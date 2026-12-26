# Public doorway: friends reach Jellyfin through the VPS

```text
friend -- tcp 443 --> VPS -- WireGuard --> OPNsense -- DMZ --> mini04 (nginx) -- Tailscale --> Jellyfin
```

Why it is built this way: [ADR 0003](../adr/0003-vps-relay.md). The two Ansible roles:
[vps_relay](../../ansible/roles/vps_relay/README.md), [edge_proxy](../../ansible/roles/edge_proxy/README.md).

Last tested: never. This runbook was written from the code before the first real install. Correct it as you go.

**Never merge or run a deploy between 04:15 and 05:45** (mini04's clock): updates and its reboot run then.

**How to use it.** Do the steps in order. Each step has **Do**, **Check** and **Undo**. If a check fails, stop.
Do not go on with a failed check.

Words used here: **tailnet** = your private Tailscale network. **WireGuard** = the VPN between VPS and home.
**DMZ** = a separate home network for the one exposed machine (mini04). **vault** =
`ansible/group_vars/all/vault.yml`, the encrypted settings file.

## Placeholders

Replace these everywhere. Never write the real values into this repository, an issue or a PR: it is public.

| Placeholder | Meaning |
|---|---|
| `<domain>` | your public domain (like example.com) |
| `<jellyfin-name>` | the full name friends type: `<word>-<word>.<domain>` |
| `<vps-public-ip>` | the VPS's public IPv4 address |
| `<user>` | your login on the VPS |
| `<mini04-user>` | your login on mini04 |
| `<vps-tunnel-ip>`, `<opnsense-tunnel-ip>`, `<mac-tunnel-ip>` | the three WireGuard addresses (same small `/29` range, not used anywhere else, not in Tailscale's range, 100.64 to 100.127) |
| `<mini04-ip>` | mini04's address in the DMZ |

## Close it now

Unplugging mini04 is the sure stop. Closing the VPS is the next. Any one of 1 to 3 closes the door to friends.

| # | What | Where | Note |
|---|---|---|---|
| 1 | **Unplug mini04's network cable.** Label it now | at home | Seconds. The sure one: needs no login and no working software. The dashboard screen stops updating |
| 2 | Close the VPS: remove the tcp 443 rule, or power it off | VPS provider's panel | Also works when home is down. Removing the rule may leave open streams running; powering off does not |
| 3 | VPN > WireGuard > Instances > turn off the doorway instance > Apply | OPNsense page | About a minute, also from away. Open streams die. Do **not** only disable the pass rule: open connections can live on |
| 4 | `sudo systemctl stop nginx` | on the VPS (needs the admin tunnel) | |
| 5 | Delete the DNS record | DNS provider | Slow: old answers stay cached. Do it too, but not alone |

None of these stops a hacked Jellyfin from talking out. #76 limits what it can reach. If you suspect Jellyfin,
also stop it through git: set `replicas: 0` in `talos/manifests/jellyfin/deployment.yaml` by PR, merge, and sync
the `jellyfin` app.

Turn the door on again by undoing what you did. After turning WireGuard on, allow about 2 minutes.

## The login check

nginx on mini04 asks Jellyfin (`/Users/Me`) whether the login of a request is valid, and passes nothing else
on. Without a login only this answers: the web client's files, `/health`, what the login page shows, login and
Quick Connect, and pictures by id. API keys (Jellyseerr, the arr apps) never work from outside.

| Switch (`edge_proxy` defaults) | Default | `false` means |
|---|---|---|
| `edge_require_login` | `true` | Jellyfin alone decides; it hands a file to anyone who knows its id. Only a stream request that is not static direct play is still checked |
| `edge_stream_requires_login` | `true` | Static direct play (`/Videos` or `/Audio/<id>/stream?static=true`) passes without a login. Nothing else changes |

- With both `true`, direct play fails in apps that ask for the file without a token: Jellyfin for Android TV,
  Findroid and external players. To allow them, set `edge_stream_requires_login: false` by PR. **Do not** if
  the library has disc folders (`BDMV`, `VIDEO_TS`): for those a stranger who knows the id starts FFmpeg.
- The Chromecast receiver sends its token as `api_key`, which Jellyfin 12.4 ignores by default. Expect it to
  fail at the edge with the switches in either position, except with `edge_require_login: false`.
- All of this about apps is **by reading their source, not tested**. Step 14 tests the real ones.
- `500` from the doorway = the check could not be made: Jellyfin or the path to it is down.
- After a sign-out the old token can still pass the edge for up to about 11 seconds.
- Pictures by genre, studio, person or artist name are refused for everyone: Jellyfin creates a folder for
  every unknown name. The web client asks by id.
- A ban is per address. A friend who shares one public address with an attacker is banned with them.
- **At each Jellyfin upgrade,** check the list of routes that answer without a login again.
- Anything by name (`/Studios/<name>` and the like, `/Years/<year>`) is refused too, not only pictures.
  New Quick Connect codes: 5 a minute per address (burst 10). `/Playback/BitrateTest`: at most 3000000 bytes.
- The VPS drops **new** connections to 443 over 20 a second per address (burst 100), and opens at most 100 a
  second to mini04 (burst 300; only completed handshakes count, so faked packets cannot use it up). Open
  connections, SSH and WireGuard are not affected.
- A query with `studios=` or `artists=`, or with a parameter name that is not plain, is refused: for those
  Jellyfin creates the names it does not know.

**Known limits** (not fixed): a signed-in friend can read the file path of a film (Jellyfin's own
behaviour). The doorway does not limit transcodes: the account settings in step 2 do. A flood from very many real
addresses, or of fake ones filling the VPS's connection table, can still keep new visitors out; mini04
stays usable.

## 0. Before you start

Tick all of these.

- [ ] A backup of OPNsense (System > Configuration > Backups) and of the vault file. Open both once.
- [ ] A second factor on: GitHub, Tailscale, the DNS provider, the VPS provider, and the e-mail that can
      reset them. Recovery codes on paper.
- [ ] The vault passphrase is long and random (20 characters or more). The encrypted vault is public, so only
      the passphrase protects it.
- [ ] OPNsense is up to date, and any temporary firewall rule is deleted (above all any rule that lets the
      WAN side in).
- [ ] You can reach the OPNsense page from away (over the tailnet). Without this, kill switch 3 works only at
      home.
- [ ] mini04 is up to date: `sudo apt update && sudo apt full-upgrade`, then reboot.
- [ ] A keyboard you can plug into mini04, and a screen on it (needed for step 12).
- [ ] mini04 is plugged into the DMZ network and still shows its dashboard.
- [ ] Your domain's DNS is at Cloudflare, with auto-renew on.
- [ ] On the Mac: this repository, Ansible, and `brew install wireguard-tools`. In `ansible/`:
      `ansible-galaxy install -r requirements.yml`.

All `ansible-playbook` commands below run from the `ansible/` folder of a checkout of `main`.

## 1. Merge the code. The doorway stays off

**Do.** Merge in this order, waiting for a green deploy (or checks) after each:

1. #77 (fixed versions for the deploy tools). It deploys nothing: run "Deploy" for `mini04` in `check` mode once.
2. #50 (Jellyfin settings check)
3. #78 (monitoring, switched off)
4. #81 (no private names in deploy logs). Do the owner steps in its description, the first one before merging.
5. #79 (kiosk sandbox)
6. #80 (mini04 lockdown)
7. #76 (NetworkPolicies). Merging starts a Talos deploy that waits for approval: reject it, then follow
   `docs/dr/network-policies.md`.
8. The combined doorway PR (branch `edge/shape-b`).

#51 is **not** merged by itself: the combined PR holds it.

#79, #80 and the combined PR change mini04 as soon as they merge (the screen's sandbox, updates, SSH settings).
After each, check `ssh <mini04-user>@mini04` and the dashboard screen.

Close #47, #51, #52, #53 and #66 without merging: the combined PR replaces them.

**Check.** Each "Deploy" run in GitHub Actions is green. The run after the last merge shows the `edge_proxy`
tasks as skipped. The dashboard screen still works.

**Undo.** Revert the merge commit. Files and settings that a role already put on mini04 stay: see the role's
README.

## 2. Lock Jellyfin in

Strangers' requests end at Jellyfin, so limit it first.

**Do.**

1. Finish `docs/dr/network-policies.md` (it arrived with #76, step 1): enforcement and the `jellyfin` sync. It
   stops the Jellyfin pod from opening connections to your other apps.
2. In Jellyfin's admin page:

   | Setting | Value |
   |---|---|
   | Networking > Known proxies | the cluster's pod range |
   | Networking > Local networks | only your own devices' tailnet addresses (and the home network if a TV uses it). Never mini04, never the pod range, never the whole tailnet range (100.64 to 100.127) |
   | Networking > Allow remote connections | on |
   | Your admin account | remote connections off, hidden from the login screen, name hard to guess, long password |
   | Every account | "Hide this user from login screens" on |
   | Friends' accounts | not admin, only the libraries they need, no deleting, no Live TV management, remote bitrate limit (start with 8 Mbps), at most 2 sessions, "Allow video playback that requires transcoding" off unless a device needs it (the doorway has no limit for transcodes) |
   | Failed logins before lockout | 10 |
   | API keys and plugins | delete what you do not use |

   Do the Mac or the iPhone use IPv6 on the tailnet? Then add their tailnet IPv6 addresses to Local networks
   too, or the admin account is refused from them. Known proxies stays the pod range.

3. Make a **test account** for yourself: a friend account that can only watch.

**Quick Connect:** only approve a code that you can read on your own TV or device, never one somebody sends
you. Whoever's code you approve gets your account. Keep remote connections off for the admin account: a token
of it is then useless through the doorway.

**Check.**

- The policy blocks (this must time out):
  `kubectl -n homeserver exec deploy/jellyfin -- curl -m 5 http://grafana.monitoring.svc.cluster.local:3000`
- The settings check (#50) prints no `FAIL`. If you added tailnet IPv6 addresses to Local networks, it also
  needs `JF_DOORWAY_IP6`:
  `JF_POD_CIDR=<pod-range> JF_DOORWAY_IP=<mini04-tailnet-ip> JF_DOORWAY_IP6=<mini04-tailnet-ipv6> talos/scripts/jellyfin-edge-check.sh`
  Without IPv6 entries:
  `JF_POD_CIDR=<pod-range> JF_DOORWAY_IP=<mini04-tailnet-ip> talos/scripts/jellyfin-edge-check.sh`
- Playing a video, Jellyseerr sign-in and refreshing one title's metadata still work.

**Undo.** The policy: see `docs/dr/network-policies.md`, "Undo". The settings: set them back in the page.

## 3. The name and the DNS rules

**Do.**

1. Pick two random words. `<jellyfin-name>` is `<word>-<word>.<domain>`. Keep it in your password manager.
   It is a secret. Make **no DNS record for it yet**, and never a wildcard record (`*.<domain>`).
2. In the Cloudflare zone: turn **Universal SSL off** (it silently adds its own CAA records, which would undo
   the next point), turn DNSSEC on, and turn on **Certificate Transparency Monitoring** with your e-mail.
3. Add two CAA records on the domain itself (name `@`). CAA says who may issue certificates for it:

   | Tag | Value |
   |---|---|
   | `issue` | `;` (nobody may issue single-name certificates) |
   | `issuewild` | `letsencrypt.org; validationmethods=dns-01` |

4. Create an API token with **Zone / Zone / Read** and **Zone / DNS / Edit**, limited to this one zone. Keep
   it in your password manager. It goes onto mini04 by hand in step 5, never into the vault or GitHub.

**Check.** `dig +short CAA <domain>` shows exactly your two records.

**Undo.** Delete the records and the token.

## 4. Keys and vault

**Do.**

1. On the Mac, make its WireGuard key:

   ```bash
   mkdir -p ~/.config/edge-vps && cd ~/.config/edge-vps
   (umask 077; wg genkey > mac.key); wg pubkey < mac.key     # prints the Mac's PUBLIC key
   ```

2. On OPNsense: VPN > WireGuard > Instances > **+** (turn on *advanced mode*). Name `edgevps`, press
   **Generate new keypair**, listen port `51820`, MTU `1412`, tunnel address `<opnsense-tunnel-ip>/29`,
   **Gateway empty**, peers empty. Save. Do **not** turn WireGuard on yet. Copy the **public** key.
3. Add the keys below to the vault (`ansible-vault edit group_vars/all/vault.yml`). The names and hints are in
   `group_vars/all/vault.yml.example`.

   | Vault key | Value |
   |---|---|
   | `vault_edge_domain` | `<domain>` |
   | `vault_edge_jellyfin_host` | `<jellyfin-name>` |
   | `vault_edge_acme_email` | your e-mail for Let's Encrypt |
   | `vault_edge_tailnet_domain` | your tailnet's name (may exist already) |
   | `vault_edge_vps_tunnel_ip` | `<vps-tunnel-ip>` |
   | `vault_edge_opnsense_tunnel_ip` | `<opnsense-tunnel-ip>` |
   | `vault_edge_admin_tunnel_ip` | `<mac-tunnel-ip>` |
   | `vault_edge_mini04_ip` | `<mini04-ip>` |
   | `vault_edge_opnsense_wg_pubkey` | OPNsense's public key |
   | `vault_edge_admin_wg_pubkey` | the Mac's public key |

4. Choose a new, unique **sudo password for the VPS**. It goes into your password manager only. It is **not**
   a vault value: GitHub Actions can open the vault. Every VPS run asks for it (`--ask-become-pass`).
5. Commit the edited (still encrypted) vault in a PR and merge it.

**Check.** `head -1 group_vars/all/vault.yml` starts with `$ANSIBLE_VAULT`. The deploy run is green.

**Undo.** Revert the PR. Delete the OPNsense instance and `mac.key`.

## 5. Prepare mini04

**Do.**

1. OPNsense: give mini04 a fixed address (DHCP reservation) in the DMZ: `<mini04-ip>`. Restart mini04.
2. On mini04, write the DNS token file (root only, so the token never reaches the shell history):

   ```bash
   sudo install -D -m 600 /dev/null /etc/lego/env
   sudoedit /etc/lego/env
   ```

   One line: `CLOUDFLARE_DNS_API_TOKEN=<token>`

**Check.** On mini04: `ip -br -4 addr` shows `<mini04-ip>`, and
`sudo stat -c '%U %a %s' /etc/lego/env` shows `root 600` and a size above 0.

**Undo.** `sudo rm /etc/lego/env`. Remove the reservation.

## 6. Create the VPS and run the first install

**Do.**

1. Order a small VPS with **Debian 13** and your SSH public key.
2. In the provider's panel firewall allow **only tcp 22 and udp 51820**. Remove any default 80, 443, 8443.
3. Open the provider's web console (works without the network). Create `<user>` with sudo, your SSH key, and
   **the sudo password from step 4**. Keep this console login: it is your way back in.
4. From the Mac, `ssh <user>@<vps-public-ip>`. Compare the host key fingerprint with the console
   (`ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub`) before you accept it.
5. Run the first install through the public address:

   ```bash
   ansible-playbook edge-vps.yml --ask-vault-pass --ask-become-pass -e edge_vps_user=<user> \
     -e ansible_host=<vps-public-ip> -e vps_relay_enabled=true -e vps_relay_ssh_public=true
   ```

   The inventory has the VPS switches **off**. Without `-e vps_relay_enabled=true` the run does nothing.

**Check.**

- The run ends without failures and prints `VPS WireGuard public key: ...`. Note it for step 7.
- On the VPS: `sudo sshd -T | grep -E '^(passwordauthentication|permitrootlogin)'` shows `no` twice.
- `systemctl is-active wg-quick@wg0 nginx` shows `active` twice.

**Undo.** Delete the VPS. It holds nothing you need.

## 7. Admin tunnel, then lock the VPS

**Do.**

1. On the Mac, create `~/.config/edge-vps/edgevps.conf` (`chmod 600`):

   ```ini
   [Interface]
   PrivateKey = <content of mac.key>
   Address = <mac-tunnel-ip>/32
   MTU = 1412

   [Peer]
   PublicKey = <VPS public key from step 6>
   AllowedIPs = <vps-tunnel-ip>/32
   Endpoint = <vps-public-ip>:51820
   ```

2. Start it when you work on the VPS, stop it after:

   ```bash
   sudo wg-quick up ~/.config/edge-vps/edgevps.conf
   sudo wg-quick down ~/.config/edge-vps/edgevps.conf      # when done
   ```

3. `ssh <user>@<vps-tunnel-ip>` once, and accept the same host key as in step 6. If it does not connect with
   Tailscale on, turn Tailscale off for the session.
4. Run again, through the tunnel, now with the firewall:

   ```bash
   ansible-playbook edge-vps.yml --ask-vault-pass --ask-become-pass -e edge_vps_user=<user> \
     -e vps_relay_enabled=true -e vps_relay_firewall_enabled=true
   ```

   This is the normal command for every later VPS run. Add `--check --diff` to preview.
5. In the provider's panel remove tcp 22.

**Check.**

- `ssh <user>@<vps-tunnel-ip>` works. `ssh -o ConnectTimeout=10 <user>@<vps-public-ip>` times out.
- The provider's web console login works. Test it now, not on the day you need it.
- On the VPS: `systemctl --failed` lists nothing, and
  `sudo nft list set inet relay relay_allow4 | head` shows many address ranges (the country list). An empty set
  means tcp 443 is closed to everyone. A failed download is tried four times, five minutes apart, before the
  unit shows as failed: wait 20 minutes before you look for the cause (`sudo journalctl -u relay-allow4`).
- A second run of the command above reports `changed=0`.

**Undo.** In the web console: `sudo nft delete table inet relay` and `sudo systemctl disable relay-firewall`.
Note: `systemctl stop relay-firewall` does **not** open the VPS. The rules stay loaded.

## 8. Connect OPNsense to the VPS

Menu names can differ a little between OPNsense versions.

**Do.**

1. **Aliases** (Firewall > Aliases, type Host): `EDGE_VPS` = `<vps-tunnel-ip>`, `MINI04` = `<mini04-ip>`.
2. **Peer** (VPN > WireGuard > Peers > **+**):

   | Field | Value |
   |---|---|
   | Name | `vps` |
   | Public key | the VPS public key |
   | Pre-shared key | empty |
   | Allowed IPs | `<vps-tunnel-ip>/32` (only this: it is the lock) |
   | Endpoint address / port | `<vps-public-ip>` / `51820` |
   | Instances | `edgevps` |
   | Keepalive interval | `25` |

3. **Interface** (Interfaces > Assignments > **+**): the WireGuard device of `edgevps`, description `EDGEVPS`,
   enable and lock it. No IP configuration. "Block private networks" **off**. If the device is not listed yet,
   first add a block-all rule on the **WireGuard (Group)** tab, turn WireGuard on, assign the interface, then
   remove that group rule.
4. **Rules** on `EDGEVPS`. Create the block rule first.

   | | Block rule | Pass rule |
   |---|---|---|
   | Enabled | yes | **no, until step 9** |
   | Sequence | 200 | 100 |
   | Action | Block | Pass |
   | Direction, Quick | In, yes | In, yes |
   | Version, protocol | IPv4+IPv6, any | IPv4, TCP |
   | Source | any | `EDGE_VPS` |
   | Destination, port | any | `MINI04`, `443` |
   | Log | **yes** | yes |
   | Description | `edge: block all from VPS` | `edge: VPS to mini04 443` |

5. Check by eye: the **Floating** and **WireGuard (Group)** rule tabs hold nothing that could match this
   traffic; there is no port forward (Destination NAT) on `EDGEVPS`; no Source NAT (outbound) rule names `DMZ`
   or `EDGEVPS`.
6. **Direct Jellyfin path** (better speed): on your home network's interface, above the rule that blocks
   private networks: Pass, In, IPv4, **UDP**, source that network, destination `MINI04`, port `41641`,
   description `tailscale direct to mini04`.
7. VPN > WireGuard > tick **Enable WireGuard**, Apply.

**Check.**

- VPN > WireGuard > Diagnostics shows a recent handshake.
- Interfaces > Diagnostics > Ping: host `<vps-tunnel-ip>`, size `1384`, "do not fragment". It answers. If not,
  lower the MTU by 20 on all three ends until it does (VPS: add `-e vps_relay_wg_mtu=<value>` to **every** VPS
  run, or change the default in a PR).

**Undo.** Turn off the `edgevps` instance.

## 9. Negative tests from the VPS

You now play the attacker who owns the VPS. Run this with the pass rule **off**, then turn the pass rule on and
run it again. Run it again after every OPNsense update or rule change.

**Do.** Log in over the tunnel. The provider's panel must still block tcp 22: the first command removes the
VPS's own firewall.

```bash
sudo nft delete table inet relay          # `systemctl stop relay-firewall` would NOT open it
```

```bash
OPN=<opnsense-tunnel-ip>
NETS="<your home networks, each like 203.0.113.0/24, separated by spaces> 1.1.1.1/32"
PEER=$(sudo wg show wg0 allowed-ips | awk -v ip="$OPN/32" 'index($0, ip){print $1}')
sudo wg set wg0 peer "$PEER" allowed-ips "$OPN/32,$(echo $NETS | tr ' ' ',')"
for n in $NETS; do sudo ip route replace "$n" dev wg0; done
t(){ timeout 4 bash -c "</dev/tcp/$1/$2" 2>/dev/null && echo "OPEN    $1:$2" || echo "blocked $1:$2"; }
```

`NETS` should cover every home network, the ISP box's network included. Then probe, one line per target:

| Probe | Must show |
|---|---|
| `t <mini04-ip> 443` | `blocked` while the pass rule is off; `OPEN` once it is on and step 10 is done |
| `t <mini04-ip> 22`, `t <mini04-ip> 80` | blocked |
| `t $OPN 443`, `t $OPN 22`, `t $OPN 53` | blocked (the firewall on the tunnel) |
| `t <firewall address in each home network> 443` | blocked |
| `t <switch> 80` | blocked |
| `t <each cluster node> 50000`, and `6443` | blocked |
| `t <router> 80`, `t <ISP box> 80` | blocked |
| `t 1.1.1.1 443` | blocked (the VPS must not use your line to reach the internet) |
| `ping -c1 -W3 <mini04-ip>` | no answer |

**Check.** A `blocked` counts **only if OPNsense logged it**: Firewall > Log Files > Live View, filter on the
label `edge: block all from VPS`. Every blocked TCP probe and the ping must appear. No log line means the
packet never arrived, and the test proved nothing.

**Put it back** (restart, never reload):

```bash
sudo systemctl restart wg-quick@wg0 relay-firewall && sudo wg show wg0 allowed-ips
```

Only the two `/32` entries of your setup may be listed per peer, and
`sudo nft list table inet relay` shows the table again.

> **Never run `systemctl reload wg-quick@wg0`.** A reload removes the private key and the tunnel dies, your SSH
> session with it. Use `restart`.

Then, with the pass rule correct, **enable the pass rule** and run the block above once more.

**Undo.** The "put it back" command. Disable the pass rule.

## 10. Turn mini04 on, with a test certificate

"Staging" means Let's Encrypt's test service: its certificates are not trusted, but mistakes cost nothing.

**Do.**

1. Tailscale admin console, policy file: let `tag:edge` reach the Jellyfin proxy on tcp 443 (and keep its
   Grafana grant for the screen). In the policy's `tests` block move that target from "deny" to "accept".
2. In a PR, in `ansible/inventory.yml` under `mini04`: `edge_enabled: true`. Preview first:

   ```bash
   ansible-playbook mini04.yml --check --diff --ask-become-pass --ask-vault-pass \
     -e mini04_user=<mini04-user>
   ```

   Then merge. The deploy applies it.

**Check.** The deploy is green. On mini04:

```bash
systemctl is-active nginx fail2ban lego-renew.timer      # three times "active"
lego --version                                           # 5.10.3 (installed and updated by hand, no apt)
systemctl --failed                                       # nothing
sudo nginx -t                                            # "test is successful"
sudo openssl x509 -noout -issuer -enddate -in "/var/lib/lego/staging/certificates/_.<domain>.crt"
sudo fail2ban-client status                              # edge-jellyfin-auth and nginx-*; no sshd jail (off)
sudo ls /etc/nginx/edge/bans/                            # one ban list per jail
tailscale ping jellyfin                                  # an address, not "via DERP"
```

The issuer contains `STAGING`. The dashboard screen still works.

If the run stops with "lego could not obtain the certificate": `sudo tail -50 /var/log/edge-lego.log`. If it
stops with "nginx -t failed", or an nginx task fails with its output hidden: run `sudo nginx -t` on mini04.
The deploy log is public, so it says nothing more on purpose. Do not paste those outputs into GitHub.

**Undo.** PR `edge_enabled: false`, merge, **and then** on mini04
`sudo systemctl disable --now nginx fail2ban lego-renew.timer`. The flag alone removes nothing: with it off
the role does not touch the host.

## 11. The whole path, still private

**Do.** In the provider's panel open tcp 443. On a laptop connected to your phone's hotspot (mobile data,
Tailscale and the admin tunnel **off**; the mobile provider must be Portuguese or Romanian):

```bash
curl -k --resolve <jellyfin-name>:443:<vps-public-ip> https://<jellyfin-name>/health
```

**Check.**

- The answer is `Healthy`.
- On mini04, `sudo tail -5 /var/log/nginx/edge-jellyfin.log` shows the **hotspot's** public address.
- While a request is open (play something, or repeat the curl in a loop), `ss -tn sport = :443` on mini04 shows
  `<vps-tunnel-ip>` as the other side. If it shows the firewall's DMZ address instead, a NAT rule is rewriting
  the traffic: fix step 8.5, or every friend will share one ban.
- `curl -vk https://<vps-public-ip>/` closes without showing a certificate.
- Turn on a VPN exit in another country: the first `curl` times out.
- Repeat step 9: only `<mini04-ip>:443` is open.

**Undo.** Close tcp 443 in the panel.

## 12. Real certificate, then the last locks

### 12.1 Real certificate

**Do.** PR: under `mini04` in the inventory add `edge_acme_staging: false`. Merge. Then tie the CAA record to
your Let's Encrypt account. On mini04:

```bash
sudo grep -rhoE 'https://acme-v02\.api\.letsencrypt\.org/acme/acct/[0-9]+' /var/lib/lego/production/ | sort -u
```

Change the `issuewild` value to
`letsencrypt.org; validationmethods=dns-01; accounturi=<that address>`.

**Check.** The `curl` of step 11 works **without** `-k`. `dig +short CAA <domain>` shows the two records.

**Undo.** Set `edge_acme_staging: true` in a PR. Remove `accounturi` from the record.

### 12.2 mini04's own firewall

With it on, SSH to mini04 works over Tailscale only. **Keyboard and screen on mini04 first.**

**Do.**

1. Set a safety timer on mini04 that removes the firewall again in 15 minutes:

   ```bash
   sudo systemd-run --on-active=15min --unit=edge-undo /usr/sbin/nft delete table inet edge
   ```

2. PR: under `mini04`: `edge_firewall_enabled: true`. Merge at once.

**Check.** From a **new** terminal: `ssh <mini04-user>@mini04` works. Run the "Deploy" workflow by hand
(target `mini04`, mode `check`): green. `tailscale ping jellyfin` on mini04 is still direct. The step 11 `curl`
still works. `sudo nft list table inet edge` shows the table.

Only when all pass: `sudo systemctl stop edge-undo.timer`. If something failed, wait for the timer, then undo
(below) at once: a reboot or the next deploy would bring the firewall back.
If the timer fired although all was well: `sudo systemctl restart edge-firewall`.

**Undo.** PR back to `false`, merge, then on mini04:
`sudo systemctl disable edge-firewall && sudo nft delete table inet edge`.
Note: `systemctl stop edge-firewall` does **not** open the host. The rules stay loaded.

### 12.3 Outgoing filter (lockdown role, #80)

It limits what nginx and the screen may connect to. It has its own switch, `lockdown_firewall_enabled`. Follow
that role's [README](../../ansible/roles/lockdown/README.md), with the keyboard still plugged in.
Then repeat the checks of 12.2.

**Undo.** PR back to `false`, merge, then on mini04:
`sudo systemctl disable lockdown-firewall && sudo nft delete table inet lockdown`.

## 13. Alerts

**Do.**

1. Monitoring (#78): follow the "Turn on" lines at the top of `talos/manifests/monitoring/edge-probe.yaml`. It
   probes the public name from the cluster. It needs the DNS record, so finish it right after step 15.
2. Certificate alert: Certificate Transparency Monitoring is on (step 3).
3. OPNsense: Services > Monit, mail yourself when the filter log shows `edge: block all from VPS`. A healthy
   VPS never hits that rule.

**Check.** Run one probe of step 9 again: the Monit mail arrives within 10 minutes. (Check how your OPNsense
writes the rule in its filter log; this was not tested.)

Whenever public access is closed on purpose (step 15.3), set the probe back to 0 replicas, or it alerts.

**Undo.** Remove the Monit test; set the probe back to 0 replicas in a PR.

## 14. Go-live gate

All boxes must be ticked. "Hotspot" = phone on mobile data, Tailscale off. Set `H=<jellyfin-name>` and add
`--resolve $H:443:<vps-public-ip>` to each `curl` while there is no DNS record yet. Type the commands in
the same terminal:

```bash
H=<jellyfin-name>
R=(--resolve "$H:443:<vps-public-ip>")
```

**Jellyfin and mini04**

- [ ] Step 2's checks pass (policy blocks; settings check has no `FAIL`).
- [ ] Jellyfin runs the newest release, or the refused-routes box below passes and you update as soon as the
      next one is out.
- [ ] `curl -s "${R[@]}" https://$H/Users/Public` shows `[]`.
- [ ] Admin login with the **right** password from the hotspot is **refused**. The same login from the Mac over
      the tailnet works. If the hotspot one works, Known proxies or Local networks are wrong.
- [ ] **Every app your friends really use,** on the device they use: log in, Quick Connect, play (one title
      that plays directly and one that transcodes), subtitles, seek, resume, casting if they cast. All work.
- [ ] No login, nothing created. The first line prints `403`; the second must list no such folder:

  ```bash
  N=zz$RANDOM$RANDOM; curl -s "${R[@]}" -o /dev/null -w "%{http_code}\n" "https://$H/Studios/$N/Images/Primary"
  kubectl -n homeserver exec deploy/jellyfin -- find /config/metadata -name "$N*"
  ```

- [ ] A stream address without a token is refused (`401`), for a real id of your library (skip the expected
      `401` only if you set `edge_stream_requires_login: false`; then the second line must still print `401`):

  ```bash
  ID=<id of one title>
  curl -s "${R[@]}" -o /dev/null -w "%{http_code}\n" -r 0-99 "https://$H/Videos/$ID/stream?static=true"
  curl -s "${R[@]}" -o /dev/null -w "%{http_code}\n" "https://$H/Videos/$ID/stream"
  ```
- [ ] Refused routes. Every line prints `403`, except `//plugins`, which prints `400`:

  ```bash
  for u in Startup/Configuration Plugins //plugins %50lugins Packages System/Logs web/ConfigurationPages Users emby/Plugins; do
    curl -s "${R[@]}" -o /dev/null -w "%{http_code} $u\n" "https://$H/$u"; done
  ID=00000000000000000000000000000000
  curl -s "${R[@]}" -o /dev/null -w "%{http_code} second login\n" -X POST "https://$H/Users/$ID/Authenticate?pw=x"
  curl -s "${R[@]}" -o /dev/null -w "%{http_code} upload\n"       -X POST "https://$H/UserImage"
  curl -s "${R[@]}" -o /dev/null -w "%{http_code} delete\n"       -X DELETE "https://$H/Items/$ID"
  ```

- [ ] Bans. From the hotspot, send wrong passwords for the test account:

  ```bash
  for i in 1 2 3 4 5 6 7 8; do
    curl -s "${R[@]}" -o /dev/null -w "%{http_code}\n" -X POST "https://$H/Users/AuthenticateByName" \
      -H 'Content-Type: application/json' -H 'Authorization: MediaBrowser Client="t", Device="t", DeviceId="t", Version="1"' \
      -d '{"Username":"<test account>","Pw":"wrong"}'
  done
  ```

  First `401`, then `000` (no answer at all: banned). `429` in between is the rate limit and also fine. Another
  connection (your home) still works. Lift the ban on mini04:
  `sudo fail2ban-client set edge-jellyfin-auth unbanip <address>`.
- [ ] Unlock the test account in Jellyfin if it got locked. Disable it, repeat the loop: it gets banned too
      (a disabled account answers `403`). Enable it again.
- [ ] mini04: `apt list --upgradable 2>/dev/null | grep -c security` shows `0`, and
      `systemctl is-enabled unattended-upgrades` shows `enabled`.

**From the VPS and from outside**

- [ ] Step 9 with the pass rule on: only `<mini04-ip>:443` is open, everything else is in the OPNsense log, and
      the Monit mail arrived.
- [ ] A port scan of your **own** VPS from the hotspot shows only 443: `nmap -Pn -p- <vps-public-ip>`
- [ ] `curl -vk https://<vps-public-ip>/` and a wrong name (`--resolve wrong.<domain>:443:<vps-public-ip>`)
      are closed without a certificate.
- [ ] From another country (a VPN exit): no answer.
- [ ] `dig +short CAA <domain>` from the hotspot shows only your two records.
- [ ] Searching your domain on crt.sh shows only `*.<domain>`. `<jellyfin-name>` appears nowhere.

**Home**

- [ ] OPNsense is up to date and has no temporary rule. SSH and the web page are not reachable from WAN, DMZ or
      EDGEVPS.
- [ ] Every account of step 0 used its second factor today.
- [ ] **Kill switch test.** Play a video on the hotspot. Do kill switch 3 from your phone: new requests fail
      within 10 seconds. Turn it on again (back within about 2 minutes). Then pull mini04's cable: same result.
      Plug it in. Write down how long each took.

## 15. Open the door, watch, close again

**Do.**

1. Cloudflare DNS: one **A** record, name `<word>-<word>`, value `<vps-public-ip>`, **DNS only** (grey cloud: the
   orange proxy would let Cloudflare read logins and video). No AAAA record. No wildcard record.
2. On a phone on mobile data, open `https://<jellyfin-name>`, log in with the **watch-only test account** and
   play a video for 10 minutes. Tick the gate's ban and admin checks once more, without `--resolve`.
3. **Close public access again**: delete the A record and remove tcp 443 in the provider's panel. It stays
   closed until Authentik (single sign-on) is ready. Set the monitoring probe back to 0 replicas.

**Check.** After step 2: it plays. With the monitoring of step 13 on, `sudo systemctl stop nginx` on the VPS
raises an alert within about 6 minutes (start it again). After step 3: the phone cannot open the page.

**Undo.** To open again: the A record and the panel rule.

Friends get accounts only after that decision. Tell them never to type a Quick Connect code somebody else sends
them.

## Routine tasks

| When | Task |
|---|---|
| weekly | `systemctl --failed` on the VPS and on mini04. Nothing may be listed |
| monthly | certificate renewal check (below); Jellyfin's Activity page for logins you do not know; update OPNsense; look for a new lego release |
| after each OPNsense update or rule change | step 9 |
| after each Jellyfin update | below |
| every 6 months | the kill switch test |

### Certificate renewal

mini04 checks every day (`lego-renew.timer`). lego renews when due.

```bash
systemctl list-timers lego-renew.timer
systemctl status lego-renew.service             # last run not "failed"
sudo openssl x509 -noout -enddate -in "/var/lib/lego/production/certificates/_.<domain>.crt"
sudo systemctl start lego-renew.service         # run the check now
sudo tail -20 /var/log/edge-lego.log            # holds private names: do not paste it
```

The end date should always be more than about three weeks away.

### Jellyfin update

Update as soon as a release with security fixes is out. Change the image tag in
`talos/manifests/jellyfin/deployment.yaml` in a PR, merge, sync the `jellyfin` app. Then, because new routes may
appear or old ones move:

1. Play with each app (web, phone, TV). A wrongly refused route shows as `403` in
   `/var/log/nginx/edge-jellyfin.log` on mini04.
2. Run the refused-routes and ban checks of step 14 again.
3. Read the release notes for new routes. The allow list is in
   `ansible/roles/edge_proxy/templates/nginx.conf.j2`: which first path segments pass, which non-read requests
   pass, and which admin routes are refused. Change it by PR only.

If a flaw needs no login or lets code run and there is no fix yet: close the door (kill switch 3) until there is.

### lego update (by hand)

Nothing updates lego on its own.

1. Pick the new version on `https://github.com/go-acme/lego/releases` and read its notes.
2. Get the two checksums:

   ```bash
   V=<new version, like 5.11.0>
   curl -sL "https://github.com/go-acme/lego/releases/download/v$V/lego_${V}_checksums.txt" |
     grep -E "linux_(amd64|arm64)\.tar\.gz$"
   ```

3. Check one of them against the file itself:

   ```bash
   curl -sLO "https://github.com/go-acme/lego/releases/download/v$V/lego_v${V}_linux_amd64.tar.gz"
   shasum -a 256 "lego_v${V}_linux_amd64.tar.gz"
   ```

4. PR: change `edge_lego_version` and both lines of `edge_lego_sha256` (`x86_64` = amd64, `aarch64` = arm64) in
   `ansible/roles/edge_proxy/defaults/main.yml`. Merge.
5. On mini04: `lego --version` shows the new version, then run the renewal check above.

**Undo.** Revert the PR.

### Country list refused (under 80%)

The VPS refreshes the list of Portuguese and Romanian addresses every week. If the new list has less than 80% of
the addresses of the last good one, or looks wrong, it is refused: the unit fails and the old list stays.

```bash
systemctl --failed
sudo journalctl -u relay-allow4.service -n 20
sudo systemctl reset-failed relay-allow4.service
sudo systemctl start relay-allow4.service       # try again
```

If the list really did shrink that much:

```bash
sudo rm /etc/nftables.d/relay-allow4.nft
sudo systemctl reset-failed relay-allow4.service
sudo systemctl start relay-allow4.service
sudo nft list set inet relay relay_allow4 | head
```

A friend who suddenly cannot connect may have an address registered in another country. Look for their address
in `/var/log/nginx/relay.log` on the VPS: if it is not there at all, the firewall dropped it.

## If you think the VPS or mini04 is hacked

Do not reboot or delete before you have noted the time and saved the logs.

**VPS**

While the VPS is hacked, **bans and per-visitor limits no longer count**: it tells mini04 each visitor's address
and can invent a new one every time, or name a friend's to get it banned. Only the server-wide backstop (400
requests in flight, 300 a second) and the login check remain. The backstop only limits the damage: while it is
full, friends are refused too.

1. Kill switch 3 (OPNsense instance off). Keep the Mac's admin tunnel down: a hacked VPS can send traffic to the
   Mac through it.
2. Delete the VPS in the provider's panel.
3. Look on crt.sh and in your Cloudflare mails for certificates you did not expect.
4. Change friends' Jellyfin passwords and end their sessions.
5. Build a new one: steps 6, 7, 9 with a **new sudo password**. Put the new public key in the OPNsense peer and
   in the Mac's `edgevps.conf`, and the new public address in both (and in the DNS record).
6. Check the OPNsense filter log for hits on `edge: block all from VPS`.

**mini04**

1. Unplug it (kill switch 1). If Jellyfin may be affected, stop it too (see "Close it now").
2. Delete the DNS API token at Cloudflare. Check every DNS record, the CAA records included.
3. Remove the machine from the Tailscale admin console.
4. Reinstall it from scratch. New sudo password (change it in the vault too), new DNS token, new certificate.
   Remove the old `accounturi` from the CAA record until the new account exists (step 12.1).
5. Change all friends' Jellyfin passwords and end their sessions: mini04 sees them.
6. If Jellyfin was reached: restore its `/config` from a backup taken before, and change all its passwords and
   API keys.

**Your Mac or GitHub account**: assume everything is lost. Change the vault passphrase **and** every value in
the vault, the CI key, the cluster secret keys and all tokens.
