# Plan: a Talos worker VM on mini04, the kiosk display host

Audience: the operator, and a local language model working for him. This is a design and decision document,
not yet an executable runbook: the hardware facts of mini04 could not be read when it was written (section 3.1),
so the build steps (section 7) stay an outline until the read-only audit (WP1) fills them in. Where it says STOP,
stop and report to the operator; never decide for him. Written 2026-12-06.

Facts are marked `[verified <source>]` (a repo path read on `origin/main` at `2e96aa6`, or a read-only command run
on the date above) or `[UNVERIFIED]` with how to confirm them. Nothing on mini04, victus or the cluster was changed
to write this plan.

## 0. Purpose, scope, non-goals, definition of done

**Purpose.** mini04 is a small Debian 13 box whose only job is to show a Grafana dashboard on a screen (`cage` +
Chromium, `ansible/roles/kiosk`). Its CPU and RAM sit mostly idle. A Talos **worker** VM on it, run by
libvirt/QEMU like mini03 on victus, puts that idle capacity into the cluster, and its spare disk space becomes a
third disk for the media library (Sonarr, Radarr, Jellyfin). The kiosk keeps working exactly as today.

**In scope:**

1. A read-only audit of mini04 (hardware, disk layout, idle load, network) that fills section 3.1.
2. VM sizing that keeps the kiosk responsive.
3. How the VM gets its disk, and what that costs the kiosk's own disk.
4. How the VM's disk becomes media storage for the arr stack and Jellyfin.
5. Networking and how the node joins the cluster (the mini03 path).
6. Reusing the `victus_vm` Ansible role for a second host.
7. Risks, and the decisions only the operator can make.

**Non-goals.** Building anything now. Changing the kiosk (`roles/kiosk`) or its display. Moving Jellyfin or the arr
apps off mini01. Backing up the media library. GPU passthrough (the kiosk uses the GPU for the screen). Touching
mini03 or victus.

**Definition of done (for the later build, not for this plan):**

- [ ] WP1 audit report delivered and section 3.1 filled in; every `[UNVERIFIED]` hardware line resolved.
- [ ] The operator has answered decisions D1 to D9 (section 5).
- [ ] The kiosk shows the dashboard throughout, and after a host reboot, with the VM running.
- [ ] `kubectl get node mini04` is `Ready` with its label and taint; `talosctl get volumestatus` shows `data` and
      `media3` mounted.
- [ ] Sonarr and Radarr on mini01 see `/library/disk3` as a root folder; Jellyfin plays a file from it.
- [ ] mini04 host reboot test passed: the VM comes back by itself and the node rejoins.
- [ ] One week of measurements on the host (kiosk free memory, load, temperature) is within the limits of section 4.

## 1. Rules for the executor

The same rules as `docs/plans/mini03-vm.md` section 1, with mini04 in place of victus. In short:

1. PR-only for the repository, read-only for the cluster (memory: no live changes; changes go through PR + Argo
   sync). `talosctl apply-config`, `virsh` verbs that change state, `ansible-playbook` against mini04, `lvcreate`,
   `parted`, `resize2fs` and the like are **operator-run**: the executor writes them, the operator types them.
2. **The kiosk display must never be disturbed by the executor.** No restart of `kiosk.service`, no package
   install, no reboot of mini04, no change to its partitions or LVM.
3. No secrets printed. No host details in the repo or PR text: no IPv4 addresses or ranges, MACs, disk serials,
   `/dev/disk/by-id` names or full tailnet host names. Use `<mini04-ip>`, `<mini04-vm-mac>`, `<disk-device>`. The
   guard `.github/scripts/check-no-host-details.sh` rejects them.
4. Draft PRs, one concern per PR, branched from `origin/main` (local `main` is stale). Run
   `bash .github/scripts/run-all-guards.sh` before every commit.
5. **mini04 is auto-deployed.** `.github/workflows/deploy.yml` applies `ansible/mini04.yml` for real on every push
   to `main` that touches `ansible/mini04.yml`, `ansible/roles/kiosk/**`, `ansible/roles/host_config/**`,
   `ansible/inventory.yml` or `ansible/group_vars/all/**` [verified `.github/workflows/deploy.yml` lines 17-28].
   Any PR touching those paths changes the live kiosk at merge. Say so in the PR body.

## 2. Prerequisites and dependencies

