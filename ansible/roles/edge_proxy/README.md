# edge_proxy role (mini04 as the public doorway)

nginx (HTTPS reverse proxy to Jellyfin), lego (Let's Encrypt certificates), fail2ban (bans) and an optional
firewall, on mini04. mini04 sits in the DMZ network behind OPNsense. Public traffic arrives only from the VPS
tunnel address.

Design: [ADR 0004](../../../docs/adr/0004-vps-relay.md). Owner steps, checks and undo:
[the runbook](../../../docs/dr/edge-doorway.md). Comments in the code that say "plan N.N" refer to the older
plan in draft PR #47.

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
2. Installs nginx, fail2ban, nftables and unattended-upgrades (Debian and Tailscale updates, reboot at 05:30
   when needed; Debian installs updates after 06:00, so the reboot is the next day).
3. Gets **one wildcard certificate** `*.<domain>` over DNS (port 80 stays closed), with a pinned lego release
   from GitHub at `/usr/local/bin/lego`, checked by sha256. `lego-renew.timer` runs daily. Staging and
   production certificates are kept apart under `/var/lib/lego/`.
4. nginx on 443 takes the friend's address from the VPS's PROXY header, and only from the VPS tunnel
   address. Anything else gets no certificate and no page.
5. fail2ban: wrong logins (`edge-jellyfin-auth`, 5 in 10 minutes, ban 1 hour, longer each time), too many
   requests, and probing bots. Bans are lists that nginx reads, because every packet comes from the VPS. The
   `sshd` jail bans in the firewall.
6. With `edge_firewall_enabled`: table `inet edge` (incoming dropped unless listed): SSH on `tailscale0` only,
   443 from the VPS tunnel address only, udp 41641 for a direct Tailscale path.

## What may pass to Jellyfin

Defined in `templates/nginx.conf.j2`. **Re-check after every Jellyfin update.**

- Plain paths only. Encoded or double slashes, dot segments, `#` and control characters get `400`.
- The first part of the path must be on a list of what friends' apps use.
- Anything but GET, HEAD and OPTIONS needs a listed route: sign in and out, Quick Connect, playback reports,
  played and favourite marks, own settings. No uploads, password or user changes, or deletes.
- Admin routes, the second login route, server configuration and the list of all accounts (`/Users`) are
  refused for every method.

Administer Jellyfin over the tailnet; that path does not go through this nginx.

## Limits

Per client address: 5 logins a minute (bursts of 5 more), 30 requests a second (burst 200), 30 connections.
Request body at most 20 MB.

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
| `edge_rate` | see `defaults/main.yml` | Limits per client address (see below) |
| `edge_log_retention_days` | `14` | Days of logs kept |

## Logs

`/var/log/nginx/edge-jellyfin.log` (requests, without query strings, which can hold tokens),
`jellyfin-login.log`, `limited.log`, and `/var/log/edge-lego.log` (root only; it can hold private names, so do
not paste it anywhere). Tasks that handle secret names hide their output, because the deploy log is public:
if an nginx task fails, run `sudo nginx -t` on mini04.

## Rollback

Turn off the WireGuard instance on OPNsense: that alone closes the doorway. To stop the services, set
`edge_enabled: false` by PR **and** run `sudo systemctl disable --now nginx fail2ban lego-renew.timer` (and
`edge-firewall`, then `sudo nft delete table inet edge`). The flag alone removes nothing.

## Checks

`sudo nginx -t`, `systemctl is-active nginx fail2ban lego-renew.timer`, `systemctl --failed`,
`sudo fail2ban-client status edge-jellyfin-auth`, `sudo nft list table inet edge`,
`sudo ls /var/lib/lego/production/certificates/`.
