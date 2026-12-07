# Plan: the kiosk as the internet-facing edge doorway

Audience: a local language model working for the operator, and the operator himself (sections 9 and 10 are
his). Follow it literally, one PR at a time. Where it says STOP, stop and report to the operator; never
decide for him. Written 2026-12-07. Decision record: [ADR 0003](../adr/0003-kiosk-edge-doorway.md).

Facts are marked `[RAN <command>]` (run read-only on 2026-12-07), `[READ <path or URL>]` (read on that
date) or `[UNVERIFIED]` with how to confirm them. Host details (public IP, LAN addresses, tailnet name,
tailnet IPs) are NEVER written in this repo (`.github/scripts/check-no-host-details.sh`); they appear here as
`<placeholders>` and live in the Ansible vault or in the operator's head.

This plan replaces the dropped "mini04 Talos VM on the kiosk host" plan (draft PR #39 and stack #42 to #46,
all closed unmerged). PR #41 (rename the host `mini04` to `kiosk`) stays open and is now optional.

## 0. Intent, goals, non-goals, anti-goals

**Intent.** A few friends reach Jellyfin, and later a Terraria server, from the internet without joining
the tailnet. Exposure stays narrow: one small host that is not a cluster node answers on the internet and
forwards to exactly those services over the tailnet.

**Shape.**

```
friend ──internet──> ISP modem ──(router)──> kiosk: nginx (443, TLS, Let's Encrypt)
                     port forward             nginx stream (7777/tcp, later games)
                                                  │
                                                  │ tailnet, ACL: tag:edge may reach 3 targets only
                                                  ▼
                      jellyfin (operator Ingress, 443)  grafana (operator Ingress, 443, display only)
                      terraria (operator LoadBalancer Service, 7777, later)
```

**Goals.**

1. `https://<jellyfin-public-name>` works from the internet with a valid Let's Encrypt certificate.
2. Game ports (first: Terraria 7777/tcp) are forwarded at layer 4 to a cluster game server.
3. The kiosk stays the dashboard display (cage + Chromium on Grafana), unchanged.
4. The kiosk holds no cluster credentials, and the tailnet policy lets it reach only Jellyfin 443,
   Grafana 443 and the game port(s).
5. Abuse is slowed and logged at the doorway: rate limits, fail2ban, access logs with the real client IP.
6. The kiosk sits in its own network segment (a DMZ VLAN, or the outer segment of the existing double NAT,
   section 6), so a breached doorway cannot reach the home LAN.
7. Every repo change merges disabled; the operator flips one flag per PR when he is ready.

**Non-goals.** Exposing anything else (Immich, Vaultwarden, Grafana, the arr apps, Argo CD, SSH) to the
internet. SSO or Authentik in front of Jellyfin (separate plan, `docs/plans/authentik.md`). A VPS doorway
(only if the CGNAT check fails, section 3.1 and PR-6). GitOps for the tailnet policy file (the policy holds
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
- If PR #41 merges first, every `mini04` path and name below becomes `kiosk` (`ansible/kiosk.yml`, host
  `kiosk`, job `kiosk`). Rebase, do not merge the two renames by hand.
- Run `bash .github/scripts/run-all-guards.sh`, `yamllint`, `ansible-lint` and the playbook
  `--syntax-check` before pushing, as PR #41's evidence section does.

## 2. Prerequisites and dependencies

- The Tailscale operator in the cluster, with ingress class `tailscale` `[READ talos/apps/tailscale-operator.yaml,
  argocd/values/tailscale-operator.yaml]`.
- The deploy workflow and its `tag:ci` grant to the kiosk on tcp:22 `[READ ansible/README.md:100-125,
  docs/dr/talos-deploy.md:27-35]`.
- The operator's decisions in section 11 (they do not block writing the PRs; they block flipping flags).

## 3. Facts (gathered 2026-12-07)

### 3.1 Public reachability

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

- Equal: no CGNAT. Double NAT only. Fix with section 6 option B (kiosk on the modem's LAN, one forward on
  the modem) or bridge mode on the modem, or a forward on both devices.
- Different, or in 100.64.0.0/10 or a private range: CGNAT. Ask the ISP for a public (ideally static) IPv4;
  many ISPs give one on request. If they refuse, the home doorway cannot work: STOP, PR-6 (VPS doorway).

### 3.2 Where the tailnet policy lives

