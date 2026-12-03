# Restore the arr stack

Layout A: Sonarr, Radarr, Prowlarr, Bazarr and Jellyseerr run on mini01 in the namespace `arr`.
mini03 (the VM on victus) only torrents. Items marked "pending #NN" depend on a pull request that is
not merged yet; check the PR before relying on them.

Last tested: never. Revise this runbook after the first real restore test.

## What is where

| Piece | Where | Backed up? |
|---|---|---|
| Config of Sonarr, Radarr, Prowlarr, Bazarr, Jellyseerr | one SQLite config PVC per app in namespace `arr`: `sonarr-config` (5Gi), `radarr-config` (5Gi), `prowlarr-config` (1Gi), `bazarr-config` (1Gi), `jellyseerr-config` (2Gi); class `topolvm-fast`, which is local-path (pending #22, #23, #26) | Yes: Velero `arr-nightly` (pending WP7 PR) and the app's own backup |
| Media library | static local PVs on the two media disks of mini01, claims `library-disk1` and `library-disk2` (pending #21); folders `Movies/`, `Shows/`, `Anime/` and a `.recycle` per disk | **No.** No redundancy; a known risk in this repo |
| Downloads | claim `staging` on mini03 (static local PV), exported by the `staging-share` Samba pod; the apps mount it over SMB as claim `downloads` at `/downloads` (pending #21) | No: re-downloadable |
| qBittorrent and gluetun | mini03, from the torrent plan (later; not part of this stack yet) | n/a |
| Secrets | SealedSecrets in git: `staging-share-credentials`, `sonarr-secrets`, `radarr-secrets`, `prowlarr-secrets` (pre-generated `<APP>__AUTH__APIKEY`) | Ciphertext in git; the sealing key is separate (see below) |

Backups, described generically (the schedule is built in a separate PR, pending WP7):

- Velero `arr-nightly`, 03:45 UTC, kept 30 days. It covers the config volumes plus Kubernetes objects only.
  Where Velero runs and how a restore is done in general: `docs/dr/talos-backups.md`, section "Velero".
- In-app backups: once the WP9 UI step is done (the schedule and retention are set in each app's UI; until then
  they do not exist), every app makes one daily and keeps 14. They are stored inside each app's config volume,
  so a Velero restore brings them back too.

Access while you work: Sonarr and Radarr have no tailnet address. Use
`kubectl -n arr port-forward svc/sonarr 8989:8989` and `kubectl -n arr port-forward svc/radarr 7878:7878`.
Jellyseerr, Prowlarr and Bazarr are on the tailnet (pending the WP6 ingress PR).

## Rules for every scenario

- Changes go through a pull request and an Argo sync. The apps are manual-sync: nothing comes back until
  you sync the `arr` application. Do not `kubectl apply` or `kubectl patch` anything to speed this up.
- The commands below that change state are `velero restore create` and deleting the damaged object. They are
  the same kind of step as in `docs/dr/talos-backups.md`. Everything else is read-only.
- Velero copies files while an app may be writing, so a copy of a live SQLite database can be inconsistent.
  Prefer the in-app backup zip (inside the restored config volume) over the restored database file if the app
  does not start or shows a damaged database.
- Never print an app's `config.xml` or the sealed Secret values into a terminal log or a PR.

## (a) One app's config is corrupt

Pick the lighter route first.

### a1. In-app backup through the UI (the app still opens)

1. Reach the app (port-forward for Sonarr and Radarr, tailnet for the others).
2. Sonarr, Radarr, Prowlarr: System > Backup, choose the newest zip, Restore. Bazarr: System > Backups.
   Jellyseerr: Settings > Maintenance (backup of its settings) if present; if not, use route a2.
   `[UNVERIFIED exact menu labels; confirm on the first test and fix this line]`
3. Wait for the app to restart, then run the checks in "Verify after a restore".

### a2. Restore the config volume from Velero (the app does not open, or the volume is gone)

1. List backups and pick a Completed one from before the damage:
   `velero backup get | grep arr-nightly` and `velero backup describe <backup> --details`
   (it must list the app's config volume).
2. Velero restores file-system-backup data only through a restored pod, and it will not write into an
   existing PVC. So delete the app's Deployment and its config PVC (`sonarr-config`, `radarr-config`,
   `prowlarr-config`, `bazarr-config` or `jellyseerr-config`; the Deployment has the app's name). The old
   dynamically provisioned PV goes `Released`; keep it until the restore is verified.
3. Restore the app's objects and data together, with NO resource filter, so the Deployment, ReplicaSet, Pod
   and PVC all come back:
   `velero restore create arr-<app>-<date> --from-backup <backup> --include-namespaces arr --selector app.kubernetes.io/name=<app>`
   (`<app>` is `sonarr`, `radarr`, `prowlarr`, `bazarr` or `jellyseerr`).
   Wait until `velero restore describe arr-<app>-<date> --details` (read-only) shows the PodVolumeRestore as
   `Completed`. Then sync the `arr` application in Argo. The app starts on the restored volume.
4. Delete the old `Released` PV object (find it with `kubectl get pv | grep <app>-config`). Its local-path
   directory under `/var/mnt/data/local-path` on mini01 stays on disk; removing it by hand is optional.
5. If it reports a damaged database, restore the newest in-app zip from `Backups/` through the UI (a1).
6. Run "Verify after a restore".

To rehearse without touching the live app, restore into a scratch namespace the way
`docs/dr/talos-backups.md` does for its drill (`--namespace-mappings arr:arr-restore-test`), inspect the
volume with a one-off read-only pod, then delete the scratch namespace.

## (b) The whole `arr` namespace is lost

Cause examples: someone deleted the namespace, or the Argo application was pruned.

1. Check the platform first: the sealed-secrets controller is running with the ORIGINAL key. If the cluster
   was rebuilt, restore the key before anything else: `docs/rebuild-node.md` (section "Platform and restore
   order") and `docs/dr/talos-backups.md` (section "Sealing key"). If the key is lost for good, none of the
   four SealedSecrets decrypt: re-seal `staging-share-credentials`, `sonarr-secrets`, `radarr-secrets` and
   `prowlarr-secrets` against the live controller's certificate (`kubeseal --fetch-cert`, then
   `kubeseal --cert`), commit the new ciphertext through a PR, and note that each app's API key then changes
   unless you seal the same values again. Prowlarr, Bazarr and Jellyseerr keep the old keys of Sonarr and
   Radarr in their own config and must be updated in their UI (Settings > Apps, Settings > Sonarr/Radarr,
   Settings > Services).
2. Before the Argo sync, delete the `Released` static PV objects `arr-library-disk1`, `arr-library-disk2`,
   `arr-staging` and `arr-downloads` (they stay `Released` after their claims were deleted with the namespace).
   This deletes Kubernetes objects only: with `Retain`, local and static SMB PVs never touch the data on disk.
   Argo recreates them from git and they bind to `library-disk1`, `library-disk2`, `staging` and `downloads`
   through their `claimRef` (added in #21, pending). Do not let anything format or relabel the media disks.
3. Restore objects and config volumes from the newest Completed `arr-nightly`:
   `velero restore create arr-full-<date> --from-backup <backup> --include-namespaces arr --exclude-resources persistentvolumes`
   Exclude the static PVs: they are declared in git and bind through their `claimRef`. `[UNVERIFIED whether
   Velero rebinds the config volumes cleanly with this exclusion; confirm in the first test]`
4. Sync the `arr` application in Argo so anything git declares and Velero did not bring back is created.
5. Run "Verify after a restore". Sonarr and Radarr will rescan root folders; do not trigger "rename" or
   "organize" jobs during recovery.

## (c) mini03 is lost or rebuilt

Staging is lost. That is acceptable: downloads are re-downloadable and nothing in staging is the only copy
once an import has finished.

1. Rebuild the VM: `docs/dr/mini03-rebuild.md`. Design and volumes: `docs/dr/mini03.md`.
2. The `staging` volume comes back blank. Sync the storage pieces (claim `staging`, the `staging-share` pod,
   pending #21) and make sure the `staging-share-credentials` SealedSecret decrypts.
3. On mini01, the claim `downloads` (SMB to `staging-share`) must reconnect. If the pods report a stale mount,
   delete those pods so they remount; Argo recreates them. Read-only checks: `kubectl -n arr get pvc`,
   `kubectl -n arr get pods`.
4. Items that were mid-download are gone. In Sonarr and Radarr, Activity > Queue shows them as failed or
   missing. Remove them from the queue and let the apps search again; they re-grab the releases.
5. qBittorrent and gluetun (later, from the torrent plan): add the torrents again, or let Sonarr and Radarr
   re-send them. Completed files that were already imported are in the library and are not affected.
   Pending the torrent plan.

## (d) mini01 is lost

This is the dangerous one. mini01 holds the apps and both media disks.

- **If the media disks survive** (the machine failed but the disks are fine): move the disks, or rebuild mini01
  and reattach them. Rebuild: `docs/rebuild-node.md`. Do not reinstall onto a disk that holds media; the
  installer erases its target disk, so check the disk list first.
- Then restore the platform and the sealing key (as in (b) step 1), sync the storage PR contents so the static
  PVs point at the media folders again, restore config as in (b), and verify. The library comes back as is.
- **If a media disk is lost: its content is gone.** There is no backup of the library and no second copy.
  What can be recovered: titles can be re-downloaded by Sonarr and Radarr once the config is back and the
  library paths are empty (monitored items show as missing). Personal files, rare releases and anything
  not available again cannot. This is a known open risk (see `docs/BACKLOG.md`); Jellyfin only reads the disks
  and holds no copy.

## Verify after a restore

Run these in order. Read-only commands only.

1. Pods: `kubectl -n arr get pods` shows every app `Running` and ready; `kubectl -n arr get pvc` shows the
   config claims, `library-disk1`, `library-disk2` and `downloads` as `Bound`.
2. Each app opens (port-forward or tailnet) and asks for a login; the login still works.
   If Sonarr, Radarr or Prowlarr come up from an EMPTY config (no `config.xml` restored), they have no user, and
   the first-run "create login" screen does not appear: `<APP>__AUTH__METHOD=Forms` and `AUTH__REQUIRED` are set by
   env, so the screen is skipped and every login fails. Create the user through the API with the key from the
   app's Secret, inside the pod (no key leaves it): `GET /api/v3/config/host` (Prowlarr: `/api/v1/config/host`),
   set `username`, `password` and `passwordConfirmation` in that JSON, then `PUT /api/v3/config/host/1` with header
   `X-Api-Key: $<APP>__AUTH__APIKEY`. HTTP 202 means it was saved. The passwords are in Vaultwarden.
3. Sonarr and Radarr: Settings > Media Management > Root Folders lists the folders under both disks
   (`Shows`, `Anime`, `Movies`), each with free space shown. System > Status has no new errors, and the
   health page shows no "missing root folder" or "download client unavailable" warning.
4. Prowlarr: Settings > Apps shows Sonarr and Radarr, and Test passes. Bazarr: Settings > Sonarr and Radarr,
   Test passes.
5. Jellyseerr is linked: Settings > Services shows Sonarr and Radarr, Test passes, and a search shows
   existing titles as available.
6. Jellyfin (namespace `homeserver`) still lists the library. It reads the same disks and is not restored by
   this runbook.
7. After (a2), (b) or (c): wait for the next in-app backup to be written, and check the next night's
   `arr-nightly` is Completed.

## What is NOT recoverable

- The media library: no backup, no redundancy. Disk loss means data loss (except what can be re-downloaded).
- Staging and downloads: not backed up by design.
- Changes made since the last in-app backup or `arr-nightly` (up to about 24 hours of config and history).
- The sealing key, if you did not keep the offline copy: see `docs/dr/talos-backups.md`, "Sealing key".
- Anything that exists only in the Velero backup location if that location is also lost.
