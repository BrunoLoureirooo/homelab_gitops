# 0003: The kiosk host becomes the internet-facing edge doorway

## Status

Accepted, 2026-12-07 (owner decision). Takes effect step by step through `docs/plans/kiosk-edge-doorway.md`;
until the VPS relay passes 443 to the kiosk, nothing is exposed. Amended by ADR 0004
(`docs/adr/0004-vps-relay.md`, proposed 2026-12-10, draft PR #66): the home line is behind CGNAT, so the
internet reaches the kiosk through a rented VPS relay over the tailnet, not through router port forwards.
Narrows the rule "Access is Tailscale only. No router port forwards, no public exposure" in
`docs/homelab-brief.md` section 1. Replaces the dropped plan of a Talos worker VM on the kiosk host (draft
PR #39 and its stack #42 to #46, closed unmerged).

## Context

A few friends should reach Jellyfin without joining the tailnet (phase 1; game servers are a later phase).
The homelab has been tailnet-only by rule. The kiosk host (Debian 13, i3-2350M, 5.6 GiB RAM, wired, on the
tailnet) already runs outside the cluster as the Grafana dashboard display. The earlier plan would have run
a Talos VM, a cluster node, on that same host.

## Decision

- The kiosk host is the single doorway: the VPS relay passes tcp 443 to it over the tailnet (ADR 0004; the
  line is behind CGNAT, so router forwards cannot work); nginx terminates HTTPS (Let's Encrypt); it reaches
  the service over the tailnet.
- Scope of the exposure (phase 1): Jellyfin over HTTPS only. Game servers and layer-4 forwarding are
  deferred to later phases (plan section 12); the VPS relay in front of the kiosk is ADR 0004. Nothing else: no Grafana, Immich, Vaultwarden, arr apps, Argo CD, SSH or router admin from the internet.
- The kiosk is tagged `tag:edge`. The tailnet policy lets `tag:edge` reach only Jellyfin tcp:443, Grafana
  tcp:443 (for the display, anonymous Viewer). Only CI and the owner may reach the
  kiosk, on tcp:22; only the VPS relay (`tag:vps`, ADR 0004) reaches it on tcp:443.
- The kiosk is NOT a cluster node and holds no cluster credentials (no kubeconfig, talosconfig, SOPS/age
  key, Argo CD, Velero or MinIO credentials, no Ansible vault password).
- The kiosk is isolated at layer 2 on the owner's managed TP-Link switch, which all cluster nodes use: its
  port may send only to the router uplink (owner decision 2026-12-07; the Mercusys router cannot do VLANs).
  This is not a routed DMZ: one subnet, no inter-VLAN firewall. The plan's section 6 has the per-family
  switch configuration, the Tailscale path consequence and what the switch does not protect.
- Repo changes for the doorway merge disabled (`edge_enabled: false`) because kiosk merges auto-deploy; the
  owner flips the flags during the runbook.

## Threat model (summary; the plan's section 4 has the table)

The attacker is anyone on the internet. The kiosk is not reachable from the internet at the IP level:
strangers' TLS and HTTP reach it only through the VPS relay (ADR 0004). Assets in reach: nginx on 443 and,
through it, Jellyfin's login and API. Mitigations: Debian packages with automatic
security updates, rate limits and fail2ban at the doorway, Jellyfin hardening (latest release, Known
Proxies, no admin remote access, non-admin friend accounts, remote bitrate limits). A fully breached kiosk
reaches only the two tailnet targets above (the policy is enforced by the destination nodes, so root on
the kiosk cannot widen it) and none of the cluster nodes' switch ports (L2 isolation). It can still reach
the router and what hangs off the router directly (plan section 6.7).

## Why the doorway is not a cluster node

A node runs kubelet with credentials that read the Secrets of the pods scheduled on it, sees pod traffic,
and is trusted by the Talos and Kubernetes APIs. A VM on a host is owned by whoever owns the host. An
internet-facing host must therefore carry nothing whose loss costs more than a reinstall: the doorway and a
cluster node (even as a VM) cannot share a machine. That is why the Talos VM plan for this host was dropped.

## Alternatives considered

- A VPS as the whole doorway (TLS on the VPS, closed PR #55). The line turned out to be behind CGNAT
  (2026-12-10), so a VPS is required after all; ADR 0004 makes it a layer-4 relay and keeps TLS, the
  certificates and the bans on the kiosk.
- Tailscale Funnel or a hosted tunnel (for example Cloudflare Tunnel, playit.gg). Less control over TLS,
  limits and logs; video through some tunnels is against their terms. Rejected for Jellyfin; a relay for games is
  a question for the later game phase.
- Friends join the tailnet (sharing). Needs the Tailscale app on every device; TV apps cannot. Rejected.
- Expose the cluster's ingress directly. Puts a cluster node on the internet. Rejected.

## Consequences

- The homelab has a public surface for the first time: one port (443), relayed from the VPS's address to
  one host. Its updates, logs and
  bans are the owner's to watch.
- Jellyfin sees every doorway client as the kiosk's tailnet address (the Tailscale operator's proxy rewrites
  `X-Forwarded-For`); real client IPs exist only in the kiosk's nginx log.
- The tailnet policy gains `tag:edge` and per-service tags (`tag:edge-jellyfin`, `tag:edge-grafana`) on the operator's proxies.
- With the kiosk cut off from mini01 at L2, the kiosk-to-Jellyfin tailnet path is no longer the LAN: it is
  a hairpin through the public address if the ISP's CGNAT supports it, otherwise a DERP relay (plan section
  6.6).
- The proxy must never put forward-auth in front of Jellyfin's API paths: it breaks the native apps (the
  later SSO phase uses the Jellyfin SSO plugin instead, plan section 12).
- Closing everything again is one action: point the DNS name away from the VPS or stop the relay (ADR 0004).
