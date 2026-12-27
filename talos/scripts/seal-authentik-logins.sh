#!/usr/bin/env bash
# Create and seal the secret half of Authentik's logins (docs/dr/authentik-logins.md).
#
#   seal-authentik-logins.sh            needs kubeseal, openssl, python3 and the Tailscale app; not the cluster
#   seal-authentik-logins.sh way-back   only a new temporary admin, for when no admin can log in any more
#
# The first form only makes what is missing in talos/sealed-secrets/, so delete a file and run it again to renew it:
#   authentik-admin-devices   the devices admins may log in from. Asks for their names; addresses and
#                             login come from Tailscale (template: authentik-admin-devices.yaml.tmpl).
#   authentik-ldap            the LDAP outpost's token and TLS key, and the password Jellyfin searches
#                             with, which goes on the clipboard for Jellyfin's LDAP page.
#   authentik-ldap-ca         the outpost's certificate for Jellyfin, always made together with authentik-ldap.
#
# Values live in this process only: nothing secret is printed, written to disk or put on a command line.
# SEAL_CERT (default the repo's certificate) and TAILSCALE (the command) can be overridden.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cert="${SEAL_CERT:-$root/argocd/sealed-secrets/pub-cert.pem}"
dir="$root/talos/sealed-secrets"
template="$root/talos/scripts/authentik-admin-devices.yaml.tmpl"
tailscale="${TAILSCALE:-$(command -v tailscale || echo /Applications/Tailscale.app/Contents/MacOS/Tailscale)}"
host=authentik-ldap.authentik.svc.cluster.local

die() { echo "seal-authentik-logins: $*" >&2; exit 1; }
for t in kubeseal openssl python3; do
  command -v "$t" >/dev/null 2>&1 || die "$t is not installed"
done
tmp="$(mktemp -d)" # sealed files only
copied= # set while a password is on the clipboard, so that Ctrl-C clears it too
trap 'rm -rf "$tmp"; [[ -z "$copied" ]] || printf "" | pbcopy' EXIT

seal() { # seal NAMESPACE NAME KEY VALUE [KEY VALUE ...], values through a pipe
  local ns="$1" name="$2"
  shift 2
  printf '%s\0' "$@" | python3 -c '
import base64, json, sys
v = sys.stdin.buffer.read().split(b"\0")[:-1]
data = {k.decode(): base64.b64encode(x).decode() for k, x in zip(v[::2], v[1::2])}
print(json.dumps({"apiVersion": "v1", "kind": "Secret", "data": data,
                  "metadata": {"name": sys.argv[2], "namespace": sys.argv[1]}}))' "$ns" "$name" |
    KUBECONFIG=/dev/null kubeseal --cert "$cert" --format yaml >"$tmp/$name.yaml"
}
keep() { # move the sealed files into the repo and list them
  for f in "$@"; do
    mv "$tmp/$f.yaml" "$dir/$f.yaml"
    grep -qxF "  - $f.yaml" "$dir/kustomization.yaml" || printf '  - %s.yaml\n' "$f" >>"$dir/kustomization.yaml"
    echo "sealed $f"
  done
}

if [[ "${1:-}" == way-back ]]; then
  # A new name every time: an account that has a passkey already would ask for it. `created`: it is made
  # once, and never switched on again after you deactivate it. Only the hash of the password is sealed.
  name="way-back-$(date +%y%m%d-%H%M%S)"
  password="$(openssl rand -hex 24)"
  # shellcheck disable=SC2016 # the $ are part of the hash format
  blueprint="$(printf %s "$password" | python3 -c '
import base64, hashlib, secrets, sys
salt = secrets.token_hex(16)
key = hashlib.pbkdf2_hmac("sha256", sys.stdin.buffer.read(), salt.encode(), 1000000)
print(f"""version: 1
metadata:
  name: homelab-way-back
entries:
  - model: authentik_core.user
    state: created
    identifiers: {{username: {sys.argv[1]}}}
    attrs:
      name: Temporary admin
      groups: [!Find [authentik_core.group, [name, homelab-admins]]]
      password_hash: pbkdf2_sha256$1000000${salt}${base64.b64encode(key).decode()}""")' "$name")"
  seal authentik authentik-way-back way-back.yaml "$blueprint"
  keep authentik-way-back
  copied=1
  printf %s "$password" | pbcopy
  read -rp "The password of $name is on the clipboard. Save it in the password manager, then press Enter: "
  echo "done: commit talos/sealed-secrets/, and remove authentik-way-back again after use"
  exit
fi
[[ $# -eq 0 ]] || die "unknown argument: $1"

if [[ ! -e "$dir/authentik-admin-devices.yaml" ]]; then
  read -rp "Tailscale names of the admin devices, separated by spaces: " devices
  # Refuses an unknown or tagged device, another person's device, and any placeholder that is left.
  blueprint="$("$tailscale" status --json | python3 -c '
import ipaddress, re, sys, json
status, names = json.load(sys.stdin), sys.argv[2].lower().split()
me = status["Self"]["UserID"]
login = status["User"][str(me)]["LoginName"]
known = {d["DNSName"].split(".")[0].lower(): d for d in [status["Self"], *(status["Peer"] or {}).values()]}
addresses = []
if not names:
    sys.exit("no device given")
for name in names:
    device = known.get(name)
    if not device or device.get("Tags") or device["UserID"] != me:
        sys.exit(f"{name}: not one of your own devices in this tailnet")
    addresses += [str(ipaddress.ip_address(a)) for a in device["TailscaleIPs"]]
if not re.fullmatch(r"[A-Za-z0-9._%+@-]+", login):
    sys.exit("unexpected characters in the Tailscale login")
text = open(sys.argv[1]).read().split("\nversion:", 1)[1]
text = "version:" + text.replace("@@LOGIN@@", login).replace("@@ADDRESSES@@", " ".join(addresses))
if "@@" in text or login not in text or not addresses:
    sys.exit("the template still has a placeholder")
print(text, end="")' "$template" "$devices")" || die "no admin devices sealed"
  seal authentik authentik-admin-devices admin-devices.yaml "$blueprint"
  keep authentik-admin-devices
fi

if [[ ! -e "$dir/authentik-ldap.yaml" ]]; then
  password="$(openssl rand -hex 32)"
  key="$(openssl ecparam -name prime256v1 -genkey -noout)"
  crt="$(openssl req -x509 -sha256 -days 3650 -key <(printf '%s\n' "$key") -config <(
    printf '%s\n' '[req]' 'distinguished_name = dn' 'x509_extensions = ext' 'prompt = no' \
      '[dn]' 'CN = authentik-ldap' '[ext]' 'basicConstraints = critical,CA:FALSE' \
      'keyUsage = critical,digitalSignature' 'extendedKeyUsage = serverAuth' "subjectAltName = DNS:$host"
  ))"
  seal authentik authentik-ldap outpost-token "$(openssl rand -hex 32)" bind-password "$password" \
    tls.crt "$crt" tls.key "$key"
  seal homeserver authentik-ldap-ca authentik-ldap.pem "$crt"
  keep authentik-ldap authentik-ldap-ca
  copied=1
  printf %s "$password" | pbcopy
  read -rp "The LDAP bind password is on the clipboard. Save it in the password manager, then press Enter: "
fi
echo "done: commit talos/sealed-secrets/"