| # | Dependency | Read-only proof | If not ready |
|---|---|---|---|
| P1 | SSH to mini04 works from the Mac | `ssh -o BatchMode=yes -o ConnectTimeout=8 mini04 true` exits 0. On 2026-12-06 it failed with `Permission denied (publickey)`: the passphrase-protected key was not in the agent | Operator runs `ssh-add --apple-use-keychain ~/.ssh/mini04` |
| P2 | WP1 audit done (CPU has VT-x/AMD-V and x86-64-v2, enough RAM, a disk source for the VM) | section 3.1 filled | STOP: no design numbers are final before it |
| P3 | mini03 finish line closed (smoke test, network check, victus reboot test, ISO detach) | `docs/dr/mini03-finish-line.md`; BACKLOG still lists it open on 2026-12-03 | Recommended first: it proves the VM pattern this plan copies |
| P4 | Operator answers D1-D9 | section 5 | STOP at the WP that depends on it |
| P5 | Router DHCP reservation possible for a new MAC | operator confirms | STOP at WP5 |
| P6 | sops/age key and a Tailscale auth key | as for mini03 (`docs/dr/mini03-rebuild.md`, "What the repo does not hold") | STOP at WP6 |

## 3. Facts

### 3.1 mini04 hardware and OS: UNVERIFIED (SSH not available on 2026-12-06)

Every line below is `[UNVERIFIED]`. RAN `ssh -o BatchMode=yes -o ConnectTimeout=8 mini04 true` →
`Permission denied (publickey)`, exit 255. Per the rules, no other key was tried. What is known without SSH:

- mini04 is on the tailnet, OS `linux`, online [verified `tailscale status --json` on the Mac, 2026-12-06].
- It is Debian 13 running `cage` + Chromium as the unprivileged user `kiosk` on tty1 from `kiosk.service`, boots to
  `graphical.target`, has sleep/suspend/hibernate masked, and gets `host_config` (Tailscale, SSH hardening, CI
  deploy key) [verified `ansible/roles/kiosk/tasks/main.yml`, `ansible/roles/kiosk/templates/kiosk.service.j2`,
  `ansible/roles/host_config/tasks/main.yml`]. The role README still says "Untested on real hardware", but the host
  is online, so it was applied at least once [UNVERIFIED which version is live].
- No display manager: `cage` replaces getty on tty1 (`Conflicts=getty@tty1.service`) [verified kiosk.service.j2].
- The design estimate for the kiosk is about 0.5 GB of RAM [verified `docs/homelab-brief.md` line 99; an
  estimate, not a measurement].
- No Ansible role manages libvirt, LVM or extra disks on mini04 today; the repo has only `host_config` and `kiosk`
  for it [verified `ansible/mini04.yml`].
- `ansible/inventory.yml` still has the `TODO(user)` for `ansible_user`; CI passes it as the repo variable
  `MINI04_USER` [verified `ansible/inventory.yml` line 38, `deploy.yml` line 155].

WP1 fills in this table (commands in WP1):

| Fact | Value | Why it matters |
|---|---|---|
| CPU model, cores/threads | [UNVERIFIED] | vCPU count (section 4) |
| `vmx`/`svm` flag count | [UNVERIFIED] | 0 means no KVM: STOP, the plan is dead |
| x86-64-v2 support | [UNVERIFIED] | Talos requires x86-64-v2 [verified docs.siderolabs.com Proxmox guide, "meets Talos's x86-64-v2 requirement"] |
| RAM total, used at idle with the kiosk running | [UNVERIFIED] | VM memory (section 4) |
| Disks: model, size, partition table, LVM or plain, filesystem, free space, free VG extents | [UNVERIFIED] | storage option (section 4.2) |
| Free M.2/SATA slot for a second disk | [UNVERIFIED, physical check] | option S1 |
| SMART health of the disk | [UNVERIFIED; needs `sudo smartctl`] | a single non-redundant disk |
| NIC: wired or Wi-Fi, interface name | [UNVERIFIED] | macvtap needs a wired NIC (D3) |
| libvirt/QEMU installed | [UNVERIFIED; expected no] | packages to install |
| Idle CPU load, Chromium RSS, temperatures | [UNVERIFIED] | host reserve, thermal risk |
| unattended-upgrades and automatic reboots | [UNVERIFIED] | the node leaves the cluster on every host reboot |

### 3.2 Cluster facts (read-only, 2026-12-06)

- Nodes: mini01 (control plane), mini02, mini03, all Talos v1.14.2 / Kubernetes v1.36.4, all `Ready`. mini02 is no
  longer cordoned (`spec.unschedulable` empty) [RAN `kubectl get nodes -o custom-columns=...`].
- `kubectl top nodes`: mini01 827m (20%), 6920Mi (61%); mini02 154m (3%), 1273Mi (17%); mini03 198m (5%), 2872Mi
  (38%). Capacity: 4 CPU each; memory about 11.5, 7.6 and 7.7 GiB [RAN].
