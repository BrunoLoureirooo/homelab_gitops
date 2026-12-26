# vps_relay role (the public front door while the home line is behind CGNAT)

A rented VPS that is a stateless layer-4 pipe. Design, threat model and the owner's runbook:
[`docs/plans/vps-relay.md`](../../../docs/plans/vps-relay.md) and [ADR 0004](../../../docs/adr/0004-vps-relay.md).

```text
friend ── 443/tcp ──> VPS nginx stream (SNI allow-list, + PROXY protocol header)
                        └─ tailnet ──> kiosk nginx :443 (TLS, Let's Encrypt, rate limits, fail2ban) ──> Jellyfin
```

There is no certificate, key, password or user data on the VPS: rebuilding it elsewhere is "new VPS,
bootstrap, run the playbook, change one DNS record".

**Off by default.** With the defaults (`vps_relay_enabled: false`) the role does nothing. It runs only from
`ansible/edge-vps.yml`, by hand; no `deploy.yml` job or path selects it.

## What it does when `vps_relay_enabled` is true

1. Asserts the settings are real (no `<placeholder>`, at least one SNI name). With the firewall on it
   refuses to run unless `tailscale ip -4` answers (lock-out guard), unless `vps_relay_ssh_public` is true.
2. Installs `nginx` + `libnginx-mod-stream`, `nftables`, `unattended-upgrades` (security only, reboot at
   05:00 when needed).
3. Writes `/etc/nginx/nginx.conf` with a `stream` block only (nothing listens on 80):
   - 443: `ssl_preread` reads the SNI name; names in `vps_relay_https_server_names` go to the kiosk
     (`vps_relay_https_upstream_host`, MagicDNS) with `proxy_protocol on`; anything else is closed locally.
   - upstreams are resolved per connection through MagicDNS, IPv4 only (the kiosk trusts one IPv4).
4. Only with `vps_relay_firewall_enabled`: table `inet relay` (policy drop) from `relay-firewall.service`:
   public 443/tcp, DHCP; tcp 22 on `tailscale0` only.

## Variables

All in `defaults/main.yml`. Vault keys (`group_vars/all/vault.yml.example`): `vault_edge_tailnet_domain`
(shared with the kiosk) and `vault_become_password_edge_vps`.
The kiosk needs `vault_edge_vps_tailnet_ip`.

## Not ready to run

The playbook runs this role only, and the role does not harden sshd yet. Do not enable it until that
task and the tunnel setup are added.

## Rollback

Point the DNS name back (or nowhere): that alone closes the door. On the VPS:
`sudo systemctl disable --now nginx relay-firewall`. Or delete the VPS: it holds nothing.

## Checks

`sudo nginx -t`, `sudo ss -lntup`, `sudo nft list table inet relay`, `tailscale ping mini04` (want
"direct", not "via DERP"), `tail /var/log/nginx/relay.log`.
