#!/usr/bin/env bash
# Create and seal the secrets of one app that logs in with Authentik (docs/dr/sso-apps.md).
#
#   seal-sso-app.sh immich     first copy Immich's settings: Administration, Settings, "Copy to clipboard"
#   seal-sso-app.sh vaultwarden
#
# It makes a new client secret and seals both sides of it: authentik-<app> for Authentik, and what the app itself
# reads. They only work together, so commit all files at once. It refuses to overwrite; delete the sealed files
# first to renew.
#
# Needs kubeseal, openssl and python3, not the cluster. It asks for the addresses, because they hold the tailnet
# name, which is not committed. Values live in this process only: nothing secret is printed, written to disk or put
# on a command line. SEAL_CERT (default the repo's certificate) can be overridden.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cert="${SEAL_CERT:-$root/argocd/sealed-secrets/pub-cert.pem}"
dir="$root/talos/sealed-secrets"

die() { echo "seal-sso-app: $*" >&2; exit 1; }
for t in kubeseal openssl python3; do
  command -v "$t" >/dev/null 2>&1 || die "$t is not installed"
done
tmp="$(mktemp -d)" # sealed files only
trap 'rm -rf "$tmp"' EXIT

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
keep() { # move the sealed files into the repo and list them; refuse to overwrite
  for f in "$@"; do
    [[ ! -e "$dir/$f.yaml" ]] || die "$f.yaml already exists; delete it first to renew it"
    mv "$tmp/$f.yaml" "$dir/$f.yaml"
    grep -qxF "  - $f.yaml" "$dir/kustomization.yaml" || printf '  - %s.yaml\n' "$f" >>"$dir/kustomization.yaml"
    echo "sealed $f"
  done
}
ask() { # ask QUESTION [DEFAULT]: an address
  local a
  read -rp "$1${2:+ [$2]}: " a
  a="${a:-${2:-}}"
  [[ "$a" =~ ^https://[a-z0-9.-]+$ ]] || die "the address must look like https://name.domain, without a path"
  printf %s "$a"
}

app="${1:-}"
[[ $# -eq 1 ]] || die "usage: seal-sso-app.sh immich|vaultwarden"
authentik="$(ask "Authentik address (https://authentik.<tailnet>.ts.net)")"
issuer="$authentik/application/o/$app/"
secret="$(openssl rand -hex 32)"

case "$app" in
  immich)
    url="$(ask "Immich address" "https://immich.${authentik#*.}")"
    # The file replaces all settings of Immich, and a missing one falls back to its default without a word. So it is
    # the complete export with only the login changed, once with and once without password login.
    config() { # config true|false
      printf '%s\0' "$issuer" "$secret" "$1" "$(pbpaste)" | python3 -c '
import json, sys
issuer, secret, password, export = sys.stdin.read().split("\0")[:4]
sections = """backup ffmpeg image integrityChecks job library logging machineLearning map metadata newVersionCheck
nightlyTasks notifications oauth passwordLogin reverseGeocoding server storageTemplate templates theme trash user"""
try:
    settings = json.loads(export)
    missing = set(sections.split()) - set(settings)
except (ValueError, TypeError):
    sys.exit("the clipboard does not hold the settings of Immich")
if missing:
    sys.exit("the settings on the clipboard are not complete: " + " ".join(sorted(missing)))
settings["oauth"].update(enabled=True, autoRegister=True, buttonText="Log in with Authentik", issuerUrl=issuer,
                         clientId="immich", clientSecret=secret, scope="openid email profile",
                         signingAlgorithm="RS256", tokenEndpointAuthMethod="client_secret_post")
settings["passwordLogin"]["enabled"] = password == "true"
print(json.dumps(settings, indent=2))'
    }
    with="$(config true)" || exit 1
    without="$(config false)" || exit 1
    seal authentik authentik-immich immich-client-secret "$secret" immich-url "$url"
    seal homeserver immich-config immich-config.yaml "$with"
    seal homeserver immich-config-sso-only immich-config.yaml "$without"
    keep authentik-immich immich-config immich-config-sso-only
    printf "" | pbcopy
    ;;
  vaultwarden)
    url="$(ask "Vaultwarden address" "https://vaultwarden.${authentik#*.}")"
    # Vaultwarden takes its SSO settings as environment variables (talos/values/vaultwarden.yaml), not a config
    # file: the authority (Authentik's address with the trailing slash) and the client secret, sealed as one
    # Secret in the homeserver namespace. SSO_AUTHORITY holds the tailnet name, so it is never committed either.
    seal authentik authentik-vaultwarden vaultwarden-client-secret "$secret" vaultwarden-url "$url"
    seal homeserver vaultwarden-sso SSO_AUTHORITY "$issuer" SSO_CLIENT_SECRET "$secret"
    keep authentik-vaultwarden vaultwarden-sso
    ;;
  *)
    die "usage: seal-sso-app.sh immich|vaultwarden"
    ;;
esac
echo "done: commit talos/sealed-secrets/"