- All three nodes report a **Tailscale (CGNAT-range) address as `InternalIP`**; kubelet and flannel run over the
  tailnet [RAN `kubectl get nodes -o jsonpath=...` and classified the first two octets locally; no address printed
  here]. `docs/dr/mini03.md` "How the guest joins" step 6 still says to check for the LAN address: the live cluster
  disagrees, as `docs/plans/mini03-vm.md` D9 already noted.
- mini03 carries label `node-role.homeserver/tier=mobile`, label `node-role.homeserver/pool=media-backup`, taint
  `node-role.homeserver/tier=mobile:NoSchedule` [RAN]. The Velero `node-agent` DaemonSet now tolerates exactly that
  taint (`key node-role.homeserver/tier, operator Equal, value mobile`) [RAN `kubectl -n velero get ds node-agent
  -o jsonpath='{.spec.template.spec.tolerations}'`]. `csi-smb-node`, `kube-flannel`, `kube-proxy`,
  `pod-udp-snat`, `node-exporter` and `smartctl-exporter` all run 3/3 [RAN `kubectl get ds -A`].
- Per-pod memory on mini03 [RAN `kubectl top pods`]: the per-node DaemonSets together about 145 MiB
  (node-agent 82, csi-smb-node 21, kube-proxy 15, node-exporter 10, flannel 9, smartctl-exporter 5, pod-udp-snat 2);
  `staging-share` (Samba) 150 MiB; Grafana 876 MiB; Prometheus 625 MiB; minio-replica 300 MiB; qBittorrent 117 MiB.
  Pods sum to about 2.3 GiB of the node's 2.8 GiB, so Talos itself, kubelet, containerd and the extensions use
  about 0.55 GiB.

### 3.3 Where the media lives today (correcting the brief)

The brief for this plan said the media is on mini02's disks. **It is not.** The library is on mini01:

- Two Toshiba disks on mini01, Talos user volumes `u-media` and `u-media2`, xfs, mounted at `/var/mnt/media` and
  `/var/mnt/media2`; each about 298 GiB (320 GB) [RAN `talosctl -n mini01 get volumestatus u-media -o yaml`, size
  fields only].
- Free space on 2026-12-06: `/var/mnt/media` 49.0 GiB, `/var/mnt/media2` 227.6 GiB, so about 277 of 596 GiB
  free [RAN Prometheus `node_filesystem_avail_bytes` / `node_filesystem_size_bytes` through
  `kubectl -n monitoring exec deploy/prometheus -- wget -qO- ...`].
- The arr apps (Sonarr, Radarr, Prowlarr, Bazarr, Jellyseerr) run on mini01 in namespace `arr` and write the
  library through **static local PVs** `arr-library-disk1` and `arr-library-disk2` (pinned to mini01), mounted at
  `/library/disk1` and `/library/disk2` [verified `talos/manifests/arr/library-local.yaml`,
  `talos/manifests/arr/sonarr.yaml` lines 69-70; RAN `kubectl get pv`].
- Jellyfin (namespace `homeserver`, mini01, Quick Sync) mounts the same two volumes **read-only by hostPath** at
  `/media/disk1` and `/media/disk2` [verified `talos/manifests/jellyfin/deployment.yaml` lines 102-120].
- Downloads come from mini03's `staging` volume, exported by the `staging-share` Samba pod and mounted on mini01 by
  `csi-driver-smb` as the static PV `arr-downloads` [verified `talos/manifests/arr/downloads-smb.yaml`,
  `talos/manifests/arr/staging-share.yaml`; ADR `docs/adr/0002-arr-apps-on-mini01-staging-over-smb.md`].
- "disk2/Movies" in the brief is `/var/mnt/media2/Movies` on mini01 (BACKLOG, Jellyfin note of 2026-12-02).
- mini02's ZFS pool (`tank`) serves the NAS shares, Immich and the Velero target, not the media library
  [verified `docs/BACKLOG.md`].
- **The media library has no backup** today [verified `docs/BACKLOG.md`, arr row; the Jellyfin header says the
  hostPaths are not backed up].

### 3.4 How mini03 joined (the pattern to copy)

[verified `docs/dr/mini03.md`, `docs/dr/mini03-rebuild.md`, `talos/nodes/mini03.*`,
`talos/patches/volumes-mini03.yaml`, `talos/schematics/mini03.yaml`, `ansible/roles/victus_vm`]

