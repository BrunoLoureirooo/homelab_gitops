# Plan: the nightly media disk picker

Audience: the operator, and a cheaper language model implementing PR-E of `docs/plans/mini04-vm.md`. Written
2026-12-06. Facts are marked as in that plan; the API facts are in its section 3.4 b.

## 0. Purpose, rules, non-goals

**Purpose (owner decision D3).** With three library disks, the disk a new title lands on should be the one with
the most free space, without anyone remembering to choose. New titles enter through Jellyseerr, whose Radarr and
Sonarr servers each carry a default root folder (and Sonarr an anime root folder). A nightly job resets those
defaults to the disk with the most free space.

**Rules (owner, D3):**

1. The existing per-disk root folders stay (`/library/disk{1,2,3}/{Movies,Shows,Anime}`).
2. Each title stays entirely on one disk. The job never moves, copies, renames or deletes media.
3. It only changes Jellyseerr's defaults. A title added directly in Sonarr/Radarr still gets whatever root folder
   the person picks there.

**Non-goals.** Balancing existing media. Choosing per request. Changing Sonarr/Radarr settings (not needed: the
Jellyseerr API can set the defaults, `docs/plans/mini04-vm.md` 3.4 b).

## 1. Behaviour

For each category, independently:

| Category | Free space read from | Jellyseerr field set |
|---|---|---|
| Movies | Radarr `GET /api/v3/rootfolder` | Radarr servers: `activeDirectory` |
| Shows | Sonarr `GET /api/v3/rootfolder` | Sonarr servers: `activeDirectory` |
| Anime | Sonarr `GET /api/v3/rootfolder` | Sonarr servers: `activeAnimeDirectory` |