- Not in the repo. There is no policy file and no ACL workflow; the repo only describes policy edits as
  operator steps `[RAN git ls-tree -r origin/main | grep -iE 'acl|policy|hujson'; READ
  docs/dr/talos-deploy.md:27-35, ansible/README.md:117-120]`. PR #41's body also calls it "Tailnet policy"
  and edits it as an owner step `[RAN gh pr view 41]`.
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

Recommendation: DNS-01 (option A or B), so only 443 and the game ports are forwarded. A is preferable
long-term (own name, not dependent on a free service); B costs nothing and works today.

### 3.5 The kiosk today

| Fact | Source |
|---|---|
| Debian 13.7 (trixie), 4 threads, 5.6 GiB RAM, about 4.7 GiB available, wired `eno1` | `[RAN ssh mini04 cat /etc/debian_version; nproc; free -h; ip -br addr]` |
| Listening: tcp 22 on all addresses; tailscaled's peer API on the tailnet address; udp 41641 (WireGuard) | `[RAN ss -ltnu]` |
| No host firewall active: `nftables`, `ufw`, `firewalld` services inactive; `nft` 1.1.3 installed | `[RAN systemctl is-active; apt-cache policy nftables]` |
| Not installed but available from Debian: nginx 1.26.3 + `libnginx-mod-stream`, caddy 2.6.2, fail2ban 1.1.0, crowdsec 1.4.6, lego 4.9.1, certbot 4.0.0 (+ cloudflare/rfc2136 plugins), ddclient 3.11.2, unattended-upgrades 2.12 | `[RAN apt-cache policy ...]` |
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
| TCP/UDP forwarding | `stream` module, packaged as `libnginx-mod-stream` | no | yes, plugin |
| Certificates | external ACME client (lego or certbot, both packaged) | built in | built in |
| Updates | Debian security team, `unattended-upgrades` | Debian security team, but an old 2.6 | custom `xcaddy` build: no apt updates, we rebuild for every CVE |
| fail2ban support | stock filters (`nginx-botsearch`, `nginx-limit-req`) | log format needs custom filters | same |

**Decision: nginx + `libnginx-mod-stream` + lego**, all from Debian. One package source, security updates
through `unattended-upgrades`, L4 games without a custom build. Caddy's only win (automatic certificates)
costs one lego systemd timer. lego (not certbot) because it covers DuckDNS and Cloudflare DNS-01 and
HTTP-01 in one packaged binary.

**fail2ban over CrowdSec.** fail2ban 1.1.0 from Debian reads nginx logs and bans with nftables. Debian's
CrowdSec 1.4.6 is old, and a current CrowdSec means a third-party apt repository on the internet-facing host
plus a central API account. Revisit if fail2ban proves too blunt.

## 4. Threat model and blast radius

**Assets reachable from the internet:** nginx on 443 (one virtual host), nginx stream on the game ports.
Everything else answers nothing (host firewall, section 5.5).

**Attacker goals and what stops them:**

| Threat | Mitigation |
|---|---|
| Exploit nginx or the TLS stack | Debian security updates via `unattended-upgrades`; nginx workers run as `www-data`; minimal config; default server rejects unknown SNI |
| Brute-force Jellyfin logins | nginx `limit_req` on the login endpoint, fail2ban on 401s, Jellyfin per-user lockout, no admin login from outside |
| Exploit Jellyfin itself (pre-auth or post-auth bug) | latest release, watch advisories; non-admin friend accounts; admin remote access off; Jellyfin runs in the cluster with its existing limits; Velero backup of `/config` |
| Scan for other services | only 443 and game ports forwarded; unknown Host/SNI gets no answer |
| Breach of the kiosk (root) | see blast radius below |
| Exhaust home upload or mini01 CPU (transcodes) | per-user remote bitrate limit, connection limits per IP, friends only |

**Blast radius of a fully breached kiosk (root):**

- Tailnet: only Jellyfin 443, Grafana 443 (read-only anonymous Viewer; the Grafana admin login form is
  reachable, protected by its password) and the game port(s). The policy is enforced by the DESTINATION
  nodes, so root on the kiosk cannot widen it. No grant to cluster nodes, Talos API, Kubernetes API, SSH,
  Immich, Vaultwarden, Argo CD, MinIO or the NAS.