- Host: `ansible/roles/victus_vm`, off by default (`victus_vm_enabled: false`); a separate destructive switch
  (`victus_vm_disk_provision`) builds a GPT + one LVM volume group on a **whole, blank** second disk found by serial,
  then three raw virtio disks (`os`, `backups`, `staging`). UEFI (OVMF, Secure Boot off), q35, `host-passthrough`
  CPU, macvtap on the wired NIC, `machine.slice` `CPUWeight=25`, sleep inhibitor, autostart, VNC on the host's
  loopback. Local values (MAC, ISO path, switches) live in an untracked `~/victus-vm.local.yml`.
- Guest: schematic with `siderolabs/qemu-guest-agent` and `siderolabs/tailscale`; `talos/nodes/mini03.env` picks
  the install disk by size band (`DISK_SIZE_EXPR='< 100GB'`, `DISK_SIZE_MIN_GB=50` so the ISO's loop devices are
  never chosen); `volumes-mini03.yaml` caps EPHEMERAL at 24 GiB and claims the data disks by size band.
- Join: ISO from `talos/fetch-assets.sh`, maintenance mode, `talos/render.sh mini03`, first
  `talosctl apply-config --insecure` to the VM's LAN address; the control-plane endpoint had to be the LAN address
  in the untracked `talos/local/cluster.local.env` (the short name `mini01` did not resolve in maintenance mode);
  Tailscale auth key (single use, one day) in `talos/secrets/tailscale-mini03.sops.yaml`; node added to
  `TALOS_NODES`.
- Sizing rule: allocation = observed peak / 0.6 (BACKLOG, "Right-size the mini03 VM").

### 3.5 External facts

- Talos worker minimum 1 GiB RAM / 1 core / 10 GiB disk; recommended 2 GiB / 2 cores / 100 GiB [verified
  docs.siderolabs.com/talos/v1.12/getting-started/system-requirements, via Context7].
- Talos needs x86-64-v2; the Sidero VM guides say UEFI, q35, CPU type `host`, virtio NIC, raw disks preferred, and
  "Ballooning: Disabled, Talos doesn't support memory hotplug" [verified Sidero Proxmox guide v1.12/v1.15, via
  Context7]. The `victus_vm` domain template defines `<memballoon model='virtio'/>`
  [verified `ansible/roles/victus_vm/templates/domain.xml.j2` line 84]; mini03 runs with it, but a balloon must
  never be used to take memory back from the guest.
- macvtap does not work on Wi-Fi, and the host cannot reach a macvtap guest over the same NIC [stated in
  `docs/dr/mini03.md`; standard macvlan behaviour].
- Debian 13 package names for the host side: `qemu-system-x86`, `libvirt-daemon-system`, `ovmf`, `lvm2`
  [UNVERIFIED for trixie; `apt-cache policy <name>` on mini04 in WP1 confirms].

## 4. Recommended design

```
 mini04 (Debian 13 host, unchanged kiosk)
 +---------------------------------------------------------------+
 | tty1: cage + Chromium (user kiosk) --> Grafana over tailnet    |
 | Tailscale (host) stays                                        |
 | machine.slice CPUWeight=25  (kiosk wins any contention)       |
 | wired NIC ---- macvtap ---------------------------+           |
 | disk source (S1..S4, D2):                         |           |
 |   <node>-os    40 GiB --- vda --+                 |           |
 |   <node>-media rest   --- vdb --+-- libvirt domain <node> (D9) |
 +---------------------------------------------------------------+
   inside the VM: Talos worker (name D9)
     vda: STATE / EPHEMERAL (cap 16 GiB) / data -> /var/mnt/data
     vdb: media3 (xfs) -> /var/mnt/media3
     taint tier=mobile:NoSchedule, label pool=media
     pod library3-share (Samba, like staging-share) exports /var/mnt/media3
                 |  SMB (csi-driver-smb on mini01)
                 v
   mini01: Sonarr/Radarr /library/disk3 (read-write), Jellyfin /media/disk3 (read-only)
```

### 4.1 Sizing

Principle: the kiosk is the host's job and must never swap or stutter. Memory is a hard split (no ballooning,
section 3.5); CPU is soft, because `machine.slice` at weight 25 against the session's 100 makes the VM yield.

- **Host reserve (memory):** max(3 GiB, 25% of RAM). Debian plus `cage`/Chromium showing one Grafana dashboard is
  estimated at 0.5 to 1 GB, but Chromium grows over days of auto-refresh, QEMU adds about 0.2 to 0.3 GiB overhead
  per VM, and the host needs page cache. [UNVERIFIED: replace the estimate with WP1's measured idle use, and
  require reserve >= 2 x measured kiosk use.]
