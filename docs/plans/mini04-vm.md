# Plan: mini04, a Talos worker VM on the kiosk host

Audience: the operator, and a cheaper language model that implements one PR at a time. This is the final design
and the implementation plan. Each PR in section 6 is meant to be built without asking questions; where it says
STOP, stop and report to the operator; never decide for him. Written 2026-12-06.

**Names used in this plan (owner decision D4).** The Debian 13 kiosk display box that is called `mini04` today is
renamed **`kiosk`** (Ansible host, Debian hostname, Tailscale device, GitHub environment). The new Talos VM that
runs on it takes the name **`mini04`** (libvirt domain, Talos hostname, Kubernetes node, Tailscale device, LV
prefix). Until PR-0 and runbook step 5 are done the host still answers as `mini04`; every command below uses the
names as they are at that step.

Facts are marked `[verified <source>]` (a repo path read on `origin/main` at `2e96aa6`, a URL, or a read-only
command run on the date above) or `[UNVERIFIED]` with how to confirm them. Nothing on the host, victus or the
cluster was changed to write this plan. The nightly default-disk picker has its own design page:
`docs/plans/media-disk-picker.md`.

## 0. Purpose, scope, non-goals, definition of done

**Purpose.** The kiosk box shows a Grafana dashboard on a screen (`cage` + Chromium, `ansible/roles/kiosk`). Its
CPU is about 97% idle and it has a 267.5 GiB partition (`/srv`) that holds nothing. A Talos **worker** VM on it
(libvirt/QEMU, the mini03 pattern) puts the idle CPU and RAM into the cluster, and the whole `/srv` partition
becomes a third media disk (`disk3`) for Sonarr, Radarr, Bazarr and Jellyfin. A nightly job chooses which disk new
titles go to. The kiosk keeps working exactly as today.

**In scope:** renaming the host to `kiosk`; the disk layout; the libvirt VM; the Talos node `mini04`; the Samba
share of disk3 and its SMB mounts in the apps; the nightly picker and its alert; the owner runbook.

**Non-goals.** Merging disks (mergerfs, union, LVM across hosts): dropped by the owner. Moving any file between
disks. Moving Jellyfin or the arr apps off mini01. Backing up the media library (disk1 and disk2 have no backup
either). GPU passthrough. Changing the kiosk role's behaviour. Running general workloads on mini04.

**Definition of done:**

- [ ] The host is `kiosk` everywhere (inventory, playbook, workflow, GitHub environment and variable, Debian
      hostname, Tailscale device, docs); the push-triggered deploy run after PR-0 is green.
- [ ] `/srv` is gone from `/etc/fstab`; volume group `kiosk` holds `mini04-os` (32 GiB) and `mini04-media` (rest).
- [ ] `virsh -c qemu:///system dominfo mini04` on the host shows `Autostart: enable` and `State: running`.
- [ ] `kubectl get node mini04` is `Ready`, with labels `node-role.homeserver/tier=mobile`,
      `node-role.homeserver/pool=media` and taint `node-role.homeserver/tier=mobile:NoSchedule`.
- [ ] `talosctl -n mini04 get volumestatus u-media3` shows the volume ready (xfs, mounted at `/var/mnt/media3`).
- [ ] `disk3-share` runs on mini04; Sonarr, Radarr and Bazarr see `/library/disk3` read-write, Jellyfin sees
      `/media/disk3` read-only; root folders `/library/disk3/{Movies,Shows,Anime}` exist in the apps.
- [ ] The picker CronJob ran once successfully and Jellyseerr's defaults point at the disk with the most free space.
- [ ] Outage test (runbook step 22) and host reboot test (step 23) passed; the kiosk showed the dashboard throughout.
- [ ] One week of host measurements is within section 4.2.

## 1. Rules for the executor

1. **PR-only for the repository, read-only for the cluster and the hosts** (memory: no live changes; changes go
   through PR + Argo sync). Never run `kubectl apply/patch/create/delete/edit`, `talosctl apply-config`, `virsh`
   verbs that change state, `ansible-playbook` without `--syntax-check`, `lvcreate`, `wipefs`, `umount` or
   `hostnamectl`. Those are runbook steps (section 7) that the operator types.
2. **The kiosk display must never be disturbed by the executor.** No restart of `kiosk.service`, no package
   install, no reboot, no change to partitions or LVM on the host.
3. No secrets printed. No host details in the repo or PR text: no IPv4 addresses, MACs, disk serials or UUIDs,
   `/dev/disk/by-id` names or full tailnet names. Use `<kiosk-ip>`, `<mini04-vm-ip>`, `<mini04-vm-mac>`,
   `<srv-uuid>`. The guard `.github/scripts/check-no-host-details.sh` rejects some of them.
4. Draft PRs, one per section-6 entry, each branched from `origin/main` (local `main` is stale) in the order of
   section 6. Run `bash .github/scripts/run-all-guards.sh` before every commit.
5. **The kiosk host is auto-deployed.** `.github/workflows/deploy.yml` applies the kiosk playbook for real on every
   push to `main` that touches the playbook, `roles/kiosk/**`, `roles/host_config/**`, `ansible/inventory.yml` or
   `ansible/group_vars/all/**` [verified `.github/workflows/deploy.yml` lines 17-28]. Every PR body states whether
   its merge triggers that run. Only PR-0 does; PR-A must not.

## 2. Decisions

### 2.1 Owner decisions (final)

| Id | Decision | Date | Consequence |
|---|---|---|---|
| D1 | Build a Talos worker VM on the kiosk box, to use its idle CPU/RAM and its disk for more media. | 2026-12-06 | This plan. |
| D2 | The VM gets **all** of the `/srv` partition (sda5). No disk merging, no mergerfs, no union: that idea is dropped. | 2026-12-06 | Section 4.3; 4.8 records why mergerfs was rejected. |
| D3 | A nightly process picks the default disk for new media by free space. Existing per-disk root folders stay. Each title stays on one disk. Never move files between disks. | 2026-12-06 | `docs/plans/media-disk-picker.md`, PR-E. |
| D4 | The kiosk host is renamed `kiosk`; the new VM/node takes the name `mini04` (supersedes the earlier `mini05` call). | 2026-12-06 | PR-0 and runbook steps 2-9 come first; LVs are `mini04-os` / `mini04-media`. |

### 2.2 Calls made for the owner (proposals; the owner may override any of them)

| Id | Call | Why |
|---|---|---|
| C1 | VM size **3 vCPU / 3 GiB**, re-checked after one week. | Section 4.2. |
| C2 | `/srv` partition wiped and made one LVM PV/VG `kiosk` with LVs `mini04-os` **32 GiB** and `mini04-media` (all the rest, about 235 GiB). `/srv` removed from fstab. Abort if `/srv` holds anything but an empty `lost+found`. | Section 4.3. |
| C3 | disk3 is a Talos user volume `media3` (xfs) on mini04, exported by a Samba pod `disk3-share` pinned to mini04, and mounted through `smb.csi.k8s.io` PVs at `/library/disk3` (rw) in Sonarr, Radarr, Bazarr and at `/media/disk3` (ro) in Jellyfin. | Section 4.5. |
| C4 | mini04 carries the **same taint as mini03** (`node-role.homeserver/tier=mobile:NoSchedule`) and label `node-role.homeserver/pool=media`, so only `disk3-share` and the DaemonSets run there. | Section 4.4, unknown d. |
| C5 | The picker is a nightly CronJob that reads free space from the Sonarr/Radarr `rootfolder` API and sets Jellyseerr's default root folders (movies, shows, anime) through Jellyseerr's settings API. | `docs/plans/media-disk-picker.md`. |
| C6 | A **new, small Ansible role `kiosk_vm`** in its own playbook `ansible/kiosk-vm.yml`, run by hand only. `victus_vm` is not generalised. The disk is provisioned by hand (runbook step 10); the role only asserts the LVs exist. | Section 4.7. |
| C7 | The GitHub repo variable `MINI04_USER` becomes **`KIOSK_ADMIN_USER`**, the extra var `mini04_user` becomes `kiosk_admin_user`, and the vault key `vault_become_password_mini04` becomes `vault_become_password_kiosk`. Not `KIOSK_USER`/`kiosk_user`: `kiosk_user` is already the kiosk role's display account (`ansible/roles/kiosk/defaults/main.yml` line 4) and `-e kiosk_user=<login>` would make the kiosk unit run as the admin login. | Section 4.1. |
| C8 | The VM reuses the **mini03 schematic** (`SCHEMATIC=mini03`: `qemu-guest-agent` + `tailscale`) and its pinned ISO. No new schematic or pin. | Same extensions; nothing to keep in step. |
| C9 | The disk3 SMB mounts add `soft` (explicit; it is the default) and `echo_interval=15` to the `arr-downloads` options. | Unknown e. |

## 3. Facts

### 3.1 The kiosk host (read-only ssh, 2026-12-06)

