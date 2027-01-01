# Homelab backlog

The single list of services and their state. Update it in the same PR that changes a service's
state. Last reviewed: 2026-12-03.

Status words: **Done** (running, verified), **Partway** (some of it exists), **Planned** (agreed, not
started), **Running off-cluster**, **To remove**, **Dropped**.

## Services

| Service | Status | Notes |
|---|---|---|
| Immich | Done | Library on mini02 over SMB (`tank/immich`), reachable on the tailnet |
| Vaultwarden | Done | |
| AdGuard Home | Done | Blocking verified |
| Jellyfin | Done | Library on mini01's two Toshiba disks; Quick Sync playback |
| Velero backups (MinIO on mini02) | Done | Nightly and hourly schedules; second copy is below |
| Tailscale access (operator) | Done | |
| Sealed secrets | Done | |
| cp-reserva-bot | Done | Running |
| NAS (Samba on the mini02 ZFS pool) | Partway | Running; ZFS datasets job, SMB on the tailnet are merged; shares are `shared`, `paperless`, `immich`. Hand-off plan: `docs/plans/nas-completion.md` |
| mini03 (VM on victus) | Partway | Talos worker VM on victus, joined 2026-11-05 (labels `tier=mobile`, `pool=media-backup`, taint `NoSchedule`; volumes `data`, `backups`, `staging`). Still to do: smoke test, victus reboot test, detach the install ISO, rebuild runbook. Under arr layout A mini03 only torrents: it hosts the `staging` volume, exported over SMB by the `staging-share` pod (#21). It also still runs the monitoring stack and the Velero replica (see "Right-size the mini03 VM") |
| Second backup copy (on mini03) | Partway | Replica MinIO live; first mirror complete 2026-11-05 (4,698 objects, 51.7 GiB), daily at 13:00 UTC. Pending: restore drill and a failure alert |
| Sonarr and the arr stack | Done | Live since 2026-12-02 (layout A): Sonarr, Radarr, Prowlarr, Bazarr and Jellyseerr on mini01 in namespace `arr`, tailnet ingress for all five (#27, #33), Forms login enforced by env. Library = static local PVs on the two media disks; downloads come from mini03's `staging` over SMB. First request verified end to end (request, download, import, subtitles). Velero `arr-nightly` covers the config volumes (#25). Open: #28 non-root (merge after a few quiet days). Restore runbook: `docs/dr/arr-restore.md`. The media library has no backup |
| Torrent client with gluetun VPN | Done | qBittorrent behind gluetun (ProtonVPN WireGuard, NAT-PMP port forwarding) on mini03, live 2026-12-02 (#29-#31): egress via the VPN only, kill switch tested, disk guard pauses below 20 GiB free. Seeds stop after 7 days and Sonarr/Radarr remove them (#36). Watch: NAT-PMP sometimes times out after a reconnect; a pod restart fixes it (an alert for a missing forwarded port is open work) |
| Lidarr | Planned | Music counterpart of Sonarr/Radarr in namespace `arr` (mini01). qBittorrent already has the `music` category and `/downloads/torrents/music`; Prowlarr and Jellyseerr-style requests would follow the same pattern |
| VPN for the rest of the tailnet | Planned | A second VPN instance, separate from the torrent gluetun and with its own WireGuard key, that the owner's other tailnet traffic exits through (for example a Tailscale exit node whose upstream is the VPN), to protect everyday browsing; DNS stays on AdGuard for an extra layer of ad blocking. Design open |
| Paperless | Planned | Uses the NAS `paperless` share |
| Monitoring | Partway | Prometheus, Alertmanager, Grafana, kube-state-metrics, node-exporter drafted in the `monitoring` app (plan `docs/plans/monitoring.md`); not synced yet (PR #128 open; alerts go to Discord, decisions D1/D4 made; the webhook secret still has to be sealed). Pending: probes, display |
| Authentik | In progress | **Top priority (owner, 2026-12-03).** Single sign-on. SSO only (owner, 2026-12-28): Jellyfin, Immich, Actual Budget, Vaultwarden, and Paperless from its first deploy. All other apps, Jellyseerr included, keep their own admin login, tailnet only. Plan: `docs/plans/authentik.md` |
| Uptime Kuma | Dropped | Redundant with Prometheus/Alertmanager + healthchecks.io watchdog |
| Actual Budget | Partway | Drafted: manifests and manual-sync Argo app `actual-budget` (mini01, tailnet only, 2Gi `topolvm-fast`, covered by the nightly `homeserver` Velero backup). Also drafted: Coverflex meal-card importer (`actual-mealcards`), shipped at 0 replicas until the Actual account, token and sealed Secret exist (plan section 7a). Not synced yet. Plan: `docs/plans/actual-budget.md` |
| Homepage | Planned | Dashboard |
| Terraria server | Planned | Game server; node to be decided |
| Local LLM | Running off-cluster | On Bruno's work hardware, outside business hours; not part of this cluster |
| spotify-saver | Removed (repo and cluster); leftover volume pending | See "Leftover: spotify-saver" below |
| Home Assistant | Dropped | Removed from the plan 2026-10-24 |

## Leftover: spotify-saver

The app is gone from the repo and the cluster. One step remains for Bruno: delete the Released
PersistentVolume bound to `homeserver/spotifysaver-data` (it was empty). Two reminders that need a person:

- Remove the `spotifysaver` device in the Tailscale admin console (Machines).
- Delete the app in the Spotify developer dashboard.

## Other open work (not services)

- mini03 finish line (`docs/plans/mini03-vm.md`, section 0): the smoke-test pod (WP8), the two-way
  network and MTU check (WP10), the victus reboot test (WP11), then detach the install ISO.
- Restore drill from the mini03 replica (restore Vaultwarden into a scratch namespace): the only proof the
  second copy is usable.
- Failure alert for the mirror job and for `tank/backups` usage: the alert rules are written (monitoring app);
  they reach your phone only once the alert channel is chosen (decision D1 in the monitoring plan).
- Rebuild mini03 from the repo alone: the endpoint address lives only in an untracked local file, the VM
  settings in `~/victus-vm.local.yml`, and the first-boot lessons are not written down yet.
- Second copy of the photo library outside the house: decision pending (cloud bucket, external disk, or
  both). The mini03 replica is a second machine, not a second site.
- mini01 CPU upgrade (7th-gen part, BIOS update first); afterwards re-enable HEVC 10-bit hardware decoding.
- Check that Dan Da Dan has metadata in Jellyfin after the rename.
- DHCP reservations on the router and the endpoint-name switch.
- Post-cutover PRs #53 and #54: held on purpose.
- Temporary stopgaps from the mini01 install (see the memory note on temporary cleanup).
- **AdGuard Home blocklists:** the current lists let too much through; add more filter lists (ads, trackers, malware)
  and check the block rate afterwards.
- **VLANs:** network segmentation is still pending (no plan written yet).
- **Three control-plane nodes (deferred):** move from one control plane (mini01) to three (mini01, mini02, mini03) so etcd
  keeps quorum through one node failure. Two control planes would be worse than one: losing either loses quorum.
  - Why deferred: the gain is modest, because most services are pinned to one node (Jellyfin needs mini01's iGPU,
    storage is on mini02, torrents are on mini03). The urgent pain, cluster DNS lost while mini01 is down, is handled
    separately by spreading CoreDNS. Running pods keep running without the control plane.
  - Gates before starting: mini02 has a healthy system disk (today it is the WD drive on watch: SMR, and it also holds
    one member of the ZFS mirror) and the mini02 pool reshape is done; the VLAN migration is finished (do not change
    the network and etcd membership together); a verified etcd snapshot plus restore test, with snapshots stored off
    mini01; and victus (hosts the mini03 VM) is accepted as running 24/7.
  - Risks to plan for: converting a worker to a control plane in Talos likely needs a reset and reinstall (confirm
    against the Talos docs when planning), and on mini02 that reset must not wipe the ZFS member partition on the
    system disk. etcd peer traffic currently goes over Tailscale, and relayed (DERP) paths can cause etcd timeouts or
    quorum loss. The cluster endpoint is a single node today and needs a multi-node endpoint. etcd latency on HDDs.
- **Right-size the mini03 VM (done, pending apply):** 2026-12-06, 18 days of data: RAM peak 3.02 GiB (p99 2.62), CPU peak
  2.39 cores (p99 0.59). Rule peak = 60% of allocation gives RAM 8192 to 6144 MiB (peak about 53% of the 5.73 GiB the
  guest sees; 5 GiB would be about 64%) and vCPU stays 4 (2.39 / 0.6 = 3.98). Needs the ansible run plus a VM
  stop and start. Original note: target = peak use / 0.6. Baseline 2026-12-03 (26 h, two downloads, nightly
  backups): node peak 2.6 GiB RAM, of which monitoring 1.6 GiB, Velero 0.5 GiB, qBittorrent + staging-share 0.35 GiB;
  CPU peak 1.77 cores (5-min average), mostly WireGuard while downloading at about 16 MiB/s. Re-measure after more
  downloads and some days of seeding. Decide first whether monitoring stays on mini03 (about 4.5 GiB target with it,
  about 2 GiB without; check the Talos minimum).
- **Alert on a missing forwarded port** (gluetun NAT-PMP): once a port is lost, qBittorrent is bound to `lo` and fully
  offline until a new one arrives. gluetun's liveness probe keeps retrying; the alert is for when that does not help.
- **Jellyfin did not pick up the first movie in an empty `disk2/Movies`** until a manual scan (2026-12-02); check
  that the next import on disk2 shows up by itself.
- **qBittorrent categories:** Sonarr and Radarr use the defaults `tv-sonarr` and `radarr`; switch them to `tv` and
  `movies` (the folders the seed config creates) when no download is in flight.
- **Proton exit node (parked 2026-12-10):** design in `docs/plans/proton-exit-node.md` on branch `docs/proton-exit-node`
  (draft PR #63, closed without merging; the branch is kept). Relates to the "VPN for the rest of the tailnet" row.
  - Decided: D1 server country Spain. D4 clients are every device outside the cluster: victus, Mac, iPhone; no minis.
    D5 runs on mini02, an exception to the usual rule that such services go on mini01, so it does not compete for CPU
    with Jellyfin's software HEVC 10-bit transcodes there.
  - Blocker, D2: which DNS answers while a device has the exit node on (Tailscale bypasses AdGuard by default then).
    Options: (1) gluetun forwarder: in tunnel, no AdGuard filtering; (2) AdGuard "Use with exit node": filtering kept,
    but lookups go out to Quad9 from the home IP, not through Proton; (3) Proton NetShield: in tunnel, weaker fixed
    lists; (4) AdGuard upstream set to gluetun DNS: full filtering and in tunnel, but every device's DNS then depends
    on the mini02 pod, so it needs a verified fallback.
  - Still open: D3 moderate NAT; D6 at home, router-level Proton or the exit node everywhere; D7 Tailscale Mullvad
    add-on instead of Proton; whether "the Mac" is the work Mac (employer policy).
  - Before building: narrow the allow-all tailnet grant in the admin console. Risks: mini02's WD disk is on watch
    after bad sectors; the mini02 pool reshape will mean downtime.
