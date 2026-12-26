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
tailscaled, which runs as root, opens the connection for that user. The kiosk's sandbox (a separate
change, PR #79) hides the socket from the screen. Without such a sandbox a service can reach it.

It is independent of `edge_proxy`'s `inet edge` table. A packet must pass both, so either, both
or neither can be on. If Tailscale gives Grafana or Jellyfin a new address, run the playbook
again.

To turn it on, at home with a keyboard ready and one SSH session kept open:

1. `sudo systemd-run --on-active=10min --unit=lockdown-undo systemctl stop lockdown-firewall`
2. Set `lockdown_firewall_enabled: true` and deploy.
3. Open a new SSH session, run a `mode=check` deploy, look at the screen.
4. `sudo systemctl stop lockdown-undo.timer` (if locked out, wait 10 minutes).
5. Reboot once and test again.

Turning the flag off again does **not** unload the rules: also run the command below.

## Rollback at the machine's keyboard (Ctrl-Alt-F2)

```sh
sudo systemctl disable --now lockdown-firewall                                   # firewall
sudo rm /etc/ssh/sshd_config.d/00-lockdown.conf && sudo systemctl reload ssh     # sshd
nano ~/.ssh/authorized_keys     # delete the restrict,from=... prefix of the CI key line
```

The next deploy puts all of it back unless the change is also reverted in the repository.