1. Candidates: root folders whose path matches `^/library/disk(\d+)/<Category>/?$`.
2. Skip a candidate that is not `accessible` or has no `freeSpace` (disk3 unreachable): logged, not an error.
3. Skip a candidate with `freeSpace` at or below 20 GiB (Sonarr/Radarr's Minimum Free Space, arr-stack D3).
4. Pick the largest `freeSpace`; a tie goes to the lower disk number.
5. If no candidate is left: leave that default unchanged, log it, and make the run fail (exit 1) so `JobFailed`
   alerts: all disks are nearly full.
6. Jellyseerr: `GET /api/v1/settings/{radarr|sonarr}`; for every server with `is4k == false`, if the field differs,
   set it and `PUT /api/v1/settings/{radarr|sonarr}/{id}` with **the whole object it read** (the PUT replaces the
   object). Unchanged servers are not written.
7. Any HTTP error or timeout (120 s per call) marks the run failed (exit 1) after the other categories were
   handled. Nothing secret is printed: never the response bodies (they contain the Sonarr/Radarr API keys).
8. `DRY_RUN=true` logs the decisions and skips every PUT (for the first test).

Free space comes from the apps, not from mounts, so the job needs no volume, is not pinned to mini01, and cannot
hang on a dead SMB mount of its own; Sonarr computes the free space of `/library/disk3` through its own mount,
and the 120 s timeout bounds a slow answer.

## 2. Files (PR-E)

### 2.1 `talos/manifests/arr/media-disk-picker.yaml`

Header comment: purpose, rules, link to this doc, secrets used. Two objects.

**ConfigMap `media-disk-picker`**, key `pick.py` with exactly this script:

```python
"""Nightly: point Jellyseerr's default root folders at the library disk with the most free space.

docs/plans/media-disk-picker.md. Reads free space from Sonarr/Radarr, writes only Jellyseerr's
server defaults, never touches media. Never prints response bodies (they hold API keys).
"""
import json
import os
import re
import sys
import urllib.request

MIN_FREE = int(os.environ.get("MIN_FREE_GIB", "20")) * 2**30
DRY_RUN = os.environ.get("DRY_RUN", "false") == "true"
TIMEOUT = 120
SONARR = "http://sonarr.arr.svc.cluster.local:8989"
RADARR = "http://radarr.arr.svc.cluster.local:7878"
SEERR = "http://jellyseerr.arr.svc.cluster.local:5055"
ROOT = re.compile(r"^/library/disk(\d+)/(Movies|Shows|Anime)/?$")
GIB = 2**30

# service, base URL, env var with its API key, ((category, Jellyseerr field), ...)
SOURCES = (
    ("radarr", RADARR, "RADARR_API_KEY", (("Movies", "activeDirectory"),)),
    ("sonarr", SONARR, "SONARR_API_KEY", (("Shows", "activeDirectory"), ("Anime", "activeAnimeDirectory"))),
)


def call(method, url, key, body=None):
    data = None if body is None else json.dumps(body).encode()
    req = urllib.request.Request(url, data=data, method=method, headers={
        "X-Api-Key": key, "Accept": "application/json", "Content-Type": "application/json"})
    with urllib.request.urlopen(req, timeout=TIMEOUT) as resp:
        return json.load(resp)


def pick(folders, category):
    best = None  # (path, free, disk)
    for f in folders:
        m = ROOT.match(f.get("path", ""))
        if not m or m.group(2) != category:
            continue
        path, free, disk = f["path"].rstrip("/"), f.get("freeSpace"), int(m.group(1))
        if not f.get("accessible") or free is None:
            print(f"{category}: skip {path} (not accessible)")
            continue
        if free <= MIN_FREE:
            print(f"{category}: skip {path} ({free / GIB:.1f} GiB free, not above the minimum)")
            continue
        if best is None or free > best[1] or (free == best[1] and disk < best[2]):
            best = (path, free, disk)
    return best


def main():
    failed = False
    wanted = {}  # service -> {field: path}
    for service, base, key_env, categories in SOURCES:
        try:
            folders = call("GET", f"{base}/api/v3/rootfolder", os.environ[key_env])
        except Exception as e:  # noqa: BLE001 - report and carry on with the other service
            print(f"{service}: cannot read root folders: {type(e).__name__}: {e}")
            failed = True
            continue
        for category, field in categories:
            best = pick(folders, category)
            if best is None:
                print(f"{category}: no disk above the minimum free space; default left unchanged")
                failed = True
                continue
            print(f"{category}: {best[0]} ({best[1] / GIB:.1f} GiB free)")
            wanted.setdefault(service, {})[field] = best[0]

    key = os.environ["JELLYSEERR_API_KEY"]
    for service, fields in wanted.items():
        try:
            servers = call("GET", f"{SEERR}/api/v1/settings/{service}", key)
        except Exception as e:  # noqa: BLE001
            print(f"jellyseerr {service}: cannot read settings: {type(e).__name__}: {e}")
            failed = True
            continue
        for server in servers:
            if server.get("is4k"):
                continue
            changes = {f: p for f, p in fields.items() if server.get(f) != p}
            if not changes:
                print(f"jellyseerr {service} server {server['id']}: unchanged")
                continue
            for f, p in changes.items():
                print(f"jellyseerr {service} server {server['id']}: {f} {server.get(f)} -> {p}")
            if DRY_RUN:
                print("dry run: not written")
                continue
            server.update(changes)
            try:
                call("PUT", f"{SEERR}/api/v1/settings/{service}/{server['id']}", key, server)
            except Exception as e:  # noqa: BLE001
                print(f"jellyseerr {service} server {server['id']}: write failed: {type(e).__name__}: {e}")
                failed = True
    print("result: " + ("FAILED" if failed else "ok"))
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
```

**CronJob `media-disk-picker`** (namespace `arr`), modelled on `talos/manifests/backup-replica/mirror-cronjob.yaml`:

- `schedule: "15 5 * * *"` (05:15 UTC, after the 03:45 `arr-nightly` Velero schedule), `timeZone` not set (UTC
  like the other CronJobs), `concurrencyPolicy: Forbid`, `startingDeadlineSeconds: 3600`,
  `successfulJobsHistoryLimit: 3`, `failedJobsHistoryLimit: 3`.
- `jobTemplate.spec`: `backoffLimit: 1`, `activeDeadlineSeconds: 900`; pod `restartPolicy: Never`,
  `automountServiceAccountToken: false`; **no nodeSelector, no toleration** (any untainted node).
- Container `picker`: image `docker.io/library/python:3.13-alpine@sha256:<digest>` (on 2026-12-06 the tag's index
  digest was `sha256:9ef1a599f863231c3d91e941389bfdc4a2d6070557243d54df1a4e57015b960e`, read from the Docker Hub
  API; re-resolve with `docker buildx imagetools inspect docker.io/library/python:3.13-alpine` and keep the tag as a
  comment); `command: ["python3", "-I", "/script/pick.py"]`.
- env: `SONARR_API_KEY` from Secret `sonarr-secrets` key `SONARR__AUTH__APIKEY`; `RADARR_API_KEY` from
  `radarr-secrets` key `RADARR__AUTH__APIKEY`; `JELLYSEERR_API_KEY` from `media-disk-picker` key
  `JELLYSEERR_API_KEY`; `MIN_FREE_GIB: "20"`; `DRY_RUN: "false"`; `PYTHONDONTWRITEBYTECODE: "1"`.
- `securityContext`: pod `runAsNonRoot: true`, `runAsUser: 65534`, `runAsGroup: 65534`,
  `seccompProfile: RuntimeDefault`; container `allowPrivilegeEscalation: false`, `readOnlyRootFilesystem: true`,
  `capabilities.drop: [ALL]`.
- resources: requests `cpu: 10m, memory: 32Mi`, limits `cpu: 200m, memory: 64Mi`.
- volume: ConfigMap `media-disk-picker` at `/script`, read-only.

### 2.2 Other files

- `talos/manifests/arr/kustomization.yaml`: add `media-disk-picker.yaml` after `jellyseerr.yaml`; update the header
  comment.
- `talos/manifests/monitoring/rules-core.yml`, after `BackupReplicaMirrorFailed`:

  ```yaml
      - alert: MediaDiskPickerStale
        expr: time() - kube_cronjob_status_last_successful_time{namespace="arr", cronjob="media-disk-picker"} > 36 * 3600
        labels: {severity: warning}
        annotations: {summary: "The media disk picker has not succeeded for more than 36 h (it runs nightly): Jellyseerr's default root folders may point at a full disk"}
  ```

  A failed run is already caught by `JobFailed` (`rules-core.yml` line 203). The stale rule also catches a Job that
  never starts (for example the Secret is missing, which leaves the pod in `CreateContainerConfigError`, not
  failed). Note: before the first success the metric does not exist, so the rule is silent until then.
- `talos/sealed-secrets/kustomization.yaml`: header comment line
  `media-disk-picker.yaml  arr/media-disk-picker  JELLYSEERR_API_KEY (Jellyseerr's API key, for the nightly
  picker)`. The owner adds the sealed file and its `resources:` entry on the PR branch (runbook step 21 of the
  mini04 plan); the PR cannot merge before that (`check-sealed-secrets-listed.sh`, kustomize build).
- `docs/plans/arr-stack.md` section 4.4: after "New titles default to disk2 ...", add: "Since PR-E of
  `docs/plans/mini04-vm.md` the default is set nightly by `media-disk-picker` (`docs/plans/media-disk-picker.md`)."

## 3. Verification

The script above was run on 2026-12-06 against a local mock of the three APIs [RAN]: with disk3 at 235 GiB it set
all three defaults to disk3 and the PUT bodies differed from the GET objects only in the changed fields (API keys
kept); with disk3 `accessible: false` it skipped disk3, chose disk2 and wrote nothing (unchanged); with every disk
at 10 GiB it changed nothing and exited 1; a 4K server was left alone.

1. Before the PR: run the script locally against a mock (or with `DRY_RUN=true` against port-forwards) and check:
   picks the larger disk; skips an inaccessible disk; skips a disk at or below 20 GiB; exits 1 when nothing
   qualifies; PUT body equals the GET object except the changed fields; nothing printed contains an API key.
2. CI: `kustomize build talos/manifests/arr | kubeconform -strict -ignore-missing-schemas`; `promtool check rules`
   on `rules-core.yml` if available (or the repo's monitoring check); `run-all-guards.sh`.
3. After sync: first run by the Argo CD "Create Job" action (owner). Log shows three category lines and
   `result: ok`; Jellyseerr > Settings > Services shows the chosen folders. With disk3 empty (about 235 GiB) and
   disk2 at 227.6 GiB the first run is expected to move all three defaults to disk3.
4. Outage test (mini04 plan step 22): with the VM stopped a run logs `skip /library/disk3/... (not accessible)`
   and picks disk2.

## 4. Failure modes

| Symptom | Cause | Fix |
|---|---|---|
| `JobFailed` for `media-disk-picker-*` | an API call failed, or no disk above 20 GiB | read the Job log; free space or fix the app |
| `MediaDiskPickerStale` | Job not starting (Secret missing, image pull) or failing for 36 h | `kubectl -n arr describe job ...` |
| 401 from Jellyseerr | API key regenerated in the UI | re-seal `media-disk-picker` |
| Defaults flip nightly between two disks | free space within a few GiB | expected (K8 in the mini04 plan) |