- **VM memory:** RAM minus the host reserve, rounded down to a whole GiB, at least 2 GiB (Talos recommended).
- **vCPU:** host threads minus 1, at least 2. With weight 25 the kiosk still wins when it needs the CPU.
- **Then apply the cluster rule** after one week: what is scheduled there should peak at about 60% of the VM's
  allocatable. A storage-only node (Talos about 0.55 GiB + DaemonSets about 0.15 GiB + Samba about 0.15 GiB, from
  3.2) peaks near 0.9 GiB, so 2 GiB is enough for that; anything above is room for the workloads in D5.

| mini04 RAM / threads | VM | Host keeps |
|---|---|---|
| 4 GiB / any | do not build (VM would be under 2 GiB) | - |
| 8 GiB / 4 | 5 GiB / 3 vCPU | 3 GiB |
| 16 GiB / 4 | 12 GiB / 3 vCPU | 4 GiB |
| 16 GiB / 8 | 12 GiB / 6 vCPU | 4 GiB |
| 32 GiB / 8+ | 24 GiB / threads - 1 | 8 GiB |

Recommendation: **take the row that matches WP1, but start the VM at 2 GiB above what D5's workloads need
(minimum 4 GiB) and grow it later**; a memory change needs a VM stop/start, so starting small costs one restart
and avoids squeezing the kiosk on day one.

### 4.2 How the VM gets its disk

| Option | What it takes | Risk to the kiosk | Downtime | Verdict |
|---|---|---|---|---|
| **S1. A second physical disk, whole, as an LVM VG** (exactly the victus pattern) | a free M.2/SATA slot and a spare disk (the owner is moving disks between machines) | none: the kiosk's own disk is not touched | a power-off to fit it | **Best if a slot exists** |
| **S2. Free extents in the kiosk's existing LVM VG** | Debian was installed with LVM and left space unallocated (the guided installer usually gives it all to root) | low: `lvcreate` only adds volumes | none | **Best if the space is already free** |
| **S3. A preallocated raw image file on the host filesystem** (`fallocate`, not a growing qcow2) | free space on the root filesystem | low, as long as the host keeps at least 20 GiB / 20% free; a growing qcow2 could fill the host's root and break the kiosk, so no qcow2 | none | **Default when S1 and S2 are not possible** |
| S4. Shrink the kiosk's root and make a partition or LV | ext4 cannot shrink while mounted: boot a live USB, `e2fsck`, `resize2fs`, then `lvreduce` (LVM) or `parted resizepart` (plain partition), then create the new volume | **medium to high**: a wrong size order (LV shrunk below the filesystem) destroys the kiosk OS; needs a keyboard and screen at the box; a full image backup first | 30-60 min offline | Last resort, operator by hand only |

Recommendation: **S1 if there is a free slot, otherwise S2, otherwise S3. Avoid S4.** Under S3, the only cost
against a block device is a host filesystem layer under the guest's xfs; for media (large sequential files read
over a 1 Gb LAN) it does not matter. Under all options, hand the VM two raw virtio disks: a small OS disk (40 GiB:
EPHEMERAL capped at 16 GiB, `data` the rest; Talos minimum is 10 GiB) and the media disk.

### 4.3 How the space becomes media storage

| Option | How | Verdict |
|---|---|---|
| **M1. SMB export from mini04 to mini01** | Talos user volume `media3` on the VM; a Samba pod `library3-share` pinned to mini04 (copy of `staging-share`: same image pin, account uid 1000, ClusterIP only); on mini01 a static `csi-driver-smb` PV mounted read-write by Sonarr/Radarr at `/library/disk3` and read-only by Jellyfin at `/media/disk3` | **Recommended.** Uses only patterns already live (staging-share + `arr-downloads`); the arr apps and Jellyfin stay on mini01 next to the Quick Sync GPU and the other two disks |
| M2. Local PV on mini04, apps move to mini04 | Run Jellyfin or the arr apps on mini04 | No: Jellyfin needs mini01's iGPU (`intel-gpu-plugin` runs on 1 node), and the arr apps were put on mini01 on purpose (ADR 0002) |
| M3. Add it to an existing pool | mini02's ZFS pool or mini01's xfs volumes | Not possible across machines without iSCSI/NBD; a pool that depends on a kiosk's uptime is worse than a separate disk |
| M4. mergerfs/union of disk1..3 | One logical library | Not used anywhere in the repo; adds a FUSE layer and hides which disk a file is on. No |

Consequences of M1, to accept:

- Imports to disk3 are one SMB copy from mini03 (staging) to mini01 and a second SMB copy to mini04; Jellyfin
  streams disk3 titles over SMB. A 1 Gb LAN carries several 4K streams; Wi-Fi would not (D3).