- LAN: nothing, if the kiosk is in its own segment (section 6). Without the segment, the whole LAN is
  reachable at L2/L3: that is why section 6 is part of this plan, not future work.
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
edge_public_ip_mode: direct         # direct | vps; only `direct` is implemented (vps = PR-6, asserts and stops)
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
edge_stream_ports:
  - name: terraria
    listen: 7777
    proto: tcp                        # tcp | udp
    upstream_host: terraria           # operator LoadBalancer Service hostname (PR-4)
    upstream_port: 7777
    enabled: false                    # true only after PR-4 is synced and tagged
edge_rate:
  login_per_minute: 5                 # POST /Users/AuthenticateByName per client IP
  requests_per_second: 30             # everything else per client IP, burst 200 (the web UI is chatty)
  conn_per_ip: 30
  stream_conn_per_ip: 4
edge_log_retention_days: 14
```

Vault keys (operator adds them with `ansible-vault edit`): `vault_edge_tailnet_domain`,
`vault_edge_dns_token`, `vault_edge_mgmt_cidrs`. The role asserts they are defined only when
`edge_enabled` is true, so merging PR-1 needs no vault change.

### 5.2 Packages and services (only when `edge_enabled`)

`nginx`, `libnginx-mod-stream`, `lego`, `fail2ban`, `ddclient` (if `edge_ddns_enabled`),
`unattended-upgrades` (security origin only, automatic reboot off: the screen must not blink at night; the
operator reboots after kernel updates). nginx gets a systemd drop-in `After=tailscaled.service` and
`Wants=tailscaled.service`.

### 5.3 TLS and HTTP

- Certificate: lego `run` once, `renew --days 30` from a daily systemd timer, `--renew-hook "systemctl reload
  nginx"`. Files in `/var/lib/lego` (0700 root). DNS token in `/etc/lego/env` (0600 root), never in a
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
    ssl_certificate     /var/lib/lego/certificates/<edge_domain>.crt;
    ssl_certificate_key /var/lib/lego/certificates/<edge_domain>.key;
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

### 5.4 Layer 4 (games)

```nginx
# /etc/nginx/modules-enabled loads ngx_stream_module (libnginx-mod-stream).
stream {
    resolver 100.100.100.100 valid=30s;
    limit_conn_zone $binary_remote_addr zone=edge_stream:10m;
    log_format edge_stream '$remote_addr [$time_local] $protocol $status $bytes_sent $bytes_received $session_time "$upstream_addr"';
    access_log /var/log/nginx/stream.log edge_stream;
    server {                                   # one per enabled edge_stream_ports entry
        listen 7777;                           # `listen 7777 udp;` for proto udp
        set $up "terraria.<tailnet>.ts.net";   # nginx needs a variable for runtime resolution
        proxy_pass $up:7777;
        limit_conn edge_stream 4;
        proxy_timeout 10m;
    }
}
```

