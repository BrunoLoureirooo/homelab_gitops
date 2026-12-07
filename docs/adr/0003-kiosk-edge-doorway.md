# 0003: The kiosk host becomes the internet-facing edge doorway

## Status

Accepted, 2026-12-07 (owner decision). Takes effect step by step through `docs/plans/kiosk-edge-doorway.md`;
until its runbook opens a port forward, nothing is exposed. Narrows the rule "Access is Tailscale only. No
router port forwards, no public exposure" in `docs/homelab-brief.md` section 1. Replaces the dropped plan of
a Talos worker VM on the kiosk host (draft PR #39 and its stack #42 to #46, closed unmerged).

## Context

A few friends should reach Jellyfin, and later game servers (Terraria first), without joining the tailnet.
The homelab has been tailnet-only by rule. The kiosk host (Debian 13, i3-2350M, 5.6 GiB RAM, wired, on the
tailnet) already runs outside the cluster as the Grafana dashboard display. The earlier plan would have run
a Talos VM, a cluster node, on that same host.

## Decision

- The kiosk host is the single internet-facing doorway: the router forwards tcp 443 and the game ports to
  it; nginx terminates HTTPS (Let's Encrypt) and forwards games at layer 4; it reaches the services over
  the tailnet.
- Scope of the exposure: Jellyfin over HTTPS, and the game ports that the plan enables one by one. Nothing
  else: no Grafana, Immich, Vaultwarden, arr apps, Argo CD, SSH or router admin from the internet.
- The kiosk is tagged `tag:edge`. The tailnet policy lets `tag:edge` reach only Jellyfin tcp:443, Grafana
  tcp:443 (for the display, anonymous Viewer) and the game port(s). Only CI and the owner may reach the
  kiosk, on tcp:22.
- The kiosk is NOT a cluster node and holds no cluster credentials (no kubeconfig, talosconfig, SOPS/age
  key, Argo CD, Velero or MinIO credentials, no Ansible vault password).
- The kiosk sits in its own network segment (a DMZ VLAN, or the outer segment of the double NAT where the
  router cannot do VLANs): DMZ to LAN denied, LAN to DMZ allowed for management.
- Repo changes for the doorway merge disabled (`edge_enabled: false`) because kiosk merges auto-deploy; the
  owner flips the flags during the runbook.

## Threat model (summary; the plan's section 4 has the table)

The attacker is anyone on the internet. Assets in reach: nginx on 443, nginx stream on the game ports, and
through them Jellyfin's login and API and the game server. Mitigations: Debian packages with automatic
security updates, rate limits and fail2ban at the doorway, Jellyfin hardening (latest release, Known
Proxies, no admin remote access, non-admin friend accounts, remote bitrate limits). A fully breached kiosk
reaches only the three tailnet targets above (the policy is enforced by the destination nodes, so root on
the kiosk cannot widen it) and nothing on the home LAN (segment).

## Why the doorway is not a cluster node

A node runs kubelet with credentials that read the Secrets of the pods scheduled on it, sees pod traffic,
and is trusted by the Talos and Kubernetes APIs. A VM on a host is owned by whoever owns the host. An
internet-facing host must therefore carry nothing whose loss costs more than a reinstall: the doorway and a
cluster node (even as a VM) cannot share a machine. That is why the Talos VM plan for this host was dropped.

## Alternatives considered

- A VPS as the doorway, linked over the tailnet with the same grants. Needed if the line is behind CGNAT;
  costs a few euros a month and puts the proxy off-site. Kept as the fallback (the plan's PR-6).
- Tailscale Funnel or a hosted tunnel (for example Cloudflare Tunnel, playit.gg). Less control over TLS,
  limits and logs; video through some tunnels is against their terms. Rejected for Jellyfin; a game relay
  remains an option if the home line cannot accept inbound connections.
- Friends join the tailnet (sharing). Needs the Tailscale app on every device; TV apps cannot. Rejected.
- Expose the cluster's ingress directly. Puts a cluster node on the internet. Rejected.

## Consequences

- The homelab has a public surface for the first time: one host, two kinds of ports. Its updates, logs and
  bans are the owner's to watch.
- Jellyfin sees every doorway client as the kiosk's tailnet address (the Tailscale operator's proxy rewrites
  `X-Forwarded-For`); real client IPs exist only in the kiosk's nginx log.
- The tailnet policy gains `tag:edge` and per-service tags (`tag:edge-jellyfin`, `tag:edge-grafana`,
  `tag:edge-game`) on the operator's proxies.
- Closing everything again is one action: delete the port forwards on the modem/router.
