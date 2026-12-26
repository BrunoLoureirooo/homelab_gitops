#!/usr/bin/env bash
# Read-only check of Jellyfin's edge hardening (docs/plans/kiosk-edge-doorway.md section 7, PR-3).
# Run it after the checklist is done in the Jellyfin admin UI and before the kiosk forwards friends in.
# Jellyfin's network.xml and system.xml live on the jellyfin-config PVC and are managed through the UI, so
# the manifests cannot set them; this script only reads them with `kubectl exec` and changes nothing.
#
#   jellyfin-edge-check.sh
#
# Prints `<item> PASS|FAIL|INFO`, never a value (the proxy and subnet entries are host details).
#   known-proxies        FAIL while KnownProxies is empty (checklist item 2)
#   local-networks       FAIL while LocalNetworkSubnets is empty (item 3)
#   enable-remote-access FAIL unless EnableRemoteAccess is true (item 10)
#   quick-connect        INFO on|off (item 7: leave it on; native apps sign in with Quick Connect)
# Exit 0 when no item FAILs, 1 when one does, 2 when the files cannot be read.
#
# Env: JF_NAMESPACE (default homeserver), JF_DEPLOY (default jellyfin). JF_NETWORK_XML and JF_SYSTEM_XML
# (paths) replace the kubectl reads, for the offline self-test.
set -uo pipefail

ns="${JF_NAMESPACE:-homeserver}"
dep="${JF_DEPLOY:-jellyfin}"

read_cfg() { # <file name> <override path>
  if [[ -n "${2:-}" ]]; then
    cat "$2"
  else
    kubectl --request-timeout=15s -n "$ns" exec "deploy/$dep" -- cat "/config/config/$1" 2>/dev/null
  fi
}

if ! { net="$(read_cfg network.xml "${JF_NETWORK_XML:-}")" && sys="$(read_cfg system.xml "${JF_SYSTEM_XML:-}")"; }; then
  echo "cannot read Jellyfin's network.xml or system.xml (is the pod running and kubectl pointed at the cluster?)" >&2
  exit 2
fi
[[ -n "$net" && -n "$sys" ]] || {
  echo "cannot read Jellyfin's network.xml or system.xml (empty)" >&2
  exit 2
}

# A list element is filled when it has at least one <string> child; `<X />` and `<X></X>` are empty.
filled() { # <xml> <element>
  printf '%s\n' "$1" | sed -n "/<$2>/,/<\/$2>/p" | grep -q '<string>'
}
flag() { # <xml> <element>: prints true or false
  printf '%s\n' "$1" | sed -n "s|.*<$2>\([A-Za-z]*\)</$2>.*|\1|p" | head -n1 | tr '[:upper:]' '[:lower:]'
}

rc=0
check() { # <name> <ok 0/1>
  if (($2 == 0)); then echo "$1 PASS"; else echo "$1 FAIL"; rc=1; fi
}

filled "$net" KnownProxies
check known-proxies $?
filled "$net" LocalNetworkSubnets
check local-networks $?
[[ "$(flag "$net" EnableRemoteAccess)" == true ]]
check enable-remote-access $?

case "$(flag "$sys" QuickConnectAvailable)" in
  true) echo "quick-connect INFO on" ;;
  false) echo "quick-connect INFO off" ;;
  *) echo "quick-connect INFO unknown" ;;
esac
exit "$rc"