- When mini04 (host or VM) is down, disk3 titles fail to play and Sonarr/Radarr report the root folder missing;
  disk1/disk2 are unaffected. Use disk3 for whole series/movies, never split one show across disks.
- Jellyfin today uses hostPath only; adding an SMB PVC to `homeserver` follows the Immich pattern
  (`immich-library-smb`, live) [RAN `kubectl get pv`].

### 4.4 Networking and join

- **Wired NIC: macvtap (`direct`)**, as mini03. Nothing on the host changes, so nothing can cut the kiosk's own
  network or Tailscale. Cost: the host cannot reach the VM over that NIC. For a kiosk that matters in one case: if
  the `ts-grafana` Tailscale proxy pod (today on mini03) were ever scheduled on mini04, the kiosk's Chromium would
  reach Grafana through a relayed path. Keep that proxy off mini04.
- **Wi-Fi only: NAT is the fallback**, and it is plausible here because every node's `InternalIP` is its Tailscale
  address (3.2): the VM joins over the tailnet. The first `talosctl apply-config --insecure` must reach the guest's
  NATed port 50000, through an SSH tunnel to mini04 [UNVERIFIED: unproven for a cluster node, the role calls NAT
  "unproven"; prove it with a throwaway VM first].
- **Join:** the mini03 sequence in 3.4 unchanged: a `mini04-vm` schematic (same two extensions), `talos/nodes/<name>.env`
  and `.yaml`, `talos/patches/volumes-<name>.yaml`, a sops Tailscale key, `TALOS_NODES`. Endpoint: the LAN address
  in `talos/local/cluster.local.env`, as for mini03.
- **Scheduling:** reuse the taint `node-role.homeserver/tier=mobile:NoSchedule` so the Velero node-agent and every
  existing toleration work unchanged, and add label `node-role.homeserver/pool=media`. Pods choose the node by
  `kubernetes.io/hostname`, as on mini03.

### 4.5 Reusing the Ansible role

What in `victus_vm` is host-specific [verified `ansible/roles/victus_vm/tasks/*.yml`, `defaults/main.yml`]: every
variable is prefixed `victus_vm_`; the disk logic (`disk.yml`, 243 lines) only knows "whole blank disk found by
serial → GPT → one VG → LVs"; the package list is Arch's; the unit and drop-in names say `victus`. The rest (KVM
check, NIC checks, libvirtd, `machine.slice` weight, domain template, autostart, inhibitor, VNC) is generic.

| Approach | Cost | Verdict |
|---|---|---|
| **R1. Generalize into `talos_vm`** (rename `victus_vm_*` to `talos_vm_*`, host values in `inventory.yml` host vars; add `talos_vm_disk_mode: whole_disk \| existing_vg \| image_file`; package list by `ansible_os_family`) | one refactor PR; the operator renames the keys in `~/victus-vm.local.yml`; acceptance: `ansible-playbook victus.yml --check --diff` shows **no change** on victus (unit and drop-in file names kept via defaults) | **Recommended**: two hosts with the same need is the point at which one role pays off |
| R2. Copy to `mini04_vm` | about 500 lines duplicated; two roles drift | Only if the operator does not want victus touched at all |
| R3. Call `victus_vm` for mini04 with overrides | `victus_vm_*` names on mini04, and the disk code still cannot do S2/S3 | No |

Put the VM in its own playbook, `ansible/mini04-vm.yml`, run by hand (or `workflow_dispatch`), **not** in
`ansible/mini04.yml`: a merge then never builds or changes the VM, and the auto-apply path filter and its guard
(`check-deploy-paths.sh`) stay as they are. The `existing_vg` mode must only ever `lvcreate` in a VG that has the
free extents, never touch PVs, partitions or existing LVs; `image_file` only `fallocate`s a file and refuses if the
host would keep less than the configured free space.

## 5. Decisions for the operator

