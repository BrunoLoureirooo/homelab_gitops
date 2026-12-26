# edge_proxy role (the kiosk as the public doorway)

nginx (HTTPS reverse proxy to Jellyfin), lego (Let's Encrypt),
fail2ban and an optional nftables table.

The host sits in a DMZ VLAN routed by a firewall. Public traffic arrives only from the VPS tunnel.
This role does not yet trust the tunnel's PROXY header or limit 443 to the tunnel: a follow-up change
adds both, so do not enable the role before it.

Design, threat model and the
owner's runbook: [`docs/plans/kiosk-edge-doorway.md`](../../../docs/plans/kiosk-edge-doorway.md)
and [ADR 0003](../../../docs/adr/0003-kiosk-edge-doorway.md).

**Off by default.** With the defaults (`edge_enabled: false`) the role does nothing: it is
listed in `ansible/mini04.yml` after `kiosk`, but its only task is skipped, so a deploy run
reports `changed=0`. The owner turns it on, one flag per PR, during the runbook.

## What it does when `edge_enabled` is true

Order matters; a listener never exists without its certificate file.

1. Asserts the settings are real (no `<placeholder>`, vault values present). A premature enable fails closed.
2. Installs `nginx`, `lego`, `fail2ban`, `unattended-upgrades` (Debian's default origins and
   Tailscale; reboots at 05:30, host local time, when an update needs it).
3. Writes `/etc/nginx/nginx.conf` (replaces the package file),
   `/etc/nginx/edge/proxy-common.conf`, and starts nginx with no listeners. nginx starts after `tailscaled`.
4. lego (dns-01 only, so port 80 stays closed): `/usr/local/sbin/edge-lego run <hostname>|renew` (token read from `/etc/lego/env`, 0600, never
   on a command line), daily `lego-renew.timer`. One certificate per enabled site hostname, no wildcard:
   `/var/lib/lego/certificates/<server_name>.crt`, each server in `sites.conf` uses its own. DuckDNS
   holds one TXT value per domain at a time, so the orders run one after another. A marker file per CA
   and hostname makes flipping `edge_acme_staging` (or adding a site) issue again.
5. Writes the 443 sites (`edge/http.d/sites.conf`). The
   default server rejects the TLS handshake for unknown names.
6. fail2ban jails on the kiosk (`edge-jellyfin-auth`, `nginx-limit-req`, `nginx-botsearch`, `sshd`):
   the Tailscale operator rewrites `X-Forwarded-For`, so Jellyfin cannot ban; this host can.
7. Only with `edge_firewall_enabled`: table `inet edge` (policy drop) loaded by `edge-firewall.service`.
   SSH is accepted on `tailscale0` only.

## Variables

All in `defaults/main.yml`, each with its meaning. The vault keys (`vault_edge_domain`,
`vault_edge_acme_email`, `vault_edge_dns_token`, `vault_edge_tailnet_domain`) are read only when
`edge_enabled` is true; see `group_vars/all/vault.yml.example`. `edge_acme_dns_provider` is
`duckdns` (default) or `cloudflare`.

## Switching things on (owner steps, in the plan's order)

1. `ansible-vault edit group_vars/all/vault.yml` and add the four `vault_edge_*` keys.
2. Set `edge_enabled: true` for the kiosk in `inventory.yml` (the plan's PR-5), then preview:
   `ansible-playbook mini04.yml --check --diff --ask-become-pass --ask-vault-pass`.
3. `edge_acme_staging: false` and `edge_firewall_enabled: true` later (PR-7). With the firewall on,
   SSH works over Tailscale only: check that first, and have a keyboard for the host at hand.

## Rollback

Disable the VPS tunnel on the firewall: that alone closes the doorway. To stop the services:
`sudo systemctl disable --now nginx fail2ban lego-renew.timer` (and `edge-firewall` if enabled).

## Checks

`nginx -t` (also run by the role before reload), `systemctl is-active nginx fail2ban`,
`sudo fail2ban-client status edge-jellyfin-auth`, `sudo nft list table inet edge`,
`ls /var/lib/lego/certificates/`.

Notes: the login rate limit and the fail2ban filter match `/Users/AuthenticateByName`
case-insensitively (Jellyfin's routes are).
