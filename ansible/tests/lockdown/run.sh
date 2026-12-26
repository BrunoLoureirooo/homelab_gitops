#!/usr/bin/env bash
# Container test of roles/lockdown: runs the real mini04.yml against a Debian 13 container over
# SSH with a CI-like key, then checks sshd, the updates and the firewall. Needs Docker.
# The kiosk's browser is not installed (disk space) and its unit only sleeps: only lockdown and
# what it depends on is tested. Kernel settings are NOT applied: /proc/sys is read-only in these containers.
# The addresses are made up; 100.64.77.0/24 stands in for the tailnet, 198.18.77.0/24 for a LAN.
#
#   ansible/tests/lockdown/run.sh          # KEEP=1 leaves the containers running
#
# `check && pass || bad` is used on purpose (pass cannot fail).
# shellcheck disable=SC2015,SC2317,SC2329
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
ansible_dir="$(cd "$here/../.." && pwd)"
t=edge-lock-target s=edge-lock-server c=edge-lock-controller
ts_ip=100.64.77.2 lan_ip=198.18.77.2
fails=0

cleanup() {
  [[ -n "${KEEP:-}" ]] && return
  docker rm -f "$t" "$s" "$c" >/dev/null 2>&1 || true
  docker network rm edge-lock-ts edge-lock-lan >/dev/null 2>&1 || true
}
trap cleanup EXIT

pass() { echo "PASS $*"; }
bad() { echo "FAIL $*"; fails=$((fails + 1)); }
# ok|no "name" command...: the command must succeed (ok) or fail (no).
ok() { local n="$1"; shift; if "$@" >/dev/null 2>&1; then pass "$n"; else bad "$n"; fi; }
no() { local n="$1"; shift; if "$@" >/dev/null 2>&1; then bad "$n"; else pass "$n"; fi; }

on_t() { docker exec "$t" bash -c "$1"; }
on_c() { docker exec -i "$c" bash -c "$1"; }
# Host checking off: this is for the hand-made probes only, the playbook uses known_hosts.
sshq() { docker exec "$c" ssh -o BatchMode=yes -o StrictHostKeyChecking=no \
  -o UserKnownHostsFile=/dev/null -o ConnectTimeout=5 -o IdentitiesOnly=yes "$@"; }
play() { # play <extra ansible-playbook arguments>
  docker exec -w /work "$c" bash -c 'ansible-playbook mini04.yml -e mini04_user=owner \
    -e "{\"kiosk_packages\":[\"fonts-dejavu-core\"]}" \
    -e "host_config_ci_runner_pubkey=\"$(cat /keys/ci.pub)\"" --private-key /keys/ci '"$*"
}
recap() { grep -E '^mini04 +:' <<<"$1" | tail -1; }

# The interface on the "tailnet" network is renamed, as the rules match on the name.
name_tailscale0() {
  on_t "d=\$(ip -o -4 addr show | awk '\$4 ~ /^$ts_ip\//{print \$2}'); [ \$d = tailscale0 ] ||
    { ip link set \$d down; ip link set \$d name tailscale0; ip link set tailscale0 up; }
    ip route replace 100.100.100.100/32 dev tailscale0"
}

docker build -q -t edge-lock-target-img -f "$here/Dockerfile.target" "$here" >/dev/null
docker build -q -t edge-lock-controller-img -f "$here/Dockerfile.controller" "$here" >/dev/null
docker network create --subnet 100.64.77.0/24 edge-lock-ts >/dev/null
docker network create --subnet 198.18.77.0/24 edge-lock-lan >/dev/null
# No --privileged: /proc/sys stays read-only, so no kernel setting can reach the Docker VM.
docker run -d --name "$t" --hostname mini04 --network edge-lock-lan --ip "$lan_ip" \
  --cap-add SYS_ADMIN --cap-add NET_ADMIN --security-opt seccomp=unconfined \
  --security-opt apparmor=unconfined --cgroupns=host -v /sys/fs/cgroup:/sys/fs/cgroup:rw \
  --tmpfs /run --tmpfs /run/lock \
  --add-host grafana.tn.test:100.64.77.10 --add-host jellyfin.tn.test:100.64.77.11 \
  --add-host lan.tn.test:198.18.77.10 edge-lock-target-img >/dev/null
