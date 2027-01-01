# vps_relay role (the VPS in front of the home line)

A rented VPS that only relays. The home line is behind the provider's shared address, so friends connect to
the VPS, and the VPS sends their encrypted traffic home through a WireGuard tunnel.

Design: [ADR 0003](../../../docs/adr/0003-vps-relay.md). Owner steps, checks and undo:
[the runbook](../../../docs/dr/edge-doorway.md).

```text
friend -- 443/tcp --> VPS nginx stream (one allowed name, adds the friend's address: PROXY protocol)
                        -- WireGuard (wg0) --> OPNsense --> mini04 nginx :443 (TLS) --> Jellyfin
```

The VPS is **not on the tailnet**. It holds no certificate, TLS key, DNS token or user data.

**Off by default**, also in `inventory.yml`. It runs only from `ansible/edge-vps.yml`, by hand from the owner's
Mac; no workflow runs it.

## Running it

From `ansible/`, with the admin tunnel up:

```bash
ansible-playbook edge-vps.yml --ask-vault-pass --ask-become-pass -e edge_vps_user=<user> \
  -e vps_relay_enabled=true -e vps_relay_firewall_enabled=true
```

- The inventory has `vps_relay_enabled: false`. Without the two `-e` flags (or the same change in the
  inventory) the run does nothing.
- The sudo password is typed at each run. It is not in the vault, because CI can open the vault.
- First install, before the tunnel exists: add `-e ansible_host=<vps-public-ip> -e vps_relay_ssh_public=true`
  and leave the firewall flag out.

## What it does when enabled

1. Hardens SSH first (keys only, no root login) and stops if `sshd -T` says otherwise.
2. Refuses a missing or placeholder setting, a malformed key or address, and switching the firewall on from a
   run that did not come through the tunnel.
3. Installs `nginx` (stream module), `nftables`, `unattended-upgrades` (security updates, reboot at 05:00 when
   needed) and `wireguard-tools`. Turns IPv6 off.
4. WireGuard: makes the VPS private key on the VPS (it never leaves it) and prints the public key. Two peers:
   OPNsense and the Mac. No peer has a fixed endpoint; they call the VPS.
5. nginx on 443: reads the requested name without decrypting. Names in `vps_relay_https_server_names` go to
   mini04; anything else is closed on the VPS. Nothing listens on 80.
6. Limits: 64 connections per client address, 512 in total, 10 s to send the name, 1 h without traffic ends a
   connection.
7. With `vps_relay_firewall_enabled`: the table `inet relay` (input, forward and output all dropped unless
   listed). Public: tcp 443 from the listed countries, udp 51820. SSH and ping only through the tunnel.
   Outgoing towards home: mini04:443 only.
8. Country list (default Portugal and Romania), from RIPE's public file, weekly (`relay-allow4.timer`). Until
   the first refresh has worked, 443 is closed. A list under 80% of the last good one is refused. A failed
   refresh is tried four times, five minutes apart; then the unit shows as failed and the last good list stays.
   `sudo systemctl reset-failed relay-allow4.service` allows a new try by hand.

## Variables

From `defaults/main.yml`. Vault keys: see `group_vars/all/vault.yml.example`.

| Variable | Default | Meaning |
|---|---|---|
| `vps_relay_enabled` | `false` | Master switch. `false`: the role changes nothing |
| `vps_relay_firewall_enabled` | `false` | The VPS firewall. Turn on only from a run through the tunnel |
| `vps_relay_ssh_public` | `false` | First install only: keep tcp 22 open to the internet in the firewall |
| `vps_relay_tunnel_ip` | vault `vault_edge_vps_tunnel_ip` | The VPS's WireGuard address |
| `vps_relay_opnsense_tunnel_ip` | vault `vault_edge_opnsense_tunnel_ip` | OPNsense's WireGuard address |
| `vps_relay_admin_tunnel_ip` | vault `vault_edge_admin_tunnel_ip` | The admin Mac's WireGuard address; the only SSH source |
| `vps_relay_opnsense_pubkey` | vault `vault_edge_opnsense_wg_pubkey` | OPNsense's WireGuard public key |
| `vps_relay_admin_pubkey` | vault `vault_edge_admin_wg_pubkey` | The Mac's WireGuard public key |
| `vps_relay_wg_port` | `51820` | WireGuard UDP port |
| `vps_relay_wg_mtu` | `1412` | Tunnel MTU (largest packet size). Same on all three ends |
| `vps_relay_upstream_ip` | vault `vault_edge_mini04_ip` | mini04's DMZ address |
| `vps_relay_https_upstream_port` | `443` | Port on mini04 |
| `vps_relay_https_server_names` | empty list | Host names that are forwarded. The inventory sets it from the vault |
| `vps_relay_allow_countries` | `[PT, RO]` | Countries whose addresses may open 443 |
| `vps_relay_conn_per_ip` | `64` | Connections at once per client address |
| `vps_relay_conn_total` | `512` | Connections at once, all clients together |
| `vps_relay_log_retention_days` | `7` | Days of nginx logs kept (they hold addresses) |

## Things that bite

- **Never `systemctl reload wg-quick@wg0`.** It removes the private key and the tunnel dies. Use `restart`.
- `systemctl stop relay-firewall` does **not** open the VPS: the rules stay loaded. To really open it:
  `sudo nft delete table inet relay`. To put it back: `sudo systemctl restart relay-firewall`.
- If `relay.nft` does not load, a closed table (admin SSH and WireGuard only) is loaded and the unit fails.
- The nginx config task hides its output, because it would print the secret host name. If it fails, run
  `sudo nginx -t` on the VPS.
- Turning a flag back to `false` removes nothing from the host.

## Rollback

Turn off the WireGuard instance on OPNsense. On the VPS: `sudo systemctl stop nginx`. Or delete the VPS: it
holds nothing that cannot be made again.

## Checks

`sudo nginx -t`, `sudo ss -lntup`, `sudo wg show`, `sudo nft list table inet relay`,
`sudo nft list set inet relay relay_allow4 | head`, `systemctl --failed`, `sudo tail /var/log/nginx/relay.log`.

## New connections

`relay.nft` limits **new** connections; open ones, SSH and WireGuard are not touched.

- Per address, on arrival at 443: `vps_relay_new_conn_per_ip_rate`/`_burst` (20 a second, 100).
- In total, on the way out to mini04: `vps_relay_new_conn_total_rate`/`_burst` (100 a second, 300). nginx opens
  these only after a completed handshake, so faked packets cannot use them up. Over it nginx's connect fails
  and the visitor's connection is closed; during a flood from many real addresses friends are refused too.

`sudo nft list chain inet relay input` and `... output` show the drop counters.
