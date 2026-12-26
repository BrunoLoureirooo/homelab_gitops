# Plan: the kiosk as the internet-facing edge doorway

**Phase 1 scope (owner decision, 2026-12-07): the reverse proxy works on the kiosk and is validated with
Jellyfin, which already works. Nothing else.** Terraria and all game / layer-4 work are deferred to later
phases (section 12).

**Update 2026-12-10: the home line is behind CGNAT** (3.1, answered). Router port forwards cannot work and
were removed. The internet reaches the kiosk through a rented VPS that relays tcp 443 over the tailnet;
the kiosk still terminates TLS. Decision record [ADR 0004](../adr/0004-vps-relay.md), plan and runbook
[`docs/plans/vps-relay.md`](vps-relay.md) (draft PR #66). DNS is decided: DuckDNS (3.4). The sections
below are amended where this changes them.

Audience: a local language model working for the operator, and the operator himself (sections 9 and 10 are
his). Follow it literally, one PR at a time. Where it says STOP, stop and report to the operator; never
decide for him. Written 2026-12-07. Decision record: [ADR 0003](../adr/0003-kiosk-edge-doorway.md).

Facts are marked `[RAN <command>]` (run read-only on 2026-12-07), `[READ <path or URL>]` (read on that
date) or `[UNVERIFIED]` with how to confirm them. Host details (public IP, LAN addresses, tailnet name,
tailnet IPs) are NEVER written in this repo (`.github/scripts/check-no-host-details.sh`); they appear here as
`<placeholders>` and live in the Ansible vault or in the operator's head.

This plan replaces the dropped "mini04 Talos VM on the kiosk host" plan (draft PR #39 and stack #42 to #46,
all closed unmerged). The kiosk host keeps the name `mini04` (owner decision 2026-12-07): host `mini04`,
playbook `ansible/mini04.yml`.

## 0. Intent, goals, non-goals, anti-goals

**Intent.** A few friends reach Jellyfin from the internet without joining the tailnet. Exposure stays
narrow: one small host that is not a cluster node answers on the internet and forwards to exactly that
service over the tailnet.

**Shape.**

```
friend ──internet──> VPS relay (tcp 443, SNI passthrough) ──tailnet──> kiosk: nginx (443, TLS, Let's Encrypt)
                     ADR 0004, docs/plans/vps-relay.md
                                                  │
                                                  │ tailnet, ACL: tag:edge may reach 2 targets only
                                                  ▼
                      jellyfin (operator Ingress, 443)  grafana (operator Ingress, 443, display only)
```

**Goals.**

1. `https://<jellyfin-public-name>` works from the internet with a valid Let's Encrypt certificate.
2. The kiosk stays the dashboard display (cage + Chromium on Grafana), unchanged.
3. The kiosk holds no cluster credentials, and the tailnet policy lets it reach only Jellyfin 443 and
   Grafana 443 (the display).
4. Abuse is slowed and logged at the doorway: rate limits, fail2ban, access logs with the real client IP.
5. The kiosk is isolated at layer 2 on the managed TP-Link switch (section 6), so a breached doorway cannot
   reach the cluster nodes' ports. The Mercusys cannot do VLANs; section 6.7 lists what this does not cover.
6. Every repo change merges disabled; the operator flips one flag per PR when he is ready.

**Non-goals.** Exposing anything else (Immich, Vaultwarden, Grafana, the arr apps, Argo CD, SSH) to the
internet. SSO or Authentik in front of Jellyfin (separate plan, `docs/plans/authentik.md`). Game servers and layer-4
forwarding (deferred, section 12). GitOps for the tailnet policy file (the policy holds
host aliases with tailnet IPs, which a public repo must not carry; it stays in the admin console). Shipping
kiosk logs to the cluster.

**Anti-goals** (things this plan must never do).

- Make the kiosk a cluster node, give it a kubeconfig, talosconfig, SOPS/age key, Argo CD token, Velero or
  MinIO credentials, or the Ansible vault password.
- Open the router's admin page, SSH or Grafana to the internet; use the router's "DMZ host" feature (that
  forwards every port).
- Give `tag:edge` any grant whose destination is `*`, `tag:k8s`, `autogroup:member` or a cluster node.
- Expose the Jellyfin admin account to the internet.
- Run a hand-built proxy binary that no package manager updates.

## 1. Rules for the executor

- One PR per item of section 8, each from a fresh branch off `origin/main` (except where section 8 says a PR
  stacks). Never merge. Never `kubectl apply`, `kubectl patch` or `talosctl` writes: cluster changes go
  through a PR and a manual Argo CD sync by the operator.
- Merges that touch `ansible/mini04.yml`, `ansible/roles/kiosk/**`, `ansible/roles/host_config/**`,
  `ansible/inventory.yml` or `ansible/group_vars/all/**` AUTO-DEPLOY to the kiosk
  `[READ .github/workflows/deploy.yml:16-29]`. The new role must be added to that path filter (PR-1), and
  every merge before the operator flips `edge_enabled` must be a no-op on the host (`changed=0`).
- Run `bash .github/scripts/run-all-guards.sh`, `yamllint`, `ansible-lint` and the playbook
  `--syntax-check` before pushing.

## 2. Prerequisites and dependencies

- The Tailscale operator in the cluster, with ingress class `tailscale` `[READ talos/apps/tailscale-operator.yaml,
  argocd/values/tailscale-operator.yaml]`.
- The deploy workflow and its `tag:ci` grant to the kiosk on tcp:22 `[READ ansible/README.md:100-125,
  docs/dr/talos-deploy.md:27-35]`.
- The operator's decisions in section 11 (they do not block writing the PRs; they block flipping flags).

## 3. Facts (gathered 2026-12-07)

### 3.1 Public reachability

**Answered 2026-12-10: CGNAT.** The ONT's WAN address is in 100.64.0.0/10; the public IPv4 is shared and
dynamic, and the ISP will not assign a public IPv4. Inbound IPv6 is blocked by the home router and is not
used. So no router forward can reach the kiosk; the way in is the VPS relay (ADR 0004,
`docs/plans/vps-relay.md`). The owner removed the router 443 forwards; DHCP reservations stay. The facts
and conclusions below are the 2026-12-07 investigation, kept for the record; "probably NOT CGNAT" was wrong.

| Fact | Source |
|---|---|
| Tailscale on the Mac sees UDP working, a public IPv4 that is NOT in the CGNAT range 100.64.0.0/10 (value not committed), `MappingVariesByDestIP: false` (endpoint-independent NAT, good for direct tailnet paths), `PortMapping: UPnP` | `[RAN Tailscale netcheck]` |
| NAT-PMP to the router fails with result `NetworkFailure`; the router answers UPnP as a **Mercusys MR80X** (miniupnpd 2.2.2) | `[RAN Tailscale netcheck, curl of the router's UPnP rootDesc.xml]` |
| UPnP `GetExternalIPAddress` on the router returns an EMPTY address | `[RAN curl SOAP GetExternalIPAddress against the router]` |
| traceroute: hop 1 the router, hop 2 `<modem-ip>` (a private address, the ISP modem), hops 3 to 6 private ISP-internal addresses | `[RAN traceroute -n -m 6 1.1.1.1]` |

**Conclusion (high confidence): double NAT.** The Mercusys router sits behind the ISP modem; its WAN address
is private (miniupnpd reports no usable external address and NAT-PMP refuses, which is what it does when its
WAN IP is private `[UNVERIFIED: miniupnpd behaviour from memory]`; hop 2 is the modem).

**Conclusion (low to medium confidence): probably NOT CGNAT.** The public address Tailscale sees is an
ordinary public IPv4, not 100.64.0.0/10. Private hops 3 to 6 do not prove CGNAT: many ISPs number their
internal routers privately. Only the modem's own WAN address decides it.

**The check the operator must do (blocks everything public):** open the modem's admin page at `<modem-ip>`,
read its WAN/Internet IPv4 address, and compare it with `curl -4 https://ifconfig.me` from any home device.

- Equal: no CGNAT. Double NAT only. Fix with a forward on both devices (modem to the Mercusys, Mercusys to
  the kiosk) or bridge mode on the modem (forward on the Mercusys only).
- Different, or in 100.64.0.0/10 or a private range: CGNAT. Ask the ISP for a public (ideally static) IPv4.
- Result (2026-12-10): CGNAT, and the ISP refused. The VPS relay (ADR 0004) is the way in.

### 3.2 Where the tailnet policy lives

- Not in the repo. There is no policy file and no ACL workflow; the repo only describes policy edits as
  operator steps `[RAN git ls-tree -r origin/main | grep -iE 'acl|policy|hujson'; READ
  docs/dr/talos-deploy.md:27-35, ansible/README.md:117-120]`.
- Tags in use: `tag:ci` (ephemeral GitHub runners, grant to the Talos nodes on tcp:50000/6443 and to the
  kiosk and victus on tcp:22), `tag:k8s` and `tag:k8s-operator` (operator and its proxies). The Talos nodes
  are untagged and addressed by `hosts` aliases. Any allow-all grant was narrowed to src
  `autogroup:member`, `tag:k8s`, `tag:k8s-operator` `[READ docs/dr/talos-deploy.md:27-35]`.
- The kiosk today is an untagged, user-owned device (`AdvertiseTags: null`) running Tailscale 1.104.7
  `[RAN ssh mini04 tailscale debug prefs, tailscale version]`.

### 3.3 How Jellyfin and Grafana are on the tailnet

| Service | Object | Tailnet name | Port | Backend | Proxy pod node |
|---|---|---|---|---|---|
| Jellyfin | Ingress `jellyfin`, ns `homeserver`, class `tailscale`, `tls.hosts: [jellyfin]` | `jellyfin.<tailnet>.ts.net` | 443 (HTTPS, ts.net cert) | Service `jellyfin:8096` | mini01 |
| Grafana | Ingress `grafana`, ns `monitoring`, ProxyClass `observability`, `tls.hosts: [grafana]` | `grafana.<tailnet>.ts.net` | 443 | Service `grafana:3000` | mini03 |

`[READ talos/manifests/jellyfin/ingress.yaml, talos/manifests/monitoring/grafana.yaml:83-96; RAN kubectl get
ingress -A, kubectl get pods -n tailscale -o wide]`. Only 443 is served by the proxy; grant only tcp:443.

- The kiosk shows `kiosk_url` = `vault_kiosk_url`, a `https://grafana.<tailnet>.ts.net/?kiosk` URL
  `[READ ansible/inventory.yml:41-44, ansible/roles/kiosk/defaults/main.yml:19-21]`.
- Grafana has anonymous access as `Viewer`, sign-up off, version hidden `[READ
  talos/manifests/monitoring/grafana.yaml:42-51]`. The display needs nothing else.
- **The operator's proxy overwrites `X-Forwarded-For`** with the tailnet source address:
  `r.Out.Header.Set("X-Forwarded-For", c.SrcAddr.Addr().String())` `[READ
  github.com/tailscale/tailscale ipn/ipnlocal/serve.go, func addProxyForwardedHeaders, main on 2026-12-07]`.
  So Jellyfin can at best learn "the request came from the kiosk", never the friend's IP. The friend's IP
  exists only in the kiosk's nginx log. Bans happen on the kiosk, not in Jellyfin.
- The operator mints an auth key with the `tailscale.com/tags` annotation's tags **only when the proxy's state
  Secret does not exist yet** `[READ cmd/k8s-operator/sts.go, the `if orig == nil` block; ingress.go reads
  the annotation]`. Adding the annotation to an existing Ingress does not re-tag the live device; the
  operator tags the live devices in the admin console (section 10, step 4).

### 3.4 Domain

No public domain of the operator's is in the repo `[RAN rg for public domain names over the repo, excluding
ts.net and vendor domains]`. Options (prices approximate, operator to confirm):

| Option | Cost | DDNS | Certificate challenge |
|---|---|---|---|
| A. Own domain at a cheap registrar, DNS hosted at a provider with an API (for example Cloudflare, free) | about 10 EUR/year for `.com`, some TLDs less | `ddclient` updates the A record | DNS-01 via an API token scoped to the zone; port 80 stays closed |
| B. Free DuckDNS subdomain `<name>.duckdns.org` | free | DuckDNS update URL (`ddclient` supports it) | DNS-01 via the DuckDNS token (lego `duckdns` provider); port 80 stays closed |
| C. Any of the above with HTTP-01 | | | needs port 80 forwarded to the kiosk too |

Recommendation: DNS-01 (option A or B), so only 443 is relayed. A is preferable
long-term (own name, not dependent on a free service); B costs nothing and works today.

**Decided 2026-12-10 (owner): B, DuckDNS.** One name per service (`jellyfin.<name>.duckdns.org`), all
pointing at the VPS's static IPv4, set once by hand; no ddclient (`edge_ddns_enabled: false`). dns-01 with
lego's `duckdns` provider, one certificate per hostname and no wildcard, because DuckDNS holds one TXT value
per domain at a time. A later move to an own domain on Cloudflare DNS (DNS-only, never proxied) is an
optional configuration change (`docs/plans/vps-relay.md` section 4).

### 3.5 The kiosk today

| Fact | Source |
|---|---|
| Debian 13.7 (trixie), 4 threads, 5.6 GiB RAM, about 4.7 GiB available, wired `eno1` | `[RAN ssh mini04 cat /etc/debian_version; nproc; free -h; ip -br addr]` |
| Listening: tcp 22 on all addresses; tailscaled's peer API on the tailnet address; udp 41641 (WireGuard) | `[RAN ss -ltnu]` |
| No host firewall active: `nftables`, `ufw`, `firewalld` services inactive; `nft` 1.1.3 installed | `[RAN systemctl is-active; apt-cache policy nftables]` |
| Not installed but available from Debian: nginx 1.26.3, caddy 2.6.2, fail2ban 1.1.0, crowdsec 1.4.6, lego 4.9.1, certbot 4.0.0 (+ cloudflare/rfc2136 plugins), ddclient 3.11.2, unattended-upgrades 2.12 | `[RAN apt-cache policy ...]` |
| `unattended-upgrades` is NOT installed: no automatic security updates today | `[RAN apt-cache policy unattended-upgrades]` |
| apt sources: Debian trixie, trixie-security, trixie-updates, Tailscale stable | `[RAN grep ^deb /etc/apt/sources.list*]` |

Repo side: playbook `ansible/mini04.yml` runs roles `host_config` then `kiosk` on host `mini04` (group
`standalone`); role layout `defaults/ files/ handlers/ tasks/ templates/ README.md` `[READ ansible/mini04.yml,
ansible/roles/kiosk/]`. `host_config` installs Tailscale, sets the timezone, disables SSH password login and
authorizes the CI key. A new role `edge_proxy` follows the same layout and is listed in `mini04.yml` after
`kiosk`.

### 3.6 Jellyfin facts

- Running image `jellyfin/jellyfin:12.4` `[RAN kubectl get deploy -n homeserver jellyfin -o
  jsonpath='{..image}'; READ talos/manifests/jellyfin/deployment.yaml:53]`. 12.4 (26 Oct) is the latest
  release listed `[READ github.com/jellyfin/jellyfin/releases]`.
- Security advisories: the latest batch (22 Sep 2026: GHSA-6828-c7cx-hvqm critical path traversal,
  GHSA-cf3c-8m59-2vhx high SVG SSRF, and five others) and the June batch list "affected < 12.0, patched 12.0"
  for the two checked `[READ github.com/jellyfin/jellyfin/security/advisories and the two advisory pages]`.
  12.4 is past all advisories on the first page; the operator watches the repo's security advisories.
- **Known Proxies**: "the IP address(es) of your reverse proxy must be configured under Known Proxies in
  Jellyfin's Network settings"; without it, "Jellyfin will discard all forwarded-for headers"
  `[READ https://jellyfin.org/docs/general/post-install/networking/reverse-proxy/]`. In code it is
  `NetworkConfiguration.KnownProxies` (`string[]`), entries may be an IP, a CIDR subnet or a host name, and with
  any entry set Jellyfin honours `X-Forwarded-For/-Proto/-Host` with no forward limit `[READ
  jellyfin MediaBrowser.Common/Net/NetworkConfiguration.cs, Jellyfin.Server/Extensions/ApiServiceCollectionExtensions.cs]`.
- It is stored in `/config/config/network.xml` on the `jellyfin-config` PVC, edited through the admin UI
  (Dashboard, Networking). It is not in the repo, and a manifest cannot set it without fighting the UI.
  Today: `<KnownProxies />` and `<LocalNetworkSubnets />` empty, `EnableRemoteAccess` true,
  `RequireHttps` false, `QuickConnectAvailable` true `[RAN kubectl exec deploy/jellyfin -- grep ... network.xml
  system.xml (read-only)]`.
- Consequence today: Jellyfin sees every tailnet client as the operator proxy pod's address (a private pod
  address), so with an empty Local Networks list everyone counts as LAN. Through the doorway, friends would
  count as LAN too, skipping per-user remote restrictions and remote bitrate limits. Hardening (section 7)
  fixes this.
