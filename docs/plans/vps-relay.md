# Plan: the VPS relay, the public front door behind CGNAT

Written 2026-12-10. Decision record: [ADR 0004](../adr/0004-vps-relay.md), which amends ADR 0003 (draft
PR #47, `docs/plans/kiosk-edge-doorway.md`). Supersedes the closed draft PR #55. Code:
`ansible/roles/vps_relay` (new), `ansible/edge-vps.yml` (new), `edge_ingress: vps` in
`ansible/roles/edge_proxy`.

Facts are marked `[RAN <command>]`, `[READ <path or URL>]` or `[UNVERIFIED]`. Host details (public IP,
tailnet name, tailnet IPs, LAN addresses) are never written here; they are `<placeholders>` and live in the
Ansible vault (`ansible/group_vars/all/vault.yml`) or in the owner's head. Nothing in this plan is done by
an agent on a live system: sections 6 and 7 are the owner's.

## 1. Why

The home line is behind CGNAT (the ONT's WAN address is in 100.64.0.0/10; the public IPv4 is shared and
dynamic) and the ISP will not assign a public IPv4. Inbound IPv6 is blocked by the router, and IPv6-only
would exclude IPv4 friends. So the router forwards of PRs #52/#53 cannot work, and a rented VPS with a
static public address becomes the primary way in, not a fallback. The owner removes the router 443
forwards; DHCP reservations stay.

Goals: Jellyfin for friends (phase 1), game servers for friends (Terraria tcp 7777 first; later games may
need UDP), more later. Friends are mostly in Portugal and Spain.

## 2. Design

```text
friend ─ 443/tcp ─> VPS (tag:vps)  nginx stream: ssl_preread, SNI allow-list, proxy_protocol on
                      └─ tailnet ─> kiosk mini04 (tag:edge) :443, listen ... proxy_protocol
                                     nginx TLS (lego dns-01), realip from the VPS only, rate limits, fail2ban
                                       └─ tailnet ─> jellyfin (operator Ingress, tag:edge-jellyfin) :443
friend ─ 7777/tcp ─> VPS  nginx stream ─ tailnet ─> terraria (operator Service, tag:edge-game) :7777
owner  ─ tailnet ──> VPS :22 (SSH), :8080 (Gatus UI)
```

### 2.1 The VPS is a stateless dumb pipe

- **nginx `stream`, not HAProxy.** Both pass TLS through with a PROXY header. HAProxy's UDP listeners exist
  only in `log-forward` sections `[READ haproxy.org/download/3.3/doc/configuration.txt, bind address
  prefixes udp@]`, while nginx stream proxies UDP (`listen 53 udp`) `[READ
  nginx.org/en/docs/stream/ngx_stream_proxy_module.html]`, so one tool covers 443 and every game. The kiosk
  already runs nginx.
- 443: `ssl_preread on` exposes `$ssl_preread_server_name` without terminating TLS `[READ
  nginx.org/en/docs/stream/ngx_stream_ssl_preread_module.html]`. A `map` sends the allowed names to
  `<kiosk>.<tailnet>.ts.net:443`; anything else (no SNI, scanners) goes to a local socket that closes it.
  `proxy_protocol on` sends a PROXY v1 header to the kiosk `[READ ngx_stream_proxy_module.html,
  proxy_protocol]`.
- Upstreams are variables resolved per connection through MagicDNS (`resolver 100.100.100.100
  ipv6=off`), so nginx starts even before tailscaled answers, and always connects from its tailnet IPv4
  (the one address the kiosk trusts).
- No certificate, key, DNS token or user data on the VPS. Its only secrets are the Gatus Discord webhook
  and heartbeat URL. Logs (client addresses) are rotated after 7 days.
- Verified end to end in containers `[RAN, see section 8]`: known SNI reaches the kiosk and the kiosk logs
  the client's address, unknown SNI and no SNI are closed at the relay.

### 2.2 The kiosk accepts PROXY protocol only from the VPS (`edge_ingress: vps`)

- `listen 443 ssl proxy_protocol`, `real_ip_header proxy_protocol`, `set_real_ip_from
  <vps-tailnet-ip>` `[READ nginx.org/en/docs/http/ngx_http_realip_module.html]`. A header from any other
  sender is ignored for the client address `[RAN: forged header from another address logged with the
  sender's own address]`.
- Host firewall: 443 only on `tailscale0` from `<vps-tailnet-ip>`; no public port. The tailnet policy
  (section 3) is the identity check; the address pin is the second layer.
- **fail2ban needed a change.** Every packet now comes from the VPS, so the nftables ban action would
  match nothing. The web jails use fail2ban's stock `nginx-block-map` action, which writes the banned
  address into `/etc/nginx/edge/banned.map` and reloads nginx; nginx maps `$remote_addr` (the real
  client after realip) and closes the connection (444). sshd keeps the nftables ban `[RAN: banip, the
  banned client is refused through the relay, another client is not, unbanip clears it]`.
- ddclient must be off: the DNS name points at the VPS, not the home line. The role asserts it, and
  dns-01 (port 80 is not relayed).
- `edge_ingress: direct` renders byte-identical files to PR #53 `[RAN diff of rendered templates]`.

### 2.3 Game ports

A data-driven list `vps_relay_ports` (name, proto tcp|udp, listen, upstream_host, upstream_port,
enabled). Terraria 7777/tcp is the example entry, `enabled: false` until a game is deployed. No PROXY
protocol on game ports (game servers do not speak it), so game servers see the relay, not the player.

Where the tunnel ends:

| Target | Path | Verdict |
|---|---|---|
| a. The game's Tailscale operator Service (`terraria`, tag:edge-game, closed PR #48's design) | VPS to the proxy pod, one tailnet hop | **recommended** |
| b. Through the kiosk (nginx stream on the kiosk, closed PR #54) | VPS to kiosk to cluster: two hops; the kiosk is L2-isolated (plan 0003 section 6), so its own leg to the cluster is a hairpin or DERP; game traffic on the doorway host | rejected |

The cluster's pod UDP leaves through hard NAT (node SNAT, then the router, then CGNAT), which is why
tailnet paths between two NATed peers fall back to DERP. DERP is TCP relaying with "limited quality of
service" (plan 0003 section 6.6): bad for games. The VPS changes this: it has a public address with udp
41641 open, and Tailscale makes a direct connection when at least one side has easy NAT or an open port
`[READ tailscale.com/docs/install/cloud/hetzner, "If at least one side of a tunnel has easy NAT";
tailscale.com/docs/reference/faq/firewall-ports]`. So the relay's firewall opens udp 41641 (a deviation
from "only 443 and game ports", on purpose). Whether the home side's CGNAT still forces DERP is
`[UNVERIFIED]`: measure with `tailscale ping terraria` on the VPS (runbook 7.4). If it stays on DERP,
the fallback is a Tailscale peer relay at home (open decision 4).