docker network connect --ip "$ts_ip" edge-lock-ts "$t"
docker run -d --name "$s" --network edge-lock-ts --ip 100.64.77.10 --cap-add NET_ADMIN \
  edge-lock-target-img sleep infinity >/dev/null
docker exec "$s" bash -c 'ip addr add 100.64.77.11/24 dev eth0; ip addr add 100.100.100.100/32 dev eth0'
docker cp "$here/server.py" "$s:/server.py"
docker exec -d "$s" python3 /server.py
docker run -d --name "$c" --network edge-lock-ts --ip 100.64.77.3 --add-host "mini04:$ts_ip" \
  edge-lock-controller-img sleep infinity >/dev/null
docker network connect --ip 198.18.77.3 edge-lock-lan "$c"
name_tailscale0

# The playbooks, with a stub instead of the encrypted vault (never copied).
on_c 'mkdir -p /work /keys'
COPYFILE_DISABLE=1 tar -C "$ansible_dir" --no-xattrs --exclude=group_vars/all/vault.yml --exclude=tests -cf - . |
  docker exec -i "$c" tar -C /work -xf -
on_c 'cat > /work/group_vars/all/vault.yml' <<'VAULT'
---
vault_become_password_mini04: testpw
vault_kiosk_url: "https://grafana.tn.test/?kiosk"
vault_edge_tailnet_domain: tn.test
VAULT
# COLLECTIONS=<an ansible_collections directory> copies them instead, for when Galaxy is down.
if [[ -n "${COLLECTIONS:-}" ]]; then
  on_c 'mkdir -p /root/.ansible/collections/ansible_collections'
  COPYFILE_DISABLE=1 tar -C "$COLLECTIONS" --no-xattrs -cf - ansible/posix community/general |
    docker exec -i "$c" tar -C /root/.ansible/collections/ansible_collections -xf -
else
  on_c 'cd /work && ansible-galaxy install -r requirements.yml >/dev/null'
fi
on_c 'ssh-keygen -q -t ed25519 -N "" -f /keys/ci -C ci; ssh-keygen -q -t ed25519 -N "" -f /keys/owner -C owner'
# Day 0: both keys in the login's account, with no options.
on_t 'install -d -m 700 -o owner -g owner /home/owner/.ssh; install -d -m 700 /root/.ssh; systemctl is-system-running --wait >/dev/null || true'
on_c 'cat /keys/owner.pub /keys/ci.pub' | docker exec -i "$t" bash -c 'cat > /home/owner/.ssh/authorized_keys; chown owner: /home/owner/.ssh/authorized_keys; chmod 600 /home/owner/.ssh/authorized_keys'
on_c 'cat /keys/owner.pub' | docker exec -i "$t" bash -c 'cat > /root/.ssh/authorized_keys'
on_c "mkdir -p ~/.ssh; for i in 1 2 3 4 5 6 7 8; do ssh-keyscan -H mini04 > ~/.ssh/known_hosts 2>/dev/null; [ -s ~/.ssh/known_hosts ] && break; sleep 2; done"

echo "--- before the role (proves the refusal tests can fail)"
ok "baseline: root login by key works" sshq -i /keys/owner "root@$ts_ip" true
ok "baseline: forwarding works" sshq -i /keys/owner -W 127.0.0.1:22 "owner@$ts_ip"

echo "--- victus: the CI key task, without the new variable"
on_c 'cat > /work/victus-key.yml' <<'PLAY'
---
- name: The victus play, CI key task only
  hosts: victus
  become: true
  roles: [host_config]
PLAY
out=$(docker exec -w /work "$c" bash -c 'ansible-playbook victus-key.yml --check --diff --private-key /keys/ci \
  -e ansible_host=mini04 -e ansible_user=owner -e ansible_become_password=testpw \
  -e "host_config_ci_runner_pubkey=\"$(cat /keys/ci.pub)\"" --start-at-task "Authorize the control node*"')
echo "$out" | tail -8
grep -q 'changed=0 .*failed=0' <<<"$(grep -E '^victus +:' <<<"$out")" && pass "victus check: no change" || bad "victus check"

echo "--- check mode on the bare host"
if out=$(play --check); then pass "--check on a bare host"; else bad "--check on a bare host"; grep -B8 -A8 "ERROR\|fatal:" <<<"$out" | head -30; fi
recap "$out"

