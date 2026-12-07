# edge_proxy role (the kiosk as the internet-facing doorway)

nginx (HTTPS reverse proxy to Jellyfin, `stream` for game ports), lego (Let's Encrypt),
fail2ban, an optional nftables table and optional ddclient. Design, threat model and the
owner's runbook: [`docs/plans/kiosk-edge-doorway.md`](../../../docs/plans/kiosk-edge-doorway.md)
and [ADR 0003](../../../docs/adr/0003-kiosk-edge-doorway.md).

**Off by default.** With the defaults (`edge_enabled: false`) the role does nothing: it is
listed in `ansible/mini04.yml` after `kiosk`, but its only task is skipped, so a deploy run
reports `changed=0`. The owner turns it on, one flag per PR, during the runbook.

## What it does when `edge_enabled` is true

Order matters; a listener never exists without its certificate file.

1. Asserts the settings are real (no `<placeholder>`, vault values present). A premature enable fails closed.
2. Installs `nginx`, `libnginx-mod-stream`, `lego`, `fail2ban`, `unattended-upgrades` (security only,
   automatic reboot off), `ddclient` if `edge_ddns_enabled`.
3. Writes `/etc/nginx/nginx.conf` (replaces the package file so a `stream {}` block can exist),
   `/etc/nginx/edge/proxy-common.conf`, and starts nginx with no listeners. nginx starts after `tailscaled`.
4. lego: `/usr/local/sbin/edge-lego run|renew` (token read from `/etc/lego/env`, 0600, never on a
   command line), daily `lego-renew.timer`, certificate in `/var/lib/lego/certificates/<edge_domain>.crt`
   covering `edge_domain` and every enabled site name. A marker file per CA and name set makes flipping
   `edge_acme_staging` (or adding a site) issue again.
5. Writes the 443 sites (`edge/http.d/sites.conf`) and game ports (`edge/stream.d/edge.conf`). The
   default server rejects the TLS handshake for unknown names.
6. fail2ban jails on the kiosk (`edge-jellyfin-auth`, `nginx-limit-req`, `nginx-botsearch`, `sshd`):
   the Tailscale operator rewrites `X-Forwarded-For`, so Jellyfin cannot ban; this host can.
7. Only with `edge_firewall_enabled`: table `inet edge` (policy drop) loaded by `edge-firewall.service`.

## Variables

All in `defaults/main.yml`, each with its meaning. The vault keys (`vault_edge_tailnet_domain`,
`vault_edge_dns_token`, `vault_edge_mgmt_cidrs`) are read only when `edge_enabled` is true; see
`group_vars/all/vault.yml.example`. `edge_public_ip_mode` must be `direct`: the VPS mode is not
implemented in this role yet.

`edge_ddns_zone` is the one addition to the plan's variable list: the Cloudflare zone for
ddclient, empty meaning `edge_domain`.

## Switching things on (owner steps, in the plan's order)

1. `ansible-vault edit group_vars/all/vault.yml` and add the three `vault_edge_*` keys.
2. Set the kiosk's `edge_*` values in `inventory.yml` (the plan's PR-5), then preview:
   `ansible-playbook mini04.yml --check --diff --ask-become-pass --ask-vault-pass`.
3. `edge_acme_staging: false` and `edge_firewall_enabled: true` later (PR-7). The firewall refuses to
   enable with an empty `edge_mgmt_cidrs` (lock-out guard); have a keyboard or the LAN at hand.

## Rollback

Delete the router/modem port forwards: that alone closes the doorway. To stop the services:
`sudo systemctl disable --now nginx fail2ban lego-renew.timer` (and `edge-firewall` if enabled).

## Checks

`nginx -t` (also run by the role before reload), `systemctl is-active nginx fail2ban`,
`sudo fail2ban-client status edge-jellyfin-auth`, `sudo nft list table inet edge`,
`ls /var/lib/lego/certificates/`.

Notes: the login rate limit and the fail2ban filter match `/Users/AuthenticateByName`
case-insensitively (Jellyfin's routes are). The firewall's management set is IPv4 only.