### 2.4 VPS host hardening

- nftables table `inet relay`, policy drop: public 443/tcp, enabled game ports, udp 41641, DHCP/DHCPv6,
  ICMP/ICMPv6 (neighbour discovery for the IPv6 range); tcp 22 and the Gatus port on `tailscale0` only.
- SSH: `host_config` turns password login off. Public SSH exists only during bootstrap
  (`vps_relay_ssh_public: true`, or before the firewall is on); afterwards also close 22 in the provider's
  panel firewall. Lock-out guard: the role refuses to turn the firewall on while `tailscale ip -4` is empty.
- unattended-upgrades for security updates, automatic reboot at 05:00 when needed.
- No fail2ban on the VPS: it has no login surface on the internet (SSH is tailnet-only) and cannot see
  HTTP; bans happen on the kiosk where the requests are readable.

### 2.5 External monitoring (Gatus on the VPS)

- Gatus `v5.38.0`, pinned by index digest `[RAN docker manifest inspect: OCI index with amd64]`, in podman
  with the host network (no published ports, so podman writes no firewall rules), config from
  `templates/gatus.yaml.j2`.
- Endpoints, generated from the role's variables: every public name (`[STATUS] == 200`,
  `[CERTIFICATE_EXPIRATION] > 240h`, so a stalled lego renewal alerts 10 days before expiry), every enabled
  TCP game port (`tcp://...`, `[CONNECTED] == true`), extra endpoints from `vps_relay_gatus_endpoints`.
  UDP games get no automatic probe (Gatus's udp check needs a protocol-specific payload).
  The probes connect to the VPS's own public address; that works when the address sits on the VPS's
  interface, not behind provider NAT `[UNVERIFIED for IONOS]`: if every probe fails right after 7.7, that is why.
- Alerts: Discord through `${DISCORD_WEBHOOK_URL}` from a 0600 env file, default alert 3 failures / 2
  successes, send on resolved `[READ github.com/twin/gatus README: alerting.discord, default-alert,
  environment variables, tcp endpoints]`. `[RAN the real image with the rendered config: 4 endpoints
  validated; binds only to web.address]`.
- UI on the VPS's tailnet address only (`web.address` from `tailscale ip -4` at run time) plus the
  firewall rule on `tailscale0`.
- Dead VPS: Gatus pings `vault_edge_vps_heartbeat_url` (a healthchecks.io check, period 5 min) every 5
  minutes; healthchecks.io notifies Discord when the pings stop. Optional: an UptimeRobot HTTPS monitor on
  the public Jellyfin name, which also catches the VPS's own network.
- "Selected tailnet services" are not probed: `tag:vps` may reach only the kiosk on 443 (which demands a
  PROXY header) and the game ports. The public probe already covers DNS, relay, tunnel, kiosk, certificate
  and Jellyfin. The whole-home-down signal stays the Alertmanager Watchdog heartbeat to healthchecks.io
  (`talos/manifests/monitoring/alertmanager.yml`).

## 3. Tailnet policy (owner pastes into the admin console; not in the repo)

Merge with plan 0003 section 9 (PR #49); keep everything already there.

```hujson
{
  "tagOwners": {
    "tag:vps":       ["autogroup:admin"],
    "tag:edge-game": ["tag:k8s-operator"],   // only when a game is deployed
  },
  "grants": [
    // The relay reaches exactly the kiosk's 443 and the declared game ports.
    {"src": ["tag:vps"], "dst": ["tag:edge"],      "ip": ["tcp:443"]},
    {"src": ["tag:vps"], "dst": ["tag:edge-game"], "ip": ["tcp:7777"]},   // one entry per enabled game port, udp:<port> for UDP
    // Only the owner reaches the relay.
    {"src": ["autogroup:admin"], "dst": ["tag:vps"], "ip": ["tcp:22", "tcp:8080"]},
  ],
  "tests": [
    {"src": "tag:vps", "accept": ["tag:edge:443"], "deny": ["tag:edge:22", "tag:edge-jellyfin:443"]},
  ],
}
```

- `tag:vps` must not be in the `src` of any grant whose `dst` is `*`. `autogroup:member` covers devices of
  users who are direct members `[READ tailscale.com/docs/reference/syntax/policy-file, dst selectors]`;
  tagged devices are not user devices, so a `src: autogroup:member` grant does not include the relay.
  `.github/SECRETS.md` already narrows the allow-all to `autogroup:member`, `tag:k8s`, `tag:k8s-operator`
  `[READ .github/SECRETS.md:73-74]`; check the live policy says the same.
- Reverse direction: those remaining `dst: *` grants still let `tag:k8s` devices reach the relay (on
  tcp 22 and 8080, the only ports its firewall opens on `tailscale0`). To get "nothing reaches the relay
  but the owner", replace `dst: *` for `tag:k8s`/`tag:k8s-operator` with their real destinations; this is
  PR #49's policy work (open decision 5).
- Tag the kiosk `tag:edge` (plan 0003 section 10.4) before the relay goes live: the first grant targets it.
- `[UNVERIFIED]` that the console accepts tags as `tests` destinations (same caveat as plan 0003 section
  9); if it rejects the block, drop it and rely on the policy row of 7.8.

## 4. DNS (decided: DuckDNS)

Owner decision 2026-12-10: a DuckDNS subdomain `<name>.duckdns.org`, one name per service
(`jellyfin.<name>.duckdns.org`), all pointing at the VPS's static IPv4. Sub-names of a DuckDNS domain
resolve to the domain's address `[UNVERIFIED, check with dig]`. Set the address once by hand (DuckDNS web
page or its update URL with `&ip=<vps-public-ip>`); nothing updates it automatically, and ddclient on the
kiosk stays off. An AAAA record for the VPS's IPv6 is optional (open decision 2).

- Certificates stay on the kiosk, dns-01 via lego's `duckdns` provider (`edge_acme_dns_provider`), one
  certificate per service hostname, no wildcard: DuckDNS holds one TXT value per domain at a time.
  lego's DuckDNS provider solves challenges one after another (`DUCKDNS_SEQUENCE_INTERVAL`, default 60 s)
  `[READ github.com/go-acme/lego providers/dns/duckdns/duckdns.toml]`, but per-host certificates avoid
  relying on it. The role issues one certificate per enabled site hostname (done on PR #51, section 5).
- Caveats: a DuckDNS API outage delays a renewal (the daily `lego-renew.timer` retries; Gatus alerts 10 days
  before expiry); some corporate or school filters block dynamic-DNS domains; DuckDNS has no CAA records
  `[UNVERIFIED]` (ADR 0004 consequences).
- Later move to an owned domain on Cloudflare DNS (DNS-only, grey cloud; never proxied: Cloudflare would
  terminate TLS, and its terms restrict video through the CDN `[UNVERIFIED]`): create a zone token with
  Zone:DNS:Edit, put it in `vault_edge_dns_token`, set `edge_acme_dns_provider: cloudflare` and
  `edge_domain`, add A records for each service name to the VPS, update `vps_relay_https_server_names`,
  re-run the kiosk (new certificates) and the relay, then add CAA (`issue "letsencrypt.org;
  validationmethods=dns-01"`).

## 5. Impact on open PRs

This PR stacks on #53 (base `edge/kiosk-edge-production`) and supersedes #55. The list below is what each
other PR had to say or do differently; status as of 2026-12-10 after the follow-up commits on those
branches (#51's change reaches this branch through merges of #51 into #52, #53 and here).

| PR | Change |
|---|---|
| #47 plan + ADR 0003 | **Done on #47.** 3.1: CGNAT confirmed (ONT WAN in 100.64.0.0/10), ISP refuses a public IPv4: the VPS is the way in (ADR 0004), not a fallback. 3.4/open question 2: DuckDNS decided. 10.1: the A record points at the VPS, no ddclient. 10.3 (router forwards): delete; the owner removes the router 443 forwards. 10.9 outside test: through the VPS (section 7.5 here). Section 9: add section 3's grants. Section 12: the VPS item points to ADR 0004; Terraria's "router forward" becomes a `vps_relay_ports` entry. ADR 0003 decision bullet "the router forwards tcp 443 to it" becomes "the VPS relay passes tcp 443 to it over the tailnet"; its threat model gains "not reachable from the internet at IP level". `docs/homelab-brief.md` sentence should name the VPS. Section 6 (switch isolation) still applies unchanged |
| #49 tailnet tags | **Done in #49's description** (the policy lives in the admin console, not the repo). Annotations unchanged. Owner policy steps gain `tag:vps` (tagOwners, grants, tests of section 3) and the reverse-direction narrowing of `dst: *` for `tag:k8s*` |
| #50 | No change (its CI failure is unrelated) |
| #51 `edge_proxy` | `edge_ingress: vps` is added by this PR on top. **Done on #51:** one certificate per service hostname (owner's DuckDNS decision): one lego order and one marker per enabled site instead of one certificate for `edge_domain` plus all sites, and `sites.conf` pointing each server at its own file. README rollback wording (done here for `vps`) |
| #52 enable | `edge_ddns_enabled: false` and `edge_ingress: vps` (done in this PR's inventory). Its owner steps lose the router forward and the "CGNAT check" (answered): **done in #52's description**; code unchanged (its placeholders fail closed) |
| #53 production + firewall | Public `tcp dport 443` becomes 443 from the relay's tailnet address on `tailscale0` (done here under `edge_ingress: vps`). `vault_edge_mgmt_cidrs` still needed (LAN SSH). Its post-run check `curl https://jellyfin.<edge_domain>/` goes through the VPS. **Done in #53's description**; code unchanged |
| #55 VPS fallback (closed) | Superseded: no TLS, no `edge_proxy` and no DNS token on the VPS |

Merge order: #51, #52, #53, this PR, in one sitting. Put the real values (domain, e-mail) on this
branch, the top of the stack: while #52 and #53 merge with their `<placeholders>`, their kiosk deploys
stop at the role's assert (fail closed), so ddclient never points the name at the home line and no
public 443 opens; the deploy after this PR applies the final state. Folding #52, #53 and this PR into one
is equally fine.

## 6. Provider

Default: **IONOS VPS S+, Spain datacenter**: 1 vCPU, 2 GB RAM, 60 GB NVMe, one public IPv4 plus an IPv6
/80, traffic "unlimited up to 1 Gbit/s", about 5 EUR/month without VAT plus 10 EUR setup, monthly, 30-day
refund `[UNVERIFIED: owner's survey, not read by me]`. The relay needs far less (nginx stream is a few MB;
Gatus about 30 MB `[UNVERIFIED]`). Provider-neutral: any Debian VPS with a static public IPv4. Debian 13 is
the tested image; Debian 12 should work (podman 4.3 has no quadlet, which the role does not use)
`[UNVERIFIED]`. Ubuntu is not supported as is: `host_config` fetches Tailscale's apt repo from the
`/debian/` path for every Debian-family host. Rejected: Oracle Cloud Free (Madrid), Hetzner (ADR 0004).

## 7. Owner runbook

Do the steps in order; nothing here is done by an agent.

**7.1 Tailnet policy.** Section 3: `tag:vps` in tagOwners, the grants, the tests. Kiosk tagged `tag:edge`.
Create an auth key: tagged `tag:vps`, pre-approved, not ephemeral, single use.

**7.2 Provision.** IONOS VPS S+ in Spain, Debian 13 (else 12), your SSH public key. In the IONOS panel
firewall allow tcp 22 (bootstrap only), tcp 443, udp 41641 and the enabled game ports `[UNVERIFIED: panel
names and defaults]`. Log in, create your login with sudo, keep root key-only. Note the public IPv4.

**7.3 Bootstrap.**
`ansible-playbook edge-vps.yml --ask-vault-pass -e edge_vps_user=<login> -e ansible_host=<vps-public-ip> -e tailscale_authkey=<key>`
(the relay is still off). Check `tailscale status` on the VPS shows it as `edge-vps` with `tag:vps`.

**7.4 Vault and relay.** `tailscale ip -4` on the VPS into `vault_edge_vps_tailnet_ip`; add
`vault_become_password_edge_vps`, `vault_edge_vps_discord_webhook` (`ansible-vault edit
group_vars/all/vault.yml`). In `inventory.yml` under `edge-vps`: `vps_relay_https_server_names` (the
real `jellyfin.<name>.duckdns.org`), `vps_relay_enabled: true`. Run with `--check --diff`, then for real
(from now on without `-e ansible_host`). Then `vps_relay_firewall_enabled: true`, run, confirm SSH over the
tailnet still works, and close tcp 22 in the IONOS panel. On the VPS: `tailscale ping mini04`; want
"via <ip>:<port>" (direct), not "via DERP".

**7.5 DNS.** Point `<name>.duckdns.org` at the VPS's IPv4; `dig +short jellyfin.<name>.duckdns.org`
from outside. Make sure nothing at home still updates it (ddclient, the router's DDNS client).

**7.6 Kiosk.** Merge the stack (section 5) with the real values on this branch, or run
`ansible-playbook mini04.yml --check --diff --ask-become-pass --ask-vault-pass` first. Staging certificate
first as in plan 0003 (10.5), production after (10.6).

**7.7 Gatus.** healthchecks.io: a check with period 5 min, grace 10 min, notifying Discord; its ping URL
into `vault_edge_vps_heartbeat_url`. `vps_relay_gatus_enabled: true`, run. UI:
`http://edge-vps.<tailnet>.ts.net:8080` from your device. Optional: UptimeRobot HTTPS monitor on the
Jellyfin name.

**7.8 Tests.**

| Test | How | Want |
|---|---|---|
| Outside HTTPS | phone on mobile data: `curl -sI https://jellyfin.<name>.duckdns.org/` and the app | 200/302, Let's Encrypt certificate issued to that name |
| SNI allow-list | `openssl s_client -connect <vps-public-ip>:443` (no name) and `curl -k --resolve other.example:443:<vps-public-ip> https://other.example/` | connection closed, nothing in the kiosk logs |
| Real client IP | `sudo tail /var/log/nginx/edge-jellyfin.log` on the kiosk while the phone loads | the phone's public address, not the relay's |
| PROXY only from the relay | from your Mac on the tailnet: `curl -k --haproxy-protocol https://<kiosk>.<tailnet>.ts.net/` | times out (the kiosk firewall admits 443 from the relay's address only) |
| fail2ban | 6 wrong passwords from the phone | `sudo fail2ban-client status edge-jellyfin-auth` lists it; `cat /etc/nginx/edge/banned.map`; the phone is refused, other clients are not; `sudo fail2ban-client set edge-jellyfin-auth unbanip <ip>` |
| Game port | game deployed and entry enabled: `nc -vz <name>.duckdns.org 7777` from outside, then join; `tailscale ping terraria` on the VPS | connects; direct path, note the latency |
| Gatus alert | `sudo systemctl stop nginx` on the kiosk for 4 minutes | Discord alert after about 3 minutes, a resolved message after start |
| Dead VPS | power the VPS off in the panel (or stop `gatus`) for 20 minutes | healthchecks.io alert in Discord; Jellyfin over the tailnet still works for you |
| Policy | on the VPS: `nc -vz -w3 mini04 22`, `nc -vz -w3 jellyfin 443` | both fail |

**Rollback.** Point the DNS name nowhere (or stop nginx on the VPS): that closes the door. Kiosk:
`edge_enabled: false` or plan 0003's rollback. The VPS holds nothing; deleting it loses nothing.

## 8. Jellyfin for remote friends (owner settings, not config)

- Set a per-user remote ("Internet streaming") bitrate limit for every friend, as plan 0003 section 7
  (8 Mbps). mini01's iGPU cannot hardware-decode HEVC 10-bit, so such remote transcodes are CPU-bound;
  the home upload is the real ceiling (each stream crosses it once, home to VPS).
- Whether Jellyfin classifies friends as remote depends on its Known Proxies / LAN networks settings (PR
  #50's check) `[UNVERIFIED for the relay path]`.
- Abuse and copyright complaints for the public address reach the VPS customer (the owner): Jellyfin stays
  login-only, no public sign-up, no share links, no other app behind the relay without a decision.

## 9. Open decisions

Decided: DNS is DuckDNS (section 4); the provider is IONOS VPS S+ in Spain (section 6).

1. Game tunnel target: the operator Service directly (recommended, 2.3) or via the kiosk. Measured at 7.8.
2. An AAAA record for the VPS's IPv6 (the relay listens on IPv6 already).
3. Gatus probes of tailnet services beyond the public path: each needs a grant for `tag:vps`; recommended
   no.
4. If `tailscale ping terraria` from the VPS stays on DERP: a Tailscale peer relay at home, or accept.
5. Narrowing `dst: *` for `tag:k8s`/`tag:k8s-operator` (section 3), with PR #49.
6. One certificate per hostname in `edge_proxy` (section 5, #51): done on #51.
7. UptimeRobot in addition to the healthchecks.io heartbeat.

## 10. Verification ledger

RAN in Debian 13 containers with systemd (nginx 1.26.3, fail2ban 1.1.0, ansible-core from Debian; lego
and tailscale replaced by stubs; Docker DNS instead of MagicDNS):

- `vps_relay` defaults: `ok=1 changed=0 skipped=1`. Enabled: converges, second run and `--check`
  `changed=0`; `nginx -t` OK; listeners 443 and 7777 (v4+v6), 27015/udp; `inet relay` loads. Asserts stop
  a `<placeholder>` name, `proto: sctp`, port 22; the lock-out guard stops the firewall without a tailnet
  address; `vps_relay_ssh_public` adds public 22.
- With Gatus: podman runs the pinned image under systemd (needs `dbus`, now installed by the role), UI bound
  to the configured address only; rerun `changed=0`.
- `edge_proxy` with `edge_ingress: vps`: converges, idempotent, `nginx -t` OK; firewall rule pinned to the
  relay; asserts stop ddclient on, http-01, an empty relay address, an unknown mode. `direct` renders
  byte-identical to #53.
- End to end (relay container, kiosk container, client container): known SNI reaches the kiosk, which logs
  the client's address; unknown and missing SNI are closed at the relay; a forged PROXY header from a
  non-relay address is ignored; fail2ban `banip` refuses the client through the relay and only that client.

UNVERIFIED: real Tailscale paths (direct vs DERP, latency), real ACME issuance, IONOS specifics (incl. the
public address on the interface for Gatus's probes), DuckDNS
sub-name resolution and CAA, Cloudflare's terms, Debian 12, the nginx-limit-req jail matching a real
limit hit through the relay (the error log does carry the real client address `[RAN]`).