echo "--- first and second run, CI key over the tailnet address, sudo as the deploy does"
if out=$(play); then pass "first apply"; else bad "first apply"; echo "$out" | tail -30; exit 1; fi
recap "$out"
out=$(play) || bad "second apply"
recap "$out"
grep -q 'changed=0 ' <<<"$(recap "$out")" && pass "second run changed=0" || { bad "second run changed"; grep -B3 '^changed' <<<"$out" || true; }
out=$(play --check --diff) && pass "--check after apply" || bad "--check after apply"
recap "$out"
no "firewall flag off: no lockdown table" on_t 'nft list table inet lockdown'
no "firewall flag off: no unit" on_t 'systemctl cat lockdown-firewall.service'

echo "--- sshd"
on_t "sshd -T | grep -E '^(permitrootlogin|passwordauthentication|authenticationmethods|allowusers|disableforwarding|maxauthtries) '"
ok "owner key over the tailnet" sshq -i /keys/owner "owner@$ts_ip" true
ok "owner key over the LAN" sshq -i /keys/owner "owner@$lan_ip" true
ok "CI key over the tailnet" sshq -i /keys/ci "owner@$ts_ip" true
no "CI key over the LAN refused" sshq -i /keys/ci "owner@$lan_ip" true
no "root refused" sshq -i /keys/owner "root@$ts_ip" true
no "forwarding -W/-L refused" sshq -i /keys/owner -W 127.0.0.1:22 "owner@$ts_ip"
no "forwarding -R refused" sshq -i /keys/owner -o ExitOnForwardFailure=yes -R 9001:127.0.0.1:1 "owner@$ts_ip" true
ok "agent forwarding refused" on_c "eval \$(ssh-agent) >/dev/null; ssh-add -q /keys/owner; [ \"\$(ssh -o BatchMode=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -A -i /keys/owner owner@$ts_ip 'echo \${SSH_AUTH_SOCK:-none}')\" = none ]"
no "CI key gets no terminal" sshq -tt -i /keys/ci "owner@$ts_ip" tty
ok "owner key gets a terminal" sshq -tt -i /keys/owner "owner@$ts_ip" tty
out=$(sshq -o PubkeyAuthentication=no "owner@$ts_ip" true 2>&1 || true)
grep -q 'Permission denied (publickey)' <<<"$out" && pass "only publickey is offered" || bad "auth methods: $out"

echo "--- sshd: an earlier file that wins makes the role remove its own and stop"
on_t 'echo "PermitRootLogin yes" > /etc/ssh/sshd_config.d/00-earlier.conf'
no "run fails" play
no "00-lockdown.conf removed" on_t 'test -e /etc/ssh/sshd_config.d/00-lockdown.conf'
on_t 'rm /etc/ssh/sshd_config.d/00-earlier.conf'
ok "apply again" play
ok "00-lockdown.conf back and loaded" on_t 'test -e /etc/ssh/sshd_config.d/00-lockdown.conf'
no "root refused again" sshq -i /keys/owner "root@$ts_ip" true

echo "--- updates"
on_t 'systemctl list-timers --all "apt-daily*" --no-pager'
ok "download timer 03:30-03:45" on_t "systemctl show apt-daily.timer -p NextElapseUSecRealtime | grep -E ' 03:(3|4)[0-9]:'"
ok "install timer 04:15-04:30" on_t "systemctl show apt-daily-upgrade.timer -p NextElapseUSecRealtime | grep -E ' 04:(1|2|3)[0-9]:'"
out=$(on_t 'unattended-upgrade --dry-run --debug 2>&1' || true)
grep -m1 'Allowed origins' <<<"$out" || true
grep -q 'Allowed origins.*Debian-Security.*origin=Tailscale\|Allowed origins.*origin=Tailscale.*Debian-Security' <<<"$out" &&
  pass "Debian-Security and Tailscale allowed" || bad "unattended-upgrade origins"
before=$(on_t 'systemctl start nginx; systemctl show -p MainPID --value nginx')
on_t 'DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --reinstall libssl3t64 >/dev/null 2>&1'
sleep 3
after=$(on_t 'systemctl show -p MainPID --value nginx')
[[ "$after" != 0 && "$before" != "$after" ]] && pass "needrestart restarted nginx ($before -> $after)" || bad "needrestart ($before -> $after)"

echo "--- kernel setting names exist (values are applied on the real machine only)"
ok "/proc/sys is read-only here" on_t '! test -w /proc/sys/kernel/kptr_restrict || ! echo 0 > /proc/sys/kernel/kptr_restrict'
while read -r key; do
  ok "sysctl $key exists" on_t "test -e /proc/sys/${key//.//}"
