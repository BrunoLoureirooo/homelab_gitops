# edge_proxy role (the kiosk as the internet-facing doorway)

nginx (HTTPS reverse proxy to Jellyfin), lego (Let's Encrypt),
fail2ban, an optional nftables table and optional ddclient. Design, threat model and the
owner's runbook: [`docs/plans/kiosk-edge-doorway.md`](../../../docs/plans/kiosk-edge-doorway.md)
and [ADR 0003](../../../docs/adr/0003-kiosk-edge-doorway.md).

**Off by default.** With the defaults (`edge_enabled: false`) the role does nothing: it is
listed in `ansible/mini04.yml` after `kiosk`, but its only task is skipped, so a deploy run
reports `changed=0`. The owner turns it on, one flag per PR, during the runbook.

## What it does when `edge_enabled` is true

Order matters; a listener never exists without its certificate file.

1. Asserts the settings are real (no `<placeholder>`, vault values present). A premature enable fails closed.
2. Installs `nginx`, `lego`, `fail2ban`, `unattended-upgrades` (security only,
   automatic reboot off), `ddclient` if `edge_ddns_enabled`.
3. Writes `/etc/nginx/nginx.conf` (replaces the package file),
   `/etc/nginx/edge/proxy-common.conf`, and starts nginx with no listeners. nginx starts after `tailscaled`.
4. lego: `/usr/local/sbin/edge-lego run <hostname>|renew` (token read from `/etc/lego/env`, 0600, never
   on a command line), daily `lego-renew.timer`. One certificate per enabled site hostname, no wildcard:
   `/var/lib/lego/certificates/<server_name>.crt`, each server in `sites.conf` uses its own. DuckDNS
   holds one TXT value per domain at a time, so the orders run one after another. A marker file per CA
   and hostname makes flipping `edge_acme_staging` (or adding a site) issue again.
5. Writes the 443 sites (`edge/http.d/sites.conf`). The
   default server rejects the TLS handshake for unknown names.
6. fail2ban jails on the kiosk (`edge-jellyfin-auth`, `nginx-limit-req`, `nginx-botsearch`, `sshd`):
   the Tailscale operator rewrites `X-Forwarded-For`, so Jellyfin cannot ban; this host can.
7. Only with `edge_firewall_enabled`: table `inet edge` (policy drop) loaded by `edge-firewall.service`.

## Variables

All in `defaults/main.yml`, each with its meaning. The vault keys (`vault_edge_tailnet_domain`,
`vault_edge_dns_token`, `vault_edge_mgmt_cidrs`) are read only when `edge_enabled` is true; see
`group_vars/all/vault.yml.example`.

`edge_ddns_zone` is the one addition to the plan's variable list: the Cloudflare zone for
ddclient, empty meaning `edge_domain`.

## Switching things on (owner steps, in the plan's order)

1. `ansible-vault edit group_vars/all/vault.yml` and add the three `vault_edge_*` keys.
2. Set the kiosk's `edge_*` values in `inventory.yml` (the plan's PR-5), then preview:
   `ansible-playbook mini04.yml --check --diff --ask-become-pass --ask-vault-pass`.
3. `edge_acme_staging: false` and `edge_firewall_enabled: true` later (PR-7). The firewall refuses to
   enable with an empty `edge_mgmt_cidrs` (lock-out guard); have a keyboard or the LAN at hand.

## VPS ingress (`edge_ingress: vps`)

The home line is behind CGNAT, so friends arrive through the VPS relay (`roles/vps_relay`,
[`docs/plans/vps-relay.md`](../../../docs/plans/vps-relay.md)). The relay passes TLS through and prepends
a PROXY protocol header; this host still terminates TLS and holds the certificate. With `vps`:

- the 443 listeners take `proxy_protocol`; `real_ip_header proxy_protocol` with `set_real_ip_from` the
  relay's tailnet IPv4 (`vault_edge_vps_tailnet_ip`) only, so logs, rate limits and fail2ban see the
  friend's address and no other sender can set one;
- the web jails ban through fail2ban's `nginx-block-map` action into `/etc/nginx/edge/banned.map`
  (nginx closes the connection, 444): every packet comes from the relay, so an nftables ban would match
  nothing. `sshd` keeps the nftables ban. All web jails share the one file;
- the firewall admits 443 only on `tailscale0` from the relay's address;
- asserts: `edge_ddns_enabled` false (the name points at the VPS), `edge_acme_challenge` dns-01.

`direct` renders exactly what it did before this option existed.

## Rollback

With `edge_ingress: vps`, point the DNS name away from the VPS or stop the relay. With `direct`:
delete the router/modem port forwards: that alone closes the doorway. To stop the services:
`sudo systemctl disable --now nginx fail2ban lego-renew.timer` (and `edge-firewall` if enabled).

## Checks

`nginx -t` (also run by the role before reload), `systemctl is-active nginx fail2ban`,
`sudo fail2ban-client status edge-jellyfin-auth`, `sudo nft list table inet edge`,
`ls /var/lib/lego/certificates/`.

Notes: the login rate limit and the fail2ban filter match `/Users/AuthenticateByName`
case-insensitively (Jellyfin's routes are). The firewall's management set is IPv4 only.
