# Plan: the arr stack (Sonarr, Radarr, Prowlarr, Bazarr, Jellyseerr), importers on mini01

Audience: a local language model working on this repository for the operator. Follow it literally, one work
package (WP) at a time. Where it says STOP, stop and report to the operator; do not decide for him.

Written 2026-10-25, reworked 2026-12-01 for layout A (owner decision, see section 5 and
`docs/adr/0002-arr-apps-on-mini01-staging-over-smb.md`). Branch for this plan: `feat/arr-stack` (PR #19, docs only).
Nothing in this document has been deployed or applied; the manifests live in the code PRs of the stack, not here.

## 0. Purpose, scope, non-goals, definition of done

### Purpose

Run the Servarr media-management applications and the request catalogue as software deployments, so that:

- Sonarr (TV) and Radarr (movies) manage the Jellyfin library that lives on mini01's two Toshiba disks, and run on mini01 next to it;
- Prowlarr is the central place that feeds Sonarr and Radarr, Bazarr adds subtitles to the same library, and
  Jellyseerr is the single request catalogue for movies and shows (decision D16);
- the apps talk to the download client (qBittorrent on mini03, written by the torrent-gluetun plan) and tell Jellyfin to rescan;
- Jellyseerr, Prowlarr, Bazarr, Sonarr and Radarr have their own tailnet-only web address (D11, amended 2026-12-02);
  each app's configuration is backed up, and every credential is sealed or kept in the operator's password manager.

### Layout A in one paragraph

mini03 (the Talos VM on victus) is for torrenting only: qBittorrent, gluetun and a small Samba pod `staging-share`
that exports the staging folder. Everything else of the stack runs on **mini01** and writes the library directly
through static local PVs on `/var/mnt/media` and `/var/mnt/media2` (local PVs, not hostPath, so namespace `arr`
stays Pod Security baseline). Sonarr and Radarr read finished downloads over SMB from `staging-share`, mounted at
`/downloads`, the same path qBittorrent uses on mini03. The `library-share` Samba pod on mini01 is dropped.

### SCOPE LIMIT (read this first)

This plan covers **INFRASTRUCTURE ONLY**: deployment, storage, networking, credentials, backups, and how the
apps connect to each other, to Jellyfin and to the download client.

It deliberately does **not** cover, research or list: indexers, trackers, release groups, or any source
of media. The operator configures all of that himself, in the applications' own web UIs. If an executor is tempted to
"help" by adding sources, search providers or content lists anywhere (manifests, notes, PR text, commit
messages), it must not. Bazarr subtitle **providers** are likewise only touched at infrastructure level
(WP8: where the credentials live and what network access is needed); choosing providers is the operator's.

### Non-goals

- No Lidarr, Readarr, FlareSolverr or any other companion. (Later plans.) Jellyseerr is included since 2026-12-01 (D16).
- No changes to Jellyfin's deployment, to the NAS, to the torrent client or to the mini03 VM itself (their own plans).
- No SSO/OIDC. The apps use their own forms login (section 6); Jellyseerr logs in with Jellyfin accounts. Authentik is a separate plan.
- No Postgres: each app keeps its default SQLite database in its config volume (decision D9).
- No Deluge (considered and rejected, D18). No live cluster change by the executor, ever (section 1).

### Definition of done (checklist)

- [ ] WP0 audit report delivered and every `[ASSUMED]` interface confirmed or corrected.
- [ ] Namespace `arr` exists at baseline; local PVs/PVCs `library-disk1`, `library-disk2` (mini01) and the SMB claim `downloads` are Bound; PVC `staging` and the pod `staging-share` run on mini03.
- [ ] PVCs `sonarr-config`, `radarr-config`, `prowlarr-config`, `bazarr-config`, `jellyseerr-config` are Bound on mini01 (`topolvm-fast`).
- [ ] Sonarr, Radarr, Prowlarr, Bazarr, Jellyseerr run on mini01, image pinned by digest, explicit resources, health OK.
- [ ] `/library/disk1`, `/library/disk2` (local) and `/downloads` (SMB, importers only) are mounted with the same paths everywhere they appear.
- [ ] A test import copies a file from `/downloads` to `/library/diskN` as uid 1000 and Jellyfin shows it after the automatic rescan.
- [ ] Jellyseerr, Prowlarr and Bazarr are reachable on the tailnet at `https://jellyseerr`, `prowlarr`, `bazarr` (short names; full names never committed) and demand a login. Sonarr and Radarr are reachable only through `kubectl port-forward`.
- [ ] Prowlarr is linked to Sonarr and Radarr; Sonarr and Radarr use the download client; Bazarr is linked to Sonarr and Radarr; Jellyseerr is linked to Jellyfin, Sonarr and Radarr.
- [ ] Velero schedule `arr-nightly` runs and a restore test (section 8) has been done by the operator.
- [ ] All guards pass (`bash .github/scripts/run-all-guards.sh`, currently 18 checks); the BACKLOG row for the arr stack is updated.

## 1. Rules for the executor

1. **PR-only.** You change files in the repository and open pull requests. The operator merges and syncs Argo apps
   himself in the Argo web UI. Never push to `main`, never force-push, never merge, never delete a branch.
2. **The cluster is read-only for you.** Allowed: `get`, `describe`, `logs`, `top`, and `exec ... -- <read-only
   command>` (for example `df`, `ls`, `stat`, `cat` of non-secret files). Always pass `--context admin@<cluster>`.
   Forbidden: `apply`, `create`, `delete`, `patch`, `edit`, `scale`, `rollout`, `replace`, `label`, `annotate`,
   `drain`, `cordon`, `taint`, any `talosctl` write, any `argocd app sync`, any `velero create`. Never suggest
   `kubectl patch/apply` to the operator as a fix: changes go through a PR and an Argo sync.
3. **No secrets.** Never print, decode or paste a secret value. Never run `get secret -o yaml/json/jsonpath`.
   `describe secret` (key names only) is fine. API keys, passwords and tokens never enter the repo in clear text,
   a PR description, a log or a chat. Only the operator creates sealed files (section 6), with values he generates.
   Do not run `cat` on `/config/config.xml` or Bazarr's `config.yaml`: they contain the API key.
4. **No host details in files.** Do not write IPv4 addresses or CIDRs, MAC addresses, disk serial numbers,
   `/dev/disk/by-id` names or any `*.ts.net` name. Use placeholders such as `<node-ip>`, `<tailnet-name>`.
   The guard `check-no-host-details.sh` rejects them.
5. **Draft PRs, one concern per PR.** Branch from current `origin/main`: `git fetch origin && git switch -c
   <branch> origin/main`. Open every PR as a **draft**. Commit message ends with the line
   `Co-Authored-By: Claude Sonnet 5.5 <noreply@anthropic.com>`; PR descriptions end with the line
   `🤖 Generated with [Claude Code](https://claude.com/claude-code)`.
6. **Guards.** Before every commit run `bash .github/scripts/run-all-guards.sh`. All lines (18 checks today) must start with `OK`.
   Never edit a guard to make it pass; if one fails and you cannot fix your own file, STOP.
7. **Generated files.** After changing any `talos/apps-src/*.yaml`, run `talos/render-apps.sh --force` and commit
   the generated `talos/apps/*.yaml` too. Every Application needs one line in
   `talos/test/empty-cluster-expectations.txt`.
8. **StorageClass.** The cluster's only class is `topolvm-fast`, not marked default. Every PVC you write must set
   `storageClassName: topolvm-fast` (the ghcr-app template's PVC omits it: known gap, do not copy that part).
9. **Explicit resources.** Every container sets `resources.requests` and `resources.limits` for cpu and memory.
10. **Images pinned by digest**, tag kept in a comment, never `latest`.
11. **STOP conditions.** Stop and report (format in section 11) if: a precondition of a WP is false; a command's output
    differs from the "expected" in a way not covered by a troubleshooting row; a guard fails; a decision in
    section 5 that the WP depends on is missing or contradicted; you would have to write a value only the operator can supply; you
    would have to touch a file outside the WP's list; a command prints something that looks like a secret.
12. **Never decide a the operator decision.** Section 5 lists them. Where a default is recommended, you may use it only if
    the operator has said "use the defaults" in writing in the task you were given; otherwise ask.
13. If reality differs from this plan, trust what you see, write the difference in your report and ask.
14. **Scope limit** (section 0) applies to everything you write.

## 2. Prerequisites and dependencies

Each row: what is needed, the read-only command that proves it, and what to do if not.

| # | Needs | Proof (read-only) | Expected | If not |
|---|---|---|---|---|
| P1 | Node `mini03` exists and is Ready (needed only for the torrent side: `staging`, `staging-share`; the apps on mini01 do not depend on it) | `kubectl --context admin@<cluster> get node mini03` | one row, `Ready` | WRITE the PRs anyway, but mark them "do not sync until mini03 is Ready" in the PR text. The operator syncs `arr` only after P1 is true (Sonarr/Radarr need `/downloads`). |
| P2 | mini03 labels/taint as designed (matters for `staging-share`; mini01 taints are checked in WP0 step 2): taint `node-role.homeserver/tier=mobile:NoSchedule` `[ASSUMED]` from `docs/dr/mini03.md` on branch `talos/victus-vm` | `kubectl --context admin@<cluster> get node mini03 -o jsonpath='{.spec.taints}'` | contains key `node-role.homeserver/tier` | If the taint differs, change the toleration of `staging-share` in WP2 accordingly and say so in the report. |
| P3 | mini03 has the Talos user volume `staging` (`/var/mnt/staging`, 283 GiB; the owner may shrink the VM later) `[ASSUMED]`; mini01 has `/var/mnt/media` and `/var/mnt/media2` | After P1: `kubectl --context admin@<cluster> get pv` shows nothing for staging yet; check Talos config in `talos/patches/volumes-mini03.yaml` (branch `talos/victus-vm` or main once merged) | files define `staging` | STOP and ask the operator. |
| P4 | Storage class `topolvm-fast` | `kubectl --context admin@<cluster> get sc` | `topolvm-fast ... rancher.io/local-path ... WaitForFirstConsumer` | STOP. |
| P5 | `csi-driver-smb` runs on mini01 (where the importers mount `/downloads`) | `kubectl --context admin@<cluster> -n kube-system get ds csi-smb-node -o jsonpath='{.spec.template.spec.tolerations}'` | `[{"operator":"Exists"}]` (verified 2026-10-25) | If the node plugin does not run on mini01, STOP: the SMB volume `downloads` cannot mount. |
| P6 | Jellyfin runs on mini01 with the two disks | `kubectl --context admin@<cluster> -n homeserver get deploy jellyfin` | `1/1` | STOP. |
| P7 | Download client Service `qbittorrent` in namespace `arr`, port 8080 (written by the torrent-gluetun plan) `[ASSUMED]` | `kubectl --context admin@<cluster> -n arr get svc qbittorrent` | port `8080/TCP` | The arr stack can be deployed without it, but section 7 WP9 (linking) cannot be finished. Continue with WP2-WP8 and report. |
| P8 | Staging volume claim `staging` in namespace `arr`, mounted by qBittorrent at `/downloads`; created by WP2 step 4 of THIS plan (D6), consumed by the torrent-gluetun plan | `kubectl --context admin@<cluster> -n arr get pvc staging` | absent before WP2; `Bound` after WP2 (or pending until mini03 is up) | If it already exists, the torrent PR created it against D6: STOP and tell the operator; exactly one PR may define it. |
| P9 | Namespace `arr` pod-security level compatible with these pods | `kubectl --context admin@<cluster> get ns arr --show-labels` | no label (baseline, D7) or `privileged` (after the torrent PR) | Either is fine for our pods; this plan never sets the label. |
| P10 | Sealed Secrets controller and the committed certificate | `ls argocd/sealed-secrets/pub-cert.pem` | file exists | STOP. |
| P11 | Velero node agent reaches mini01 (arr apps) and mini03 (`qbittorrent-config`) | `kubectl --context admin@<cluster> -n velero get ds node-agent -o jsonpath='{.spec.template.spec.tolerations}'` | a pod on mini01 and one on mini03 (`get pods -o wide`) | mini01 is fine (verified 2026-10-25). For mini03, WP7 adds `nodeAgent.tolerations` to `talos/values/velero.yaml`; the staging volume itself is not backed up. |

### What depends on this service

- Nothing else is blocked on it. Soft links: Homepage (a tile per app, using the API keys of section 6) and Monitoring (scrape/blackbox targets `sonarr.arr.svc:8989` etc.) `[ASSUMED]` plans written elsewhere.
- The torrent-gluetun plan is the other half: both live in namespace `arr`. qBittorrent writes the claim `staging` on mini03; the importers on mini01 read the same files over SMB through `staging-share` (section 4.2).

## 3. Facts about this service

Marks: `[verified <url>]` = read in the official source on 2026-10-25; `[UNVERIFIED]` = not confirmed, with how to confirm.

### 3.1 Images

Image family: LinuxServer.io (`lscr.io/linuxserver/<app>`, mirrored at `ghcr.io/linuxserver/<app>`), because it is
the family the Servarr wiki's own examples use and its pages document every variable below
`[verified https://docs.linuxserver.io/images/docker-sonarr/]`. (Alternative: hotio, decision D4.)
The template script `docs/templates/ghcr-app/new-app.sh` resolves digests only on `ghcr.io`; since the same images
are at `ghcr.io/linuxserver/...`, the **digest lookup works** and is done with the read-only query below.

**D17 (2026-12-01): use the newest versions** (fresh install): Sonarr and Bazarr the latest LinuxServer rebuilds, Radarr the 7.x major, Prowlarr the 3.x major. The exact tags and digests are set and recorded in the code PRs. The table below is the 2026-10-25 research, kept only as the history of the older pins; do not copy these digests.

| App | Image reference to pin | OLD version tag (2026-10-25, superseded by D17) | OLD digest (do not use) |
|---|---|---|---|
| Sonarr | `ghcr.io/linuxserver/sonarr` | `4.0.20.3014-ls329` | `sha256:44b06045a98bc1f237b9ffefc4b28dab64cb29305e4a2a94875ae93b5224e4cc` |
| Radarr | `ghcr.io/linuxserver/radarr` | `6.4.4.10685-ls323` | `sha256:fc0ae3c50f8128b97e84381903ec8d6845c3a569641cb7117c124376cccb57c1` |
| Prowlarr | `ghcr.io/linuxserver/prowlarr` | `2.6.5.5623-ls165` | `sha256:b3b00047ed20f6ce2b16780145cb6a0acb51c9e28ea6aa6f5dcd33c7034f1797` |
| Bazarr | `ghcr.io/linuxserver/bazarr` | `v1.6.2-ls369` | `sha256:946dc8c5bb5331418eac60050cf40a63cb8f66ac039841dda493870e3559799c` |

Tags found via `gh api "repos/linuxserver/docker-<app>/releases?per_page=100"` (first tag starting with a digit or `v`);
the digests were resolved from `ghcr.io` with the query below. The executor re-runs the query in WP0 and, if a newer
stable release exists, uses it for Sonarr/Bazarr and the D17 majors for Radarr/Prowlarr (the owner chose the newest). Do **not** use the maintainers' `develop`,
`nightly` or `development` tags.

Digest lookup (read-only registry query; save as a scratch file OUTSIDE the repository, for example `/tmp/arr-digest.sh`,
and run with `bash /tmp/arr-digest.sh sonarr 4.0.20.3014-ls329`):

```bash
#!/usr/bin/env bash
# usage: arr-digest.sh <linuxserver-repo-name> <tag>
set -euo pipefail
repo="linuxserver/$1"; tag="$2"
tok="$(curl -fsS "https://ghcr.io/token?scope=repository:${repo}:pull" | jq -r .token)"
curl -fsSI -H "Authorization: Bearer ${tok}" \
  -H "Accept: application/vnd.oci.image.index.v1+json, application/vnd.docker.distribution.manifest.list.v2+json, application/vnd.oci.image.manifest.v1+json, application/vnd.docker.distribution.manifest.v2+json" \
  "https://ghcr.io/v2/${repo}/manifests/${tag}" | tr -d '\r' | awk 'tolower($1)=="docker-content-digest:"{print $2}'
```

Expected: one line `sha256:<64 hex>`. Empty output means the tag does not exist: stop and report.
The image reference in manifests is `ghcr.io/linuxserver/<app>@sha256:<digest> # <tag>` (the registry mirror gives the
same digest as `lscr.io`; if the operator prefers `lscr.io`, say so in the PR and he decides). The tags carry an architecture
manifest list; the node is amd64, so the index digest is correct.

### 3.2 Ports, data paths, variables

| | Sonarr | Radarr | Prowlarr | Bazarr |
|---|---|---|---|---|
| Web port | 8989 | 7878 | 9696 | 6767 |
| Config volume | `/config` | `/config` | `/config` | `/config` |
| Other documented volumes | `/tv`, `/downloads` | `/movies`, `/downloads` | none | `/movies`, `/tv` |
| `PUID`/`PGID`/`TZ`/`UMASK` | yes | yes | yes | yes |
| Docs | `[verified https://docs.linuxserver.io/images/docker-sonarr/]` | `[verified https://docs.linuxserver.io/images/docker-radarr/]` | `[verified https://docs.linuxserver.io/images/docker-prowlarr/]` | `[verified https://docs.linuxserver.io/images/docker-bazarr/]` |

The image pages' `/tv`, `/movies`, `/downloads` volume names are only examples; the Servarr wiki says to ignore them
and use consistent paths in all containers `[verified https://github.com/Servarr/Wiki/blob/master/docker-guide.md]`.
This plan uses `/library/disk1`, `/library/disk2` and `/downloads` identically in every pod.

Servarr settings by environment variable `[verified https://github.com/Servarr/Wiki/blob/master/sonarr/environment-variables.md]`:
pattern `SONARR__<NAMESPACE>__<ITEM>`; relevant names are `SONARR__AUTH__APIKEY`, `SONARR__AUTH__METHOD`,
`SONARR__AUTH__REQUIRED`, `SONARR__AUTH__TRUSTCGNATIPADDRESSES`, `SONARR__SERVER__PORT`, `SONARR__SERVER__URLBASE`.
Variables override `config.xml`; the app must be restarted after a change; names are case-sensitive.
Prowlarr uses the same pattern with prefix `PROWLARR__` (`PROWLARR__AUTH__APIKEY`, `..._METHOD`, `..._REQUIRED`)
`[verified https://github.com/Servarr/Wiki/blob/master/prowlarr/environment-variables.md]`.
Radarr: the wiki has an equivalent page (`radarr/environment-variables.md`); the names `RADARR__AUTH__APIKEY`,
`RADARR__AUTH__METHOD`, `RADARR__AUTH__REQUIRED` follow the same rule `[UNVERIFIED for Radarr specifically: WP0
step 9 greps that page]`.
Accepted values `[verified https://github.com/Servarr/Wiki/blob/master/sonarr/settings.md]`: method `Basic`, `Forms`,
`External` (`None` is not selectable for new installs and is treated as Forms in v5); required `Enabled` or
`DisabledForLocalAddresses`. Use `Forms` and `Enabled`. The wiki records a high-severity bypass (CVE-2026-30975) of
`DisabledForLocalAddresses` behind a proxy that spoofs `X-Forwarded-For`; with `Enabled` it does not apply, which is
why this plan never uses `DisabledForLocalAddresses`.

Bazarr has **no documented environment variable for its API key or login** `[UNVERIFIED: confirm at
https://wiki.bazarr.media/ or the Bazarr settings UI]`; its key and login are set in the UI (section 6).

### 3.3 Health endpoints

- Sonarr/Radarr/Prowlarr expose `GET /ping` (JSON status) without login `[UNVERIFIED: not found in the wiki pages
  read; confirm with the check in WP3 step 8]`. Manifests therefore use a **tcpSocket probe** (certain), and the plan adds
  the `/ping` check as a manual verification.
- Bazarr: tcpSocket on 6767 (an HTTP health URL is `[UNVERIFIED]`).
- LinuxServer images document no HEALTHCHECK `[verified, Sonarr page: "Health check: not documented"]`.

### 3.4 Image runtime behaviour

- The images use s6 and, by default, **start as root and drop to `PUID`/`PGID`** `[verified docs.linuxserver.io]`. So the container needs
  the default capabilities (chown, setuid, setgid, dac_override). Therefore these pods do NOT `drop: [ALL]`
  and do NOT set `allowPrivilegeEscalation: false`; they run at the Pod Security **baseline** level. Decision D5 covers
  trying the documented non-root mode later.
- Non-root mode exists: set `user: <uid>:<gid>`, `PUID`/`PGID` have no effect, `/run` must be a tmpfs owned by the
  user, permissions of mounts are your job `[verified https://docs.linuxserver.io/misc/non-root/]`. Whether it is
  supported for each of the four images is `[UNVERIFIED]` ("each image's readme notes whether non-root is supported").
- Read-only root filesystem is documented as supported for the images `[verified, image pages]` but needs the extra tmpfs
  mounts from the maintainers' read-only guide; not used in the first iteration.
- The apps update themselves only through image replacement; the maintainers advise against in-container updates
  `[verified, Bazarr page]`. Upgrade = bump the digest (section 10).

### 3.5 Resource needs

From `docs/dr/mini03.md` (branch `talos/victus-vm`): "Sonarr, Radarr and Prowlarr about 300 MB each" (now counted on mini01, 4.6). Bazarr's
subtitle processing can spike. Values chosen are in section 4.

### 3.6 Upgrade and migration notes

- Servarr databases migrate forward on start and cannot be downgraded: take an in-app backup first (section 8), then upgrade.
- D17 puts Radarr on the 7.x major and Prowlarr on the 3.x major from the first start (fresh install, no migration of an old database). Read the projects' release notes in the code PR `[UNVERIFIED: release notes not read]`.

### 3.7 Servarr behaviours this design relies on (all `[verified https://github.com/Servarr/Wiki/blob/master/sonarr/settings.md]` unless noted)

- Hardlinks and atomic moves need the same filesystem and mounts; otherwise Sonarr "will fall back and copy the file then
  delete from the source" (moves) or copy (torrent, left for seeding).
- Torrent downloads: "Completed files are left in their original location to allow you to seed the file"; Sonarr
  hardlinks if possible or copies.
- Media Management has "Skip Free Space Check" and "Minimum Free Space" ("prevent import if it would leave less than this
  amount of disk space available"), and the root folder list shows each folder's free space.
- Remote Path Mappings are a "dumb find and replace" for when the application and the download client do not see the
  same paths; not needed when both mount the same path.
- Backups: Settings > General > Backups; folder relative to the appdata folder; default interval 7 days, default retention 28 days.
- `Authentication Required: Enabled` is recommended.


## 4. Architecture and placement

### 4.1 The central design problem and decision (layout A)

Downloads finish on mini03's staging volume (`/var/mnt/staging`, its own virtual disk). The library lives on mini01's
two physical disks (`/var/mnt/media` = disk1, `/var/mnt/media2` = disk2), which only mini01 can mount. Sonarr and
Radarr must (a) read the finished file, (b) write it into the library with the right name, (c) later see the library
to detect upgrades and missing episodes, and (d) tell Jellyfin.

Facts that shape every option:

- **Hardlinks are impossible** between mini03 and mini01 (different machines, different filesystems). The import is
  always a **copy**, and with layout A the copy crosses the network once, over SMB. For torrents the source stays (it is
  still seeding); the staging copy is removed later by the torrent client's seeding limits or by the arr "Remove
  Completed" option. So every title temporarily occupies space on staging AND on the library disk.
- **Atomic moves are impossible** for the same reason. While a copy is in progress the library folder contains a partial
  file, so Jellyfin must be told to rescan only AFTER the import finishes (section 4.5) and its real-time monitor stays
  off for these folders (D8).
- The library disks are **independent filesystems with no redundancy** and are not backed up by Velero. The arr apps
  WRITE there, so the blast radius of a bug or a wrong click is real (section 9).
- The library is not on the NAS, so a plain SMB/CSI share from the NAS does not help.

Options evaluated (D1 keeps the old letters; there is no option (a) in the owner's table):

| Option | How | Verdict |
|---|---|---|
| (b) Importers on mini03, SMB export of the disks from `library-share` on mini01 | The original plan, ADR 0001. | **Superseded** by layout A (ADR 0002): it put every app on mini03 and needed an extra writable Samba pod on mini01. |
| (b-split) Sonarr/Radarr on mini03, the rest on mini01 | Importers next to staging, library over SMB. | Rejected: still needs a writable library share, and splits the stack over two nodes. |
| (c) Importers on mini01 | Library access is local; downloads are fetched from mini03 over SMB. | **CHOSEN, adjusted (layout A).** Keeps mini03 minimal (torrenting only, the owner may shrink the VM). |
| (d) A copy Job | A handoff folder plus a Job. | Rejected: the apps must see the FINAL library folder to track files, upgrade and rename. |
| (b2) NFS instead of SMB | NFS server pod. | Rejected: no `nfsd` on Talos `[UNVERIFIED]`, nothing in the repo uses NFS. |

Why layout A: mini01 has headroom (live use about 20 percent CPU and about 4.9 of 11.5 GiB; requests 48 percent of
memory), mini02 is cordoned, and the owner wants mini03 as small as possible. **Cost, recorded on purpose:** about
1.3 GiB more memory on mini01, which is the busiest node and the control plane. The limits sums of section 4.6 are
the worst case; WP0 step 2 re-measures before WP3 is synced.

```
 mini01 (Talos, 4 cores, 12 GiB, control plane)                 mini03 (Talos VM on victus, torrenting only)
 ┌────────────────────────────────────────────────┐             ┌──────────────────────────────────────────┐
 │ ns homeserver: Jellyfin (hostPath ro disks)    │             │ ns arr                                   │
 │ ns arr (baseline):                             │   SMB 445   │  qbittorrent + gluetun [torrent plan]    │
 │  sonarr radarr prowlarr bazarr jellyseerr      │◀─ csi-smb ──│   /downloads = PVC staging (local PV)    │
 │   /config  PVC topolvm-fast                    │  PV downl.  │  staging-share (Samba, mounts `staging`) │
 │   /library/disk1 /library/disk2                │             │   exports the staging folder             │
 │     = local PVs on /var/mnt/media, /media2     │             │  (+ monitoring, minio-replica, see dr)   │
 │   /downloads (sonarr, radarr) = SMB from mini03│             └──────────────────────────────────────────┘
 │  Ingress (tailscale): jellyseerr prowlarr bazarr│
 │  Sonarr/Radarr: no ingress, kubectl port-forward│
 └────────────────────────────────────────────────┘
```

### 4.2 Same paths everywhere (so no remote path mapping)

| Path | Backing | Pods |
|---|---|---|
| `/library/disk1` | static local PV on mini01 `/var/mnt/media` (whole disk 1) | sonarr, radarr, bazarr |
| `/library/disk2` | static local PV on mini01 `/var/mnt/media2` (whole disk 2) | sonarr, radarr, bazarr |
| `/downloads` (importers) | SMB share of `staging-share` on mini03, static PV + PVC `downloads` (csi-driver-smb) | sonarr, radarr |
| `/downloads` (client) | PVC `staging` (local PV on mini03 `/var/mnt/staging`), local to the pod | qbittorrent, staging-share (the share's source) |
| `/config` | PVC `<app>-config` (`topolvm-fast`, on mini01) | each app |

Prowlarr, Jellyseerr and Bazarr mount only what the table lists for them (Prowlarr and Jellyseerr: `/config`). Because
`staging-share` exports exactly the folder qBittorrent writes to, and Sonarr and Radarr mount it at the same
`/downloads` path, the path the client reports is valid inside Sonarr/Radarr and **no Remote Path Mapping is needed**.
Sonarr and Radarr do not share the RWO claim `staging`: they only see the SMB view of it.

### 4.3 Permissions (uid 1000)

- Local library PVs are plain directories of the node: files written by an app running as uid 1000 are owned by
  1000:1000, readable by Jellyfin (uid/gid 1000, read-only mounts). The arr containers run with PUID/PGID 1000 and UMASK
  002 ("folder permissions 775 and files 664", Servarr wiki `[verified docker-guide.md]`).
- Ownership of the existing library was verified on 2026-12-01 (`talosctl ls`): every media directory and file on both
  disks is uid:gid 1000:1000 (dirs 755, files 644); only the disk roots (mount points) are 0:0. uid 1000 can therefore rename,
  move and delete existing content, which D3 requires. The disk roots are not writable by 1000, so the `.recycle` folders
  are created by an init container (4.4, D3). WP0 step 6 re-checks ownership.
- `/downloads` over SMB: mount options on the PV (`uid=1000,gid=1000,file_mode=0664,dir_mode=0775`) present the files as
  1000:1000 to the importers. The share's credentials are in the Secret of C1; D12 keeps wording neutral about the account.
- Sonarr/Radarr "Set Permissions" stays OFF (the default).

### 4.4 The two-disk split rule, free space and the recycle bin

Rule (from Jellyfin's layout): **every title lives entirely on one disk.** Each app has TWO root folders and every title
is added with exactly one of them:

- Sonarr root folders (D3): `/library/disk1/Shows`, `/library/disk2/Shows`, `/library/disk1/Anime`, `/library/disk2/Anime`.
  Anime is treated as regular series (series type Standard).
- Radarr root folders (D3): `/library/disk1/Movies` and `/library/disk2/Movies`.
- `Music/` and `Captures/` on the disks are out of scope: no app gets a root folder there.

New titles default to disk2, chosen per title (D3). Operating rule: when adding a title choose the root folder whose
disk has more free space. Never use "Move files" between root folders unless the whole folder is moving.
Since PR-E of `docs/plans/mini04-vm.md` the Jellyseerr default is set nightly by `media-disk-picker` (`docs/plans/media-disk-picker.md`).

- Minimum Free Space 20480 MB (20 GiB) in Sonarr and Radarr (D3); "Skip Free Space Check" OFF. With local PVs the free
  space shown is the real XFS filesystem of each disk.
- **Recycle bin (D3):** the apps' built-in recycling bin with 7-day cleanup, one `.recycle` folder per disk root
  (`/library/disk1/.recycle`, `/library/disk2/.recycle`). The disk roots are root-owned 755, so **Sonarr and Radarr
  each get an init container that creates `.recycle` on each disk root** (owned 1000:1000). Because both disks are
  separate filesystems, a delete of a title on the other disk than the configured recycle path is a copy, not a rename.
  Sonarr and Radarr each take only one recycle-bin path. Both `.recycle` folders exist; the default bin is
  `/library/disk2/.recycle`, and disk1's is spare. No code change.
- Read-only check anytime: `kubectl --context admin@<cluster> -n arr exec deploy/sonarr -- df -h /library/disk1 /library/disk2 /downloads`.
- Staging must hold downloads plus seeding copies; the torrent plan's seeding limits protect it. "Remove Completed" in
  the download client settings removes the download after import and when its seeding goal is met `[UNVERIFIED wording]`.

### 4.5 Telling Jellyfin to rescan

Primary: in Sonarr and in Radarr, Settings > Connect > Add > "Emby / Jellyfin" `[UNVERIFIED name in the current UI]`, with:

- Host `jellyfin.homeserver.svc.cluster.local`, Port `8096`, Use SSL off (in-cluster plain HTTP; Service `jellyfin` port 8096).
- API Key: a Jellyfin API key (Dashboard > Advanced > API Keys > "+", app name `arr`) `[UNVERIFIED path for 10.10.7]`.
- Triggers: On Import, On Upgrade, On Rename, On Series/Movie Delete. "Update Library" ON.

Fallback and test (the operator may run it; the executor must not, it needs the key):
`curl -s -o /dev/null -w '%{http_code}\n' -X POST -H 'Authorization: MediaBrowser Token="<API_KEY>"' http://jellyfin.homeserver.svc.cluster.local:8096/Library/Refresh`
expected `204` `[UNVERIFIED: confirm against https://api.jellyfin.org/ in WP0]`. The key is typed in the UI, never committed.
Jellyseerr talks to Jellyfin through its own UI settings (WP4b), with its own Jellyfin connection.

### 4.6 Resources (requests and limits) and node capacity

Measurements given by the owner on 2026-12-01 for mini01: live use about 20 percent CPU and about 4.9 of 11.5 GiB
memory; requests at 48 percent of memory. (The 2026-10-25 figures were 740m, 5077Mi and requests 47 percent; limits are
already over-committed at 122 percent, which is normal for this cluster.) mini02 is cordoned. The cost of layout A is about
**1.3 GiB more on mini01**; mini01 is the busiest node and the control plane, so WP0 step 2 re-measures first.

| Container | CPU request | CPU limit | Memory request | Memory limit | Why |
|---|---|---|---|---|---|
| sonarr | 100m | 1 | 384Mi | 1Gi | idle about 300 MB; library scans and metadata refresh spike |
| radarr | 100m | 1 | 384Mi | 1Gi | same |
| prowlarr | 50m | 500m | 192Mi | 512Mi | light |
| bazarr | 100m | 1 | 256Mi | 768Mi | subtitle search and (optional) sync spikes |
| jellyseerr | 50m | 500m | 192Mi | 512Mi | Node.js, SQLite `[ASSUMED]`; the code PR fixes the final numbers |
| staging-share (mini03) | 50m | 500m | 64Mi | 256Mi | smbd, I/O-bound |

The `arr` namespace has no LimitRange today; the explicit values are mandatory anyway (rule 9). The code PRs may
adjust the numbers; this table is the starting budget.

### 4.7 Placement and namespaces

- Namespace `arr` (fixed by the brief): all apps, shared with qBittorrent. Pod Security: our pods meet **baseline**
  (local PVs, no hostPath), so WP2 creates `arr` without a label (D7). The torrent-gluetun plan's PR raises it to
  `privileged` when qBittorrent lands; our pods are unaffected.
- Pinning: Sonarr, Radarr, Prowlarr, Bazarr, Jellyseerr pin to mini01 (`nodeSelector: kubernetes.io/hostname: mini01`;
  check for a control-plane taint and tolerate it only if present, WP0). `staging-share` pins to mini03 with its
  toleration `[ASSUMED]`.
- `library-share` does not exist any more; nothing is added to `homeserver`.

## 5. Decisions (owner, 2026-12-01)

All decisions below are final. "Owner" means the owner decided it; "Claude's call" means the owner delegated it. WPs no
longer wait for answers: the executor builds on these entries. The second batch (layout A) of the same day supersedes
D1, D11 and the first D2 consequences where they differ; D16 to D18 are new.

| ID | Decision | Date | By | Consequence for this plan |
|---|---|---|---|---|
| D1 | **Layout A**, effectively option (c) (importers on mini01), adjusted. mini03 is for torrenting only: qBittorrent + gluetun + a small Samba pod `staging-share` exporting the staging folder (the owner may shrink the VM later). Sonarr, Radarr, Prowlarr, Bazarr and Jellyseerr run on mini01 and write the library directly through static local PVs on `/var/mnt/media` and `/var/mnt/media2` (local PVs, not hostPath: `arr` stays baseline). Sonarr and Radarr read finished downloads over SMB from `staging-share`, mounted at `/downloads` (same path as qBittorrent on mini03). `library-share` is DROPPED. Downloads cross the network once, as a copy over SMB, no hardlinks. Reason: keep mini03 minimal; mini01 has headroom. Cost: about 1.3 GiB more on mini01 (busiest node, control plane). See `docs/adr/0002-arr-apps-on-mini01-staging-over-smb.md`; ADR 0001 is superseded. | 2026-12-01 | owner | 4.1, 4.2, 4.6, 4.7; WP2 to WP4b, WP6. |
| D2 | A: whole-disk volumes, `disk1` and `disk2` (now local PVs, not SMB shares). No Samba recycle bin (there is no library Samba any more). | 2026-12-01 | owner | WP2; the B variants (four volumes) are not used. |
| D3 | Import the EXISTING library (no "new titles only"). Root folders on both disks: `Movies/` for Radarr; `Shows/` and `Anime/` for Sonarr (Anime as regular series). `Music/` and `Captures/` are out of scope and untouched. Rename and organise ALL existing files to the apps' naming scheme. Minimum free space 20 GiB. Built-in Sonarr/Radarr recycling bin with 7-day cleanup (WP9); one `.recycle` folder per disk root, created by an init container in each of Sonarr and Radarr (WP3) because the disk roots are root-owned. New titles default to disk2, chosen per title (Claude's call). Verified 2026-12-01: existing media is uid:gid 1000:1000, dirs 755, files 644; library is small (about 11 movies, 1 show, 1 anime). | 2026-12-01 | owner (new-title default: Claude's call) | 4.3, 4.4, WP0 steps 5-6, WP3, WP9. |
| D4 | LinuxServer.io images. | 2026-12-01 | owner | Section 3 as written. |
| D5 | Root-start with PUID/PGID drop. Non-root stays optional in WP10. | 2026-12-01 | owner | WP3, WP4; WP10 optional. |
| D6 | WP2 creates PV `arr-staging` and PVC `staging` (mini03). The torrent-gluetun plan consumes the claim and must not create it. `staging-share` mounts the same claim. | 2026-12-01 | owner | WP2. |
| D7 | WP2 creates namespace `arr` at Pod Security `baseline` (no label). The torrent plan's PR raises it to `privileged` when qBittorrent lands. | 2026-12-01 | owner | WP2; 4.7. |
| D8 | Jellyfin real-time monitoring OFF for the library folders; the arr apps notify Jellyfin. | 2026-12-01 | owner | WP9 step 4. |
| D9 | SQLite in each app's config volume. | 2026-12-01 | owner | none. |
| D10 | Pre-generated, sealed API keys (section 6). | 2026-12-01 | owner | WP2, WP3 keep the `*-secrets` files and `envFrom`. |
| D11 | **Rescoped.** Only `jellyseerr`, `prowlarr` and `bazarr` get tailnet ingress (WP6). Sonarr and Radarr have NO ingress; the owner reaches them with `kubectl -n arr port-forward svc/sonarr 8989` (and `svc/radarr 7878`). **Amended 2026-12-02 (owner):** Sonarr and Radarr get a tailnet Ingress too (`sonarr`, `radarr`); their login stays enforced by env. | 2026-12-01 | owner | WP6; section 9. |
| D12 | uid 1000 for everything that touches the library; the owner chose 1000 deliberately, knowing it can modify the whole library. The account `arrimport` (SMB) is now the account for `staging-share`, if the code uses one; this plan stays neutral about whether a dedicated account exists (the code PR decides). | 2026-12-01 | owner | WP2; section 9. |
| D13 | `TZ` = `Etc/UTC`. | 2026-12-01 | owner | WP3, WP4. |
| D14 | In-app daily backups kept 14 days, plus Velero `arr-nightly` at 03:45 UTC kept 30 days. It is the ONLY Velero schedule for `arr` (the torrent plan adds none). | 2026-12-01 | owner | WP7. |
| D15 | Bazarr is included. App login lock-down is split out of WP8 into its own step that runs regardless of Bazarr. | 2026-12-01 | owner | WP4, WP8. |
| D16 | **Jellyseerr is INCLUDED** (it was excluded before). It is the single request catalogue for movies and shows: one user (the owner), auto-approve, login with Jellyfin accounts. Runs on mini01 in `arr`; tailnet name `jellyseerr`. | 2026-12-01 | owner | WP4b, WP6, WP9. |
| D17 | **Images: the newest versions**, decided because this is a fresh install. Sonarr and Bazarr move to the latest LinuxServer rebuilds; Radarr moves to the 7.x major and Prowlarr to the 3.x major. The exact tags and digests are set in the code PRs; the table in 3.1 shows the older pins only as history. | 2026-12-01 | owner | 3.1, 3.6; WP3, WP4, WP4b. |
| D18 | **Deluge was considered and rejected.** qBittorrent stays: Sonarr/Radarr categories work natively and gluetun port forwarding is easiest with qBittorrent. | 2026-12-01 | owner | none (torrent plan unchanged). |

## 6. Credentials and secret handling

Principles: no value in the repo except as SealedSecret ciphertext; generation commands never echo; the operator
keeps every credential in his password manager (Vaultwarden). Secret objects live in `talos/sealed-secrets/` (SealedSecret
objects only), each listed in that directory's `kustomization.yaml`, delivered by the auto-sync app
`talos-sealed-secrets` (prune OFF).

### 6.1 Inventory

| # | Credential | What it is | Created by / how | Secret name (namespace) | Keys | Sealed file | How the app receives it |
|---|---|---|---|---|---|---|---|
| C1 | `staging-share` account (D12, `arrimport` if the code uses one) | SMB credential for the Samba pod on mini03 and the CSI mount of `downloads` | If the code PR uses one: the operator, `openssl rand -base64 24 \| tr -d '\n' \| pbcopy` (clipboard only), then Vaultwarden. No secret is needed if the code PR exports a guest share | `[decided in the WP2 PR]` (`arr`) | `username`, `password` | `talos/sealed-secrets/<name>.yaml` | Samba pod env; CSI `nodeStageSecretRef` |
| C2 | Sonarr API key | 32 hex chars; authenticates every client of Sonarr (Prowlarr, Bazarr, Homepage) | The operator: `openssl rand -hex 16 \| tr -d '\n' \| pbcopy` | `sonarr-secrets` (`arr`) | `SONARR__AUTH__APIKEY` | `talos/sealed-secrets/sonarr-secrets.yaml` | env via `envFrom` (variable name is the exact Servarr name, verified) |
| C3 | Radarr API key | same | same | `radarr-secrets` (`arr`) | `RADARR__AUTH__APIKEY` | `talos/sealed-secrets/radarr-secrets.yaml` | env via `envFrom` |
| C4 | Prowlarr API key | same | same | `prowlarr-secrets` (`arr`) | `PROWLARR__AUTH__APIKEY` | `talos/sealed-secrets/prowlarr-secrets.yaml` | env via `envFrom` |
| C5 | Login of each of the 4 web UIs | username + password for Forms login | The operator at first visit (6.3) | none (stored hashed in the app's database in `/config`) | | | typed in the UI |
| C6 | Bazarr API key | generated by Bazarr at first start | Bazarr; read by the operator in the UI: Settings > General > Security > API Key `[UNVERIFIED path]` | none | | | used only by clients of Bazarr (for example Homepage) |
| C7 | Jellyfin API key for the arr apps | created in Jellyfin (Dashboard > Advanced > API Keys, name `arr`) | The operator | none (entered into Sonarr and Radarr connection settings, stored in their databases) | | | UI field |
| C8 | qBittorrent web login | `[ASSUMED]` created by the torrent-gluetun plan (its own secret) | the torrent plan | `[ASSUMED]` | | | typed into Sonarr/Radarr Download Client form by the operator |
| C9 | Subtitle provider logins | Bazarr provider accounts (infra note only) | The operator | none (stored in Bazarr's `config.yaml` inside the PVC, plaintext) | | | typed in the Bazarr UI; protected by the PVC, not exposed, covered by Velero |

If D10 is "read keys from the UI", C2-C4 disappear.

### 6.2 Generate and seal (The operator does this; the executor only writes the instructions into the PR)

Run in the operator's own terminal at the repository root. Nothing is printed. Replace `<app>` and `<APP>`.

```bash
# 1. generate (clipboard only) and store the value in Vaultwarden RIGHT NOW (it is not recoverable except from the cluster later)
openssl rand -hex 16 | tr -d '\n' | pbcopy

# 2. seal it for namespace arr
pbpaste | kubectl create secret generic <app>-secrets -n arr \
    --from-file=<APP>__AUTH__APIKEY=/dev/stdin --dry-run=client -o json |
  KUBECONFIG=/dev/null kubeseal --cert argocd/sealed-secrets/pub-cert.pem --format yaml \
    > talos/sealed-secrets/<app>-secrets.yaml

# 3. clear the clipboard
printf '' | pbcopy
```

Do it three times: (`sonarr`, `SONARR`), (`radarr`, `RADARR`), (`prowlarr`, `PROWLARR`). The former `library-share-credentials` Secret is **no longer needed** (library-share was dropped). If the WP2 code PR gives `staging-share` an account (C1), seal it the same way, namespace `arr`, with the secret name that PR states. Jellyseerr needs no sealed secret (its settings live in its UI and its config volume).

Then list each new file under `resources:` in `talos/sealed-secrets/kustomization.yaml` and add a header comment line
for it. A SealedSecret is bound to its name and namespace (default strict scope), so the `-n` above must be exactly
`arr` / `homeserver`. (Pattern of `docs/dr/talos-backups.md`, "Sealing the credentials"; helper
`docs/templates/ghcr-app/seal-secret.sh` creates secrets in `homeserver` only and must NOT be used for the `arr` ones.)

### 6.3 First login ("password discovery")

- **Sonarr, Radarr, Prowlarr**: the Deployments set `<APP>__AUTH__METHOD=Forms` and `<APP>__AUTH__REQUIRED=Enabled`. On the
  first visit through the tailnet address the app shows a screen to create the administrator username and password
  (or, on older builds, a page under Settings > General > Security) `[UNVERIFIED which of the two for these versions: The operator
  sees it; if neither appears, open Settings > General > Security]`. The operator chooses a username and a generated password
  and stores both in Vaultwarden. There is no default password and none in any log.
- **Bazarr**: first visit shows the setup wizard / Settings > General > Security where the operator enables authentication
  (Forms) and sets username and password `[UNVERIFIED exact UI]`. Until the operator does this, Bazarr has no login; since it is
  only on the tailnet this is acceptable for minutes, not days: WP8 makes it the very first step.
- **Never** leave an app at "Authentication: None / Not required".

### 6.4 Retrieval later (clipboard only)

```bash
kubectl --context admin@<cluster> -n arr get secret sonarr-secrets \
  -o jsonpath='{.data.SONARR__AUTH__APIKEY}' | base64 -d | pbcopy
```
(and `radarr-secrets` / `RADARR__AUTH__APIKEY`, `prowlarr-secrets` / `PROWLARR__AUTH__APIKEY`; the library password:
`-n arr get secret <the C1 secret named in the WP2 PR> -o jsonpath='{.data.password}'`, if C1 exists). The UI login passwords are only in Vaultwarden
(and, hashed, in the app database).

### 6.5 What breaks if lost, rotation

| Credential | If lost | Rotation |
|---|---|---|
| C1 (if used) | Imports fail ("access denied" / mount error), apps still start, library untouched | New value, reseal (delete old file and its kustomization line first), merge, then `kubectl rollout restart` is done by the operator through an Argo sync of `arr` (the `staging-share` pod and the importers must re-mount; the operator deletes the arr pods in Argo UI) |
| C2-C4 | The sealed copy is the source of truth; if the cluster loses it, other apps' links break (Prowlarr, Bazarr, Homepage). Recoverable from Vaultwarden. | New key, reseal, sync the app, then update every consumer (Prowlarr > Settings > Apps; Bazarr > Settings > Sonarr/Radarr) |
| C5 | Login locked out | recovery below |
| C6 | read again in the UI | Bazarr UI regenerate |
| C7 | Jellyfin notifications fail (library is not refreshed; files are still imported) | create new key in Jellyfin, update Sonarr and Radarr connection |

### 6.6 Lost admin password recovery (Sonarr/Radarr/Prowlarr)

Order of preference, each by PR or UI, never by `kubectl patch`:

1. **Restore from the app's own backup**: Velero restore of `/config` from before the change (section 8), or the in-app backup zip
   restored through System > Backup > Restore, which restores a database with the old login. Needs a login, so only useful if another
   path gets you in.
2. **Temporary external authentication through a PR**: change `<APP>__AUTH__METHOD` to `External` in the Deployment, merge, Argo sync. `External`
   means the app performs no authentication of its own `[verified settings.md]`; the app is still only reachable on the tailnet. Open
   Settings > General > Security, set Authentication to Forms with a new username and password, save. Then revert the env var in a second PR
   and sync. Because the env override wins over `config.xml`, the revert is mandatory, otherwise the app stays unauthenticated.
   `[UNVERIFIED: whether Settings > Security is editable while the env var is set; if not, use option 3.]`
3. **Reset in the database** by a one-off pod written and run by the operator (not part of this plan): scale the app to zero in Argo, mount the
   PVC, remove the user row from the SQLite database or the `AuthenticationMethod` entry in `config.xml` (see the Servarr FAQ
   `https://wiki.servarr.com/sonarr/faq`, not retrievable in this session: `[UNVERIFIED]`).

Bazarr: same options 1 and 3 (login in `config/config.yaml` under `/config`).

## 7. Work packages

General: every WP starts with `git fetch origin && git switch -c <branch> origin/main`, ends with `bash .github/scripts/run-all-guards.sh`
(all 20 `OK`), a commit with the Co-Authored-By line, `git push -u origin <branch>`, and a DRAFT PR
(`gh pr create --draft --title "..." --body-file <file outside the repo>`). PR bodies end with the 🤖 line. Order: WP0, WP1, WP2, WP3, WP4,
WP5 (the operator), WP6, WP7, WP8 (the operator), WP9 (the operator), WP10 (optional), WP11 (docs).
WP1-WP4 and WP6, WP7 can be written in parallel PRs but MERGE in order; WP3 and WP4 edit the same
`kustomization.yaml` and the second must rebase.

PRs: #21 WP2, #22 WP3, #23 WP4, #26 WP4b, #27 WP6, #25 WP7, #28 WP10, #24 WP11. The torrent PRs (`torrent/*`, on top of `arr/wp6-ingress`) are in progress and have no numbers yet.

### WP0 - Read-only audit (no files changed; output is a report)

Goal: confirm every `[ASSUMED]` and measure before anything is written. Branch: none. Preconditions: none.

1. Repository state. `git fetch origin && git log --oneline -5 origin/main`, `gh pr list --state all --limit 40`. Look for merged PRs for mini03
   (#49, #52, #71), the torrent plan, and any file named `talos/manifests/arr*`, `docs/plans/torrent-gluetun.md`. (`library-share` is dropped; none should exist.)
   Expected today: mini03 PRs draft, no arr directory. Differences: report.
2. Cluster. `kubectl --context admin@<cluster> get nodes`, `top nodes` (record mini01 CPU and memory: the owner measured about 20 percent CPU and 4.9 of 11.5 GiB; compare with section 4.6 before WP3 is synced), `get node mini01 -o jsonpath='{.spec.taints}'` (control-plane taint?) and `get node mini03 -o jsonpath='{.spec.taints}'` (fails if absent: report).
3. Namespace. `kubectl --context admin@<cluster> get ns arr --show-labels` (NotFound is fine). Check `talos/manifests/namespaces/namespaces.yaml` for an `arr` entry.
4. Staging and torrent client. `kubectl --context admin@<cluster> -n arr get svc,pvc,deploy 2>&1`. Read the torrent plan (`docs/plans/torrent-gluetun.md` on its branch/PR) for: Service name and port, the PVC name, the mount path of the downloads volume, who creates the namespace. Record in the report. Compare with section 4.2.
5. Library layout (read-only exec into Jellyfin, which mounts both disks):
   `kubectl --context admin@<cluster> -n homeserver exec deploy/jellyfin -- ls -la /media/disk1 /media/disk2`
   and `... -- df -h /media/disk1 /media/disk2`. Expected: top-level folders (the manifest comment names `Films`, `Absolutely Anything`, `anime`, `Captures` on disk1; `TopGear`, `The.Grand.Tour` on disk2) and free space per disk. Report names and free space; D3 already fixes the roots (`Movies`, `Shows`, `Anime`), so report any difference.
6. Ownership: `... -- sh -c 'find /media/disk1 /media/disk2 -maxdepth 2 ! -uid 1000 | head -20'`. Expected: empty (verified 2026-12-01, see 4.3). Anything listed: report.
7. Samba image pin: `grep SAMBA_IMAGE talos/storage/pins.env` must equal the digest used for `staging-share` in WP2 (it was `docker.io/servercontainers/samba:smbd-only-a3.24.1-s4.23.8-r0@sha256:03bdd347...`). Use whatever `pins.env` says if it changed.
8. Image tags (D17): find the newest LinuxServer tags with `gh api "repos/linuxserver/docker-sonarr/releases?per_page=30" --jq '[.[].tag_name]'` (and radarr 7.x, prowlarr 3.x, bazarr), re-run the digest query of 3.1, and read Jellyseerr's image documentation (image, port, config path, variables). Report the chosen tags.
9. Radarr variable names: `gh api repos/Servarr/Wiki/contents/radarr/environment-variables.md --jq .content | base64 -d | grep -n AUTH`. Expected `RADARR__AUTH__APIKEY`, `..._METHOD`, `..._REQUIRED`. Also `grep -n -i "ping" ` on the Servarr wiki clone (not required).
10. Velero: `kubectl --context admin@<cluster> -n velero get schedules` (names), `kubectl --context admin@<cluster> -n velero get ds node-agent -o jsonpath='{.spec.template.spec.tolerations}'`. Read `talos/values/velero.yaml` for the `schedules:` map.
11. Argo: `kubectl --context admin@<cluster> -n argocd get applications.argoproj.io | head -40` to see app name `arr` is free.
12. Jellyfin API: read https://api.jellyfin.org/ for `Library/Refresh` and the auth header form; record. This resolves 4.5 `[UNVERIFIED]`.

Verification: the report lists every item with `confirmed` or `differs: ...`. Rollback: none. STOP point: STOP and send the report to the operator; wait for the report to be accepted before WP1 (all decisions are recorded in section 5).


### WP1 - SUPERSEDED (library share on mini01)

The original WP1 (a `library-share` Samba pod on mini01 exporting both disks to the apps on mini03) is **dropped** by
layout A (D1). Its code was removed from this branch; no `library-share` Application, manifest or sealed
`library-share-credentials` Secret is needed any more. The number WP1 is kept empty so the other WP numbers (and the
PR stack) do not move. The `.recycle` folders it used to create are now created by init containers in WP3.

### WP2 - Namespace, library local PVs, staging, staging-share and the downloads SMB volume

Goal: namespace `arr` (baseline, D7); the two static local PVs and claims for the library on mini01; the staging claim
and the `staging-share` Samba pod on mini03; the static SMB PV and claim `downloads` that Sonarr and Radarr mount; the Argo
app `arr` skeleton. Branch `arr/wp2-storage` (PR #21). Preconditions: D1, D2, D6, D7, D10, D12; P1-P5.

Files (all under `talos/manifests/arr/` plus the app files): a namespaces entry only if absent (WP0 step 3), the library
local PVs and PVCs, `staging.yaml`, the `staging-share` Deployment and Service, the `downloads` SMB PV and PVC,
`kustomization.yaml`, `talos/apps-src/arr.yaml`, generated `talos/apps/arr.yaml`, one line in
`talos/test/empty-cluster-expectations.txt`.

Requirements (the code PR carries the manifests; this plan fixes only the contract):

1. **Library PVs**: `arr-library-disk1` and `arr-library-disk2`, `local:` volumes with paths `/var/mnt/media` and
   `/var/mnt/media2`, nodeAffinity to mini01, `Retain`, `storageClassName: ""`, claims `library-disk1` and `library-disk2`
   in `arr`. They are `local` PVs, not `hostPath`, so the namespace stays baseline. Capacity is nominal. Jellyfin keeps its
   own read-only hostPath mounts untouched.
2. **Staging (D6)**: PV `arr-staging` (local, mini03 `/var/mnt/staging`) and PVC `staging` in `arr`. This plan's code is the
   only creator; the torrent plan must not define it.
3. **`staging-share`** (Samba, mini03): mounts the claim `staging` and exports that folder as one share, so the files seen
   at `/downloads` by qBittorrent are the files shared. Cluster-internal Service only (no tailnet). Image: the pinned Samba
   image the repo already uses for `samba-nas` (`talos/storage/pins.env`). Whether the export is read-only, and whether it
   uses a dedicated account (the former `arrimport`, D12), is decided in the code PR; if a credential exists it is sealed.
   Pinned to mini03 with the toleration `[ASSUMED]`.
4. **`downloads`**: a static csi-driver-smb PV (`source` = the `staging-share` Service DNS name plus the share name,
   mount options `uid=1000,gid=1000,file_mode=0664,dir_mode=0775,nobrl`) and a claim `downloads` in `arr`, `ReadWriteMany`.
   Mounted only by Sonarr and Radarr at `/downloads`. The CSI node plugin runs on mini01 (P5 checks it).
5. `talos/apps-src/arr.yaml`: manual sync, as before; expectations line says arr apps are pinned to mini01, with the
   staging pieces on mini03.
6. `talos/render-apps.sh --force`, guards, commit, draft PR "arr: namespace, library volumes, staging-share and downloads SMB volume".

Verification (after the operator's sync): `kubectl --context admin@<cluster> get pv arr-library-disk1 arr-library-disk2 arr-staging`
and `get pvc -n arr` show `Bound` (the claims stay Bound without pods; `topolvm-fast` claims come in WP3);
`kubectl --context admin@<cluster> -n arr get pods -l app.kubernetes.io/name=staging-share -o wide` is `1/1` on mini03.
Rollback: delete the Argo app `arr` (`Retain` leaves the PVs `Released`; no library file is touched).
STOP point after PR.

### WP3 - Sonarr and Radarr (on mini01)

Goal: Deployments, config PVCs, Services, init containers. Branch `arr/wp3-sonarr-radarr` (PR #22). Preconditions: WP2 merged
and synced; D3, D4, D10, D13, D17; the operator has sealed C2, C3 (6.2).

Requirements:

1. One Deployment, one `topolvm-fast` config PVC and one ClusterIP Service per app (ports 8989 and 7878), pinned to
   mini01. Image: the newest LinuxServer build per D17 (Sonarr latest rebuild; Radarr 7.x), digest-pinned, tag in a comment.
2. Mounts: `/config`, `/library/disk1`, `/library/disk2` (claims `library-disk1/2`, read-write) and `/downloads` (claim
   `downloads`, the SMB view of the staging folder). `PUID`/`PGID` 1000, `UMASK` 002, `TZ` `Etc/UTC`, `envFrom` the app's
   `*-secrets` (`<APP>__AUTH__*` per section 3.2). Probes: tcpSocket. Annotation `backup.velero.io/backup-volumes: config`.
   `automountServiceAccountToken: false`.
3. **Init container (D3)**: creates `/library/disk1/.recycle` and `/library/disk2/.recycle` owned by 1000:1000 (idempotent
   `mkdir -p` and `chown`; the disk roots are root-owned 755). It needs root, which the root-start images already allow at
   baseline. Both Sonarr and Radarr carry it.
4. **No Ingress** for either app (D11).
5. Notes the PR must carry: tcpSocket probes because `/ping` is `[UNVERIFIED]`; the mini01 memory cost (4.6); that the
   apps write the library directly with no SMB in that path.
6. Guards, commit, draft PR "arr: Sonarr and Radarr on mini01".

Verification (read-only, after the sync): pods `1/1 Running` on mini01; in the Sonarr pod `id; ls -ld /config /downloads
/library/disk1 /library/disk2 /library/disk1/.recycle; df -h /library/disk1 /library/disk2 /downloads` show uid 1000
ownership of the library and the same free space as WP0 step 5; `kubectl --context admin@<cluster> top node mini01` is
recorded and compared with 4.6.
Access for the owner: `kubectl -n arr port-forward svc/sonarr 8989` and `svc/radarr 7878`.
Rollback: remove the files from the kustomization in a PR (PVCs stay; `Retain`). STOP point after PR.

### WP4 - Prowlarr and Bazarr (on mini01)

Branch `arr/wp4-prowlarr-bazarr` (PR #23). Preconditions: WP3 merged; D15, D17; C4 sealed.

1. Prowlarr: PVC `prowlarr-config` (`topolvm-fast`), Deployment, Service port 9696, `/config` only, `PROWLARR__AUTH__*` from
   `prowlarr-secrets`, image per D17 (3.x major), pinned to mini01.
2. Bazarr: PVC `bazarr-config`, Deployment, Service port 6767, no `envFrom` (login set in the UI), `/config`,
   `/library/disk1`, `/library/disk2` read-write (it writes subtitle files next to the videos), no downloads mount.
3. Resources as 4.6. Guards; draft PR "arr: Prowlarr and Bazarr on mini01". After merge the operator syncs `arr`.
Verification: all four pods `1/1 Running` on mini01; record `top pods -n arr` and `top node mini01`.
Rollback: as WP3. STOP point after PR.

### WP4b - Jellyseerr (on mini01)

Branch `arr/jellyseerr` (PR #26). Preconditions: WP4 merged; D16, D17. Jellyseerr is the request catalogue for movies and shows
(D16): one user (the owner), auto-approve, login with Jellyfin accounts.

1. PVC `jellyseerr-config` (`topolvm-fast`), Deployment, Service (its web port), image per D17, digest-pinned, pinned to
   mini01. Mounts only `/config`; no library, no downloads. Port, config path and variables follow the image's own
   documentation, confirmed in WP0 `[UNVERIFIED until WP0]`. Velero annotation as the other apps.
2. No secret is required by this plan: the Jellyfin login and the Sonarr/Radarr keys are entered in its UI (step in WP9).
3. Guards; draft PR "arr: Jellyseerr on mini01". STOP point after PR.

### WP5 - Network and permission proof (The operator and the executor, no repository change)

Goal: measure the SMB path from staging to the importers and prove the library permissions before anyone relies on them. No PR; a report.

1. Executor (read-only): `kubectl --context admin@<cluster> get pv,pvc -A | grep -E 'arr-library|library-disk|staging|downloads'` all Bound.
2. The operator, in his terminal (these write a test file; the executor must not run them): create a test file on the
   staging side and import-copy it through the Sonarr pod:
   `kubectl --context admin@<cluster> -n arr exec deploy/sonarr -- sh -c 'dd if=/dev/zero of=/downloads/speedtest.bin bs=1M count=2048 status=none && time cp /downloads/speedtest.bin /library/disk1/Shows/speedtest.bin && ls -ln /library/disk1/Shows/speedtest.bin && rm /library/disk1/Shows/speedtest.bin /downloads/speedtest.bin'`
   (if `staging-share` is exported read-only, create the source file in the qBittorrent pod instead and only `cp` in Sonarr.)
   Expected: `ls -ln` shows owner `1000 1000`, mode `-rw-rw-r--`; the `cp` time gives MB/s over SMB. Acceptable: above about 15 MB/s. If below, troubleshooting row 2; report.
3. The operator: during step 2 (before `rm`) `kubectl --context admin@<cluster> -n homeserver exec deploy/jellyfin -- ls -ln /media/disk1/Shows/speedtest.bin` expect owner 1000, readable.
4. The operator, partial-file check (D8): observe whether the destination shows a temporary name during a large copy: informational only.
STOP point: report numbers; if the rate is unacceptable or ownership is wrong, STOP; do not proceed to WP6 until the operator says so.

### WP6 - Tailnet ingress for three apps

Branch `arr/wp6-ingress` (PR #27). Preconditions: WP4b synced; the apps are healthy; D11, D16.

1. `talos/manifests/arr/ingress.yaml` (pattern of `talos/manifests/jellyfin/ingress.yaml`): exactly three Ingresses, tailnet
   class, short names from `tls.hosts`: `jellyseerr`, `prowlarr`, `bazarr`. **No Ingress for Sonarr or Radarr** (D11): the
   owner uses `kubectl -n arr port-forward svc/sonarr 8989` (radarr 7878). The full tailnet name is never committed. A
   stale device with the same name registers as `<name>-1`: delete stale devices in the Tailscale admin console first.
2. Add the file to the kustomization; guards (host-detail guard must stay `OK`); PR "arr: tailnet ingress for jellyseerr, prowlarr, bazarr".
3. The operator after merge: delete stale devices if present; sync `arr`; complete WP8 immediately (Bazarr has no login until he sets it).
Verification: `kubectl --context admin@<cluster> -n arr get ingress` shows three ingresses with ADDRESS filled;
`kubectl --context admin@<cluster> -n tailscale get pods` shows `ts-jellyseerr-*`, `ts-prowlarr-*`, `ts-bazarr-*` Running; the operator opens `https://jellyseerr`, `https://prowlarr`, `https://bazarr` on a tailnet device.
Rollback: remove `ingress.yaml` from the kustomization and delete the stale devices. STOP point after PR.

### WP7 - Backups: Velero schedule, skip volume policy, opt-in annotation

Branch `arr/wp7-velero` (PR #25). Preconditions: WP4b merged; P11 result; D14. As implemented in #25:

1. `talos/values/velero.yaml` gets the `arr-nightly` schedule (03:45 UTC, 720h, `includedNamespaces: arr`) next to `homeserver-nightly`. It is the only Velero schedule for `arr` (D14); the torrent plan adds none.
2. `nodeAgent.tolerations` for `node-role.homeserver/tier=mobile:NoSchedule` already exist in `talos/values/velero.yaml` (they were added before this plan was executed), so WP7 does not add them.
3. `defaultVolumesToFsBackup` stays unset. Volumes are opted in per Pod by the annotation `backup.velero.io/backup-volumes: config` (the other schedules' convention).
4. A skip volume policy (ConfigMap `velero-arr-volume-policy`, referenced from the schedule's `resourcePolicy`) is the safety net: it skips csi-driver-smb volumes (`downloads`) and any volume of 10Gi or more (library PVs, staging), even if a Pod opts one in by mistake. A skip beats the annotation.
5. Alert: `VeleroBackupTooOld` also matches `velero-arr-nightly`, and `VeleroBackupMetricMissing` also covers `arr-nightly`.
6. In-app backups (the operator, UI; also in WP9): Settings > General > Backups: interval 1 day, retention 14 days (D14).

Verification (after the first run): `kubectl --context admin@<cluster> -n velero get backups | grep arr` expect `Completed`; `velero backup describe <arr backup> --details` lists pod volume backups for the config volumes only (one per app), all `Completed`, no library, `staging` or `downloads` volumes.
Rollback: revert the PR.
STOP point after PR. The operator performs the restore test of section 8 once.

### WP8 - App lock-down, then Bazarr provider setup (the operator, UI; copy-paste list)

Do this right after WP6. Part A is the app login lock-down (D15): it runs regardless of Bazarr. Part B is Bazarr only.

Part A: lock-down (all apps)
1. Open `https://prowlarr` and, through `kubectl -n arr port-forward svc/sonarr 8989` and `svc/radarr 7878`, Sonarr and Radarr: create the administrator login on the first-run screen (6.3). Jellyseerr (`https://jellyseerr`) uses Jellyfin logins and is configured in WP9 step 9. Store in Vaultwarden.
2. In each of Sonarr, Radarr and Prowlarr: Settings > General > Security: confirm Authentication = Forms and Authentication Required = Enabled (they come from the environment variables).
3. Open `https://bazarr`; in Settings > General > Security set Authentication to Forms and a username/password (store in Vaultwarden) `[UNVERIFIED exact label]`. Save, restart if asked. (Skip only if Bazarr is not deployed.)
4. Settings > General > Backups (each app): interval 1 day, retention 14 days (D14).
5. Settings > General > Analytics: turn off sending anonymous usage data if desired.

Part B: Bazarr
6. Subtitle providers in Bazarr (Settings > Providers) are chosen and entered by the operator. Infrastructure facts only: they need outbound HTTPS from the pod (the cluster has full egress), credentials are stored in `/config/config/config.yaml` on the PVC (plaintext inside the volume, not in git), Velero `arr-nightly` backs them up. This plan does not list providers.

### WP9 - First-run configuration and linking (the operator, UI; the order matters)

Order and the exact values (every host is a cluster-internal Service name, no tailnet involved):

1. **Media Management in Sonarr** (Settings > Media Management):
   - Rename Episodes ON; Standard Episode Format `{Series Title} - S{season:00}E{episode:00} - {Episode Title}`; Series Folder `{Series Title} ({Series Year})`; Season Folder `Season {season:00}` (Jellyfin naming) `[UNVERIFIED tokens: copy from the in-UI token list if any differs]`. D3: after importing the existing library, rename ALL existing files to this scheme (Series > Update > Organize).
   - Recycling Bin (D3): set Recycle Bin to `/library/disk2/.recycle` (the disk new titles go to; the setting takes one path per app), with Recycle Bin Cleanup 7 days (D3). One `.recycle` exists per disk root (`/library/disk1/.recycle`, `/library/disk2/.recycle`), created by the init container of Sonarr and of Radarr (WP3), because the disk roots are root-owned 755 and uid 1000 cannot create them. A delete of a disk1 title is then a copy across filesystems, not a rename. `[UNVERIFIED exact setting labels]`
   - Importing: leave "Use Hardlinks instead of Copy" at its default (it falls back to copy across filesystems, verified); "Import Extra Files" ON for subtitles.
   - Minimum Free Space 20480 MB (D3). Skip Free Space Check OFF. Set Permissions OFF.
   - Root Folders: add `/library/disk1/Shows`, `/library/disk2/Shows`, `/library/disk1/Anime`, `/library/disk2/Anime` (Anime as regular series, series type Standard). The UI shows free space for each: compare with `df` output of WP0. Then import the existing library from each root folder (Library Import), rather than adding only new titles (D3).
2. **Media Management in Radarr**: Movie Folder `{Movie Title} ({Release Year})`, Standard Movie Format `{Movie Title} ({Release Year})`; Minimum Free Space 20480; root folders `/library/disk1/Movies` and `/library/disk2/Movies`. Same other settings, including the Recycling Bin and renaming ALL existing files after the import (Movie > Organize); about 11 movies exist.
3. **Download client** in Sonarr and Radarr: Settings > Download Clients > Add > qBittorrent. Host `qbittorrent`, Port `8080`, Use SSL off, username/password from the torrent plan `[ASSUMED]` (Vaultwarden), Category `tv` (Sonarr) and `movies` (Radarr), Test must say success. `[ASSUMED]` host and port from the torrent plan. Enable "Remove Completed" under Completed Download Handling when the seeding rules are decided. If the test fails with a host-header or CSRF message from qBittorrent, that is the client's own web-UI setting (troubleshooting row 7).
4. **Jellyfin connection** (4.5): Jellyfin > Dashboard > Advanced > API Keys > "+" name `arr`, copy once into Vaultwarden; Sonarr and Radarr > Settings > Connect > Add "Emby / Jellyfin": host `jellyfin.homeserver.svc.cluster.local`, port 8096, SSL off, API key, triggers as in 4.5, Update Library ON, Test. Also turn Jellyfin real-time monitoring OFF for the library folders (D8). Also set Jellyfin library path(s) to include the new roots: Dashboard > Libraries: Movies library must include `/media/disk1/Movies` and `/media/disk2/Movies`; Shows: `/media/disk1/Shows` and `/media/disk2/Shows` (Jellyfin sees the same folders under different paths, which is why the apps use Jellyfin's API and not paths).
5. **Prowlarr to Sonarr and Radarr**: Prowlarr > Settings > Apps > Add > Sonarr: Prowlarr Server `http://prowlarr:9696`, Sonarr Server `http://sonarr:8989`, API Key = Sonarr's (clipboard command 6.4), Sync Level "Full Sync" (The operator's choice), Test. Repeat for Radarr (`http://radarr:7878`). The sources Prowlarr serves are configured in its UI by the operator (out of scope).
6. **Bazarr to Sonarr and Radarr**: Bazarr > Settings > Sonarr: Address `sonarr`, Port `8989`, API Key, Base URL empty, SSL off, Test. Settings > Radarr: `radarr` / `7878`. Path mappings: none needed (same `/library/...` paths everywhere); if Bazarr lists a path warning, compare the path Sonarr reports with Bazarr's mount.
7. **Smoke test**: in Sonarr add one new title with disk2 chosen as root folder (new titles default to disk2, D3), search/import manually; confirm: file lands under the chosen disk; Jellyfin shows it within a minute; ownership 1000; staging copy remains until the client removes it (expected, seeding).
8. **qBittorrent categories**: Sonarr and Radarr rely on the categories above; the torrent plan owns the client's save paths (`/downloads/...`). Sonarr and Radarr reach those files over SMB at the same `/downloads` path, so no Remote Path Mapping is added.
9. **Jellyseerr** (D16): open `https://jellyseerr`; sign in with the owner's Jellyfin account (host `jellyfin.homeserver.svc.cluster.local`, port 8096), select the Jellyfin libraries, add Sonarr (`http://sonarr:8989`) and Radarr (`http://radarr:7878`) with their API keys (6.4) and a default root folder and quality profile, and enable auto-approve. One user only (the owner); do not enable other users or open registration `[UNVERIFIED exact UI]`.

### WP10 - Optional hardening (non-root), after everything works

Branch `arr/wp10-nonroot` (PR #28). Preconditions: D5 = yes; backups taken (section 8).
Trial one app at a time, starting with Prowlarr (no library mounts): in its Deployment add `securityContext: {runAsUser: 1000, runAsGroup: 1000, fsGroup: 1000}` at pod level and `allowPrivilegeEscalation: false`, `capabilities: {drop: [ALL]}` at container level, remove `PUID`/`PGID` (no effect), add `volumes: - name: run, emptyDir: {medium: Memory}` mounted at `/run` (documented requirement: `/run` owned by the user; the emptyDir owner follows `fsGroup`; `[UNVERIFIED]` for the exact ownership, maintainers use `/run:uid=1000,gid=1000,exec`). If `/config` is owned by a different uid from the first run (the previous root-start run chowned it to 1000, so it should be 1000) the app starts; otherwise STOP. If the pod crashloops, revert; this is why it is optional. Read-only root filesystem: same trial, later.

### WP11 - Docs

Branch `arr/wp11-docs` (PR #24). Update `docs/BACKLOG.md` row "Sonarr and the arr stack" to state, create `docs/dr/arr-restore.md` containing section 8's restore test verbatim, and one row in `docs/dr/talos-backups.md` listing `arr-nightly` if that file has a schedule table. Guards, PR "docs: arr stack state and restore test".

## 8. Backup and restore

| What | Mechanism | Frequency / retention | Not covered |
|---|---|---|---|
| Config of Sonarr, Radarr, Prowlarr, Bazarr, Jellyseerr (`/config`: databases, `config.xml`/`config.yaml`, in-app backups, cover images) | Velero file-system backup (kopia), opt-in by the pod annotation `backup.velero.io/backup-volumes: config`, schedule `arr-nightly` | daily 03:45 UTC, 720h, to MinIO on mini02 (second copy on mini03 is PR #71) | the library disks (no backup exists, separate topic), staging (disposable), the SMB `downloads` mount |
| Each app's database, consistently | The app's own backup (Settings > General > Backups, a zip in `/config/Backups` or the configured folder, interval 1 day, 14 days) | daily | n/a |
| Manual export | Each app: System > Backup > "Backup Now" then download the zip; store in Vaultwarden attachments or on the NAS `backups` share | before every upgrade | |
| Sealed secrets | git (ciphertext) + Vaultwarden (values) | | |

Why two layers: the apps keep live SQLite databases. Velero copies the files while the app may write; a copy can be
inconsistent. The app's own zip is consistent and is itself inside `/config`, so Velero preserves it. A restore therefore prefers
the in-app zip (inside the restored `/config`) over the live database file. `[UNVERIFIED: whether a kopia copy of a quiet SQLite DB restores cleanly; the restore test below answers it.]`
Cover images (`MediaCover`) can reach a few GB for a large library and make backups bigger; that is accepted (they are re-downloadable); if it becomes a problem, mount an `emptyDir` over `/config/MediaCover` (The operator decision, not now).

### Restore test (The operator performs, once after WP7; the executor writes this into `docs/dr/arr-restore.md`)

Goal: prove a Velero backup of `arr` restores a usable Sonarr config, without touching the live app.

1. `kubectl --context admin@<cluster> -n velero get backups | grep arr` and note a Completed backup name `<B>`.
2. Restore into a scratch namespace, excluding things that would clash with the live objects (ingresses, PVs of the library, secrets are restored with the namespace; the Sonarr pod is scaled to zero right after):
   `velero restore create arr-test --from-backup <B> --include-namespaces arr --namespace-mappings arr:arr-restore-test --exclude-resources ingresses.networking.k8s.io,persistentvolumes --restore-volumes`
   (run on the operator's machine with the `velero` CLI pointed at the cluster; not an executor command).
3. In the scratch namespace the restored Deployments reference `library-disk1/2` and `downloads` PVCs, which do not exist there: the pods stay `Pending`. That is intended; only the restored PVC data matters. Check `kubectl --context admin@<cluster> -n arr-restore-test get pvc` shows `sonarr-config` Bound with data restored (`velero restore describe arr-test --details` lists the pod volume restore `Completed`).
4. Inspect without starting the app: create a one-off pod in the scratch namespace that mounts `sonarr-config` read-only and lists `/config` (The operator writes this by hand): expect `sonarr.db`, `config.xml`, `Backups/`. Do not print `config.xml`.
5. Clean up: `kubectl --context admin@<cluster> delete ns arr-restore-test` and `velero restore delete arr-test` (the operator). The Retain policy leaves the scratch PV `Released`: delete it deliberately.
6. A real disaster restore: restore namespace `arr` from the backup into the same namespace after deleting the Argo app's workloads, then verify login and library listing; if the database does not open, restore the newest in-app zip with System > Backup > Restore.

## 9. Security

- **Exposure**: tailnet only, via the Tailscale operator Ingress for `jellyseerr`, `prowlarr`, `bazarr`, `sonarr` and `radarr` (WP6, D11 as amended 2026-12-02). Services are ClusterIP. No hostPort, no public exposure. `staging-share` is a ClusterIP Service, not on the tailnet.
- **Authentication**: Forms login with `Authentication Required: Enabled` for Sonarr/Radarr/Prowlarr (set by env, so it cannot be turned off by mistake in the UI); Bazarr login set in WP8; Jellyseerr uses Jellyfin accounts, one user (D16). `DisabledForLocalAddresses` is not used (the wiki documents a bypass CVE for it behind proxies, and Tailscale ingress traffic looks local; `TRUSTCGNATIPADDRESSES` is left at its default `false`).
- **API keys**: per-app sealed Secrets; each pod only receives its own key.
- **Least privilege**: the apps mount the library read-write through local PVs because Sonarr/Radarr/Bazarr must write; D2 chose whole-disk volumes and D12 uid 1000, so the arr apps can modify the whole library; accepted by the owner. The only SMB path is `staging-share` (in-cluster, no tailnet), which carries downloads, not the library; its account, if any, is decided in the WP2 PR (D12). Jellyfin remains read-only. Prowlarr and Jellyseerr have no library or download mounts. Bazarr has no download mount.
- **Pod security**: baseline-compatible, no hostPath (the library uses local PVs), no privileged, no host network, default ServiceAccount token not needed: `automountServiceAccountToken: false` is set in every arr pod spec (the apps never call the Kubernetes API); WP3 requirement 2 and WP4 apply it to every arr pod. Root-start with PUID drop is the documented compromise (D5); WP10 hardens.
- **Network**: flannel in this cluster is not known to enforce NetworkPolicy `[UNVERIFIED]`; none are written. Egress is open (the apps need metadata sites; Bazarr needs provider sites).
- **Data at risk**: the writable mount on the library disks. Mitigations: the Sonarr/Radarr built-in recycling bin with 7-day cleanup (WP9) is the only safety net. No backup exists for the library: a delete after 7 days is permanent. The operator should keep "Unmonitor instead of delete" as habit.
- **Secrets in clear**: Bazarr provider credentials sit in plaintext in its PVC (and in the Velero backup in MinIO). Acceptable for a tailnet-only homelab; noted.

## 10. Operations

### Upgrade procedure (bump the digest in a PR)

1. The operator takes an in-app backup in each app (System > Backup > Backup Now) or confirms last night's `arr-nightly` is Completed.
2. Executor: pick the new tag (maintainers' release list, stable tags only), resolve the digest with the query in 3.1, edit the image line and the tag comment in `talos/manifests/arr/<app>.yaml`, one app per PR, read the project's release notes for breaking changes and quote them in the PR.
3. Guards, draft PR. The operator merges, syncs `arr` in Argo, watches the pod, opens the UI, checks System > Status shows no new errors and that the Jellyfin connection Test passes.
4. Downgrade: not supported by the databases. Rollback = revert the PR AND restore `/config` from the backup (section 8).
5. Cadence: monthly or on security advisories (the Servarr wiki lists advisories in the settings pages).

### Health checks (read-only)

- `kubectl --context admin@<cluster> -n arr get pods -o wide` all `1/1 Running`, on mini01 (`staging-share` on mini03).
- `kubectl --context admin@<cluster> -n arr top pods` against the limits in 4.6.
- `kubectl --context admin@<cluster> -n arr exec deploy/sonarr -- df -h /library/disk1 /library/disk2 /downloads`.
- In each app: System > Status (health warnings list unreachable download client, root folder missing, free space).
- Logs: `kubectl --context admin@<cluster> -n arr logs deploy/sonarr --tail=100` (the app also keeps logs in `/config/logs`).

### Troubleshooting

| # | Symptom | Where to look | Likely cause | Fix |
|---|---|---|---|---|
| 1 | Pod `Pending`, event "node(s) had untolerated taint" | `kubectl describe pod -n arr <pod>` | the pod is pinned to a node whose taint it does not tolerate (mini01 control-plane taint, or mini03's taint for `staging-share`, P2), or the node is not Ready | correct the toleration key/value in a PR; wait for P1 |
| 2 | Import very slow or times out | `time cp` in WP5; node network | SMB over the cluster network (tailnet) is slow; relayed path | measure; the operator investigates direct tailnet paths (see `pod-udp-snat` app); fall back to scheduling big imports at night |
| 3 | Pod `ContainerCreating` for a long time, event `MountVolume.MountDevice failed` for `downloads` | `describe pod`, `kubectl -n kube-system logs ds/csi-smb-node -c smb` | wrong share name, credentials secret missing or wrong (if C1 is used), `staging-share` not running on mini03, or the CSI node pod on mini01 cannot resolve/reach `staging-share.arr.svc` | check the `staging-share` pod; `describe secret <C1 secret> -n arr` shows keys `username`,`password`; verify PV `source` |
| 4 | Sonarr cannot write to `/downloads` or library: "Access to the path is denied" | `ls -ld` in the pod | files in staging not readable as 1000 through the SMB mount options (qBittorrent writes them), or files on the library disk owned by a different uid | staging: the torrent plan creates files as 1000 and `staging-share`/mount options map to 1000; library: WP0 step 6 and D3 |
| 5 | Import says "No files found" or "Import failed, path does not exist" | Activity > Queue message | download client reports a path that is not mounted at the same place in the arr pod | the importers must see `/downloads` exactly as qBittorrent does (4.2); check the `downloads` mount and the client's category save path. A Remote Path Mapping is NOT part of this design |
| 6 | Jellyfin does not show new files | Sonarr Settings > Connect > Test; Jellyfin Dashboard > Scheduled tasks | wrong Jellyfin API key or host; library folders not added to Jellyfin libraries; D8 | re-create key, check host `jellyfin.homeserver.svc.cluster.local:8096`, add the folders in Jellyfin |
| 7 | Test of qBittorrent fails: forbidden / unauthorized / host header | Sonarr log | qBittorrent web UI rejects the Host header or CSRF check, or wrong login (the torrent plan owns its settings) | tell the operator; the fix is in qBittorrent options (host header validation / allowed domains) `[UNVERIFIED]` |
| 8 | "Disk space" warning or imports blocked | System > Status | free space below Minimum Free Space on the chosen disk | choose the other root folder for new titles; delete or move content; staging: lower seeding limits |
| 9 | App restarts in a loop, log mentions `config.xml` or database corruption | `logs --previous` | a bad restore, or the PVC node is not mini01 | restore from the in-app zip or Velero (section 8) |
| 10 | `https://sonarr` shows nothing | `kubectl -n tailscale get pods` ts-sonarr; Tailscale admin console | stale device name (`sonarr-1`), proxy not running | delete stale devices; check Ingress ADDRESS |
| 11 | Velero backup shows `PartiallyFailed` for arr | `velero backup describe --details` | node-agent not on mini03 (taint) or not on mini01 | WP7 tolerations; check the DaemonSet (P11) |
| 12 | Prowlarr/Bazarr Test cannot connect to Sonarr | the pod log | wrong key, or used the tailnet name instead of the Service name | use `http://sonarr:8989` and the key from 6.4 |
| 13 | After rotating the Samba password imports fail | mount events | pods keep the old mount | The operator deletes the arr pods in the Argo UI so they re-mount |

## 11. Acceptance checklist and report format

### Acceptance (The operator sees all of this working)

- [ ] `kubectl --context admin@<cluster> -n arr get pods` shows sonarr, radarr, prowlarr, bazarr, jellyseerr `1/1 Running` on mini01; `staging-share` (and qBittorrent) run on mini03.
- [ ] `https://jellyseerr`, `https://prowlarr`, `https://bazarr` open from a tailnet device and require a login; `kubectl -n arr port-forward svc/sonarr 8989` and `svc/radarr 7878` reach Sonarr and Radarr, which require a login (D11).
- [ ] Jellyseerr signs in with a Jellyfin account, is linked to Sonarr and Radarr, auto-approves, and a test request imports end to end (D16).
- [ ] Sonarr lists four root folders and Radarr two, each with the free space of its disk.
- [ ] Prowlarr > Settings > Apps shows Sonarr and Radarr with a green test; Bazarr's Sonarr/Radarr tests are green; the qBittorrent test is green in both.
- [ ] A test title imports from `/downloads` to the chosen disk, owned by uid 1000, and appears in Jellyfin without a manual scan; the other disk is untouched.
- [ ] The measured SMB throughput is recorded in the WP5 report.
- [ ] `arr-nightly` has a Completed backup; the restore test (section 8) has been done once.
- [ ] No secret, address or tailnet name is in the repository; all guards `OK` (18 of 18 today).
- [ ] BACKLOG updated.

### Report format (after every WP)

```
WP<n>: done | blocked | needs decision
PR: <url or none>
Guards: 20/20 OK | list of failures
Verified: <commands run and what they showed, no secret values>
Differences from the plan: <or none>
Needs from the operator: <decisions, sealed files, Argo syncs, UI steps>
```

## 12. Open questions and UNVERIFIED items

1. mini03 may not exist yet; its taint key/value, node name and volume `staging` are `[ASSUMED]` from `docs/dr/mini03.md` (branch `talos/victus-vm`). Confirm in WP0.
2. Torrent plan interfaces `[ASSUMED]`: Service `qbittorrent.arr.svc:8080`, mount path `/downloads`, qBittorrent login handling. Settled by D6/D7: this plan creates claim `staging` and namespace `arr`; the torrent PR raises the label.
3. Radarr environment variable names (`RADARR__AUTH__*`): by rule only; WP0 step 9.
4. `/ping` health endpoint of Sonarr/Radarr/Prowlarr and an HTTP health path for Bazarr: not found in the sources read; tcpSocket probes used.
5. Whether the SMB mount options give the importers read (and, if the export is writable, delete) access to qBittorrent's files as uid 1000; fallback in troubleshooting row 4.
6. Whether the lsio images run correctly non-root (WP10) and read-only.
7. Exact first-run screens (admin creation, Bazarr security page), the connection type name "Emby / Jellyfin" in the current Sonarr/Radarr, the "Remove Completed" wording.
8. Jellyfin API: endpoint `/Library/Refresh` and the `Authorization: MediaBrowser Token="..."` header form; the API-key menu path in Jellyfin 10.10.7.
9. Whether Sonarr/Radarr write imports under a temporary name during the copy (affects partial files seen by Jellyfin, D8).
10. Real SMB throughput between mini03 and mini01; flannel runs over the tailnet today (node addresses are tailnet addresses).
11. Whether the Servarr FAQ's password-reset procedure applies (the wiki FAQ page was not retrievable from this session; only the GitHub copies of the wiki pages for settings, environment variables and the Docker guide were read).
12. Bazarr API key/login: no environment variable known; subtitle providers are the operator's.
13. Release notes for the pinned major versions were not read (3.6).
14. NetworkPolicy enforcement by the CNI.
15. `create mask`/`directory mask` clauses inside `SAMBA_VOLUME_CONFIG_*` with the pinned Samba image, for `staging-share` (and whether its export is read-only).
17. Jellyseerr's image, port, config path and variables (WP4b) and whether its default settings meet baseline Pod Security.
18. Real memory cost of the five apps on mini01 against the 1.3 GiB estimate (WP0 step 2, WP3 verification).
16. Contradiction between the brief and the repo to note: the brief says the library folders follow `Movies/` and `Shows/`; `talos/manifests/jellyfin/deployment.yaml` comments name older folders (`Films`, `anime`, ...). `docs/dr/mini03.md` once proposed an SMB export of the library from mini01 (dropped by layout A, D1) and puts qBittorrent/gluetun possibly in a separate namespace `torrent` with the arr apps in `arr`, whereas the brief puts both in `arr`: this plan follows the brief and the owner settled it with D7 (one namespace `arr`).