done < <(sed -n 's/^\([a-z][a-z0-9_.]*\) *=.*/\1/p' "$ansible_dir/roles/lockdown/files/sysctl.conf")

echo "--- firewall guards"
on="-e '{\"lockdown_firewall_enabled\":true,\"edge_enabled\":true}'"
no "refused when the run comes over the LAN" play "$on -e ansible_host=$lan_ip --private-key /keys/owner --ssh-common-args '-o StrictHostKeyChecking=no'"
on_t 'ip link set tailscale0 down; ip link set tailscale0 name other0; ip link set other0 up'
no "refused without tailscale0" play "$on"
on_t 'ip link set other0 down; ip link set other0 name tailscale0; ip link set tailscale0 up; ip route replace 100.100.100.100/32 dev tailscale0'
no "refused when a name resolves outside the tailnet" play "$on -e lockdown_grafana_host=lan.tn.test"
no "nothing loaded by refused runs" on_t 'nft list table inet lockdown'

echo "--- firewall on"
if out=$(play "$on"); then pass "apply with the flag on"; else bad "apply with the flag on"; echo "$out" | tail -30; exit 1; fi
recap "$out"
out=$(play "$on") || bad "second apply, flag on"
recap "$out"
grep -q 'changed=0 ' <<<"$(recap "$out")" && pass "second run changed=0" || bad "second run, flag on"
ok "--check with the flag on" play "--check $on"

# probe <open|shut> <user> <tcp|udp> <address> <port>
probe() {
  local cmd="nc -z -w2 $4 $5"
  [[ $3 == udp ]] && cmd="python3 -c 'import socket;s=socket.socket(2,2);s.settimeout(2);s.sendto(b\"x\",(\"$4\",$5));s.recv(1)'"
  if [[ $1 == open ]]; then ok "$2 $3 $4:$5 open" on_t "runuser -u $2 -- $cmd"
  else no "$2 $3 $4:$5 refused" on_t "runuser -u $2 -- $cmd"; fi
}
g=100.64.77.10 j=100.64.77.11 lan=198.18.77.3
on_c 'nc -lk 198.18.77.3 443 >/dev/null 2>&1 &'
matrix() {
  probe open kiosk tcp $g 443; probe shut kiosk tcp $g 80; probe shut kiosk tcp $j 443
  probe shut kiosk tcp $lan 443; probe shut kiosk tcp 1.1.1.1 443
  probe open www-data tcp $j 443; probe shut www-data tcp $j 80; probe shut www-data tcp $g 443
  probe shut www-data tcp 1.1.1.1 443
  probe shut owner tcp $g 443; probe shut owner tcp 1.1.1.1 443; probe shut owner udp $g 123
  probe open _apt tcp $g 80; probe open _apt tcp $lan 443; probe shut _apt tcp $g 22
  probe open systemd-timesync udp $g 123; probe shut systemd-timesync tcp $g 443
  for u in kiosk www-data owner _apt; do
    probe open "$u" udp 100.100.100.100 53; probe open "$u" tcp 100.100.100.100 53
  done
  probe open root tcp 1.1.1.1 443; probe open root tcp $g 22
}
matrix
# tailscaled runs as root: its UDP to anywhere must pass.
ok "root udp to any address (Tailscale's direct path)" on_t "python3 -c 'import socket;socket.socket(2,2).sendto(b\"x\",(\"9.9.9.9\",41641))'"
ok "kiosk loopback" on_t 'runuser -u kiosk -- nc -z -w2 127.0.0.1 22'
on_t "runuser -u owner -- sh -c 'echo hi | timeout 20 nc -l -q1 8080' >/dev/null 2>&1 &"
sleep 1
ok "replies of an incoming connection pass" bash -c "[ \"\$(docker exec $c nc -w3 $ts_ip 8080 </dev/null)\" = hi ]"
out=$(on_t 'apt-get update 2>&1' || true)
grep -qE '^(E|W|Err):' <<<"$out" && { bad "apt-get update through the filter"; echo "$out"; } || pass "apt-get update through the filter"
ssh_checks() {
  ok "SSH over the tailnet" sshq -i /keys/owner "owner@$ts_ip" true
  ok "SSH with the CI key" sshq -i /keys/ci "owner@$ts_ip" true
  no "SSH over the LAN dropped" sshq -i /keys/owner "owner@$lan_ip" true
}
ssh_checks
ok "reload works" on_t 'systemctl reload lockdown-firewall && nft list table inet lockdown'

