# edge_proxy role (mini04 as the public doorway)

nginx (HTTPS reverse proxy to Jellyfin), lego (Let's Encrypt certificates), fail2ban (bans) and an optional
firewall, on mini04. mini04 sits in the DMZ network behind OPNsense. Public traffic arrives only from the VPS
tunnel address.

Design: [ADR 0003](../../../docs/adr/0003-vps-relay.md). Owner steps, checks and undo:
[the runbook](../../../docs/dr/edge-doorway.md). Updates, kernel settings and sshd on mini04 come from the
[lockdown role](../lockdown/README.md), not from here.

**Off by default.** `ansible/mini04.yml` lists the role, but with `edge_enabled: false` it changes nothing.
**Every merge that touches it is applied to mini04 by the Deploy workflow**, so switch things on one flag per
PR.

## Before enabling it

1. The vault keys `vault_edge_domain`, `vault_edge_jellyfin_host`, `vault_edge_acme_email`,
   `vault_edge_tailnet_domain` and `vault_edge_vps_tunnel_ip`.
2. The DNS token, by hand, on mini04 (never in the vault or GitHub):
   `sudo install -D -m 600 /dev/null /etc/lego/env`, then `sudoedit /etc/lego/env`, one line
   `CLOUDFLARE_DNS_API_TOKEN=<token>`. The role checks owner and mode and never reads it.
3. A tailnet policy that lets mini04 (`tag:edge`) reach the Jellyfin proxy on tcp 443.

## What it does when `edge_enabled` is true

1. Refuses missing or placeholder settings, a site name that is not exactly one label under the domain, a
   missing token file, and (with the firewall flag) a host without a Tailscale address.
2. Installs nginx, fail2ban, nftables and logrotate.
3. Gets **one wildcard certificate** `*.<domain>` over DNS (port 80 stays closed). lego is release 5.10.3 from
   GitHub, at `/usr/local/bin/lego`, checked by sha256. **Nothing updates it: a new version is a PR by hand**
   (runbook, "lego update"). `lego-renew.timer` runs daily. Staging and production certificates are kept apart
   under `/var/lib/lego/`.
4. nginx on 443 takes the friend's address from the VPS's PROXY header, and only from the VPS tunnel
   address. Anything else gets no certificate and no page.
5. fail2ban: wrong logins (`edge-jellyfin-auth`, 5 in 10 minutes, ban 1 hour, longer each time), too many
   requests (`nginx-limit-req`) and probing bots (`nginx-botsearch`). Every packet comes from the VPS, so a
   firewall ban would match nothing: the bans are lists in `/etc/nginx/edge/bans/`, one file per jail, that
   nginx reads. **The `sshd` jail is off.**
6. Puts the three programs in systemd sandboxes (below).
7. Rotates the nginx logs daily, and within the hour once one is over 200 MB.
8. With `edge_firewall_enabled`: the host firewall (below).

## Sandboxes

| Service | What it cannot do |
|---|---|
| nginx (`nginx.service.d/harden.conf`) | Write outside its logs, `/var/lib/nginx` and `/run`; read the DNS token or SSH settings; reach tailscaled's socket or D-Bus (no local sockets at all); gain privileges |
| fail2ban (`fail2ban.service.d/harden.conf`) | Use the network; write outside the ban lists, its database and `/var/log`; see other services' sockets under `/run`; read the certificate key or the hidden host name |
| lego (`lego-renew.service`) | Write outside `/var/lib/lego` and its log; use local sockets (tailscaled, D-Bus, systemd); read `/etc/nginx/edge` or SSH settings |

The sandboxes, not the lockdown firewall, keep these three from tailscaled's socket, through which any
connection could be opened.

## Host firewall

Table `inet edge`, incoming only: everything is dropped except replies, loopback, IPv6 neighbour discovery,
SSH on `tailscale0`, 443 from the VPS tunnel address, udp 41641 (a direct Tailscale path) and DHCP replies.

- A changed table is loaded by a reload, in one step: there is no moment without rules.
- `systemctl stop` or `disable` of `edge-firewall` leaves the rules loaded. To really open the host:
  `sudo nft delete table inet edge`. The next deploy with the flag on loads it again.
- If `edge.nft` does not load at boot, `edge-closed.nft` is loaded (SSH over the tailnet and Tailscale's port;
  443 closed) and the unit shows as failed.

## What may pass to Jellyfin

Defined in `templates/nginx.conf.j2`. **Re-check after every Jellyfin update.**

- Plain paths only. Encoded or double slashes, dot segments, `#` and control characters get `400`.
- The first part of the path must be on a list of what friends' apps use.
- Anything but GET, HEAD and OPTIONS needs a listed route: sign in and out, Quick Connect, playback reports,
  played and favourite marks, own settings. No uploads, password or user changes, or deleting of media.
- Admin routes, the second login route, server configuration and the list of all accounts (`/Users`) are
  refused for every method.
- Anything by genre, studio, person or artist name, or by year, is refused for everyone, signed in or not.
  The lists, `/Artists/AlbumArtists`, `InstantMix?id=` and `/Artists/<id>/Similar` stay.
- `studios=` and `artists=` in a query are refused, in any spelling, and so is a parameter name with anything
  but letters, digits, `_ . - $ [ ]` (the id forms `studioIds`, `artistIds`, `genreIds` stay).
- `/Playback/BitrateTest` passes only up to 3000000 bytes, the largest the web client asks for.

Administer Jellyfin over the tailnet; that path does not go through this nginx.

## The login check

With `edge_require_login` nginx passes a request only after Jellyfin's `/Users/Me` accepted its login
(`auth_request`); a yes is remembered for 10 seconds, so a sign-out takes up to about 11. API keys get `403`.
`500` means the check could not be made (Jellyfin unreachable). Without a login only these answer: `/`, `/web`,
`/health`, `System/Info/Public`, `Branding`, `Users/Public`, `UserImage`, Quick Connect, the login routes and
pictures by id. **Re-check that list at each Jellyfin upgrade** (`templates/sites.conf.j2`, "BEFORE LOGIN").

`edge_stream_requires_login: false` also lets static direct play through without a login: `GET` and `HEAD` of
`/Videos|Audio/<id>/stream[.ext]` with `static=true` and only the parameters `mediaSourceId`, `playSessionId`,
`deviceId`, `tag`, `container`. A request with a token is still checked. Needed, by reading their source (not
tested), for Jellyfin for Android TV, Findroid and external players. The Chromecast receiver sends `api_key`,
which Jellyfin 12.4 ignores by default, so this switch does not help it. Disc folders (`BDMV`, `VIDEO_TS`) are
never served statically: such a request starts FFmpeg, so keep the switch `true` if the library has any.

`edge_require_login: false` turns the check off, except for stream requests that are not static direct play.

## Limits

Per client address: 5 logins a minute (bursts of 5 more), 30 requests a second (burst 200), 100 requests in flight
(HTTP/2 counts each; one connection carries at most 24, the browser queues the rest).
New Quick Connect codes: 5 a minute (burst 10).
Request body at most 20 MB. A ban hits everyone behind that public address.

**Backstop for the whole server,** for a hacked VPS that invents addresses: 400 requests in flight (HTTP/2
counts each) and 300 a second. Over the rate, up to 2000 pass at once, further ones wait, and only past 20000
queued is one refused (which would count towards `nginx-limit-req`). In flight over 400 gets `429` and counts
for no ban. Sizing, from a browser run with a transcode: one client peaked at 116 requests in one second and
averaged at most 13 a second over 10 seconds, so ten friends stay under both.

## Variables

From `defaults/main.yml`. Vault keys: see `group_vars/all/vault.yml.example`.

| Variable | Default | Meaning |
|---|---|---|
| `edge_enabled` | `false` | Master switch. `false`: the role changes nothing |
| `edge_firewall_enabled` | `false` | mini04's own firewall. Turn on last |
| `edge_domain` | vault `vault_edge_domain` | The public domain. The certificate is `*.<domain>` |
| `edge_acme_email` | vault `vault_edge_acme_email` | Let's Encrypt account e-mail |
| `edge_acme_dns_provider` | `cloudflare` | How lego proves the domain: `cloudflare` or `duckdns` |
| `edge_lego_version` | `5.10.3` | lego release that is installed |
| `edge_lego_sha256` | see `defaults/main.yml` | Checksum of that release per CPU type |
| `edge_vps_tunnel_ip` | vault `vault_edge_vps_tunnel_ip` | The only address that may reach 443 |
| `edge_acme_staging` | `true` | `true`: Let's Encrypt's test service |
| `edge_tailnet_domain` | vault `vault_edge_tailnet_domain` | Your tailnet's name |
| `edge_http_sites` | see `defaults/main.yml` | The sites: name, public host name, tailnet target and port |
| `edge_rate` | see `defaults/main.yml` | Limits per client address and for the whole server (see below) |
| `edge_require_login` | `true` | Only a valid user login passes (see "The login check") |
| `edge_stream_requires_login` | `true` | `false`: static direct play passes without a login |
| `edge_log_retention_days` | `14` | Days of logs kept |

## Logs

`/var/log/nginx/edge-jellyfin.log` (requests, without query strings, which can hold tokens),
`jellyfin-login.log`, `limited.log`, and `/var/log/edge-lego.log` (root only; it can hold private names, so do
not paste it anywhere). Tasks that handle secret names hide their output, because the deploy log is public:
if an nginx task fails, run `sudo nginx -t` on mini04.

## Rollback

Turn off the WireGuard instance on OPNsense: that alone closes the doorway. To stop the services, set
`edge_enabled: false` by PR **and** run `sudo systemctl disable --now nginx fail2ban lego-renew.timer`. For
the firewall: `sudo systemctl disable edge-firewall`, then `sudo nft delete table inet edge`. The flags alone
remove nothing.

## Checks

`sudo nginx -t`, `systemctl is-active nginx fail2ban lego-renew.timer`, `systemctl --failed`,
`sudo fail2ban-client status edge-jellyfin-auth`, `sudo nft list table inet edge`,
`sudo ls /var/lib/lego/production/certificates/`.