- Per-user remote access: Users, Edit User, "Allow remote connections to this server"; server-wide under
  Networking, Remote Access Settings; Local Networks under Networking `[READ
  https://jellyfin.org/docs/general/post-install/networking/]`.

### 3.7 Caddy or nginx

| | nginx (Debian) | Caddy (Debian 2.6.2) | Caddy + caddy-l4 |
|---|---|---|---|
| HTTPS reverse proxy | yes | yes, automatic HTTPS | yes |
| Certificates | external ACME client (lego or certbot, both packaged) | built in | built in |
| Updates | Debian security team, `unattended-upgrades` | Debian security team, but an old 2.6 | custom `xcaddy` build: no apt updates, we rebuild for every CVE |
| fail2ban support | stock filters (`nginx-botsearch`, `nginx-limit-req`) | log format needs custom filters | same |

**Decision: nginx + lego**, all from Debian. One package source, security updates
through `unattended-upgrades`. Caddy's only win (automatic certificates)
costs one lego systemd timer. lego (not certbot) because it covers DuckDNS and Cloudflare DNS-01 and
HTTP-01 in one packaged binary.

**fail2ban over CrowdSec.** fail2ban 1.1.0 from Debian reads nginx logs and bans with nftables. Debian's
CrowdSec 1.4.6 is old, and a current CrowdSec means a third-party apt repository on the internet-facing host
plus a central API account. Revisit if fail2ban proves too blunt.