echo "--- restart with the flag on"
docker restart "$t" >/dev/null
sleep 5
on_t 'systemctl is-system-running --wait >/dev/null' || true
name_tailscale0
ok "unit active after restart" on_t 'systemctl is-active lockdown-firewall'
ok "table loaded after restart" on_t 'nft list table inet lockdown'
no "no ordering cycle at boot" on_t 'journalctl -b --no-pager | grep -i "ordering cycle"'
matrix
ssh_checks

echo "--- reload without a gap, stop keeps the rules"
# Thousands of new connections from the kiosk user to a refused target while the rules are swapped:
# none may get through. The control (delete, then load) must let some through, or the probe is blind.
docker exec -i "$t" bash -c 'cat > /tmp/gap.py' <<'PY'
import socket, sys, time
end = time.time() + 8; n = ok = 0
while time.time() < end:
    c = socket.socket(); c.settimeout(0.05); n += 1
    ok += c.connect_ex(("100.64.77.11", 443)) == 0
    c.close()
print(n, ok)
PY
gap() { # gap <command repeated meanwhile>: prints "<attempts> <got through>"
  docker exec "$t" runuser -u kiosk -- python3 /tmp/gap.py &
  on_t "end=\$((SECONDS + 7)); while [ \$SECONDS -lt \$end ]; do $1; done"
  wait
}
out=$(gap 'systemctl reload lockdown-firewall') ; echo "reload loop: $out"
[[ "${out#* }" == 0 ]] && pass "no connection got through during reloads" || bad "gap during reload: $out"
out=$(gap 'nft delete table inet lockdown; sleep 0.05; nft -f /etc/nftables.d/lockdown.nft'); echo "control: $out"
[[ "${out#* }" != 0 ]] && pass "control: delete then load lets connections through" || bad "control saw no gap"
on_t 'systemctl stop lockdown-firewall'
ok "unit stopped, table still loaded" on_t 'nft list table inet lockdown'
ssh_checks
ok "start again" on_t 'systemctl start lockdown-firewall'

echo "--- a rules file that does not load"
on_t 'echo "garbage {" >> /etc/nftables.d/lockdown.nft'
no "reload fails" on_t 'systemctl reload lockdown-firewall'
ok "old rules stay" on_t 'nft list table inet lockdown | grep -q "dport 443"'
probe open kiosk tcp $g 443; probe shut kiosk tcp $j 443
docker restart "$t" >/dev/null
sleep 5
on_t 'systemctl is-system-running --wait >/dev/null' || true
name_tailscale0
no "unit failed after boot" on_t 'systemctl is-active lockdown-firewall'
ok "fallback loaded" on_t 'nft list table inet lockdown'
probe shut kiosk tcp $g 443; probe shut www-data tcp $j 443; probe shut owner tcp 1.1.1.1 443
probe shut kiosk tcp $lan 443
probe open _apt tcp $g 80; probe open _apt tcp $lan 443; probe open systemd-timesync udp $g 123
probe open kiosk udp 100.100.100.100 53; probe open root tcp 1.1.1.1 443; probe open root tcp $g 22
ok "root udp to any address (Tailscale's direct path)" on_t "python3 -c 'import socket;socket.socket(2,2).sendto(b\"x\",(\"9.9.9.9\",41641))'"
out=$(on_t 'apt-get update 2>&1' || true)
grep -qE '^(E|W|Err):' <<<"$out" && bad "apt-get update on the fallback" || pass "apt-get update on the fallback"
ssh_checks
if out=$(play "$on"); then pass "a deploy repairs the file"; else bad "repair deploy"; echo "$out" | tail -30; fi
ok "unit active again" on_t 'systemctl is-active lockdown-firewall'
probe open kiosk tcp $g 443

echo "--- undo by hand, next deploy loads the rules again"
on_t 'nft delete table inet lockdown'
ok "SSH over the LAN again" sshq -i /keys/owner "owner@$lan_ip" true
ok "--check with the table gone" play "--check $on"
no "--check loads nothing" on_t 'nft list table inet lockdown'
ok "deploy again" play "$on"
ok "table back" on_t 'nft list table inet lockdown'
ssh_checks

echo "failures: $fails"
exit $((fails > 0))