| Id | Question | Options | Recommended default |
|---|---|---|---|
| D1 | Do it at all, after WP1? | Build / drop | Build only if WP1 shows >= 8 GiB RAM, VT-x/AMD-V and x86-64-v2 |
| D2 | Disk source | S1 second disk / S2 free VG extents / S3 raw image file / S4 shrink | S1, else S2, else S3; not S4 |
| D3 | Network | macvtap (wired) / NAT (Wi-Fi only) / bridge | macvtap; if Wi-Fi only, decide whether a cable is possible before trying NAT |
| D4 | VM size | section 4.1 table | the matching row, started smaller (4.1) |
| D5 | What runs there besides `library3-share` | (a) storage only; (b) the monitoring stack moved from mini03, which lets mini03 shrink (BACKLOG "Right-size the mini03 VM": about 2 GiB target without monitoring); (c) future stateless apps | (a) first, then (b) after a week if the kiosk stays healthy. Note: with (b) the kiosk and the monitoring it displays fail together on a mini04 reboot, but alerting no longer depends on the gaming desktop |
| D6 | Media on mini04 is re-downloadable only | yes / no | **Yes.** No Velero for it (would not fit: `tank/backups` has 71.5 GiB free, the replica volume 69 GiB) and the rest of the library has no backup either. Use dedicated root folders so Sonarr/Radarr can re-fetch after a disk loss. Never put home videos or anything not re-downloadable there |
| D7 | Role approach | R1 / R2 | R1 |
| D8 | Host reboots | Leave Debian's default / disable automatic reboots and reboot by hand | Confirm whether unattended-upgrades reboots the box (WP1); prefer manual, announced reboots |
| D9 | Node name | `mini04` (same name as the host; on victus the host and the node have different names) / a new name such as `mini05` | Ask: `mini04` is both the Ansible host and the MagicDNS name of the kiosk, and the VM's Tailscale hostname must differ from the host's (both stay on the tailnet). A distinct name (for example `mini05`) avoids two tailnet devices fighting over one name |

## 6. Credentials

Same set as mini03 (`docs/plans/mini03-vm.md` section 6): Talos secrets bundle and age key (exist), a new
single-use one-day Tailscale key in `talos/secrets/tailscale-<node>.sops.yaml`, the VM's MAC in the vault
(`vault_<role>_mac`, never committed), the mini04 sudo password (already `vault_become_password_mini04`), and a new
SealedSecret `library3-share-credentials` (uid 1000 account), sealed against the live controller certificate
(`docs/dr/mini03-rebuild.md`, "Sealing secrets").

## 7. Build outline (work packages)

Each WP is a STOP point. Operator-run steps are marked.

- **WP0. Prerequisites.** Close the mini03 finish line (P3). Operator loads the SSH key (P1).
- **WP1. Read-only audit of mini04 (executor, read-only).**

  ```
  lscpu | grep -E 'Model name|^CPU\(s\)|Thread|Core|Socket'
  grep -c -E 'vmx|svm' /proc/cpuinfo
  /lib64/ld-linux-x86-64.so.2 --help | grep -E 'x86-64-v[234]'
  free -h; uptime; nproc
  lsblk -o NAME,SIZE,TYPE,FSTYPE,MOUNTPOINTS,MODEL,ROTA     # do not paste SERIAL into the repo
  df -hT -x tmpfs -x devtmpfs
  sudo -n vgs 2>&1; sudo -n lvs 2>&1                       # only if sudo -n works
  sudo -n smartctl -H <disk-device> 2>&1
  cat /etc/os-release | head -3
  systemctl is-active kiosk.service; systemctl get-default
  ps -o rss=,comm= -u kiosk | sort -n | tail
  systemd-analyze blame | head; systemctl list-units --type=service --state=running --no-pager
  ls /sys/class/net; for n in /sys/class/net/*; do [ -d $n/wireless ] && echo "$n wireless"; done
  ip -br link
  tailscale status --self --peers=false | head -2           # do not paste the tailnet name
  ls -l /dev/kvm; dpkg -l | grep -E 'libvirt|qemu' | head
  systemctl is-enabled unattended-upgrades 2>&1; grep -r Automatic-Reboot /etc/apt/apt.conf.d/ 2>/dev/null
  cat /sys/class/thermal/thermal_zone*/temp 2>/dev/null
  ```

  Report the values (no IPs, MACs, serials). Fill section 3.1. STOP for D1-D4.
- **WP2. Role PR (executor, draft).** R1 refactor with victus `--check --diff` showing no change, plus
  `ansible/mini04-vm.yml` with the role **off** (`talos_vm_enabled: false`). Separate PR from anything that touches
  the auto-applied mini04 paths, and say in the body whether the merge triggers a mini04 apply.
- **WP3. Disk source (OPERATOR).** S1: fit the disk, check it is blank by serial. S2: confirm `vgs` free extents.
  S3: nothing yet (the role creates the file). S4: only with a full image backup and a live USB, by hand.
- **WP4. Host build (OPERATOR).** `ansible-playbook mini04-vm.yml --check --diff`, then once with the provision
  switch on. Verify: the kiosk never blinked; `virsh dominfo` shows the domain defined and shut off.
- **WP5. MAC, router reservation, ISO (OPERATOR).** As mini03 WP5.
- **WP6. Talos files PR (executor, draft).** Schematic, node env/yaml (taint `tier=mobile`, label `pool=media`),
  volumes patch (EPHEMERAL cap 16 GiB, `data`, `media3` claiming `!system_disk`), `versions.env` pins. CI
  `render.sh <node> --ci` and `talosctl validate --mode metal` pass. Operator mints the Tailscale key.