## 4. Threat model and blast radius

**Assets reachable from the internet:** nginx on 443 (one virtual host), only through the VPS relay (ADR
0004); the kiosk has no public address. Everything else answers nothing (host firewall, section 5.5).

**Attacker goals and what stops them:**

| Threat | Mitigation |
|---|---|
| Exploit nginx or the TLS stack | Debian security updates via `unattended-upgrades`; nginx workers run as `www-data`; minimal config; default server rejects unknown SNI |
| Brute-force Jellyfin logins | nginx `limit_req` on the login endpoint, fail2ban on 401s, Jellyfin per-user lockout, no admin login from outside |
| Exploit Jellyfin itself (pre-auth or post-auth bug) | latest release, watch advisories; non-admin friend accounts; admin remote access off; Jellyfin runs in the cluster with its existing limits; Velero backup of `/config` |
| Scan for other services | only 443 relayed, by SNI allow-list at the VPS; unknown Host/SNI gets no answer |
| Breach of the kiosk (root) | see blast radius below |
| Exhaust home upload or mini01 CPU (transcodes) | per-user remote bitrate limit, connection limits per IP, friends only |

**Blast radius of a fully breached kiosk (root):**

- Tailnet: only Jellyfin 443, Grafana 443 (read-only anonymous Viewer; the Grafana admin login form is
  reachable, protected by its password). The policy is enforced by the DESTINATION
  nodes, so root on the kiosk cannot widen it. No grant to cluster nodes, Talos API, Kubernetes API, SSH,
  Immich, Vaultwarden, Argo CD, MinIO or the NAS.
- LAN: none of the cluster nodes' switch ports, once the switch isolates the kiosk (section 6). Still
  reachable: the Mercusys (admin page) and whatever hangs off the Mercusys directly (its Wi-Fi, its own LAN
  ports), and possibly the nodes through the router if it forwards same-LAN traffic (6.7, tested in 10.2).
  Without the switch change the whole LAN is reachable at L2/L3: that is why section 6 is part of this plan.
- Credentials found on the kiosk: its own sudo password (sent by Ansible's become; must be unique to this
  host), the DNS/DDNS API token (scope it to one zone or the DuckDNS subdomain), the Let's Encrypt account
  key, the Tailscale node key (tag:edge, which the policy confines). No kubeconfig, talosconfig, SOPS/age key,
  vault password or cloud credentials. The CI deploy key's PUBLIC half only.
- Display: the attacker controls the screen. Annoying, harmless.

**Why the doorway is not a cluster node:** a node runs kubelet with credentials that can read Secrets of the
pods scheduled on it, sees pod traffic, and sits inside the cluster network and the Talos API trust. Any
VM on the doorway host would be owned by whoever owns the host (that is why the mini04 Talos VM plan was
dropped). The doorway must be a host whose total loss costs one config and a re-install.

## 5. Proxy design (PR-1, role `edge_proxy`)

### 5.1 Variables (defaults keep everything off)

```yaml
# ansible/roles/edge_proxy/defaults/main.yml (the contract; PR-1 writes it)
edge_enabled: false                 # master switch: false = the role changes nothing on the host
edge_firewall_enabled: false        # host nftables table `inet edge` (5.5); separate switch, flipped last
edge_domain: ""                     # e.g. <name>.duckdns.org or <your-domain>; assert non-empty when enabled
edge_acme_email: ""                 # Let's Encrypt account e-mail
edge_acme_challenge: dns-01         # dns-01 | http-01 (http-01 also opens port 80)
edge_acme_dns_provider: duckdns     # lego provider name: duckdns | cloudflare
edge_acme_staging: true             # use the LE staging CA until the operator flips it (avoids rate limits)
edge_ddns_enabled: false            # ddclient keeps the A record on the current public IP
edge_tailnet_domain: "{{ vault_edge_tailnet_domain }}"   # <tailnet>.ts.net, vault only (host detail)
edge_mgmt_cidrs: "{{ vault_edge_mgmt_cidrs | default([]) }}"  # LAN ranges allowed to SSH; vault only
edge_http_sites:
  - name: jellyfin
    server_name: "jellyfin.{{ edge_domain }}"
    upstream_host: jellyfin           # MagicDNS short name of the operator Ingress
    upstream_port: 443
    enabled: true
edge_rate:
  login_per_minute: 5                 # POST /Users/AuthenticateByName per client IP
  requests_per_second: 30             # everything else per client IP, burst 200 (the web UI is chatty)
  conn_per_ip: 30
edge_log_retention_days: 14
```

Vault keys (operator adds them with `ansible-vault edit`): `vault_edge_tailnet_domain`,
`vault_edge_dns_token`, `vault_edge_mgmt_cidrs`. The role asserts they are defined only when
`edge_enabled` is true, so merging PR-1 needs no vault change.

### 5.2 Packages and services (only when `edge_enabled`)

`nginx`, `lego`, `fail2ban`, `ddclient` (if `edge_ddns_enabled`),
`unattended-upgrades` (security origin only, automatic reboot off: the screen must not blink at night; the
operator reboots after kernel updates). nginx gets a systemd drop-in `After=tailscaled.service` and
`Wants=tailscaled.service`.

### 5.3 TLS and HTTP

- Certificates: one per site hostname, no wildcard (DuckDNS holds one TXT value at a time, 3.4): lego `run`
  once per hostname, `renew --days 30` from a daily systemd timer, `--renew-hook "systemctl reload nginx"`. Files in `/var/lib/lego` (0700 root). DNS token in `/etc/lego/env` (0600 root), never in a
  command line (no `ps` leak).