- i3-2350M, 2 cores / 4 threads, `vmx` present, `/dev/kvm` present, x86-64-v2 supported
  [RAN `/lib64/ld-linux-x86-64.so.2 --help` → `x86-64-v2 (supported, searched)`].
- RAM 5752 MiB total; `used` 987 MiB, `available` 4764 MiB; processes of user `kiosk` sum to 1356 MiB RSS
  (shared pages counted more than once, so an upper bound) [RAN `free -m`; `ps -o rss= -u kiosk`]. Load 0.15.
- One 298 GiB HGST HDD (rotational). Partitions: EFI 976 MiB, `/` 20.5 GiB (18.6 GB free), `/var` 8.2 GiB
  (7.2 GB free), swap 977 MiB, **`/srv` 267.5 GiB = 287,177,703,424 bytes**, ext4, 2.1 MB used
  [RAN `lsblk`, `lsblk -bdno SIZE`, `df -B1`]. (The brief's "263 GB" is corrected here.)
- `ls -la /srv` shows only `lost+found` (root, mode 700, not readable without sudo) [RAN]. fstab line 16:
  `UUID=<srv-uuid> /srv ext4 defaults 0 2`, preceded by the installer comment `# /srv was on /dev/sda5 during
  installation` [RAN `grep -n /srv /etc/fstab`]. `srv.mount` is active.
- No LVM: package `lvm2` is not installed [RAN `dpkg -l lvm2`]. No libvirt. Debian 13 candidates:
  `qemu-system-x86` 1:10.0.13, `libvirt-daemon-system` 11.3.0, `ovmf` 2025.02, `lvm2` 2.03.31
  [RAN `apt-cache policy`]. `libvirtd.service` ships in package `libvirt-daemon` on trixie
  [verified packages.debian.org contents search, trixie amd64].
- NIC `eno1` (wired), `tailscale0`. Hostname `mini04`; `/etc/hosts` has a `127.0.1.1 mini04` line [RAN].
- `sleep.target` and `suspend.target` masked (kiosk role); `unattended-upgrades` not installed [RAN].
- `sudo -n` does not work for the executor; anything needing root is a runbook step.

### 3.2 Repo and CI facts

- `ansible/inventory.yml`: host key `mini04`, `ansible_host: mini04`, `ansible_user: "{{ mini04_user |
  default('CHANGEME') }}"`, `ansible_become_password: "{{ vault_become_password_mini04 }}"`, `kiosk_url` from the
  vault [verified lines 33-44].
- `host_config` sets the Tailscale hostname only when joining with an auth key (`--hostname={{ inventory_hostname
  }}`, `ansible/roles/host_config/tasks/main.yml` line 94); **no role manages `/etc/hostname`**
  [verified grep of `ansible/roles`]. The Debian hostname change is therefore a runbook step.
- `deploy.yml` job `mini04`: `environment: mini04`, env `MINI04_USER: ${{ vars.MINI04_USER }}`, required-variables
  step fails first if a secret/variable is empty, Tailscale `ping: mini04`, `getent hosts mini04`,
  `ssh-keyscan -H mini04`, then `ansible-playbook mini04.yml -e "mini04_user=$MINI04_USER"`
  [verified lines 134-224]. GitHub environments today: `mini04`, `talos-apply`, `talos-check`, `victus`; the
  `mini04` environment holds `ANSIBLE_VAULT_PASSWORD` and `CI_DEPLOY_SSH_KEY`; repo variable `MINI04_USER` exists
  [RAN `gh api .../environments`, `gh variable list`, names only].
- `.github/scripts/harden-repo.sh` line 143 creates environment `mini04` (main-only, no reviewer);
  `.github/scripts/check-deploy-paths.sh` lines 96-114 hold the path-filter fixtures; `.github/SECRETS.md` lines
  55-125 document the environments, the tailnet policy (`grants` with `dst: ["mini04", "victus"]` on tcp:22) and
  `MINI04_USER`.
- Files that name the kiosk host `mini04` [RAN `git grep -l mini04`]: `ansible/inventory.yml`, `ansible/mini04.yml`,
  `ansible/README.md`, `ansible/roles/kiosk/README.md`, `ansible/roles/kiosk/tasks/main.yml` (comment),
  `ansible/roles/host_config/tasks/main.yml` (comments), `ansible/group_vars/all/vault.yml.example`,
  `.github/workflows/deploy.yml`, `.github/SECRETS.md`, `.github/scripts/check-deploy-paths.sh`,
  `.github/scripts/harden-repo.sh`, `.github/scripts/ansible-become-pass.sh` (comment), `README.md`,
  `argocd/OPERATIONS.md`, `docs/BACKLOG.md`, `docs/homelab-brief.md`, `docs/plans/monitoring.md`,
  `docs/dr/talos-deploy.md`.
- `talos-deploy.yaml` runs on pushes touching `talos/nodes/**`, `talos/patches/**`, `talos/schematics/**`,
  `talos/secrets/**`, `talos/versions.env` and applies, after the `talos-apply` approval, only to the nodes listed
  in the variable `TALOS_NODES` [verified lines 22-30, 62, `talos/deploy/apply.sh` line 92].
- Argo apps `arr`, `jellyfin` and `monitoring` are **manual sync**; `talos-sealed-secrets` syncs automatically and
  holds only SealedSecrets [verified `talos/apps/*.yaml`]. Namespace `arr` is now Pod Security `privileged`
  (torrent plan), `homeserver` `privileged` [verified `talos/manifests/namespaces`].
- Alerting: rule `JobFailed` (`kube_job_status_failed{job_name!~"zfs-scrub-.*"} > 0`, warning) already exists in
  the `prometheus-rules` ConfigMap source `talos/manifests/monitoring/rules-core.yml` line 203; staleness rules
  follow the `BackupReplicaMirrorStale` pattern (line 245); kube-state-metrics exports `jobs,cronjobs`
  [verified `kube-state-metrics.yaml` line 29].
- Velero: pod volumes are opt-in (`backup.velero.io/backup-volumes`), `defaultVolumesToFsBackup` unset
  [verified `talos/values/velero.yaml` lines 7-37]. Sonarr, Radarr, Jellyfin opt in `config` only.

### 3.3 Cluster facts (read-only, 2026-12-06)

- Nodes mini01 (cp), mini02, mini03, Talos v1.14.2, Kubernetes v1.36.4; mini03 tainted
  `node-role.homeserver/tier=mobile:NoSchedule` [RAN `kubectl get nodes`].
- Every non-DaemonSet pod that tolerates the `tier=mobile` taint also has `nodeSelector kubernetes.io/hostname:
  mini03` (qbittorrent, staging-share, alertmanager, grafana, kube-state-metrics, prometheus, ts-grafana,
  ts-prometheus, minio-replica) [RAN `kubectl get pods -A -o json`, filtered]. Reusing the taint on mini04 cannot
  pull any of them there.
- EPHEMERAL (`/var`) use: mini03 3.89 GiB, mini02 3.75 GiB, mini01 19.05 GiB [RAN Prometheus
  `node_filesystem_size_bytes - node_filesystem_avail_bytes`].
- Sonarr root folders `/library/disk{1,2}/{Shows,Anime}`, Radarr `/library/disk{1,2}/Movies`; the API reports
  disk1 49.0 GiB and disk2 227.6 GiB free, all `accessible: true` [RAN `GET /api/v3/rootfolder` inside each pod].
- Jellyseerr (Seerr v3.5.2) has one Radarr server (id 0, `is4k=false`, default, `activeDirectory
  /library/disk2/Movies`) and one Sonarr server (id 0, default, `activeDirectory /library/disk2/Shows`,
  `activeAnimeDirectory /library/disk2/Anime`); its API key is set [RAN `node -e` reading
  `/app/config/settings.json`, keys not printed].
- SMB PVs live: `arr-downloads` (claim in `arr`, secret in `arr`) and `immich-library-smb` (claim in `homeserver`,
  **secret in `nas`**): a PV may reference a credentials Secret in another namespace [RAN `kubectl get pv`].
  `csi-smb-node` v1.20.3, `dnsPolicy: ClusterFirstWithHostNet` [RAN].

### 3.4 Answers to the unknowns

**a. Talos system disk size.** Worker minimum 10 GiB, recommended 100 GiB; "a minimum of 10 GiB of total disk space
is required, with 100 GiB recommended"; EPHEMERAL "expands to fill all remaining space"
[verified https://docs.siderolabs.com/talos/v1.14/getting-started/system-requirements, and Context7
`/websites/siderolabs`]. Proposal: **32 GiB**. The 100 GiB recommendation is for general workloads; this node runs
one Samba pod plus DaemonSets, and the busiest comparable node (mini03) uses 3.9 GiB of EPHEMERAL. 32 GiB leaves
about 30 GiB for EPHEMERAL (images, logs, an upgrade's second image set): 7x today's use on mini03. Every GiB more
is a GiB less media.

**b. Jellyseerr API.** Yes. `GET /api/v1/settings/radarr` and `GET /api/v1/settings/sonarr` return the server
lists; `PUT /api/v1/settings/{radarr|sonarr}/{id}` **replaces** the whole server object with the body (only `id` is
forced), so the script must GET, change the field, and PUT the full object back. Fields: `activeDirectory`
(Radarr and Sonarr) and `activeAnimeDirectory` (Sonarr). Auth: header `X-Api-Key: <Seerr main API key>`, which
acts as user 1 (the admin) [verified `server/routes/settings/{radarr,sonarr}.ts` and
`server/lib/settings/index.ts` at tag v3.5.2 on github.com/seerr-team/seerr; `server/middleware/auth.ts` via
Context7 `/seerr-team/seerr`]. So no fallback to Sonarr/Radarr settings is needed. **Free space:** from the
Sonarr/Radarr `GET /api/v3/rootfolder` API (`path`, `accessible`, `freeSpace` per root folder)
[verified `src/Sonarr.Api.V3/RootFolders/RootFolderResource.cs` at v4.0.20.3014; RAN live, 3.3]. Chosen over
statfs on mounted volumes: it needs no mounts, so the job is not pinned to mini01, cannot hang on a dead SMB mount
of its own, and sees exactly what the apps see (including `accessible: false` for an unreachable disk3).

**c. SMB root folders in Sonarr/Radarr.** Yes: `/downloads` is already an `smb.csi.k8s.io` volume read and deleted
from by both apps [verified `talos/manifests/arr/downloads-smb.yaml`, ADR
`docs/adr/0002-arr-apps-on-mini01-staging-over-smb.md`], and the `rootfolder` API reports free space through any
mount. Only the SQLite config must stay local (it does: `topolvm-fast`). When a root folder vanishes, Sonarr skips
the disk scan instead of marking files deleted: `if (!_diskProvider.FolderExists(rootFolder)) ... "Series' root
folder ({0}) doesn't exist." ... return;` [verified `src/NzbDrone.Core/MediaFiles/DiskScanService.cs` at
v4.0.20.3014]. Imports are copies anyway (ADR 0002), so no hardlink is lost.

**d. How mini03 joined, and mini04's scheduling.** [verified `docs/dr/mini03-rebuild.md` steps 1-10,
`talos/nodes/mini03.{env,yaml}`, `talos/patches/volumes-mini03.yaml`, `talos/patches/tailscale.yaml`,
`talos/schematics/mini03.yaml`] Schematic with `siderolabs/qemu-guest-agent` + `siderolabs/tailscale`; ISO from
`talos/fetch-assets.sh mini03 iso`; VM boots maintenance mode; control-plane **LAN** address in untracked
`talos/local/cluster.local.env` (the short name does not resolve in maintenance mode); `talos/render.sh mini03`
(needs `SOPS_AGE_KEY_FILE`) merges `nodes/mini03.yaml` (HostnameConfig, UnattendedInstallConfig with a size-band
disk selector, KubeNodeConfig labels and taint), `patches/volumes-mini03.yaml` and the sops
`secrets/tailscale-mini03.sops.yaml` (ExtensionServiceConfig with `TS_HOSTNAME` and a single-use, one-day,
untagged auth key); first `talosctl apply-config --insecure -n <ip>`; node added to `TALOS_NODES`. Machine secrets
come from `talos/secrets/secrets.sops.yaml`. mini04 follows the same path (section 6, PR-B; runbook 14-18).
**Recommendation:** taint mini04 like mini03 (C4). Reasons: 3 GiB of RAM on a box whose first job is a screen; the
node disappears whenever the kiosk box reboots; the existing tolerations are all paired with a hostname selector
(3.3), so nothing moves by accident; Velero's node-agent already tolerates exactly this taint, and the other
DaemonSets run on mini03 so they tolerate it too.

**e. Behaviour when the host or VM is down.** (1) `disk3-share` cannot run (pinned, local PV); after the default
300 s not-ready toleration the pod is evicted and its replacement stays Pending until mini04 returns; the
`disk3-share` Service has no endpoints. (2) Existing CIFS mounts on mini01 are `soft` by default: "The program
accessing a file ... will not hang when the server crashes and will return errors"; an unresponsive server is
detected and reconnected at "three times the value of the echo_interval" (default 60 s)
[verified https://www.man7.org/linux/man-pages/man8/mount.cifs.8.html]. So reads block up to about 3 minutes, then
return errors; with `echo_interval=15` (C9) about 45 s. The mount reconnects by itself when the share returns,
because it was made to the stable ClusterIP of the Service. (3) A pod that **starts** while the share is down
(for example Sonarr after a mini01 reboot) stays `ContainerCreating` (CSI NodeStage fails) until the share is back.
This is already true of `/downloads` for Sonarr/Radarr; it is new for Jellyfin and Bazarr (risk K5).
(4) Sonarr/Radarr show the disk3 root folder as missing and skip scans (c). Jellyfin logs a library folder as
"inaccessible or empty, skipping" (forum reports, https://forum.jellyfin.org/t-library-scan-fails-10-9-0)
[UNVERIFIED for 10.11/12.4: runbook step 22 tests that a scan during an outage does not remove disk3 items].
(5) Velero: backups are unaffected (no opt-in volume on mini04, the SMB volumes are never opted in); the node-agent
pod on mini04 goes unavailable, so `DaemonSetNotScheduled` and `NodeNotReady` fire, as for any node.
**Recommended mount options:** the `arr-downloads` set plus `soft,echo_interval=15` (C9). Not `hard`: a hard mount
would hang Jellyfin and the arr apps' threads indefinitely.

**f. `/srv` contents and fstab line.** `ls -la /srv`: only `lost+found` (drwx------ root), nothing else; fstab:
`UUID=<srv-uuid> /srv ext4 defaults 0 2` [RAN, 3.1]. `lost+found`'s own contents need root to list; runbook
step 1 lists them and aborts if not empty.

### 3.5 Other external facts

- Talos VMs: UEFI, q35, CPU `host`, virtio NIC, raw disks preferred, "Ballooning: Disabled ... Talos doesn't
  support memory hotplug" [verified docs.siderolabs.com Proxmox guide v1.12 via Context7]. The `kiosk_vm` domain
  therefore sets `<memballoon model='none'/>` (victus_vm's template keeps a virtio balloon, line 84).
- Tailscale: machine names are unique; a new device whose name is taken gets `<name>-1`, and keeps it after the
  other device is renamed; `tailscale set --hostname=<name>` or the admin console renames; an admin-console
  rename overrides "Auto-generate from OS hostname" [verified https://tailscale.com/kb/1098/machine-names].
  So the kiosk must be renamed **and the old name freed before** the VM's Tailscale extension first registers.
- Seerr honours an `API_KEY` environment variable (forces the key) [verified `server/lib/settings/index.ts`
  v3.5.2]. Not used: the picker reads the existing key from a SealedSecret instead, so Jellyseerr is not changed.
- macvtap: the host cannot reach its own macvtap guest over the same NIC; the rest of the LAN and the tailnet can
  [stated `docs/dr/mini03.md`; proven on mini03].

## 4. Design

```
 kiosk  (Debian 13 host, was "mini04"; display unchanged)
 +-------------------------------------------------------------------+
 | tty1: cage + Chromium (user kiosk) --> Grafana over the tailnet    |
 | host Tailscale device "kiosk"; machine.slice CPUWeight=25          |
 | sda5 (was /srv) = LVM PV -> VG "kiosk":                            |
 |    mini04-os    32 GiB  --> vda --+                                |
 |    mini04-media ~235 GiB --> vdb --+-- libvirt domain "mini04"     |
 | eno1 ---- macvtap ---------------------+   3 vCPU / 3 GiB, UEFI    |
 +-------------------------------------------------------------------+
   Talos worker "mini04" (Tailscale device "mini04", InternalIP on the tailnet)
     vda: Talos + EPHEMERAL          vdb: user volume media3 (xfs) -> /var/mnt/media3
     taint tier=mobile:NoSchedule, label pool=media
     pod arr/disk3-share (Samba) exports /var/mnt/media3 as //disk3-share.arr.svc.cluster.local/disk3
                 |  SMB 3.1.1, csi-driver-smb on mini01
                 v
   mini01: Sonarr/Radarr/Bazarr /library/disk3 (rw)   Jellyfin /media/disk3 (ro)
   nightly CronJob arr/media-disk-picker: free space from Sonarr/Radarr -> Jellyseerr default root folders
```

### 4.1 The rename (D4) and why it is first

The VM's Tailscale extension registers with `TS_HOSTNAME=mini04`. If the kiosk still holds that name, the VM
becomes `mini04-1` and stays so (3.5). So the kiosk is renamed and verified **before** any VM exists.

What changes, and who does it:

| Item | From | To | By |
|---|---|---|---|
| Inventory host key and `ansible_host` | `mini04` | `kiosk` | PR-0 |
| Playbook | `ansible/mini04.yml` | `ansible/kiosk.yml` (`hosts: kiosk`) | PR-0 |
| Extra var / repo variable | `mini04_user` / `MINI04_USER` | `kiosk_admin_user` / `KIOSK_ADMIN_USER` (C7) | PR-0 + owner (step 2) |
| Vault key | `vault_become_password_mini04` | `vault_become_password_kiosk` | owner commits the re-encrypted vault to the PR-0 branch (step 6) |
| deploy.yml job, environment, ping/getent/keyscan, concurrency group, dispatch option | `mini04` | `kiosk` | PR-0 |
| GitHub environment | `mini04` | `kiosk` (environments cannot be renamed: create new, delete old) | owner (steps 2, 9) |
| harden-repo.sh `env_setup` | `mini04` | `kiosk` | PR-0 |
| check-deploy-paths.sh fixtures | `ansible/mini04.yml` | `ansible/kiosk.yml`, plus skip fixtures for the VM files | PR-0 (+PR-A) |
| Tailnet policy (CI SSH grant, any `hosts` alias) | `mini04` | `kiosk` | owner (steps 3, 9) |
| Debian hostname and `/etc/hosts` 127.0.1.1 line | `mini04` | `kiosk` | owner (step 5) |
| Tailscale device | `mini04` | `kiosk` | owner (step 5) |
| Mac `~/.ssh/config` | `Host mini04` | `Host kiosk` (same HostName and `IdentityFile ~/.ssh/mini04`; renaming the key file is optional) | owner (step 4) |
| Docs (3.2 list) | kiosk called mini04 | `kiosk` | PR-0 |

`known_hosts` on the Mac has no `mini04` entry (IP-based) [RAN `grep -c mini04 ~/.ssh/known_hosts` → 0]; CI
rebuilds `known_hosts` by `ssh-keyscan` each run. Neither is affected.

**Auto-deploy during the rename: every half-done state fails closed.** The deploy job checks variables and
secrets first, then must ping the host by name, before Ansible runs:

| State at the moment of a push that matches the path filter | What the job does |
|---|---|
| Host renamed, PR-0 not merged (job `mini04`) | `ping: mini04` fails (name gone) → job fails, nothing applied |
| PR-0 merged, host not renamed yet (job `kiosk`) | `ping: kiosk` fails → nothing applied |
| PR-0 merged, environment `kiosk` missing | GitHub creates an empty environment; the required-secrets step fails → nothing applied |
| `KIOSK_ADMIN_USER` not set | required-variables step fails → nothing applied |
| Vault key not renamed | `vault_become_password_kiosk` undefined → fails before the first task → nothing applied |
| Everything in place | applies `host_config` + `kiosk`; expected no change (nothing in the roles depends on the name except the auth-key join, which is skipped) |

The PR-0 merge itself matches the filter (`ansible/inventory.yml`), so it triggers one real apply. The runbook
does all owner steps (2-7) **before** merging, so that run is the proof. The one way the rename can disturb the
screen is Chromium's profile lock, which records the hostname; step 5 stops `kiosk.service` before the change and
starts it after, and step 5's reboot proves a clean start.

### 4.2 Sizing (C1)

- Host total 5752 MiB. Kiosk measured about 1.0-1.3 GiB (3.1). Cluster rule (BACKLOG "Right-size the mini03 VM"):
  allocation = observed peak / 0.6, so the host keeps about 1.3 / 0.6 = **2.2 GiB**.
- VM 3072 MiB + QEMU overhead about 0.25 GiB = 3.3 GiB; host keeps about 2.3 GiB, plus 977 MiB swap as a cushion.
- Inside the VM: Talos/kubelet/containerd about 0.55 GiB, DaemonSets about 0.15 GiB, Samba about 0.15 GiB
  (mini03 measurements in the earlier version of this plan): about 0.85 GiB used of about 2.7 GiB visible. The rest
  is buffer for Samba under import load.
- CPU: 3 of 4 threads; `machine.slice` `CPUWeight=25` against the session's 100 makes the VM yield to Chromium.
- Re-check after a week (step 24): host `MemAvailable` never under 0.5 GiB and no swap-in storms; else drop to
  2560 MiB (one VM restart).

### 4.3 Disk layout (C2)

- `/srv` (sda5, 267.45 GiB) → PV → VG `kiosk` → `mini04-os` 32 GiB, `mini04-media` `-l 100%FREE` (about 235.4 GiB =
  about 252.8 GB). The rest of the disk (EFI, `/`, `/var`, swap) is untouched.
- Provisioned **by hand** (step 10), not by Ansible: it is a one-time destructive change to the system disk, and a
  person checking `/srv` is empty first is the safety, as for mini03's disk wipe.
- In the guest: install disk = the disk `< 100GB` and `>= 20GB` (the 32 GiB LV is about 34.4 GB; the ISO's loop
  devices and the CD-ROM are under 1 GB); `media3` = `!system_disk && disk.size > 200u * GB && disk.size < 300u *
  GB`. No `data` volume and no EPHEMERAL cap: nothing on mini04 uses `topolvm-fast`, so EPHEMERAL takes the whole
  OS disk (Talos default).
- Cost accepted: the kiosk OS and the media share one HDD; media writes are bursty imports; a failing disk takes
  both down (risk K2).

### 4.4 The Talos node

As mini03 (3.4 d) with: hostname `mini04`; `SCHEMATIC=mini03` (C8); labels `node-role.homeserver/tier: mobile`,
`node-role.homeserver/pool: media`; taint `node-role.homeserver/tier: mobile:NoSchedule`; network macvtap on `eno1`
with a router DHCP reservation for the VM's MAC; kubelet InternalIP on the tailnet (inherited from
`patches/common.yaml`, as on every node).

### 4.5 Storage path (C3, C9)

- `arr/disk3-share`: copy of `staging-share` (same image pin, account `arrimport` uid 1000 from the existing Secret
  `staging-share-credentials`, ClusterIP only), share `[disk3]` on `/share`, init container creates `Movies`,
  `Shows`, `Anime`, `.recycle` and hands the share root and those folders (non-recursively) to 1000:1000.
- Local PV `arr-media3` (`/var/mnt/media3`, node affinity mini04) + PVC `arr/media3`, used only by `disk3-share`.
- SMB PV `arr-library-disk3` + PVC `arr/library-disk3` (RWX) for Sonarr, Radarr, Bazarr at `/library/disk3`.
- SMB PV `homeserver-media-disk3` + PVC `homeserver/media-disk3` (ROX, mount option `ro`) for Jellyfin at
  `/media/disk3`, credentials Secret referenced in namespace `arr` (the `immich-library-smb` precedent).
- Reusing `staging-share-credentials` avoids a new SealedSecret; the account is the same uid-1000 import account.

### 4.6 Failure behaviour

See 3.4 e. Summary: disk1/disk2 keep working; disk3 titles fail to play; Sonarr/Radarr flag the root folder; the
picker skips disk3; apps that restart during the outage wait for the share.

### 4.7 Ansible role choice (C6)

| Option | Verdict |
|---|---|
| Generalise `victus_vm` into a host-agnostic role | **Rejected.** The precondition (victus check-mode shows no diff) cannot be met by the executor: it needs the owner's vault and sudo passwords. The disk logic shares nothing (whole blank second disk found by serial vs. a partition of the system disk). The role drives the live mini03 on the gaming desktop; a refactor risks it for no gain. |
| **New role `kiosk_vm` (copy of the generic parts, no disk code)** | **Chosen.** About 150 lines: KVM/NIC asserts, Debian packages, libvirtd, `machine.slice` weight, an assert that the two LVs exist, the domain template (two disks, no balloon, macvtap only), define/autostart/start. Touches nothing of victus. |
| Put the VM in `kiosk.yml` | **Rejected.** Every merge touching the inventory or `host_config` would then run the VM role in CI. |

The playbook `ansible/kiosk-vm.yml` is outside the deploy path filter (`ansible/roles/kiosk/**` does not match
`ansible/roles/kiosk_vm/**`, and the filter names the playbook file exactly); PR-A adds fixtures proving it [RAN a copy of
`check-deploy-paths.sh` with the three PR-A fixtures added: all `PASS ... skip`]. Its
switches live in an untracked `~/kiosk-vm.local.yml` (like `~/victus-vm.local.yml`), so turning the VM on never
edits `inventory.yml` or the vault.

### 4.8 Approaches considered

| Approach | Verdict |
|---|---|
| mergerfs / union of disk1..3 into one library | **Rejected by the owner (D2).** Adds a FUSE layer and a privileged pod; spreads one title across disks unless tuned, and hides which disk a file is on, which breaks the one-title-one-disk rule and Jellyfin's per-disk paths; makes the whole library depend on the kiosk box's uptime. |
| Export the LV as a block device (iSCSI/NBD) to mini01 and mount it there | Rejected: a network block device with a local xfs on mini01 hangs or corrupts on a kiosk reboot; needs new Talos extensions. |
| Run Jellyfin or the arr apps on mini04 | Rejected: Jellyfin needs mini01's iGPU; the arr apps sit next to disk1/disk2 by design (ADR 0002). |
| NFS instead of SMB | Rejected: SMB (csi-driver-smb, Samba image, credentials) is already live for `/downloads`; NFS would add a driver. |
| Raw image file on `/srv` instead of LVM | Rejected: the partition is free, so an LV is simpler and avoids a host filesystem layer. |
| Picker reads free space by statfs on mounted volumes | Rejected in favour of the Sonarr/Radarr API (3.4 b). |
| Picker moves existing media to balance disks | Rejected by the owner (D3): never move files. |

## 5. Credentials

| Item | Where | New? |
|---|---|---|
| Kiosk sudo password | vault key renamed to `vault_become_password_kiosk` (step 6) | renamed |
| GitHub `kiosk` environment secrets `ANSIBLE_VAULT_PASSWORD`, `CI_DEPLOY_SSH_KEY` | same values as the `mini04` environment | moved |
| VM MAC | untracked `~/kiosk-vm.local.yml` only | new, never committed |
| Tailscale auth key for the VM | `talos/secrets/tailscale-mini04.sops.yaml` (single-use, one day, untagged), encrypted | new |
| Samba account for disk3 | existing `staging-share-credentials` (arr) | reused |
| Picker: Sonarr/Radarr API keys | existing `sonarr-secrets` / `radarr-secrets` (keys `SONARR__AUTH__APIKEY`, `RADARR__AUTH__APIKEY`) | reused |
| Picker: Jellyseerr API key | new SealedSecret `arr/media-disk-picker`, key `JELLYSEERR_API_KEY`, sealed against the live controller (`kubeseal --fetch-cert`, `docs/dr/mini03-rebuild.md` "Sealing secrets") | new |

## 6. Implementation plan (PRs in merge order)

Each PR: branch from `origin/main`, draft, `bash .github/scripts/run-all-guards.sh` green, body says whether the
merge triggers `deploy.yml` (kiosk) or `talos-deploy.yaml`. Commit messages and PR bodies follow the repo's
attribution rules.

### PR-0 `ansible/rename-mini04-to-kiosk`: rename the kiosk host

Depends on: nothing. **Merge triggers one real kiosk apply** (inventory changes); merge only after runbook steps
2-7.

Files:

- `ansible/mini04.yml` → `git mv` to `ansible/kiosk.yml`; `hosts: kiosk`; comments and play name say kiosk.
- `ansible/inventory.yml`: host key `kiosk:`; `ansible_host: kiosk`; `ansible_user: "{{ kiosk_admin_user |
  default('CHANGEME') }}"`; `ansible_become_password: "{{ vault_become_password_kiosk }}"`; comments: "kiosk (was
  mini04 until 2026-12; the name mini04 now belongs to the Talos VM on it)".
- `ansible/group_vars/all/vault.yml.example`: key `vault_become_password_kiosk`, comment updated.
- `.github/workflows/deploy.yml`: path filter `ansible/kiosk.yml` instead of `ansible/mini04.yml`; dispatch
  `options: [victus, kiosk]`; job id `kiosk`, `if: ... inputs.target == 'kiosk'`, `environment: kiosk`,
  `concurrency.group: deploy-kiosk`, env `KIOSK_ADMIN_USER: ${{ vars.KIOSK_ADMIN_USER }}`, required list
  `KIOSK_ADMIN_USER`, `ping: kiosk`, `getent hosts kiosk`, `ssh-keyscan -H kiosk` (and its error text), step name
  "Provision kiosk", command `ansible-playbook kiosk.yml -e "kiosk_admin_user=$KIOSK_ADMIN_USER"`; comments.
- `.github/scripts/check-deploy-paths.sh`: header comments; `check run ansible/kiosk.yml`; add
  `check skip ansible/mini04.yml` (the old name no longer deploys).
- `.github/scripts/harden-repo.sh`: `env_setup kiosk false` and its comment; step title lists `kiosk`.
- `.github/SECRETS.md`: environment table row, section "## kiosk" (`--env kiosk`), tailnet policy example
  (`"dst": ["kiosk", "victus"]` on tcp:22), repo variable section `KIOSK_ADMIN_USER`, with a note that
  `KIOSK_USER` is deliberately not used (C7).
- Docs: `ansible/README.md`, `ansible/roles/kiosk/README.md` (incl. `tailscale up --hostname=kiosk`,
  `-e kiosk_admin_user=`), comments in `ansible/roles/kiosk/tasks/main.yml` and `ansible/roles/host_config/tasks/
  main.yml` (comment lines only; these files match the filter but the PR triggers the run anyway),
  `.github/scripts/ansible-become-pass.sh` (comment), `README.md`, `argocd/OPERATIONS.md`, `docs/homelab-brief.md`,
  `docs/plans/monitoring.md` ("shown by the kiosk"), `docs/dr/talos-deploy.md` (`tag:ci` to `kiosk`),
  `docs/BACKLOG.md` row. Historic plan text that records past state may keep `mini04` with "(now `kiosk`)".
- Do **not** touch `ansible/group_vars/all/vault.yml` (encrypted; the owner commits it, step 6).

Verify: `git grep -n mini04 -- ansible .github README.md argocd docs/homelab-brief.md docs/dr` shows only
intentional history notes; `bash .github/scripts/check-deploy-paths.sh` all PASS;
`bash .github/scripts/check-workflow-safety.sh`; `ansible-playbook -i ansible/inventory.yml ansible/kiosk.yml
--syntax-check` (from `ansible/`); `actionlint` if available. Owner: step 7 check-mode.

### PR-A `ansible/kiosk-vm-role`: the VM role and its manual playbook

Depends on: PR-0 merged. **Merge triggers nothing** (prove it with the fixtures below).

Files:

- `ansible/roles/kiosk_vm/defaults/main.yml`:
  `kiosk_vm_enabled: false`, `kiosk_vm_start: false`, `kiosk_vm_name: mini04`, `kiosk_vm_vcpus: 3`,
  `kiosk_vm_memory_mib: 3072`, `kiosk_vm_vg: kiosk`, `kiosk_vm_lv_os: mini04-os`, `kiosk_vm_lv_media:
  mini04-media`, `kiosk_vm_nic: eno1`, `kiosk_vm_mac: ""`, `kiosk_vm_install_iso: ""`,
  `kiosk_vm_slice_cpu_weight: 25`, `kiosk_vm_display: true`, `kiosk_vm_display_port: 5900`,
  `kiosk_vm_autostart: true`, `kiosk_vm_packages: [qemu-system-x86, libvirt-daemon-system, ovmf, lvm2]`.
  Comments as in `victus_vm/defaults/main.yml`, sizes justified by section 4.2.
- `ansible/roles/kiosk_vm/tasks/main.yml`, copied from `victus_vm/tasks/main.yml` with: prefix `kiosk_vm_`;
  KVM assert message for Intel (`kvm_intel`, VT-x); network mode **direct only** (assert the MAC regex, the NIC
  exists and is not wireless; drop the bridge/nat branches); packages via `ansible.builtin.package` (Debian
  defaults, recommends included); `libvirtd` enabled and started (skip while `kiosk_vm_hypervisor_pending`, same
  idea as victus); drop-in `/etc/systemd/system/machine.slice.d/10-kiosk-vm.conf` with `CPUWeight`;
  **instead of `disk.yml`:** `ansible.builtin.stat` on `/dev/{{ kiosk_vm_vg }}/{{ kiosk_vm_lv_os }}` and
  `.../{{ kiosk_vm_lv_media }}` with `follow: true`, then `assert` both exist and `isblk`, fail message "create
  them by hand: docs/plans/mini04-vm.md runbook step 10; this role never creates, resizes or wipes volumes";
  render `/etc/libvirt/{{ kiosk_vm_name }}.xml` (`diff: false`, it holds the MAC); define if missing; autostart;
  start only when `kiosk_vm_start`. **No sleep inhibitor** (the kiosk role already masks sleep targets, 3.1).
- `ansible/roles/kiosk_vm/templates/domain.xml.j2`: copy of victus's with two disks
  (`{{ kiosk_vm_lv_os }}` → `vda`, boot order 1; `{{ kiosk_vm_lv_media }}` → `vdb`), each with `<serial>` = LV
  name; CD-ROM block when `kiosk_vm_install_iso` is set; `interface type='direct'` only;
  `<memballoon model='none'/>` (3.5); keep VNC on 127.0.0.1, virtio RNG, guest-agent channel.
- `ansible/roles/kiosk_vm/handlers/main.yml`: "Reload systemd units"; "Define the mini04 VM domain" (same
  UUID-preserving shell as victus).
- `ansible/kiosk-vm.yml`: one play, `hosts: kiosk`, `become: true`, role `kiosk_vm` `when: kiosk_vm_enabled |
  default(false) | bool`; header comment: manual only, never in CI, how to run (runbook step 13).
- `ansible/kiosk-vm.local.yml.example`: `kiosk_vm_enabled: true`, `kiosk_vm_mac` set to a locally administered `52:54:00` address of your own, as in `ansible/victus-vm.local.yml.example`,
  `kiosk_vm_install_iso: "/var/lib/libvirt/images/talos-mini04.iso"`, `kiosk_vm_start: false`,
  optional overrides; "copy to `~/kiosk-vm.local.yml`, never commit".
- `.github/scripts/check-deploy-paths.sh`: add `check skip ansible/kiosk-vm.yml`,
  `check skip ansible/roles/kiosk_vm/tasks/main.yml`, `check skip ansible/roles/kiosk_vm/templates/domain.xml.j2`,
  `check skip ansible/kiosk-vm.local.yml.example`.
- `ansible/README.md`: a "kiosk-vm.yml (manual only)" section.

Verify: `cd ansible && ansible-playbook kiosk-vm.yml --syntax-check`; the repo's ansible-lint/yamllint step
(`.github/workflows/lint.yaml`) passes; `bash .github/scripts/check-deploy-paths.sh` all PASS; render the template
once with dummy vars (`ansible -i localhost, -c local localhost -m template ...` or a tiny playbook in `/tmp`) and
`virt-xml-validate` it if available. Owner: step 13 `--check --diff`.

### PR-B `talos/mini04-node`: Talos config for the VM

Depends on: PR-0 (name freed). Can be opened in parallel with PR-A. **Merge triggers `talos-deploy.yaml`**
(approval gate `talos-apply`); it acts only on `TALOS_NODES`, which does not list mini04 until step 18, so the run
is a no-op diff for mini01-03.

Files:

- `talos/nodes/mini04.env`: `HOSTNAME=mini04`, `ROLE=worker`, `SCHEMATIC=mini03` (comment: same extensions, same
  pinned ISO), `DISK_SIZE_EXPR='< 100GB'`, `DISK_SIZE_MIN_GB=20`; comments on the two virtio disks (32 GiB OS
  ≈ 34.4 GB; media ≈ 252.8 GB).
- `talos/nodes/mini04.yaml`: copy of `talos/nodes/mini03.yaml` (HostnameConfig, UnattendedInstallConfig,
  KubeNodeConfig) with label `node-role.homeserver/pool: media` and the same `tier` label and taint; header comment
  "the worker VM on the kiosk host".
- `talos/patches/volumes-mini04.yaml`: one `UserVolumeConfig` `media3`: `diskSelector.match: '!system_disk &&
  disk.size > 200u * GB && disk.size < 300u * GB'`, `minSize: 100GiB`, `grow: true`, `filesystem.type: xfs`;
  header comment (no EPHEMERAL cap, no `data` volume, 4.3).
- `talos/secrets/tailscale-mini04.sops.yaml`: **added by the owner** on this branch (step 14), encrypted only.
- `.github/SECRETS.md`: `TALOS_NODES` example with `mini04=mini04`; policy example `hosts` alias `mini04` and the
  Talos grant `dst` list with `mini04`.
- `docs/plans/mini04-vm.md`: tick nothing; no change needed.

Verify: `bash talos/render.sh mini04 --ci` succeeds; `talosctl validate --mode metal --config talos/out/mini04.yaml` (render's default output
directory is `talos/out`, gitignored); `bash .github/scripts/check-talos-config.sh`; `run-all-guards.sh`. In the rendered
file: hostname `mini04`, the disk selector `disk.size < 100u * GB && disk.size >= 20u * GB`, labels, taint,
`media3`, `TS_HOSTNAME=mini04`.

### PR-C `arr/disk3-share`: Samba share and the SMB volumes

Depends on: node mini04 `Ready` with `u-media3` mounted (step 16). **Merge triggers nothing**; the owner syncs
`arr` and `jellyfin` in Argo (manual apps).

Files:

- `talos/manifests/arr/media3-local.yaml`: PV `arr-media3` (local `/var/mnt/media3`, nodeAffinity
  `kubernetes.io/hostname In [mini04]`, RWO, Retain, `storageClassName: ""`, capacity 235Gi nominal,
  `claimRef arr/media3`) + PVC `media3` — modelled on `staging.yaml`.
- `talos/manifests/arr/disk3-share.yaml`: Deployment + Service `disk3-share`, a copy of `staging-share.yaml` with:
  `nodeSelector kubernetes.io/hostname: mini04`; same toleration; init container `disk3-dirs`:
  `mkdir -p /share/Movies /share/Shows /share/Anime /share/.recycle && chown 1000:1000 /share /share/Movies
  /share/Shows /share/Anime /share/.recycle`; env `ACCOUNT_arrimport` from `staging-share-credentials`,
  `UID_arrimport=1000`, `SAMBA_VOLUME_CONFIG_disk3="[disk3]; path=/share; valid users = arrimport; guest ok = no;
  read only = no; browseable = yes; create mask = 0664; directory mask = 0775"`; volume = PVC `media3`.
- `talos/manifests/arr/library-disk3-smb.yaml`: PV `arr-library-disk3` (RWX, Retain, capacity 235Gi, `claimRef
  arr/library-disk3`, mountOptions `dir_mode=0775, file_mode=0664, uid=1000, gid=1000, vers=3.1.1, nobrl, soft,
  echo_interval=15`, csi `driver: smb.csi.k8s.io`, `volumeHandle: mini04-disk3-share#disk3#arr-library-disk3`,
  `source: //disk3-share.arr.svc.cluster.local/disk3`, `nodeStageSecretRef {name: staging-share-credentials,
  namespace: arr}`) + PVC `library-disk3` — modelled on `downloads-smb.yaml`.
- `talos/manifests/arr/kustomization.yaml`: add the three files (before `sonarr.yaml`).
- `talos/manifests/jellyfin/media-disk3-smb.yaml`: PV `homeserver-media-disk3` (ROX, same options plus `ro`,
  `volumeHandle: mini04-disk3-share#disk3#homeserver-media-disk3`, `claimRef homeserver/media-disk3`, secret in
  namespace `arr`) + PVC `media-disk3` (ROX, `storageClassName: ""`, `volumeName`).
- `talos/manifests/jellyfin/kustomization.yaml`: add the file.
- `talos/apps/arr.yaml` header comment: "disk3-share is pinned to mini04".

Verify: `kustomize build talos/manifests/arr | kubeconform -strict -ignore-missing-schemas -summary` and the same
for `talos/manifests/jellyfin`; `bash .github/scripts/check-talos-apps.sh`; Argo diff of `arr` shows only new
objects (Deployment, Service, 2 PV, 2 PVC), of `jellyfin` only 1 PV + 1 PVC.

### PR-D `arr/disk3-mounts`: mount disk3 in the apps

Depends on: PR-C synced, `disk3-share` Ready, PVCs Bound (step 19). **Merge triggers nothing**; owner syncs.

Files:

- `talos/manifests/arr/sonarr.yaml`, `radarr.yaml`: main container `volumeMounts` add
  `{ name: library-disk3, mountPath: /library/disk3 }`; `volumes` add `library-disk3` → PVC `library-disk3`;
  header comment line. Do **not** add disk3 to the `library-recycle` init container (it must not block on disk3;
  `.recycle` on disk3 is made by `disk3-share`).
- `talos/manifests/arr/bazarr.yaml`: same mount (rw; Bazarr writes subtitles).
- `talos/manifests/jellyfin/deployment.yaml`: mount `media-disk3` at `/media/disk3` `readOnly: true`; volume
  `media-disk3` → PVC `media-disk3`; header comment ("disk3 is SMB from mini04; if mini04 is down when Jellyfin
  starts, the pod waits for it").

Verify: kustomize/kubeconform as above; Argo diff shows only these four Deployments. After sync (step 20): pods
Running on mini01; `kubectl -n arr exec deploy/sonarr -c sonarr -- df -h /library/disk3`.

### PR-E `arr/media-disk-picker`: nightly picker and its alert

Depends on: PR-D synced and disk3 root folders added (step 20). Design and full script:
`docs/plans/media-disk-picker.md`. **Merge triggers nothing**; owner syncs `arr` and `monitoring`.

Files: `talos/manifests/arr/media-disk-picker.yaml` (ConfigMap with the script + CronJob),
`talos/manifests/arr/kustomization.yaml` (add it), `talos/manifests/monitoring/rules-core.yml` (rule
`MediaDiskPickerStale`), `talos/sealed-secrets/kustomization.yaml` (comment line for the new secret; the owner adds
the sealed file and its `resources` entry on this branch, step 21), `docs/plans/arr-stack.md` section 4.4
(operating rule now automated, link to the picker doc).

## 7. Owner runbook

Commands run on the Mac unless marked **(kiosk)** = over `ssh kiosk` (or `ssh mini04` before step 5), with sudo.
Every step lists its rollback. STOP on any unexpected output.

**Phase 0: preflight**

1. **(host) Prove `/srv` is empty and unused.**

   ```
   sudo ls -la /srv /srv/lost+found
   sudo find /srv -mindepth 1 ! -path /srv/lost+found | head     # must print nothing
   sudo find /srv/lost+found -mindepth 1 | head                   # must print nothing
   sudo fuser -vm /srv                                            # no process may use it
   ```

   **ABORT the whole plan** if any of the three print anything. Rollback: none (read-only).

**Phase 1: rename (PR-0)**

2. **GitHub environment and variable.** `bash .github/scripts/harden-repo.sh` from the PR-0 branch (creates
   environment `kiosk`, main-only, no reviewer), or `gh api -X PUT repos/BrunoLoureirooo/homelab_gitops/
   environments/kiosk`. Then:

   ```
   R=BrunoLoureirooo/homelab_gitops
   gh secret set ANSIBLE_VAULT_PASSWORD --env kiosk -R $R
   gh secret set CI_DEPLOY_SSH_KEY      --env kiosk -R $R < ~/.ssh/homelab-ci
   gh variable set KIOSK_ADMIN_USER -R $R --body <login>
   ```

   Rollback: `gh api -X DELETE repos/$R/environments/kiosk`; `gh variable delete KIOSK_ADMIN_USER -R $R`.
3. **Tailnet policy.** In the admin console policy file, wherever `mini04` is used for the kiosk (CI tcp:22 grant,
   any `hosts` alias), add `kiosk` next to it (an alias needs the kiosk's tailnet address). Keep `mini04` until
   step 9. Rollback: remove `kiosk`.
4. **Mac ssh config.** In `~/.ssh/config` change `Host mini04` to `Host kiosk` (keep HostName, User,
   `IdentityFile ~/.ssh/mini04`). Test after step 5: `ssh kiosk hostname`. Rollback: rename back.
5. **(host) Rename the host, keeping the screen safe.**

   ```
   sudo systemctl stop kiosk.service           # Chromium exits cleanly, its profile lock is released
   sudo hostnamectl set-hostname kiosk
   sudo sed -i 's/^\(127\.0\.1\.1[[:space:]]\+\)mini04\b/\1kiosk/' /etc/hosts
   sudo tailscale set --hostname=kiosk
   sudo systemctl start kiosk.service
   ```

   In the Tailscale admin console the machine must now show `kiosk`; if it still shows `mini04` (a name set in the
   console overrides the OS hostname), rename it there and leave "Auto-generate from OS hostname" on. Verify from
   the Mac: `tailscale status | grep -w kiosk` lists it and `tailscale ping mini04` fails (name free). The screen
   shows the dashboard. If Chromium complains that the profile is in use by another computer:
   `sudo -u kiosk rm -f /var/lib/kiosk/.config/chromium/Singleton*` then `sudo systemctl restart kiosk.service`.
   Then `sudo reboot` once and check the dashboard comes back. Rollback: the same commands with `mini04`.
6. **Vault key.** On the PR-0 branch: `cd ansible && ansible-vault edit group_vars/all/vault.yml`, rename
   `vault_become_password_mini04:` to `vault_become_password_kiosk:` (same value), save, commit and push the
   encrypted file to the PR-0 branch. Rollback: `git revert` that commit.
7. **Check-mode from the Mac** (PR-0 branch): `cd ansible && ansible-playbook kiosk.yml -e
   kiosk_admin_user=<login> --check --diff --ask-become-pass --ask-vault-pass`. Expect `changed=0` (or only
   check-mode noise). STOP on any change to `kiosk.service`. Rollback: none (read-only).
8. **Merge PR-0.** Watch the push-triggered "Deploy" run (job `kiosk`) go green and the screen stay on. If it fails,
   read the failing step (names only are printed), fix, and re-run with `workflow_dispatch` target `kiosk`, mode
   `check` then `apply`. Rollback: revert PR-0 (then steps 2-6 in reverse).
9. **Cleanup.** `gh api -X DELETE repos/$R/environments/mini04`; `gh variable delete MINI04_USER -R $R`; remove
   the kiosk's `mini04` entries from the tailnet policy. Rollback: recreate from `.github/SECRETS.md` history.

**Phase 2: disk and VM host (PR-A)**

10. **(kiosk) Turn `/srv` into the VM's volumes. Destructive; type it yourself.**

    ```
    PART="$(findmnt -no SOURCE /srv)"; echo "$PART"      # expect the 267.5 GiB partition (sda5)
    lsblk -o NAME,SIZE,FSTYPE,MOUNTPOINTS "$PART"         # 267.5G ext4 /srv; nothing else
    sudo find /srv -mindepth 1 ! -path /srv/lost+found | head; sudo find /srv/lost+found -mindepth 1 | head   # empty
    sudo cp -a /etc/fstab /etc/fstab.before-mini04
    sudo umount /srv
    sudo sed -i 's|^\([^#].*[[:space:]]/srv[[:space:]].*\)$|# removed for the mini04 VM: \1|' /etc/fstab
    sudo systemctl daemon-reload && sudo findmnt --verify
    grep -n '/srv' /etc/fstab                             # only the commented line(s)
    sudo apt-get install -y lvm2
    sudo wipefs --all "$PART"
    sudo pvcreate "$PART" && sudo vgcreate kiosk "$PART"
    sudo lvcreate -L 32G -n mini04-os kiosk
    sudo lvcreate -l 100%FREE -n mini04-media kiosk
    sudo lvs kiosk                                        # mini04-os 32.00g, mini04-media ~235g
    sudo rmdir /srv 2>/dev/null || true                   # optional; Debian's empty /srv dir may stay
    ```

    Rollback (before any VM data matters): `sudo lvremove kiosk/mini04-media kiosk/mini04-os && sudo vgremove kiosk
    && sudo pvremove "$PART" && sudo mkfs.ext4 "$PART"`, put the old fstab back (`sudo cp -a
    /etc/fstab.before-mini04 /etc/fstab`; the UUID changes after mkfs, so update it from `blkid "$PART"`),
    `sudo mount /srv`.
11. **Merge PR-A** (no deploy run expected; confirm no "Deploy" run started). Create `~/kiosk-vm.local.yml` from
    `ansible/kiosk-vm.local.yml.example` with a fresh `52:54:00:...` MAC; add a router DHCP reservation for it.
    Rollback: revert PR-A; delete the file.
12. **ISO.** From `main`: `talos/fetch-assets.sh mini03 iso` (hash-checked; same schematic, C8). Copy:
    `scp <iso> kiosk:/tmp/talos-mini04.iso` then **(kiosk)** `sudo install -d /var/lib/libvirt/images &&
    sudo install -m 0644 /tmp/talos-mini04.iso /var/lib/libvirt/images/talos-mini04.iso` (that directory is
    libvirt's default image path, which Debian's AppArmor profile allows). Rollback: delete the file.
13. **Build the host side.** `cd ansible && ansible-playbook kiosk-vm.yml -e @$HOME/kiosk-vm.local.yml -e
    kiosk_admin_user=<login> --check --diff --ask-become-pass --ask-vault-pass`, then the same without
    `--check --diff`. Verify **(kiosk)** `virsh -c qemu:///system dominfo mini04` (defined, shut off, autostart
    enable), `systemctl cat machine.slice | grep CPUWeight`, the screen unchanged. Rollback: `virsh -c
    qemu:///system undefine mini04 --nvram`; `sudo rm /etc/libvirt/mini04.xml
    /etc/systemd/system/machine.slice.d/10-kiosk-vm.conf`; optionally `sudo apt-get remove qemu-system-x86
    libvirt-daemon-system ovmf`.

**Phase 3: Talos node (PR-B)**

14. **Tailscale key.** Admin console: single-use, pre-approved, untagged, one-day key. From `talos/` with
    `SOPS_AGE_KEY_FILE` set, write the ExtensionServiceConfig (`talos/secrets/README.md` section 3, with
    `TS_HOSTNAME=mini04`) to a temp file, `sops -e` it into a second temp file, `mv` it to
    `secrets/tailscale-mini04.sops.yaml`; commit and push to the PR-B branch. Rollback: revoke the key; drop the
    commit.
15. **Start the VM.** Set `kiosk_vm_start: true` in `~/kiosk-vm.local.yml` and re-run step 13's apply (or
    **(kiosk)** `virsh -c qemu:///system start mini04`). Console: `ssh -L 5900:127.0.0.1:5900 kiosk`, VNC to
    `localhost:5900`. Read the VM's LAN address from the console or the router (the kiosk itself cannot reach the
    VM: macvtap). Rollback: `virsh -c qemu:///system destroy mini04`.
16. **Render, apply, join** (PR-B branch checked out; `talos/local/cluster.local.env` already has the
    control-plane LAN address from mini03):

    ```
    talos/render.sh mini04
    talosctl apply-config --insecure -n <mini04-vm-ip> -f talos/out/mini04.yaml
    ```

    Wait for install and reboot. Verify: `kubectl get node mini04 --show-labels` (Ready, both labels),
    `kubectl describe node mini04 | grep Taints`, `talosctl -n <mini04-vm-ip> -e <mini04-vm-ip> get volumestatus`
    (`u-media3` ready, about 235 GiB), `kubectl get pods -A -o wide --field-selector spec.nodeName=mini04` (the
    same DaemonSet pods as on mini03: flannel, kube-proxy, csi-smb-node, node-exporter, smartctl-exporter,
    pod-udp-snat, velero node-agent), `tailscale status | grep -w
    mini04` (not `mini04-1`). Rollback: `kubectl drain mini04 --ignore-daemonsets --delete-emptydir-data`,
    `kubectl delete node mini04`, `virsh destroy` + step 13's rollback; remove the device in the Tailscale console.
17. **Detach the ISO.** `kiosk_vm_install_iso: ""` and `kiosk_vm_start: true` in the local file; re-run step 13's
    apply; then `talosctl -n <mini04-vm-ip> -e <mini04-vm-ip> shutdown` and **(kiosk)** `virsh -c qemu:///system
    start mini04` (the new definition takes effect on a cold start). Node returns Ready. Rollback: set the ISO path
    again.
18. **Merge PR-B; register the node for CI.** Approve the `talos-apply` run it triggers (no-op for mini01-03).
    Tailnet policy: `hosts` alias `mini04` = the VM's tailnet address, add `mini04` to the tcp:50000/6443 grant.
    `gh variable set TALOS_NODES -R $R --body "mini01=mini01 mini02=mini02 mini03=mini03 mini04=mini04"`. Run
    "Talos deploy" with `mode=check`: mini04 shows no diff. Rollback: restore the old `TALOS_NODES`.

**Phase 4: storage (PR-C, PR-D)**

19. **Merge PR-C; sync** `arr`, then `jellyfin` in Argo. Verify: `kubectl -n arr get pod -l
    app.kubernetes.io/name=disk3-share -o wide` Running on mini04; `kubectl -n arr exec deploy/disk3-share -c samba
    -- ls -ln /share` shows `Movies Shows Anime .recycle` owned 1000; `kubectl get pvc -n arr media3
    library-disk3` and `-n homeserver media-disk3` Bound. Rollback: revert PR-C, sync (PVs are Retain; delete them
    by hand only if wanted: files on mini04 stay).
20. **Merge PR-D; sync** `arr` and `jellyfin`. Verify the pods start on mini01; `kubectl -n arr exec deploy/sonarr
    -c sonarr -- sh -c 'touch /library/disk3/Shows/.probe && ls -ln /library/disk3/Shows/.probe && rm
    /library/disk3/Shows/.probe'`; `kubectl -n homeserver exec deploy/jellyfin -- ls /media/disk3`. Then in the
    UIs: Sonarr > Settings > Media Management > Root Folders: add `/library/disk3/Shows` and
    `/library/disk3/Anime`; Radarr: add `/library/disk3/Movies` (each shows about 235 GiB free); Bazarr needs
    nothing (same paths). Jellyfin > Dashboard > Libraries: add `/media/disk3/Movies` to the library that has
    `/media/disk2/Movies`, `/media/disk3/Shows` to the shows library, `/media/disk3/Anime` to the library that
    holds `/media/disk2/Anime` (if any); keep real-time monitoring off (arr-stack D8). Rollback: remove the root
    folders/library paths (only while they are empty), revert PR-D, sync.

**Phase 5: picker (PR-E)**

21. **Seal the Jellyseerr key and merge PR-E.** Copy the API key from Jellyseerr > Settings > General. Seal against
    the live controller: `kubeseal --fetch-cert > /tmp/cert.pem`; create the Secret `media-disk-picker` in `arr`
    with key `JELLYSEERR_API_KEY` (`kubectl create secret generic ... --dry-run=client -o yaml | kubeseal --cert
    /tmp/cert.pem -o yaml > talos/sealed-secrets/media-disk-picker.yaml`), add it to `resources:` in
    `talos/sealed-secrets/kustomization.yaml`, commit to the PR-E branch. Merge; the SealedSecret syncs by itself;
    sync `arr` and `monitoring`. First run: in the Argo CD UI open the CronJob `media-disk-picker` and use the
    "Create Job" action, or wait for the 05:15 UTC run. Verify: `kubectl -n arr logs job/<name>` shows one line per
    category and `exit 0`; Jellyseerr > Settings > Services shows the chosen root folders. Rollback: revert PR-E and
    sync (Jellyseerr keeps the last defaults; set them by hand if wanted).

**Phase 6: tests and watch**

22. **Outage test** (when nobody watches): **(kiosk)** `virsh -c qemu:///system shutdown mini04`. Within about a
    minute: a disk1/disk2 title still plays in Jellyfin; Sonarr/Radarr System > Status flag the disk3 root folders;
    run Jellyfin "Scan All Libraries" once and confirm disk3 titles are **not** removed (if they are: STOP, keep the
    VM up and report; the fix is to drop disk3 from Jellyfin's libraries during outages). `NodeNotReady` and
    `DaemonSetNotScheduled` alert. Start it: `virsh -c qemu:///system start mini04`; within 5 minutes the node is
    Ready, `disk3-share` Running, disk3 plays again without restarting Jellyfin.
23. **Host reboot test:** **(kiosk)** `sudo reboot`. The dashboard returns on tty1, the VM autostarts, the node
    rejoins, disk3 plays.
24. **One-week watch:** **(kiosk)** `free -m`, `uptime`, `cat /sys/class/thermal/thermal_zone*/temp`; cluster
    `kubectl top node mini04`, `kubectl top pod -n arr -l app.kubernetes.io/name=disk3-share`. Apply section 4.2;
    change `kiosk_vm_memory_mib` in the role defaults by PR if needed (a VM stop/start).

**Full rollback (reverse order):** revert PR-E, PR-D, PR-C and sync; step 18 rollback; drain/delete node
mini04; `virsh destroy`/`undefine`; step 13 and step 10 rollbacks. The rename (phase 1) can stay.

## 8. Risks

| Id | Risk | Effect | Mitigation |
|---|---|---|---|
| K1 | Kiosk starves of RAM | Chromium OOM, blank screen | 3 GiB VM, no balloon, 977 MiB swap, one-week watch (step 24) |
| K2 | One HDD holds kiosk OS and disk3 | Disk failure takes both; media I/O slows the kiosk | disk3 is re-downloadable (like disk1/2, no backup); watch the HDD's SMART on the host by hand (the guest sees a virtio disk) |
| K3 | Rename leaves a half state | CI deploy fails | Every half state fails closed (4.1 table); steps 2-7 before merge |
| K4 | Chromium profile lock after the hostname change | Kiosk shows a profile-in-use dialog | Stop the kiosk before renaming; recovery command in step 5; reboot test |
| K5 | mini04 down while Sonarr/Radarr/Bazarr/Jellyfin restart | That pod waits in ContainerCreating until disk3 returns | VM autostart; announced reboots; already true for `/downloads`. If unacceptable for Jellyfin, drop its disk3 mount (PR-D) |
| K6 | Jellyfin scan during an outage removes disk3 items | Lost watch state / metadata for disk3 titles | Test in step 22 before relying on it; real-time monitoring off |
| K7 | Seerr API changes (PUT replaces the object) | Picker could drop a field | Script PUTs back the full object it read; pinned Seerr digest; picker logs every change |
| K8 | Picker flips the default between disk2 and disk3 often | None (each title stays on its disk); only cosmetic churn | Accepted; no hysteresis (simplicity) |
| K9 | Host reboots for updates | Node NotReady, disk3 offline | No unattended-upgrades (3.1); reboot by hand |
| K10 | Talos disk band picks the wrong disk | Install on the media LV | Bands cannot overlap (34 GB vs 253 GB); check the rendered selector (PR-B verify) |

## 9. Open questions

None blocks implementation. The owner may override any call in 2.2; the ones that change what gets built are C1
(size), C2 (32 GiB OS LV), C4 (taint) and C7 (variable names).

## 10. Not verified

- Jellyfin 12.4 behaviour when a library folder is unreachable during a scan (step 22 tests it).
- That OVMF auto-selection (`<os firmware='efi'>`) works with Debian's `ovmf` package as it does on Arch (step 13
  `virsh dominfo` and step 15 boot prove it).
- That a GitHub environment referenced before it exists is auto-created empty (the failure is closed either way).
- The tailnet policy's exact use of `mini04` (only its documented example in `.github/SECRETS.md` was read).
