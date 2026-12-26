# vps_relay role (the public front door while the home line is behind CGNAT)

A rented VPS that is a stateless layer-4 pipe. Design, threat model and the owner's runbook:
[`docs/plans/vps-relay.md`](../../../docs/plans/vps-relay.md) and [ADR 0004](../../../docs/adr/0004-vps-relay.md).

```text
friend ── 443/tcp ──> VPS nginx stream (SNI allow-list, + PROXY protocol header)
                        └─ tailnet ──> kiosk nginx :443 (TLS, Let's Encrypt, rate limits, fail2ban) ──> Jellyfin
friend ── game port ─> VPS nginx stream ── tailnet ──> game Service (Tailscale operator, tag:edge-game)
```

There is no certificate, key, password or user data on the VPS: rebuilding it elsewhere is "new VPS,
bootstrap, run the playbook, change one DNS record".

**Off by default.** With the defaults (`vps_relay_enabled: false`) the role does nothing. It runs only from
`ansible/edge-vps.yml`, by hand; no `deploy.yml` job or path selects it.

## What it does when `vps_relay_enabled` is true

1. Asserts the settings are real (no `<placeholder>`, at least one SNI name, game ports tcp/udp and not
   22/443/41641). With the firewall on it refuses to run unless `tailscale ip -4` answers (lock-out guard),
   unless `vps_relay_ssh_public` is true.
2. Installs `nginx` + `libnginx-mod-stream`, `nftables`, `unattended-upgrades` (security only, reboot at
   05:00 when needed), and `podman` + `dbus` if Gatus is on.
3. Writes `/etc/nginx/nginx.conf` with a `stream` block only (nothing listens on 80):
   - 443: `ssl_preread` reads the SNI name; names in `vps_relay_https_server_names` go to the kiosk
     (`vps_relay_https_upstream_host`, MagicDNS) with `proxy_protocol on`; anything else is closed locally.
   - one server per enabled `vps_relay_ports` entry, TCP or UDP, IPv4 and IPv6, no PROXY protocol.
   - upstreams are resolved per connection through MagicDNS, IPv4 only (the kiosk trusts one IPv4).
4. Only with `vps_relay_firewall_enabled`: table `inet relay` (policy drop) from `relay-firewall.service`:
   public 443/tcp, the enabled game ports, udp 41641 (tailscaled, so peers behind hard NAT connect
   directly instead of through DERP), DHCP; tcp 22 (and the Gatus port) on `tailscale0` only.
5. Only with `vps_relay_gatus_enabled`: Gatus (`gatus.service`, podman, host network, image pinned by
   digest). It probes every `vps_relay_https_server_names` entry (status 200 and certificate expiry) and
   every enabled TCP game port through the public name, pings `vault_edge_vps_heartbeat_url` if set, and
   alerts to Discord. Its UI listens on the tailnet address only.

## Variables

All in `defaults/main.yml`. Vault keys (`group_vars/all/vault.yml.example`): `vault_edge_tailnet_domain`
(shared with the kiosk), `vault_become_password_edge_vps`, `vault_edge_vps_discord_webhook`,
`vault_edge_vps_heartbeat_url` (optional). The kiosk needs `vault_edge_vps_tailnet_ip`.

A game port: copy the `terraria` entry in `inventory.yml` under `edge-vps` with `enabled: true` (a list
variable replaces the default as a whole), allow its port for `tag:vps` in the tailnet policy, re-run.

## Bootstrap (once per VPS)

1. Debian 13 (or 12) image with your SSH key; log in, create your login with sudo, leave root key-only.
2. Create a Tailscale auth key tagged `tag:vps` (pre-approved, not ephemeral).
3. `ansible-playbook edge-vps.yml --ask-vault-pass -e edge_vps_user=<login> -e ansible_host=<vps-public-ip> -e tailscale_authkey=<key>`
   (`host_config` installs Tailscale, joins as `edge-vps`, disables SSH passwords).
4. From then on `ansible_host` is the MagicDNS name `edge-vps`. Turn `vps_relay_enabled` and then
   `vps_relay_firewall_enabled` on; close tcp 22 in the provider's panel firewall.

## Rollback

Point the DNS name back (or nowhere): that alone closes the door. On the VPS:
`sudo systemctl disable --now nginx gatus relay-firewall`. Or delete the VPS: it holds nothing.

## Checks

`sudo nginx -t`, `sudo ss -lntup`, `sudo nft list table inet relay`, `tailscale ping mini04` (want
"direct", not "via DERP"), `tail /var/log/nginx/relay.log`, `systemctl is-active gatus`.
