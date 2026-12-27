#!/usr/bin/env bash
# Create and seal Authentik's secrets, once, before the first sync (docs/dr/authentik.md).
#
#   seal-authentik.sh          needs kubectl, kubeseal, mc, openssl, python3, curl and the cluster
#
# 1. Asks for the address Authentik will have (it holds the tailnet name, so it is sealed too).
# 2. In the LIVE backup MinIO: creates the bucket authentik-pg, a user and a policy that lets this user
#    reach only that bucket. It changes nothing else in the cluster.
# 3. Generates the secret key and the first admin password, seals everything with the repo's public
#    certificate into talos/sealed-secrets/ and lists both files in the kustomization.
# 4. Puts the admin password on the clipboard for your password manager. Only its hash is sealed.
#
# Values live in this process only: nothing secret is printed, written to disk or put on a command line.
# KUBE_CONTEXT (default admin@homelab-ts) and SEAL_CERT (default the repo's certificate) can be overridden.
set -euo pipefail

ctx="${KUBE_CONTEXT:-admin@homelab-ts}"
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cert="${SEAL_CERT:-$root/argocd/sealed-secrets/pub-cert.pem}"
dir="$root/talos/sealed-secrets"
port=19000

die() { echo "seal-authentik: $*" >&2; exit 1; }
for t in kubectl kubeseal mc openssl python3 curl; do
  command -v "$t" >/dev/null 2>&1 || die "$t is not installed"
done
for f in authentik-secrets authentik-pg-s3; do
  [[ ! -e "$dir/$f.yaml" ]] || die "$dir/$f.yaml already exists; delete it first to start over"
done

read -rp "Authentik address (https://authentik.<tailnet>.ts.net): " url
[[ "$url" =~ ^https://[a-z0-9.-]+$ ]] || die "the address must look like https://name.domain, without a path"

secret_of() { kubectl --context "$ctx" -n velero get secret minio-root -o "jsonpath={.data.$1}" | base64 -d; }
random() { openssl rand -hex 16; }

echo "== MinIO: bucket and user authentik-pg"
kubectl --context "$ctx" -n velero port-forward svc/velero-backup-target "$port:9000" >/dev/null 2>&1 &
pf=$!
disown "$pf"
tmp="$(mktemp -d)" # mc's own settings and the policy, no secrets
copied= # set while the password is on the clipboard, so that Ctrl-C clears it too
trap 'kill "$pf" 2>/dev/null || true; rm -rf "$tmp"; [[ -z "$copied" ]] || printf "" | pbcopy' EXIT
for _ in $(seq 1 30); do
  curl -fsS "http://localhost:$port/minio/health/live" >/dev/null 2>&1 && break
  sleep 1
done
kill -0 "$pf" 2>/dev/null || die "port $port is in use or the cluster is not reachable"
export MC_CONFIG_DIR="$tmp"
MC_HOST_ak="http://$(secret_of MINIO_ROOT_USER):$(secret_of MINIO_ROOT_PASSWORD)@localhost:$port"
export MC_HOST_ak
sed 's/@@BUCKET@@/authentik-pg/g' "$root/talos/dr/minio/policy.json.tmpl" >"$tmp/policy.json"
s3_secret="$(random)" # MinIO takes at most 40 characters
mc mb --ignore-existing ak/authentik-pg >/dev/null
mc admin policy create ak backup-authentik-pg "$tmp/policy.json" >/dev/null
printf '%s\n%s\n' authentik-pg "$s3_secret" | mc admin user add ak >/dev/null # an existing user gets the new password
mc admin policy detach ak backup-authentik-pg --user authentik-pg >/dev/null 2>&1 || true
mc admin policy attach ak backup-authentik-pg --user authentik-pg >/dev/null
MC_HOST_akpg="http://authentik-pg:$s3_secret@localhost:$port" mc ls akpg/authentik-pg >/dev/null || die "the new MinIO user cannot read its bucket"

seal() { # seal NAME KEY VALUE [KEY VALUE ...], values through a pipe
  local name="$1"
  shift
  printf '%s\0' "$@" | python3 -c '
import base64, json, sys
v = sys.stdin.buffer.read().split(b"\0")[:-1]
data = {k.decode(): base64.b64encode(x).decode() for k, x in zip(v[::2], v[1::2])}
print(json.dumps({"apiVersion": "v1", "kind": "Secret", "data": data,
                  "metadata": {"name": sys.argv[1], "namespace": "authentik"}}))' "$name" |
    KUBECONFIG=/dev/null kubeseal --cert "$cert" --format yaml >"$tmp/$name.yaml"
}

echo "== sealing"
password="$(random)"
# The format Authentik 2026.11 accepts: PBKDF2-SHA256, 1,000,000 rounds.
# shellcheck disable=SC2016 # the $ are part of the hash format
hash="$(printf %s "$password" | python3 -c '
import base64, hashlib, secrets, sys
salt = secrets.token_hex(16)
key = hashlib.pbkdf2_hmac("sha256", sys.stdin.buffer.read(), salt.encode(), 1000000)
print("pbkdf2_sha256$1000000$" + salt + "$" + base64.b64encode(key).decode())')"
seal authentik-pg-s3 ACCESS_KEY_ID authentik-pg ACCESS_SECRET_KEY "$s3_secret"
seal authentik-secrets AUTHENTIK_SECRET_KEY "$(random)$(random)" AUTHENTIK_WEB__BASE_URL "$url" \
  AUTHENTIK_BOOTSTRAP_PASSWORD_HASH "$hash"
for f in authentik-pg-s3 authentik-secrets; do
  mv "$tmp/$f.yaml" "$dir/$f.yaml"
  grep -qxF "  - $f.yaml" "$dir/kustomization.yaml" || printf '  - %s.yaml\n' "$f" >>"$dir/kustomization.yaml"
done

copied=1
printf %s "$password" | pbcopy
read -rp "The password of the user akadmin is on the clipboard. Save it in the password manager, then press Enter: "
echo "done: commit talos/sealed-secrets/ (two new files and kustomization.yaml)"