- Listener: 443 only (plus 80 if `http-01`, which serves the ACME webroot and redirects everything else).
  TLS 1.2 and 1.3, Mozilla "intermediate" ciphers, HSTS `max-age=31536000`, `server_tokens off`.
- Default server: `listen 443 ssl default_server; ssl_reject_handshake on;`. A client that does not ask for
  a configured name gets no certificate and no page (stops scanners that hit the IP).
- Jellyfin vhost:

```nginx
# Sketch, PR-1 templates it. <tailnet> comes from vault_edge_tailnet_domain.
resolver 100.100.100.100 valid=30s;          # MagicDNS; resolve at request time, not at nginx start
limit_req_zone  $binary_remote_addr zone=edge_login:10m rate=5r/m;
limit_req_zone  $binary_remote_addr zone=edge_all:10m   rate=30r/s;
limit_conn_zone $binary_remote_addr zone=edge_conn:10m;
server {
    listen 443 ssl; http2 on;
    server_name jellyfin.<edge_domain>;
    ssl_certificate     /var/lib/lego/certificates/jellyfin.<edge_domain>.crt;
    ssl_certificate_key /var/lib/lego/certificates/jellyfin.<edge_domain>.key;
    limit_conn edge_conn 30;
    client_max_body_size 20m;
    set $up "jellyfin.<tailnet>.ts.net";
    location = /Users/AuthenticateByName {
        limit_req zone=edge_login burst=5 nodelay;
        proxy_pass https://$up;
        include /etc/nginx/edge/proxy-common.conf;
    }
    location / {
        limit_req zone=edge_all burst=200 nodelay;
        proxy_pass https://$up;
        include /etc/nginx/edge/proxy-common.conf;
    }
}
# proxy-common.conf: proxy_ssl_server_name on; proxy_ssl_name $up; proxy_ssl_verify on;
# proxy_ssl_trusted_certificate /etc/ssl/certs/ca-certificates.crt; proxy_set_header Host $up;
# proxy_http_version 1.1; Upgrade/Connection headers for the /socket websocket; proxy_buffering off;
# proxy_read_timeout 3600s; X-Forwarded-For $remote_addr (overwritten by the operator proxy anyway, 3.3).
```

The `Host` sent upstream is the ts.net name, because the operator's proxy serves that name.

### 5.4 Layer 4

Not in phase 1 (HTTPS only). The nginx `stream` design is kept in section 12.

### 5.5 Host firewall (`edge_firewall_enabled`)

A separate table `inet edge`, loaded by its own unit `edge-firewall.service` from
`/etc/nftables.d/edge.nft`; never `flush ruleset` (Tailscale keeps its own tables). The file starts with
`table inet edge` then `delete table inet edge` so a reload is idempotent.

```nft
table inet edge {
  chain input {
    type filter hook input priority filter; policy drop;
    ct state established,related accept
    ct state invalid drop
    iif lo accept
    meta l4proto { icmp, ipv6-icmp } accept
    iifname "tailscale0" tcp dport 22 accept          # CI (tag:ci) and the operator; the ACL narrows it
    ip saddr @mgmt tcp dport 22 accept               # edge_mgmt_cidrs (vault)
    udp dport 41641 accept                           # tailscaled WireGuard (direct paths)
    tcp dport 443 accept
    tcp dport 80 accept                              # only rendered when edge_acme_challenge == http-01
    udp dport 68 accept                              # DHCP client replies
  }
  set mgmt { type ipv4_addr; flags interval; elements = { <edge_mgmt_cidrs> } }
}
```

Lock-out guard: the role refuses to enable the firewall unless `edge_mgmt_cidrs` is non-empty, and the
operator flips `edge_firewall_enabled` as the LAST step with a console/keyboard at hand (section 10, step 7).

