# lockdown (mini04 only)

Not in `host_config`, which also runs on victus. Runs after `kiosk` (the firewall names its user).

| What | Where on the host |
|---|---|
| Automatic updates (Debian, Tailscale), reboot at 05:30 when needed | `/etc/apt/apt.conf.d/52lockdown-unattended-upgrades` |
| Download at 03:30, install at 04:15 | `apt-daily.timer.d/`, `apt-daily-upgrade.timer.d/` |
| Services restarted after a library update | `/etc/needrestart/conf.d/50-lockdown.conf` |
| Kernel settings, no core dumps | `/etc/sysctl.d/60-lockdown.conf` |
| sshd: keys only, one user, no root, no forwarding | `/etc/ssh/sshd_config.d/00-lockdown.conf` |
| Firewall, **off** by default (`lockdown_firewall_enabled`) | `lockdown-firewall.service`, table `inet lockdown` |

**Do not deploy between 04:15 and 05:45** (mini04's clock): updates and the reboot run then.

The CI deploy key is also limited to tailnet source addresses with no forwarding or terminal
(`host_config_ci_runner_key_options` in `inventory.yml`, applied by `host_config`).

## Firewall

SSH is accepted from `lo` and `tailscale0` only. Root may connect anywhere. Every other user's own
connections are limited to what the rules list (DNS through MagicDNS, apt, time, DHCP, the kiosk to
Grafana, nginx to Jellyfin when `edge_enabled`), so your own user can not reach the internet without
`sudo`. Refused traffic is logged: `journalctl -k | grep lockdown-out`.

The rules do not limit tailnet targets for a user that can reach tailscaled's local socket:
tailscaled, which runs as root, opens the connection for that user. On the `edge/shape-b` branch,
nginx, lego and fail2ban are kept from it by their sandboxes; the kiosk screen by the sandbox of
PR #79 (after a restart of tailscaled, only from the next hourly kiosk restart on). Without such a
sandbox a service can reach it.

A deploy reloads the rules in one step (`systemctl reload`), so there is no moment without them,
and `systemctl stop` or `disable` leaves them loaded. If `lockdown.nft` does not load at boot (for
example a user it names is gone), `lockdown-closed.nft` is loaded instead and the unit shows as
failed: SSH over the tailnet, tailscaled, DNS, time, DHCP and updates keep working, while the kiosk
screen and nginx reach nothing.

It is independent of `edge_proxy`'s `inet edge` table. A packet must pass both, so either, both
or neither can be on. If Tailscale gives Grafana or Jellyfin a new address, run the playbook
again.

To turn it on, at home with a keyboard ready and one SSH session kept open:

1. `sudo systemd-run --on-active=10min --unit=lockdown-undo nft delete table inet lockdown`
2. Set `lockdown_firewall_enabled: true` and deploy.
3. Open a new SSH session, run a `mode=check` deploy, look at the screen.
4. `sudo systemctl stop lockdown-undo.timer` (if locked out, wait 10 minutes; then do not reboot
   before the flag is off again or the rules are fixed: the unit loads them at boot).
5. Reboot once and test again.

Turning the flag off again does **not** unload the rules: also run the two commands below.

## Rollback at the machine's keyboard (Ctrl-Alt-F2)

```sh
sudo systemctl disable lockdown-firewall && sudo nft delete table inet lockdown   # firewall
sudo rm /etc/ssh/sshd_config.d/00-lockdown.conf && sudo systemctl reload ssh     # sshd
nano ~/.ssh/authorized_keys     # delete the restrict,from=... prefix of the CI key line
```

The next deploy puts all of it back unless the change is also reverted in the repository.