`[UNVERIFIED]` nginx stream `proxy_pass` with a variable and `resolver`: confirm with `nginx -t` and a
connection test in PR-1's evidence; if it fails, render the upstream name directly and accept that nginx
must start after MagicDNS answers (the systemd ordering above).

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
    tcp dport { 7777 } accept                        # rendered from enabled edge_stream_ports
    udp dport 68 accept                              # DHCP client replies
  }
  set mgmt { type ipv4_addr; flags interval; elements = { <edge_mgmt_cidrs> } }
}
```

Lock-out guard: the role refuses to enable the firewall unless `edge_mgmt_cidrs` is non-empty, and the
operator flips `edge_firewall_enabled` as the LAST step with a console/keyboard at hand (section 10, step 7).

### 5.6 Logs and bans

- nginx access log in a format with `$remote_addr`, `$host`, `$request`, `$status`,
  `$upstream_response_time`; `/var/log/nginx/edge-*.log`, logrotate daily, `edge_log_retention_days`.
- fail2ban (`/etc/fail2ban/jail.d/edge.local`), `banaction = nftables-multiport`:
  - `edge-jellyfin-auth`: custom filter matching `POST /Users/AuthenticateByName` with status 401 in the
    edge log; `maxretry 5`, `findtime 10m`, `bantime 1h`, `bantime.increment = true`.
  - `nginx-limit-req` (stock filter, nginx error log), `nginx-botsearch` (stock).
  - `sshd` (stock; SSH is LAN/tailnet only, belt and braces).
- `journalctl -u nginx`, `fail2ban-client status` are the operator's tools (section 10.9).

## 6. Network segment for the kiosk (DMZ)

### 6.1 Policy (vendor-neutral)

| From | To | Allow |
|---|---|---|
| Internet | kiosk | only the forwarded ports: tcp 443, the enabled game ports, tcp 80 only for http-01 |
| DMZ (kiosk) | Internet | yes (apt, ACME, DDNS, Tailscale control and DERP: tcp 443, udp 3478, udp 41641 and high UDP ports) |
| DMZ | router's DMZ gateway address | DNS (udp/tcp 53), DHCP (udp 67), NTP (udp 123); NOT the router admin UI |
| DMZ | home LAN | **deny** (nothing is strictly needed, see 6.2) |
| home LAN | DMZ | allow tcp 22 to the kiosk (management from the Mac) and udp 41641 to the kiosk (6.2); the operator may simply allow all LAN to DMZ |
| DMZ | DMZ | n/a (one host) |

### 6.2 What Tailscale needs from the kiosk

The kiosk talks to the cluster only over the tailnet: WireGuard over UDP, either direct or relayed by DERP
over tcp 443. It needs NO LAN access for that. Without a direct path, traffic relays through DERP (the nearest
region `[RAN netcheck]`), which is slow for video. Direct paths still form because the cluster nodes sit on
the LAN and LAN to DMZ UDP 41641 is allowed: a node's probe to the kiosk opens the stateful firewall entry,
and the kiosk's answer rides it back. `[UNVERIFIED]` confirm after the move with `tailscale status` on the
kiosk (the jellyfin and grafana peers show `direct`, not `relay`) and
`tailscale ping jellyfin`. If they stay relayed, add the narrowest exception: DMZ to the LAN addresses of
the nodes running the proxy pods, UDP only.

### 6.3 The two ways to build the segment

**Step 1 (operator discovery, before choosing):**

1. Router: model Mercusys MR80X (found via UPnP). Look in its admin UI (and the model's manual) for: VLAN
   or "IPTV/VLAN" settings, multiple LAN subnets, guest network isolation for WIRED ports, and inter-VLAN
   firewall rules. `[UNVERIFIED]` consumer Mercusys routers usually offer VLAN tagging only for ISP
   IPTV/Internet, not user VLANs with firewall rules; expect "no".
2. Switch: is there a managed switch between the router and the kiosk? Model?
3. ISP modem at `<modem-ip>`: model, whether it has free LAN ports, whether it supports bridge mode and
   port forwarding, and its WAN IPv4 (the CGNAT check in 3.1).

**Option A, a real DMZ VLAN** (needs a router with VLANs and inter-VLAN firewall, for example OpenWrt,
OPNsense, UniFi, MikroTik). Values: `<dmz-vlan-id>`, `<dmz-cidr>`, `<dmz-gateway>`, the kiosk's port on the
switch set to untagged `<dmz-vlan-id>`. Forwards on the modem to the router, and on the router to the kiosk
(or modem in bridge mode, forwards on the router only).

**Option B, the outer segment of the existing double NAT** (works with the current hardware). Plug the kiosk
into a free LAN port of the ISP modem instead of the Mercusys. The Mercusys's NAT then IS the firewall of
section 6.1: the kiosk cannot open connections into the home LAN (no forwards on the Mercusys point to
it, and the operator turns UPnP off on the Mercusys or leaves only the cluster's own UPnP mappings, which
are WireGuard ports), while home devices reach the kiosk as an "internet" host. One port forward set lives
on the modem, straight to the kiosk. Caveats: the modem's own Wi-Fi clients would share the kiosk's segment
(turn the modem Wi-Fi off, it is likely already off since the Mercusys does Wi-Fi); option B disappears if
the modem is ever put in bridge mode; the Mac then reaches the kiosk over the tailnet or via the modem
segment address.

Target: option A, the owner's choice. If the discovery shows the Mercusys (or a switch) cannot do VLANs
with inter-VLAN firewall rules, use option B meanwhile: it gives the same isolation as 6.1 with no purchase,
and becomes option A when a VLAN-capable router arrives. Nothing in the repo depends on the choice: only
`vault_edge_mgmt_cidrs` (who may SSH) changes.

### 6.4 Worked example (EXAMPLE ONLY, OpenWrt 23+/24+, fw4, a DSA switch port `lan3`)

```
# EXAMPLE. Names and numbers are placeholders; adapt to the real device.
# /etc/config/network
config bridge-vlan
        option device 'br-lan'
        option vlan '<dmz-vlan-id>'
        list ports 'lan3:u*'            # kiosk port, untagged, PVID = DMZ VLAN
