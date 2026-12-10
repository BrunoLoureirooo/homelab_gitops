# 0004: A rented VPS is the public front door; it relays at layer 4 and never terminates TLS

## Status

Proposed, 2026-12-10. Amends [0003](0003-kiosk-edge-doorway.md) (draft PR #47): the kiosk stays the
doorway that terminates TLS, but the internet reaches it through a VPS over the tailnet instead of through
router port forwards. Supersedes the closed draft PR #55 ("VPS doorway fallback"). Plan and runbook:
[`docs/plans/vps-relay.md`](../plans/vps-relay.md).

## Context

- The home line is behind CGNAT: the ONT's WAN address is in 100.64.0.0/10 and the public IPv4 is shared
  and dynamic. The ISP will not assign a public IPv4. ADR 0003's router forward cannot work.
- IPv6 is no way out: the router blocks inbound IPv6, and IPv6-only would exclude IPv4-only friends.
- Goals: Jellyfin for a few friends (phase 1), game servers for friends later (Terraria tcp 7777 first,
  other games may need UDP), more services later. Friends are mostly in Portugal and Spain, so latency
  matters for games.
- The kiosk host already has the HTTPS proxy, certificates (lego, dns-01), rate limits and fail2ban
  (PRs #51 to #53). Tailscale already connects the kiosk to the cluster.

## Decision

- A small rented VPS (default: IONOS VPS S+ in Spain; any Debian VPS works) joins the tailnet as
  `tag:vps` and is the only public address.
- It is a stateless layer-4 pipe (`ansible/roles/vps_relay`): nginx `stream` with `ssl_preread` passes
  443 through by SNI allow-list to the kiosk's 443 over the tailnet, prepending a PROXY protocol header;
  declared game ports (TCP or UDP) go to the game's Tailscale operator Service. No certificate, private
  key, password or user data lives on the VPS.
- The kiosk keeps TLS, certificates and bans; it trusts PROXY protocol from the VPS's tailnet address only
  and has no public port at all (`edge_ingress: vps`).
- The tailnet policy lets `tag:vps` reach only the kiosk on tcp 443 and the declared game ports; only the
  owner reaches the VPS (SSH, Gatus UI).
- DNS: DuckDNS (owner decision 2026-12-10), the name points at the VPS's static IPv4; dns-01 stays on the
  kiosk; the DNS provider stays pluggable (Cloudflare DNS-only later is a config change).
- Gatus on the VPS probes the public names and game ports from outside the house and alerts to Discord;
  a healthchecks.io heartbeat notices a dead VPS.

## Alternatives considered

- **Router port forwards (ADR 0003):** impossible behind CGNAT.
- **TLS terminated on the VPS (closed #55, the `edge_proxy` role on the VPS):** puts the private key, the
  decrypted traffic and the login rate limits on a rented machine, and makes the VPS stateful (certs, DNS
  token). Rejected: a passthrough VPS is cheaper to lose and to rebuild.
- **HAProxy instead of nginx stream:** equally good at TCP passthrough with `send-proxy`, but HAProxy's
  UDP listeners only exist for log forwarding, so game UDP would need a second tool. nginx also matches
  the kiosk.
- **Cloudflare Tunnel or proxied ("orange cloud") DNS:** Cloudflare terminates TLS, and its terms restrict
  serving video through the CDN `[UNVERIFIED, owner's reading]`; no generic UDP. Rejected.
- **Tailscale Funnel:** only ports 443, 8443 and 10000, TLS only, only `*.ts.net` names, and
  "non-configurable bandwidth limits" `[READ tailscale.com/docs/features/tailscale-funnel]`. No game ports,
  no own domain, capped streaming. Rejected.
- **Oracle Cloud Free (Madrid):** free, but idle reclaim and account termination risk for a front door.
- **Hetzner:** pricier for this size, datacenters in Germany and Finland (more latency to Iberia), the
  cheapest plans were unavailable (owner's survey, 2026-12).
- **IPv6 only:** inbound blocked by the router and excludes IPv4-only friends.

## Consequences

- One more machine to patch (unattended upgrades with a 05:00 reboot) and about 5 EUR a month plus setup.
- Every stream crosses the home upload once (home to VPS) and the VPS link once; home upload stays the
  ceiling. Games gain one extra leg (friend to VPS to home and back).
- The kiosk is no longer reachable from the internet at the IP level; it still parses TLS and HTTP from
  strangers, through the relay. ADR 0003's threat model otherwise holds.
- A compromised VPS cannot read existing sessions, but it holds the address the name points at, so it
  could obtain its own certificate (http-01) and intercept new sessions. Mitigations: Certificate
  Transparency monitoring now; a CAA record limiting issuance to dns-01 and the kiosk's ACME account once
  on a domain whose DNS supports CAA (DuckDNS does not `[UNVERIFIED]`).
- Abuse and copyright complaints for the public address go to the VPS customer (the owner): Jellyfin stays
  login-only, without public sign-up or share links.
- Rebuilding elsewhere is: new VPS, bootstrap, run `ansible/edge-vps.yml`, update the vault's
  `vault_edge_vps_tailnet_ip`, re-run the kiosk, change one DNS record.