Behind the VPS relay (`edge_ingress: vps`, PR #66) the `tcp dport 443` rule becomes 443 on `tailscale0` from
the relay's tailnet address only, and nginx takes the client address from the relay's PROXY protocol
header (`docs/plans/vps-relay.md` section 2.2).

### 5.6 Logs and bans

- nginx access log in a format with `$remote_addr`, `$host`, `$request`, `$status`,
  `$upstream_response_time`; `/var/log/nginx/edge-*.log`, logrotate daily, `edge_log_retention_days`.
- fail2ban (`/etc/fail2ban/jail.d/edge.local`), `banaction = nftables-multiport`:
  - `edge-jellyfin-auth`: custom filter matching `POST /Users/AuthenticateByName` with status 401 in the
    edge log; `maxretry 5`, `findtime 10m`, `bantime 1h`, `bantime.increment = true`.
  - `nginx-limit-req` (stock filter, nginx error log), `nginx-botsearch` (stock).
  - `sshd` (stock; SSH is LAN/tailnet only, belt and braces).
- Behind the VPS relay every packet comes from the relay, so the web jails ban through fail2ban's
  `nginx-block-map` action (nginx refuses the real client address) instead of nftables; `sshd` keeps
  nftables (`docs/plans/vps-relay.md` section 2.2).
- `journalctl -u nginx`, `fail2ban-client status` are the operator's tools (section 10.9).

## 6. Network segment for the kiosk (L2 isolation on the managed switch)

**Owner decision (2026-12-07): no VLANs on the Mercusys MR80X** (it cannot do user VLANs). The isolation goes
on the owner's **managed TP-Link switch**, which every cluster node is plugged into. The Mercusys stays the
gateway, DHCP and DNS server for one LAN `<lan-cidr>`; it does not understand VLANs and cannot route or
filter between them. So this is **layer-2 isolation inside one subnet, not a routed DMZ**: the kiosk keeps its
LAN address from the Mercusys, and the switch stops its frames from reaching the cluster nodes' ports.

### 6.1 Target and policy

Switch ports (numbers come from the owner's check in 6.2): `<p-uplink>` (to the Mercusys), `<p-kiosk>`, the
cluster ports `<p-mini01>`, `<p-mini02>`, `<p-victus>` (mini03 is a VM on victus), and any other ports.

| From | To | Result |
|---|---|---|
| kiosk port | uplink port (the Mercusys: gateway, DHCP, DNS, internet) | allowed |
| kiosk port | every other switch port (mini01, mini02, victus/mini03, the rest) | **blocked at L2**: the switch never delivers the kiosk's frames there |
| other switch ports | kiosk port | frames arrive (Easy Smart design, 6.4), but the kiosk's answers are blocked, so no conversation forms in either direction |
| internet | kiosk | nothing directly (CGNAT, no router forwards); only tcp 443, relayed by the VPS over the tailnet (10.3) |
| kiosk | tailnet | unchanged: Jellyfin 443 and Grafana 443 only, enforced by the tailnet policy (section 9); the path changes, see 6.6 |

### 6.2 Discovery result and the owner's first step

Read-only look from the Mac on 2026-12-07 `[RAN a one-packet ping sweep of <lan-cidr>, arp -an, OUI lookup in
nmap's nmap-mac-prefixes, curl of the HTTP page title only (no login)]`:

- One LAN device has a **TP-Link OUI** ("TP-Link Systems"). It answers HTTP on tcp 80 and nothing on 443.
- Its page has no `<title>`, but its markup (a `logonInfo` script array and a login form posting to
  `/logon.cgi`) matches the **TP-Link Easy Smart** web UI. `[UNVERIFIED: identified by markup only; the
  model is not shown before login]`. HTTP only means the admin password crosses the LAN in clear text.
- No other TP-Link device answered. The router's OUI is Mercusys, as UPnP already said (3.1).

**Owner's first step (blocks 6.4 and 6.5):** read the model and hardware version on the switch's label (or
the web UI's system information page after login). Write down which port goes to the Mercusys, the kiosk,
mini01, mini02, victus and the Mac (if it is wired). Then use 6.4 for Easy Smart (TL-SG105E, TL-SG108E,
TL-SG116E, TL-SG108PE, TL-SG1016DE, TL-SG1024DE) or 6.5 for Smart/Omada (TL-SG2xxx, TL-SG3xxx). Keep a copy of
the switch configuration before any change (Easy Smart: System, Backup and Restore).

### 6.3 What each TP-Link family can do

**Easy Smart** `[READ static.tp-link.com TL-SG105E 4.0 / TL-SG108E 4.0 / TL-SG116E 1.0 User Guide
1910012413, Part 5 "Configuring VLAN"; tp-link.com/us/support/faq/788 (redirects to
support.omadanetworks.com/us/document/12899)]`:

| Mode | What the guide says | Use here |
|---|---|---|
| MTU VLAN | each VLAN holds the uplink port and one other port, so "devices connected to other ports cannot communicate with each other" | NO: it also cuts mini01, mini02 and victus off from each other at L2 |
| Port-based VLAN | "In port based VLAN mode, each port can only be added to one VLAN" | NO: the uplink would have to be in both groups |
| 802.1Q VLAN + PVID | untagged and tagged members per VLAN; a port's PVID decides the VLAN of the untagged frames it receives; FAQ 788 makes one port an untagged member of VLANs 1, 2 and 3 to isolate two groups that share a router | YES: the asymmetric design of 6.4 |

Also from the guide: "The switch works in one and only one VLAN mode at any time. When a specific VLAN mode
is enabled, the other two VLAN modes will be disabled automatically and the corresponding VLAN configuration
will be lost." Port-based VLAN (all ports in VLAN 1) is the factory default; 802.1Q is off. VLAN 1 cannot be
deleted. The feature list has no ACL and no port isolation. The switch takes its address by DHCP and falls
back to a fixed address from the guide if there is none.

**Smart / Omada L2+** (TL-SG2xxx, TL-SG3xxx) `[READ tp-link.com/us/support/faq/525 (port isolation);
static.tp-link.com TL-SG2008 V1 User Guide and CLI guide; tp-link.com/us/configuration-guides/configuring_acl;
tp-link.com/us/support/faq/2149 (802.1Q, new GUI)]`: 802.1Q VLANs, **port isolation** (a per-port forward
list: the port may send only to the listed ports), and **ACLs** (MAC and IP rules, first match wins, bound to a
port or a VLAN). Menu names vary by firmware; a switch adopted by an Omada controller is configured in the
controller instead `[UNVERIFIED: exact menus on the owner's firmware]`.

### 6.4 Easy Smart: 802.1Q with asymmetric membership (EXAMPLE, only if 6.2 finds an Easy Smart model)

```
EXAMPLE. Port numbers and the VLAN ID are placeholders; <edge-vlan> is any unused ID, e.g. 20.
VLAN > 802.1Q VLAN       802.1Q VLAN Configuration: Enable
  VLAN 1        untagged: ALL ports (including <p-kiosk>)        tagged: none
  VLAN <edge>   untagged: <p-uplink>, <p-kiosk>                  tagged: none    name: edge
VLAN > 802.1Q PVID Setting
  <p-kiosk>     PVID <edge-vlan>
  every other port: PVID 1 (unchanged)
```

How it works:

- The switch puts each untagged frame into the VLAN of the PVID of the port it entered on. Every frame the
  kiosk sends is in VLAN `<edge-vlan>`, whose only other member is the uplink: it reaches the Mercusys and
  nothing else on the switch. An ARP request for mini01 goes only to the Mercusys, which does not send it back
  out of the port it came from (normal bridge behaviour `[UNVERIFIED for the MR80X]`), so the kiosk cannot even
  learn mini01's MAC address.
- Frames from the Mercusys and from the nodes enter on PVID 1 ports and belong to VLAN 1. The kiosk port is an
  untagged member of VLAN 1, so it still receives them. That is why DHCP, ARP replies from the router and all
  return traffic from the internet still reach the kiosk.
- **DHCP and internet**: the kiosk's DHCP request goes up the uplink, the Mercusys answers in VLAN 1, the kiosk
  keeps its address (and its reservation) in the same subnet, gateway and DNS stay the Mercusys. Nothing
  changes on the kiosk.
- Side effect: the switch may learn MAC addresses per VLAN `[UNVERIFIED for Easy Smart]`. Then unicast frames
  from the Mercusys to the kiosk are unknown in VLAN 1 and are flooded to every VLAN 1 port. Isolation still
  holds (the nodes drop frames not addressed to them), but the kiosk's traffic is copied to their ports.

**Lock-out risk and safe order.** Which VLAN the Easy Smart management answers on is not stated in the
guide `[UNVERIFIED]`; treat it as VLAN 1. Manage the switch from a PC whose path stays in VLAN 1 (a PVID 1
port, or the Mac through the Mercusys and the uplink). Never change the PVID of the uplink or of the managing
PC's port, never remove a port from VLAN 1. Steps:

1. Backup: System, Backup and Restore, save the file. Note the switch's current address.
2. Enable 802.1Q. All ports start in VLAN 1 with PVID 1, so nothing changes yet. Check: the web UI still
   loads, `kubectl get nodes` all Ready, the kiosk screen still shows Grafana.
3. Create VLAN `<edge-vlan>` with `<p-uplink>` and `<p-kiosk>` untagged. Check: nothing changes (no PVID uses
   it yet).
4. Set `<p-kiosk>` PVID to `<edge-vlan>`. This one change is the isolation. Then run the checks of 10.2.

Rollback, from the smallest step: set `<p-kiosk>` PVID back to 1; or turn 802.1Q off and Port Based VLAN back
on; or restore the backup; last resort, the switch's reset button. The factory default is all ports in VLAN 1,
which is today's flat LAN, so a reset never cuts the cluster off.

### 6.5 Smart / Omada: port isolation, optionally an ACL (EXAMPLE, only if 6.2 finds a TL-SG2xxx/SG3xxx)

```
EXAMPLE. Port names are placeholders; the menu is "L2 Features > Switching > Port Isolation" on newer
firmware and "Switching > Port > Port Isolation" on older ones [UNVERIFIED for the owner's firmware].
Web UI:  port <p-kiosk>: forward list = <p-uplink> only
         ports <p-mini01>, <p-mini02>, <p-victus>: remove <p-kiosk> from their forward lists
CLI:     interface gigabitEthernet 1/0/<p-kiosk>
           port isolation gi-forward-list 1/0/<p-uplink>
         show port isolation interface gigabitEthernet 1/0/<p-kiosk>
```

TP-Link's FAQ notes the lists are per direction, so a pair talks only if each lists the other. Removing the
kiosk from the cluster ports' lists makes the block symmetric, which is cleaner than the Easy Smart design.

Optional ACL on `<p-kiosk>` (ingress), first match wins, permit by default:

```
EXAMPLE. permit  src <kiosk-lan-ip>  dst <router-ip>/32
         deny    src <kiosk-lan-ip>  dst <lan-cidr>
         permit  any
```

Only an ACL can admit one narrow exception (6.6, option d). Same safe order as 6.4: backup, change only the
kiosk's port, keep the management VLAN (VLAN 1) and the uplink untouched; rollback = clear the kiosk port's
forward list and unbind the ACL.

### 6.6 The key issue: the Tailscale path between the kiosk and Jellyfin

**Today (flat LAN):** `[RAN on the kiosk, read-only: tailscale ping -c 15 jellyfin; tailscale status]` the
first pings went "via DERP(mad)", then "pong from jellyfin ... via `<mini01-lan-ip>`:`<port>` in 1ms", and
status shows `direct <mini01-lan-ip>:<port>`. The Mac sees the same endpoint `[RAN tailscale status, tailscale
ping jellyfin]`. So the kiosk's direct path to Jellyfin today is the **LAN path to mini01's port**: the
operator's proxy pod sends from mini01's node address, with its source port kept by
`talos/manifests/cluster-baseline/pod-udp-snat.yaml`. Grafana's proxy (mini03) is direct over the LAN too.

**After 6.4 or 6.5 that path is gone**: the kiosk cannot exchange frames with mini01's port. What remains, in
Tailscale's order "direct, then peer relay, then DERP" `[READ tailscale.com/docs/reference/connection-types
(validated 1 Jun 2026); tailscale.com/kb/1591/peer-relays (validated 4 Feb 2026);
tailscale.com/docs/reference/derp-servers; tailscale.com/blog/how-nat-traversal-works]`:

| Option | How | Verdict |
|---|---|---|
| a. Hairpin (direct via the public endpoint) | the kiosk sends to the proxy's public endpoint learned by STUN. Behind CGNAT (3.1) the public address is the ISP's shared one, so the ISP's CGNAT must loop the packet back to the modem, the modem to the Mercusys, and the Mercusys must pass it to mini01 `[UNVERIFIED whether the CGNAT does]`. Tailscale's own article: "a great many otherwise well-behaved NAT devices don't support hairpinning" | **unknown, measure** (10.2). If it works: direct, full speed, stays in the house; isolation untouched |
| b. Peer relay | a tailnet device relays; "The UDP port you configure for peer relay traffic must be open and accessible from other devices in the tailnet" | **no help here**: the kiosk reaches nothing on the switch; a relay on a cluster node is reachable only through the same hairpin, a relay on the kiosk cannot answer mini01 |
| c. DERP | Tailscale's relay, nearest region Madrid (RTT 44 ms measured); always works. Docs: DERP has "limited quality of service", is "generally slower than direct connections and may offer lower maximum throughput" | **works, slower**: each stream also crosses the home line twice more (proxy to DERP up, DERP to kiosk down) before the kiosk sends it to the friend, so it roughly doubles upload use per friend |
| d. Re-open kiosk to mini01 at L2 | Easy Smart: add `<p-mini01>` to VLAN `<edge-vlan>` | **rejected**: it opens EVERY port of mini01 to a breached kiosk (Talos API, kubelet, NodePorts, flannel VXLAN UDP) `[UNVERIFIED which of these bind the LAN]`. Only acceptable on a Smart/Omada switch with an ACL that allows kiosk to mini01 UDP on one pinned port, which needs the proxy's WireGuard port pinned (not designed here) |
| e. Kiosk on the modem's LAN | the kiosk plugged into a free LAN port of the ISP modem instead of the switch: the Mercusys's NAT separates it from the home LAN; the proxy's probe to the kiosk opens a NAT session and the kiosk's reply rides it, so a direct path can form without hairpin `[UNVERIFIED]` | not the owner's choice; the fallback if a and c both fail |

**Recommendation: keep the isolation strict (kiosk to the uplink only) and do not open mini01.** Measure at
10.2: if `tailscale ping jellyfin` from the kiosk shows a direct path via the public endpoint, the hairpin
works and nothing else is needed. If it shows DERP, play one friend-profile stream (the 8 Mbps cap of
section 7) through the doorway from mobile data for 10 minutes. Smooth: accept DERP for phase 1 (a few
friends, capped bitrate). Stutters: STOP and report to the owner with the two fallbacks, e (no purchase) or a
Smart/Omada switch with the ACL of d. Reason: a breached kiosk is the event this design exists for, and an
L2 hole to a cluster node is permanent exposure; streaming quality for a few friends is measurable and can be
fixed later without widening the blast radius.

### 6.7 What the switch does NOT protect

- **The Mercusys itself**: the kiosk must reach its gateway, so the router's admin page stays reachable from
  the kiosk. Use a strong unique admin password; remote (WAN) management off.
- **Everything on the Mercusys side**: Wi-Fi clients and anything plugged into the Mercusys's own LAN ports
  are beyond the uplink, so the kiosk reaches them. Keep cluster nodes and anything sensitive on the switch.
- **Routing around the switch**: if the Mercusys forwards a packet back out of the LAN it came from, root on
  the kiosk can add `ip route <mini01-lan-ip>/32 via <router-ip>`; the router then delivers to mini01, and
  mini01's answer reaches the kiosk in VLAN 1 `[UNVERIFIED for the MR80X; tested in 10.2]`. If the test
  connects, the switch stops only casual access, not a root attacker. Only option e or a switch ACL closes that.
- **ARP spoofing toward the router**: the kiosk can still lie to the Mercusys about other addresses and
  attract traffic meant for them.
- **The kiosk's own firewall is not an egress filter (yet).** PR #53's `inet edge` table has an `input`
  chain only (policy drop; SSH from tailnet and `edge_mgmt_cidrs`, 443, 41641/udp, DHCP replies)
  `[READ ansible/roles/edge_proxy/templates/edge.nft.j2 on edge/kiosk-edge-production]`. It limits what
  reaches the kiosk, not what the kiosk sends. An `output` chain (deny `<lan-cidr>` except the router for
  DNS/DHCP/NTP) would stop a compromised nginx worker, not root: root can delete the table (`nft delete table
  inet edge`). Open question 3.

## 7. Jellyfin hardening checklist (operator, in the Jellyfin admin UI; PR-3 checks it)

1. Version: stay on the latest release; watch github.com/jellyfin/jellyfin security advisories (Watch,
   Custom, Security alerts). Today 12.4 (3.6).
2. Networking, **Known Proxies** = `<pod-cidr>` (the cluster pod network; read it with
   `kubectl get nodes -o jsonpath='{.items[*].spec.podCIDR}'` and use the covering range). This trusts the
   operator proxy pod, so Jellyfin takes the client address from its `X-Forwarded-For`, which is the
   tailnet address of the caller (3.3). Restart Jellyfin after saving `[UNVERIFIED: whether a restart is
   needed; the docs do not say]`.
3. Networking, **Local Networks** = `<home-lan-cidr>` plus the owner's own tailnet devices as `/32`
   entries (Mac, phone). NOT the kiosk's tailnet address and NOT `100.64.0.0/10`. Result: doorway traffic
   is remote; the owner's devices stay local.
4. Admin account: "Allow remote connections to this server" OFF. The owner uses a separate non-admin
   account day to day.
5. Friend accounts: non-admin; remote ON; only the libraries they need; no media deletion; no
   administration; remote bitrate limit (Playback, "Internet streaming bitrate limit", start at
   `<remote-bitrate-mbps>` = 8, mind the home upload); consider disallowing video transcoding for friends
   (mini01 cannot hardware-decode HEVC 10-bit, so those transcodes burn CPU).
6. Per-user failed-login lockout set (user policy "login attempts before lockout") `[UNVERIFIED: exact
   label and default; check Users, Edit User]`.
7. Quick Connect: keep Quick Connect enabled (owner decision, needed for SSO users on native apps; see
   section 12). `QuickConnectAvailable` is true today (3.6).
8. Plugins: remove what is unused; each plugin is code reachable from the internet.
9. All accounts have strong unique passwords; delete unused accounts.
10. Keep `EnableRemoteAccess` true (server-wide; false would block the friends).
11. Do not rely on Jellyfin's own IP filter or lockouts by IP: through the doorway every friend has the
    kiosk's tailnet address. IP bans happen on the kiosk (5.6).

## 8. Implementation PRs (phase 1; every one merges disabled or inert)

PR-4 (Terraria) and PR-8 (Terraria stream) are deferred to later phases (section 12): #48 and #54 are closed,
their branches kept. PR-6 (VPS) is no longer deferred: the closed #55 (TLS on the VPS) is superseded by draft
#66 (`edge/vps-relay`, base #53), the VPS relay of ADR 0004. The remaining PRs keep their numbers.

| PR | Branch | Base | Depends on | What | Effect of merging |
|---|---|---|---|---|---|
| PR-1 | `edge/kiosk-edge-proxy-role` | `origin/main` | none | role `edge_proxy` (sections 5.1 to 5.6) with README; listed in `ansible/mini04.yml` after `kiosk`; `ansible/roles/edge_proxy/**` added to `deploy.yml` push paths and to `check-deploy-paths.sh` fixtures; `vault.yml.example` gets the three `vault_edge_*` keys | one kiosk deploy run, must be `changed=0` (everything gated by `edge_enabled: false`) |
| PR-2 | `edge/tailnet-tags` | `origin/main` | none | annotation `tailscale.com/tags: "tag:k8s,tag:edge-jellyfin"` on Ingress `jellyfin`, `"tag:k8s,tag:edge-grafana"` on Ingress `grafana`; header comments point to this plan | none until Argo sync; after sync still none for the live devices (3.3); on a future re-create the operator mints keys with these tags, so the tags must be in `tagOwners` first (section 9) |
| PR-3 | `edge/jellyfin-edge-check` | `origin/main` | none | read-only script `talos/scripts/jellyfin-edge-check.sh`: `kubectl exec` reads `network.xml`/`system.xml`, asserts Known Proxies and Local Networks are non-empty, `EnableRemoteAccess` true, reports Quick Connect; prints only PASS/FAIL per item, never values (host details); doc link to section 7 | none (manual script) |
| PR-5 | `edge/kiosk-edge-enable` | `edge/kiosk-edge-proxy-role` (rebase on main after PR-1 merges) | PR-1 | sets in `ansible/inventory.yml` for the kiosk: `edge_enabled: true`, `edge_domain`, `edge_acme_email`, `edge_acme_dns_provider`, `edge_ddns_enabled`, with `<placeholders>` the operator replaces; `edge_acme_staging` stays true; `edge_firewall_enabled` stays false | a real deploy: installs and starts the proxy. Placeholders fail the role's asserts, so a premature merge fails closed |
| PR-7 | `edge/kiosk-edge-production` | `edge/kiosk-edge-enable` | PR-5 | `edge_acme_staging: false` and `edge_firewall_enabled: true` for the kiosk | a real deploy: production certificate, host firewall on (runbook 10.6, 10.7) |

| PR-6 | `edge/vps-relay` (#66) | `edge/kiosk-edge-production` | PR-7 | role `vps_relay`, playbook `ansible/edge-vps.yml`, `edge_ingress: vps` in `edge_proxy`, ADR 0004, `docs/plans/vps-relay.md` | a real kiosk deploy in vps mode; the VPS is run by hand only |

Merge order: PR-1, PR-2, PR-3 in any order (all inert); then #52, #53 and #66 in one sitting (stacked: #51,
#52, #53, #66), with the real values on #66's branch: #52 and #53 alone stop at the role's assert on their
`<placeholders>` (`docs/plans/vps-relay.md` section 5). The switch isolation needs no PR: it is switch configuration
(section 6); the repo only carries `vault_edge_mgmt_cidrs`.

## 9. Tailnet policy (operator pastes into the admin console; not in the repo)

Merge into the existing policy; keep everything already there.

```hujson
{
  "tagOwners": {
    // existing: "tag:ci", "tag:k8s-operator", "tag:k8s" ...
    "tag:edge":          ["autogroup:admin"],
    "tag:vps":           ["autogroup:admin"],
    "tag:edge-jellyfin": ["tag:k8s-operator"],
    "tag:edge-grafana":  ["tag:k8s-operator"],
  },
  "grants": [
    // existing grants stay. tag:edge must NOT appear in any grant with dst "*".
    // The doorway reaches exactly these two targets:
    {"src": ["tag:edge"], "dst": ["tag:edge-jellyfin"], "ip": ["tcp:443"]},
    {"src": ["tag:edge"], "dst": ["tag:edge-grafana"],  "ip": ["tcp:443"]},
    // Who reaches the doorway: CI deploys and the operator, SSH only.
    {"src": ["tag:ci"],          "dst": ["tag:edge"], "ip": ["tcp:22"]},
    {"src": ["autogroup:admin"], "dst": ["tag:edge"], "ip": ["tcp:22"]},
    // The VPS relay (ADR 0004, docs/plans/vps-relay.md section 3): it reaches only the kiosk's 443
    // (and, once a game is deployed, the declared game ports); only the owner reaches the relay.
    {"src": ["tag:vps"],         "dst": ["tag:edge"], "ip": ["tcp:443"]},
    {"src": ["autogroup:admin"], "dst": ["tag:vps"],  "ip": ["tcp:22", "tcp:8080"]},
  ],
  "tests": [
    {"src": "tag:edge", "accept": ["tag:edge-jellyfin:443", "tag:edge-grafana:443"],
     "deny": ["tag:edge-jellyfin:22", "tag:edge-grafana:3000"]},
    {"src": "tag:vps", "accept": ["tag:edge:443"], "deny": ["tag:edge:22", "tag:edge-jellyfin:443"]},
  ],
}
```

Notes: the CI grant to the kiosk today targets the device by name or `hosts` alias (`mini04`); replace that
destination with `tag:edge` when the kiosk is tagged (step 4 of 10.4). `[UNVERIFIED]` the console accepts
tags as `tests` destinations; if it rejects the `tests` block, drop it and run section 10.9's tests instead.
Tagging a device removes its user ownership and disables key expiry; that is intended.
`tag:vps` must not be in the `src` of any grant whose `dst` is `*`. The remaining allow-all grants for
`tag:k8s` and `tag:k8s-operator` also let those devices reach the relay and the kiosk; narrowing them is
proposed in PR #49 (owner decision).

## 10. Apply and deploy runbook (operator, end to end)

Do the steps in order. Each has a check and a rollback. Nothing here is done by an agent.

**10.0 Preflight.** The CGNAT check of 3.1: done 2026-12-10, the line is behind CGNAT. The way in is the
VPS relay (10.3).

**10.1 Domain and DDNS.** Register the domain (or the DuckDNS subdomain). Create a DNS API token scoped to
that one zone (or note the DuckDNS token). Point the name (DuckDNS: `<edge_domain>`; own domain: an
A record per service) at the VPS's static IPv4, set once by hand; nothing at home updates it (no ddclient,
no router DDNS client). Check: `dig +short jellyfin.<edge_domain>` from outside shows the VPS's address
(`docs/plans/vps-relay.md` 7.5). Rollback: point the name nowhere.

**10.2 Switch isolation (section 6).** Read the switch model and port map (6.2), then follow 6.4 (Easy
Smart) or 6.5 (Smart/Omada) in its safe order, from a PC whose path to the switch stays in VLAN 1. Reserve
the kiosk's address in the Mercusys's DHCP first (`<kiosk-lan-ip>`), so `edge_mgmt_cidrs` and the checks
below stay valid.

Checks, in a shell on the kiosk (`ssh mini04` over the tailnet still works: the tailnet path does not need
the LAN):

```sh
# Cluster nodes are unreachable (each must time out or fail; none may connect):
nc -vz -w3 <mini01-lan-ip> 50000; nc -vz -w3 <mini01-lan-ip> 6443; nc -vz -w3 <mini01-lan-ip> 22
nc -vz -w3 <mini02-lan-ip> 50000; ping -c2 -W2 <mini01-lan-ip>
ip neigh show <mini01-lan-ip>                 # FAILED or INCOMPLETE, never a MAC address
# Router and internet still work:
ip -br addr show eno1                         # same <kiosk-lan-ip> as before (DHCP still answered)
ping -c2 <router-ip>; curl -sS -m10 -o /dev/null -w '%{http_code}\n' https://deb.debian.org/
# The Jellyfin path (6.6). Wanted: "via <public-ip>:<port>" (direct, hairpin). Not wanted: "via DERP(...)".
tailscale ping -c 30 jellyfin; tailscale status | grep -E ' (jellyfin|grafana) '
# Routing around the switch (6.7): does the Mercusys forward same-LAN traffic? Temporary route, removed after.
sudo ip route add <mini01-lan-ip>/32 via <router-ip>; nc -vz -w3 <mini01-lan-ip> 22
sudo ip route del <mini01-lan-ip>/32
```

Also: the screen still shows Grafana; `kubectl get nodes` all Ready (the cluster ports did not change).
Record the `tailscale ping` result and the route test in the PR or the owner's notes. If the Jellyfin path is
DERP, do the 10-minute stream test of 6.6 at 10.9 step 4 and decide there. If the route test CONNECTS, report
to the owner (6.7) before 10.3. Rollback: set the kiosk port's PVID back to 1 (Easy Smart) or clear its forward
list (Smart/Omada); worst case, reset the switch to factory defaults (one flat VLAN 1, today's LAN).

**10.3 The VPS relay (replaces the router port forwards).** Behind CGNAT no router forward can reach the
kiosk; the owner removed them. Never "DMZ host", never UPnP. Follow `docs/plans/vps-relay.md` section 7:
7.1 tailnet policy (`tag:vps`), 7.2 provision, 7.3 bootstrap, 7.4 vault and relay, 7.5 DNS. Check: nothing
yet at the kiosk (no listener). Rollback: point the DNS name nowhere or stop nginx on the VPS.

**10.4 Tailnet policy and tags.** (a) Paste section 9 into the policy (keeps the old `mini04` CI target
for now). (b) Admin console, Machines: add `tag:edge-jellyfin` to the `jellyfin` device and
`tag:edge-grafana` to the `grafana` device, keeping `tag:k8s`. (c) Tag the kiosk `tag:edge` (console:
Edit ACL tags). (d) Replace the CI grant's `mini04` destination with `tag:edge`. Check: the screen still
shows Grafana; from the kiosk `curl -sS -o /dev/null -w '%{http_code}\n' https://jellyfin.<tailnet>.ts.net/`
answers; `curl -m5 https://<any-other-service>.<tailnet>.ts.net/` times out; a `workflow_dispatch` deploy
with `mode: check` reaches the kiosk. Rollback: remove the tag from the kiosk (re-authenticate it as the
owner with `sudo tailscale up --force-reauth` if the console will not untag) and revert the policy.

**10.5 Vault and the enable PR.** `ansible-vault edit ansible/group_vars/all/vault.yml`: add
`vault_edge_tailnet_domain`, `vault_edge_dns_token`, `vault_edge_mgmt_cidrs`. Replace PR-5's placeholders,
run check mode from the Mac (`ansible-playbook mini04.yml --check --diff --ask-become-pass
--ask-vault-pass`), then merge PR-5. Watch the Deploy run. Check on the kiosk: `systemctl is-active nginx
fail2ban`, `ls /var/lib/lego/certificates/` shows a STAGING certificate, `ss -ltn` shows 443. Rollback:
revert PR-5 (`edge_enabled: false` stops nothing by itself: run `sudo systemctl disable --now nginx
fail2ban lego-renew.timer` on the kiosk, then close the relay of 10.3).
With the VPS relay, #52, #53 and #66 merge together with the real values on #66 (section 8); for a staging
certificate first, run the playbook above from #66's branch with `-e edge_acme_staging=true` before the merge
(`docs/plans/vps-relay.md` 7.6).

**10.6 Real certificate and 10.7 host firewall** ship together in PR-7. First 10.6: merge PR-7 only when
ready for both (or split its two lines if you prefer two runs). Watch the run. Check from the
Mac: `curl -sI https://jellyfin.<edge_domain>/` with a valid chain. Rollback: set `edge_acme_staging` back to true.

**10.7 Host firewall** (same PR-7 run; have a keyboard on the kiosk or the Mac on the LAN). Check: `ssh mini04` still works over the tailnet and from `edge_mgmt_cidrs`;
`sudo nft list table inet edge`. Rollback: on the console `sudo systemctl disable --now edge-firewall` then
revert.

**10.8 Jellyfin hardening.** Section 7, items 1 to 11, in the Jellyfin UI. Then run PR-3's
`talos/scripts/jellyfin-edge-check.sh`: all PASS. Rollback: clear Known Proxies and Local Networks (back to
today's behaviour), re-enable admin remote access only if locked out.

**10.9 Verification** (last step; the final check is Jellyfin from a phone on mobile data):

1. On the kiosk: `tailscale status` shows jellyfin `direct` via the public endpoint (hairpin), or the DERP
   decision of 6.6 has been taken and recorded; nodes still unreachable (the `nc` checks of 10.2).
2. From a laptop on the phone's hotspot (Wi-Fi off): `nmap -Pn -p 1-1024 <vps-public-ip>` shows only 443
   open; `curl -k https://<vps-public-ip>/` gets no page (closed at the relay: no SNI). The home line has no
   public address of its own to scan.
3. Six wrong passwords from the hotspot: `sudo fail2ban-client status edge-jellyfin-auth` lists its IP; then
   `sudo fail2ban-client set edge-jellyfin-auth unbanip <ip>`.
4. **Outside test, from a phone on mobile data (Wi-Fi off), through the VPS relay
   (`docs/plans/vps-relay.md` 7.8):** `https://jellyfin.<edge_domain>` loads with a valid certificate; a friend account logs in and plays a video; the admin account login from outside is
   refused. Then on the kiosk `tail /var/log/nginx/edge-jellyfin.log` shows the phone's mobile IP, and in
   Jellyfin, Dashboard, Activity, the friend's session shows the kiosk's tailnet address (expected, 3.3).
   If the kiosk-to-Jellyfin path is DERP (10.2), keep the video playing 10 minutes at the friend bitrate cap
   and apply the decision rule of 6.6.

Rollback for the whole doorway: point the DNS name away from the VPS or stop nginx on the VPS (10.3). That
alone closes it. The switch isolation
can stay; it costs nothing while the doorway is closed.

## 11. Open questions (ordered; none blocks writing the PRs)

1. **CGNAT or not** (3.1): answered 2026-12-10, CGNAT, and the ISP will not assign a public IPv4. The way
   in is the VPS relay (ADR 0004).
2. **Domain**: decided 2026-12-10, DuckDNS (3.4). Sets `edge_domain` and `edge_acme_dns_provider: duckdns`.
3. **Switch model and port map** (6.2): Easy Smart or Smart/Omada, and which port is the uplink, the kiosk,
   each node. Selects 6.4 or 6.5. Blocks 10.2.
4. **Jellyfin path after isolation** (6.6): hairpin (direct), DERP, or neither good enough. Measured at 10.2
   and 10.9; if DERP stutters, the owner chooses between the kiosk on the modem's LAN and a Smart/Omada switch
   with an ACL.
5. **Does the Mercusys route same-LAN traffic** (6.7, the route test of 10.2)? If yes, the switch only stops
   casual access; the owner accepts that for phase 1 or picks one of the fallbacks of question 4.
6. **Egress rules on the kiosk**: PR #53's host firewall filters input only. Add an `output` chain (deny
   `<lan-cidr>` except the router) to PR #53 or a follow-up? Defence in depth only: root can delete it.

## 12. Deferred / later phases (not part of phase 1, no PR now)

Owner decision 2026-12-07: phase 1 only makes the reverse proxy work on the kiosk and validates it with
Jellyfin. Everything below waits for a later phase; the work already written is kept on closed PRs.

- **Terraria and game servers.** Argo app `terraria` (`games/terraria-server`, closed #48), a tailnet tag
  `tag:edge-game` with a grant on the game port, and a `vps_relay_ports` entry on the VPS relay for it
  (`docs/plans/vps-relay.md` section 2.3). Kept on branch
  `games/terraria-server`.
- **Layer-4 stream on the kiosk.** nginx `libnginx-mod-stream` with one `server` per game port
  (`proxy_pass $up:PORT` with a `resolver`, `limit_conn`, host firewall port). Kept on branch
  `edge/kiosk-edge-terraria` (closed #54), which carries the stream block and `edge_stream_ports`.
- **Friend onboarding via SSO (next phase); no invite tool in phase 1 — the owner creates Jellyfin accounts
  manually until then.** Owner decision for that phase: it uses the Jellyfin SSO plugin, which adds a "Sign
  in with SSO" button to the web login. No forward-auth in front of Jellyfin, because that breaks the native
  apps. Quick Connect stays enabled, because that is how the native apps (iOS Swiftfin/Infuse, TV) sign in
  for SSO-created users, who have no Jellyfin password.
- **VPS.** No longer deferred: the line is behind CGNAT, so the VPS relay is the way in now (ADR 0004,
  draft #66). The closed #55's design (TLS and `edge_proxy` on the VPS, branch `edge/vps-doorway`) is
  superseded.