config interface 'dmz'
        option device 'br-lan.<dmz-vlan-id>'
        option proto 'static'
        option ipaddr '<dmz-gateway>'
        option netmask '<dmz-netmask>'
# /etc/config/dhcp
config dhcp 'dmz'
        option interface 'dmz'
        option start '100'
        option limit '10'
# /etc/config/firewall
config zone
        option name 'dmz'
        list network 'dmz'
        option input 'REJECT'           # router itself: only what the rules below allow
        option output 'ACCEPT'
        option forward 'REJECT'
config forwarding
        option src 'dmz'
        option dest 'wan'               # DMZ -> internet
config forwarding
        option src 'lan'
        option dest 'dmz'               # LAN -> DMZ (management)
config rule
        option name 'dmz-dns-dhcp-ntp'
        option src 'dmz'
        option proto 'tcp udp'
        option dest_port '53 67 123'
        option target 'ACCEPT'
config redirect                         # internet -> kiosk 443 (repeat for 7777)
        option name 'edge-https'
        option src 'wan'
        option src_dport '443'
        option dest 'dmz'
        option dest_ip '<kiosk-dmz-ip>'
        option dest_port '443'
        option proto 'tcp'
        option target 'DNAT'
```

No `dmz -> lan` forwarding exists, so the default `REJECT` blocks the DMZ from the LAN.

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
7. Quick Connect: OFF unless the operator uses it (`QuickConnectAvailable` is true today, 3.6).
8. Plugins: remove what is unused; each plugin is code reachable from the internet.
9. All accounts have strong unique passwords; delete unused accounts.
10. Keep `EnableRemoteAccess` true (server-wide; false would block the friends).
11. Do not rely on Jellyfin's own IP filter or lockouts by IP: through the doorway every friend has the
    kiosk's tailnet address. IP bans happen on the kiosk (5.6).

## 8. Implementation PRs (all written now; every one merges disabled or inert)

| PR | Branch | Base | Depends on | What | Effect of merging |
|---|---|---|---|---|---|
| PR-1 | `edge/kiosk-edge-proxy-role` | `origin/main` | none | role `edge_proxy` (sections 5.1 to 5.6) with README; listed in `ansible/mini04.yml` after `kiosk`; `ansible/roles/edge_proxy/**` added to `deploy.yml` push paths and to `check-deploy-paths.sh` fixtures; `vault.yml.example` gets the three `vault_edge_*` keys | one kiosk deploy run, must be `changed=0` (everything gated by `edge_enabled: false`) |
| PR-2 | `edge/tailnet-tags` | `origin/main` | none | annotation `tailscale.com/tags: "tag:k8s,tag:edge-jellyfin"` on Ingress `jellyfin`, `"tag:k8s,tag:edge-grafana"` on Ingress `grafana`; header comments point to this plan | none until Argo sync; after sync still none for the live devices (3.3); on a future re-create the operator mints keys with these tags, so the tags must be in `tagOwners` first (section 9) |
| PR-3 | `edge/jellyfin-edge-check` | `origin/main` | none | read-only script `talos/scripts/jellyfin-edge-check.sh`: `kubectl exec` reads `network.xml`/`system.xml`, asserts Known Proxies and Local Networks are non-empty, `EnableRemoteAccess` true, reports Quick Connect; prints only PASS/FAIL per item, never values (host details); doc link to section 7 | none (manual script) |
| PR-4 | `games/terraria-server` | `origin/main` | PR-2 pattern | Argo app `terraria` (manual sync), namespace `games` (via the `namespaces` app), PVC for worlds, Deployment with requests/limits, node `<terraria-node>` (candidate mini02: 17% memory used `[RAN kubectl top nodes]`), Service `type: LoadBalancer`, `loadBalancerClass: tailscale`, `tailscale.com/hostname: terraria`, `tailscale.com/tags: "tag:k8s,tag:edge-game"`, port 7777/tcp; server password as a SealedSecret the operator seals; Velero opt-in for the world PVC; BACKLOG row updated. Image: the builder picks a maintained image and pins a digest, and STOPs to ask if none is clearly maintained | none until the operator syncs |
| PR-5 | `edge/kiosk-edge-enable` | `edge/kiosk-edge-proxy-role` (rebase on main after PR-1 merges) | PR-1 | sets in `ansible/inventory.yml` for the kiosk: `edge_enabled: true`, `edge_domain`, `edge_acme_email`, `edge_acme_dns_provider`, `edge_ddns_enabled`, with `<placeholders>` the operator replaces; `edge_acme_staging` stays true; `edge_firewall_enabled` stays false | a real deploy: installs and starts the proxy. Placeholders fail the role's asserts, so a premature merge fails closed |
| PR-6 | `edge/vps-doorway` | `edge/kiosk-edge-proxy-role` (rebase on main after PR-1 merges) | PR-1 | the CGNAT fallback, written now and inert: manual-only playbook `ansible/edge-vps.yml` (roles `host_config`, `edge_proxy`), inventory host `edge_vps` with `ansible_host: "{{ vault_edge_vps_host | default('CHANGEME') }}"`, `edge_public_ip_mode: vps`, `edge_enabled: false`; NOT in `deploy.yml` push paths (no auto-deploy; `check-deploy-paths.sh` gets a `skip` fixture); role README section "VPS mode" (the VPS joins as `tag:edge`, same grants; the home kiosk then stays display-only with `edge_enabled: false`). PR-1's `vps` assert is lifted here | none (nothing runs it) |
| PR-7 | `edge/kiosk-edge-production` | `edge/kiosk-edge-enable` | PR-5 | `edge_acme_staging: false` and `edge_firewall_enabled: true` for the kiosk | a real deploy: production certificate, host firewall on (runbook 10.6, 10.7) |
| PR-8 | `edge/kiosk-edge-terraria` | `edge/kiosk-edge-production` | PR-4, PR-7 | `edge_stream_ports[terraria].enabled: true` for the kiosk (host var override of the list) | a real deploy: nginx listens on 7777, firewall opens it (runbook 10.10) |

Merge order: PR-1, PR-2, PR-3, PR-4 in any order (all inert); then PR-5, PR-7, PR-8 in that order, each only
at its runbook step. PR-6 only on CGNAT. VLANs need no PR: the segment is router configuration (section 6);
the repo only carries `vault_edge_mgmt_cidrs`.

## 9. Tailnet policy (operator pastes into the admin console; not in the repo)

Merge into the existing policy; keep everything already there.

```hujson
{
  "tagOwners": {
    // existing: "tag:ci", "tag:k8s-operator", "tag:k8s" ...
    "tag:edge":          ["autogroup:admin"],
    "tag:edge-jellyfin": ["tag:k8s-operator"],
    "tag:edge-grafana":  ["tag:k8s-operator"],
    "tag:edge-game":     ["tag:k8s-operator"],
  },
  "grants": [
    // existing grants stay. tag:edge must NOT appear in any grant with dst "*".
    // The doorway reaches exactly these three targets:
    {"src": ["tag:edge"], "dst": ["tag:edge-jellyfin"], "ip": ["tcp:443"]},
    {"src": ["tag:edge"], "dst": ["tag:edge-grafana"],  "ip": ["tcp:443"]},
    {"src": ["tag:edge"], "dst": ["tag:edge-game"],     "ip": ["tcp:7777"]},
    // Who reaches the doorway: CI deploys and the operator, SSH only.
    {"src": ["tag:ci"],          "dst": ["tag:edge"], "ip": ["tcp:22"]},
    {"src": ["autogroup:admin"], "dst": ["tag:edge"], "ip": ["tcp:22"]},
  ],
  "tests": [
    {"src": "tag:edge", "accept": ["tag:edge-jellyfin:443", "tag:edge-grafana:443", "tag:edge-game:7777"],
     "deny": ["tag:edge-jellyfin:22", "tag:edge-grafana:3000"]},
  ],
}
```

Notes: the CI grant to the kiosk today targets the device by name or `hosts` alias (`mini04`); replace that
destination with `tag:edge` when the kiosk is tagged (step 4 of 10.4). `[UNVERIFIED]` the console accepts
tags as `tests` destinations; if it rejects the `tests` block, drop it and run section 10.9's tests instead.
Tagging a device removes its user ownership and disables key expiry; that is intended.

## 10. Apply and deploy runbook (operator, end to end)

Do the steps in order. Each has a check and a rollback. Nothing here is done by an agent.

**10.0 Preflight.** The CGNAT check of 3.1. STOP on CGNAT (ask the ISP, else PR-6).

**10.1 Domain and DDNS.** Register the domain (or the DuckDNS subdomain). Create a DNS API token scoped to
that one zone (or note the DuckDNS token). Create the A record `jellyfin.<edge_domain>` (and
`<edge_domain>` itself for games) pointing at the current public IP. Check: `dig +short
jellyfin.<edge_domain>` from the Mac shows the public IP. Rollback: delete the records.

**10.2 Segment (section 6).** Do the discovery of 6.3 step 1, choose A or B. For B: plug the kiosk into a
modem LAN port, note its new address `<kiosk-dmz-ip>` (reserve it in the modem's DHCP if possible). Check:
the screen still shows Grafana (it reconnects over the tailnet), `ssh mini04` works from the Mac (tailnet),
and from the kiosk `nc -vz -w3 <a-LAN-host-address> 22` FAILS. Rollback: plug it back into the Mercusys.

**10.3 Port forwards.** On the modem (option B) or on modem and router (option A without bridge mode):
tcp 443 to `<kiosk-dmz-ip>:443`; later tcp 7777. Never "DMZ host", never UPnP for these. Check: nothing yet
(no listener). Rollback: delete the forwards.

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
fail2ban lego-renew.timer` on the kiosk, then remove the forward of 10.3).

**10.6 Real certificate and 10.7 host firewall** ship together in PR-7. First 10.6: merge PR-7 only when
ready for both (or split its two lines if you prefer two runs). Watch the run. Check from the
Mac: `curl -sI https://jellyfin.<edge_domain>/` with a valid chain. Rollback: set `edge_acme_staging` back to true.

**10.7 Host firewall** (same PR-7 run; have a keyboard on the kiosk or the Mac on the LAN). Check: `ssh mini04` still works over the tailnet and from `edge_mgmt_cidrs`;
`sudo nft list table inet edge`. Rollback: on the console `sudo systemctl disable --now edge-firewall` then
revert.

**10.8 Jellyfin hardening.** Section 7, items 1 to 11, in the Jellyfin UI. Then run PR-3's
`talos/scripts/jellyfin-edge-check.sh`: all PASS. Rollback: clear Known Proxies and Local Networks (back to
today's behaviour), re-enable admin remote access only if locked out.

**10.9 Verification from outside** (phone on mobile data, Wi-Fi off; or a laptop on the phone's hotspot):

1. `https://jellyfin.<edge_domain>` loads with a valid certificate; a friend account logs in and plays.
2. The admin account login from outside is refused.
3. In Jellyfin, Dashboard, Activity: the friend's session shows the kiosk's tailnet address (expected, 3.3);
   on the kiosk `tail /var/log/nginx/edge-jellyfin.log` shows the phone's mobile IP.
4. Six wrong passwords from the phone: `sudo fail2ban-client status edge-jellyfin-auth` lists the phone's IP;
   then `sudo fail2ban-client set edge-jellyfin-auth unbanip <ip>`.
5. From the hotspot laptop: `nmap -Pn -p 1-1024,7777 <public-ip>` shows only 443 (and 7777 after 10.10)
   open; `curl -k https://<public-ip>/` gets no page (handshake rejected).
6. On the kiosk: `tailscale status` shows jellyfin and grafana `direct` (6.2).

Rollback for the whole doorway: delete the port forwards (10.3). That alone closes it.

**10.10 Game server.** Sync PR-4's app; tag check: the `terraria` device has `tag:edge-game` (add it in
the console if it registered before the policy had the tag). Merge PR-8; add the 7777 forward (10.3). Check from outside: `nc -vz <edge_domain> 7777`, then a
real client joins. Rollback: remove the 7777 forward, set `enabled: false`.

## 11. Open questions (ordered; none blocks writing the PRs)

1. **CGNAT or not** (3.1): the modem's WAN IPv4 vs the public IP. Blocks 10.3 onward. CGNAT plus an ISP
   refusal means PR-6 and a VPS.
2. **Domain**: own domain (which registrar/DNS host) or DuckDNS. Sets `edge_domain` and
   `edge_acme_dns_provider`.
3. **Segment**: the router/switch/modem discovery of 6.3; option A or B.
4. **Which services first and for whom**: Jellyfin only at first (assumed), which friends, their bitrate
   limit and whether they may transcode.
5. **Terraria node and image**: mini02 assumed; vanilla or tModLoader.
6. **PR #41**: keep the rename to `kiosk` or close it (changes paths in PR-1 and PR-5).