- **WP7. Boot and join (OPERATOR).** As `docs/dr/mini03-rebuild.md` steps 5-10. Verify node `Ready`, label, taint,
  `data` and `media3` mounted, and the kiosk still on screen.
- **WP8. Smoke and network checks.** Adapt `talos/dr/mini03-smoke.sh` and `mini03-network-check.sh` to take the
  node name; run them (operator).
- **WP9. library3-share PR (executor, draft).** Samba Deployment on the node (copy of `staging-share`), static local
  PV for `/var/mnt/media3`, static SMB PV/PVC in `arr` (Sonarr, Radarr at `/library/disk3`) and in `homeserver`
  (Jellyfin read-only at `/media/disk3`), the SealedSecret. Add the root folder in Sonarr/Radarr and the library
  path in Jellyfin by hand (operator).
- **WP10. Reboot test (OPERATOR).** Reboot mini04: the kiosk returns on tty1, the VM autostarts, the node rejoins,
  disk3 titles play again. Then a graceful VM stop/start.
- **WP11. One-week watch.** Host: `free -h`, load, temperature, Chromium RSS; cluster: `kubectl top node`. Apply the
  60% rule; adjust D4.

**Rollback (operator):** delete the `library3-share` app objects (files on disk stay), drain and delete the node,
`virsh shutdown` / `undefine`, then remove the LV or image file. The kiosk is untouched throughout. Under S4 there
is no cheap rollback for the shrink itself; that is why it is last.

## 8. Risks

| Risk | Effect | Mitigation |
|---|---|---|
| Kiosk starves (RAM) | Chromium OOM, blank screen | Hard host reserve (4.1); no balloon use; measure a week (WP11) |
| Kiosk stutters (CPU) | dashboard redraws late | `machine.slice` CPUWeight 25; vCPU = threads - 1 |
| VM disk I/O slows the host | slow kiosk boot/redraw | separate disk (S1) best; under S2/S3 the OS shares the disk, media writes are bursty (imports) |
| Host reboot (updates, power cut) | node `NotReady`; disk3 titles unplayable, root folder missing in Sonarr/Radarr; SMB mounts on mini01 may hang until the share returns | autostart; manual, announced reboots (D8); keep whole series on one disk; [UNVERIFIED] how `csi-driver-smb` mounts behave while the server is gone, test in WP10 |
| Single disk, no redundancy | disk loss = disk3 media lost | D6: re-downloadable only; Sonarr/Radarr re-fetch; watch SMART **on the host** (the guest's `smartctl-exporter` sees only a virtio disk) |
| Under S2/S3 one disk holds both kiosk OS and media | a failing disk takes the kiosk down too | prefer S1 |
| Power/thermal | a small box under sustained load throttles or runs hot; the display is on 24/7 already | read temperatures in WP1 and WP11; the VM's load is mostly idle Samba |
| Name clash | `mini04` is the host's MagicDNS name | D9 |
| Auto-deploy | a merge touching mini04's auto-applied paths changes the live kiosk | VM in its own manual playbook (4.5); PR body states it |
| Velero | `node-agent` runs on the node (taint reused) but nothing opts the media in | intended (D6) |

## 9. Open questions for the owner

1. Load the mini04 SSH key (`ssh-add --apple-use-keychain ~/.ssh/mini04`) so WP1 can run: every hardware number here
   waits for it.
2. Does mini04 have a free M.2/SATA slot, and is one of the reshuffled disks spare for it (S1)?
3. Is mini04 wired or Wi-Fi only? If Wi-Fi, can it get a cable?
4. What should run on the VM besides the media share (D5): storage only, or move monitoring there from mini03?
5. Confirm media on mini04 is re-downloadable only, with no backup (D6).
6. Node name: `mini04` (clashes with the host on the tailnet) or a new name such as `mini05` (D9)?
7. Generalize `victus_vm` into `talos_vm` (one refactor PR, touches victus's local vars file) or keep victus's role
   frozen and copy it (D7)?
8. Does mini04 reboot itself for updates today, and should it (D8)?
9. Is the mini03 finish line (smoke, network, reboot test, ISO detach) to be closed first (P3)?

## 10. Not verified

Everything about mini04's hardware, disks, network, load and installed packages (SSH key not in the agent on
2026-12-06). The NAT join path. How SMB mounts on mini01 behave while the share's node is down. Debian 13 package
names. Whether the live kiosk matches the role in the repo.
