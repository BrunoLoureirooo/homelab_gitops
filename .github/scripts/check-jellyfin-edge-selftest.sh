#!/usr/bin/env bash
# Proof for talos/scripts/jellyfin-edge-check.sh: which network.xml lists pass and which fail. A fake
# `kubectl` on PATH serves the fixture XML, so nothing contacts a cluster or a Jellyfin. The addresses are
# documentation and benchmark ranges, plus the broad ranges the script must refuse. Prints
# `SELFTEST <case> PASS|FAIL` with expected and got (known-proxies/local-networks, exit code); exit 1 on any FAIL.
#
# Env: JF_CHECK_SCRIPT (default the repo's script), to run the table against another version.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
script="${JF_CHECK_SCRIPT:-$here/../../talos/scripts/jellyfin-edge-check.sh}"
if [[ ! -f "$script" ]]; then
  echo "OK (no jellyfin-edge-check.sh)"
  exit 0
fi

scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
fail=0

mkdir -p "$scratch/bin"
cat >"$scratch/bin/kubectl" <<'FAKE'
#!/usr/bin/env bash
# Answers only `kubectl ... exec deploy/<name> -- cat /config/config/<file>`.
[[ " $* " == *" exec deploy/jellyfin -- cat /config/config/"* ]] || exit 1
cat "$FAKE_DIR/${!###*/}"
FAKE
chmod +x "$scratch/bin/kubectl"
printf '%s\n' '<ServerConfiguration><QuickConnectAvailable>true</QuickConnectAvailable></ServerConfiguration>' \
  >"$scratch/system.xml"

list() { # <element> <entries separated by |, empty for none>
  local e item
  if [[ -z "$2" ]]; then
    echo "  <$1 />"
    return
  fi
  echo "  <$1>"
  IFS='|' read -r -a e <<<"$2"
  for item in "${e[@]}"; do echo "    <string>$item</string>"; done
  echo "  </$1>"
}

pod=198.18.0.0/16
doorway=203.0.113.7
doorway6=2001:db8::7
lan=192.0.2.0/24

run() { # <case> <known PASS|FAIL> <local PASS|FAIL> <reason substring or -> <known entries> <local entries>
  local out rc got want_rc=0 verdict=PASS
  {
    echo '<?xml version="1.0" encoding="utf-8"?>'
    echo '<NetworkConfiguration xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance">'
    list KnownProxies "$5"
    list LocalNetworkSubnets "$6"
    echo '  <EnableRemoteAccess>true</EnableRemoteAccess>'
    echo '</NetworkConfiguration>'
  } >"$scratch/network.xml"
  out="$(PATH="$scratch/bin:$PATH" FAKE_DIR="$scratch" JF_NETWORK_XML='' JF_SYSTEM_XML='' \
    JF_NAMESPACE='' JF_DEPLOY='' JF_POD_CIDR="$pod" JF_DOORWAY_IP="$doorway" JF_DOORWAY_IP6="$doorway6" bash "$script" 2>&1)"
  rc=$?
  got="$(awk '$1 == "known-proxies" {k = substr($2, 1, 4)} $1 == "local-networks" {l = substr($2, 1, 4)}
    END {print k "/" l}' <<<"$out")"
  [[ "$2$3" == PASSPASS ]] || want_rc=1
  [[ "$got" == "$2/$3" && $rc == "$want_rc" ]] || verdict=FAIL
  [[ "$4" == - || "$out" == *"$4"* ]] || verdict=FAIL
  # The output must never repeat an address.
  grep -qE '[0-9]+\.[0-9]+\.[0-9]+|::' <<<"$out" && verdict=FAIL
  [[ $verdict == PASS ]] || fail=1
  echo "SELFTEST $1 $verdict expected=$2/$3,rc=$want_rc got=$got,rc=$rc"
}

# case                 known local reason                    KnownProxies            LocalNetworkSubnets
run good               PASS PASS -                           "$pod"                  "$lan|203.0.113.20"
run good-split-proxies PASS PASS -                           "198.18.0.0/17|198.18.128.0/17" "$lan"
run spaces             PASS PASS -                           "  $pod  "              " $lan "
run both-empty         FAIL FAIL "every private address"     ""                      ""
run proxies-empty      FAIL PASS "ignores X-Forwarded-For"   ""                      "$lan"
run proxies-all-v4     FAIL PASS "is every address"          "0.0.0.0/0"             "$lan"
run proxies-bare-zero  FAIL PASS "is every address"          "$pod|0.0.0.0"          "$lan"
run proxies-all-v6     FAIL PASS "is IPv6"                   "$pod|::/0"             "$lan"
run proxies-tailnet    FAIL PASS "whole tailnet range"       "$pod|100.64.0.0/10"    "$lan"
run proxies-too-wide   FAIL PASS "wider than the pod range"  "198.18.0.0/15"         "$lan"
run proxies-doorway    FAIL PASS "outside the pod range"     "$pod|$doorway/32"      "$lan"
run proxies-outside    FAIL PASS "outside the pod range"     "$pod|192.0.2.9"        "$lan"
run proxies-one-pod    FAIL PASS "do not cover"              "198.18.0.9"            "$lan"
run proxies-host-bits  FAIL PASS "host bits"                 "198.18.0.1/16"         "$lan"
run proxies-hostname   FAIL PASS "not an IPv4"               "$pod|proxy.invalid"    "$lan"
run proxies-bang       FAIL PASS "not an IPv4"               "$pod|!198.18.0.9"      "$lan"
run local-empty        PASS FAIL "every private address"     "$pod"                  ""
run local-all          PASS FAIL "wider than /24"            "$pod"                  "0.0.0.0/0"
run local-bare-zero    PASS FAIL "wider than /24"            "$pod"                  "0.0.0.0"
run local-tailnet      PASS FAIL "wider than /24"            "$pod"                  "100.64.0.0/10"
run local-class-a      PASS FAIL "wider than /24"            "$pod"                  "$lan|10.0.0.0/8"
run local-class-b      PASS FAIL "wider than /24"            "$pod"                  "172.16.0.0/12"
run local-class-c      PASS FAIL "wider than /24"            "$pod"                  "192.168.0.0/16"
run local-slash-23     PASS FAIL "wider than /24"            "$pod"                  "192.0.2.0/23"
run local-doorway      PASS FAIL "doorway address"           "$pod"                  "$doorway"
run local-doorway-net  PASS FAIL "doorway address"           "$pod"                  "203.0.113.0/24"
run local-pod-address  PASS FAIL "overlaps the pod range"    "$pod"                  "198.18.0.9"
run local-pod-net      PASS FAIL "overlaps the pod range"    "$pod"                  "198.18.4.0/24"
run local-host-bits    PASS FAIL "host bits"                 "$pod"                  "192.0.2.5/24"
run local-netmask      PASS FAIL "not an IPv4"               "$pod"                  "192.0.2.0/255.255.255.0"
run local-garbage      PASS FAIL "not an IPv4"               "$pod"                  "$lan|home"
run local-empty-entry  PASS FAIL "not an IPv4"               "$pod"                  "$lan||203.0.113.20"
run local-mixed-v6     PASS FAIL "entry 2 is an IPv6 range"  "$pod"                  "$lan|2001:db8::/64"
run local-mapped-v6    PASS FAIL "IPv4-mapped"               "$pod"                  "::ffff:$doorway"
run local-exclusion    PASS PASS -                           "$pod"                  "$lan|!192.0.2.9|!$pod"
run local-only-bang    PASS FAIL "only ! entries"            "$pod"                  "!$pod"
run local-bang-no-help PASS FAIL "doorway address"           "$pod"                  "203.0.113.0/24|!$doorway"
run local-bang-garbage PASS FAIL "not an IPv4"               "$pod"                  "$lan|! 192.0.2.9"
run local-bang-v6      PASS PASS -                           "$pod"                  "$lan|!2001:db8::1"
run local-v6-single    PASS PASS -                           "$pod"                  "$lan|2001:db8::1|2001:db8::2/128"
run local-v6-only      PASS PASS -                           "$pod"                  "2001:db8::1"
run local-v6-slash-127 PASS FAIL "IPv6 range"                "$pod"                  "$lan|2001:db8::2/127"
run local-v6-all       PASS FAIL "IPv6 range"                "$pod"                  "$lan|::/0"
run local-v6-unspec    PASS FAIL "unspecified"               "$pod"                  "$lan|::"
run local-v6-loopback  PASS FAIL "loopback"                  "$pod"                  "$lan|::1"
run local-v6-linklocal PASS FAIL "link-local"                "$pod"                  "$lan|fe80::1"
run local-v6-zone      PASS FAIL "not a valid IPv6"          "$pod"                  "$lan|fe80::1%eth0"
run local-v6-doorway   PASS FAIL "is the doorway address"    "$pod"                  "$lan|2001:DB8:0:0::7/128"
run local-v6-bang-wide PASS FAIL "IPv6 range"                "$pod"                  "$lan|!2001:db8::/64"

# Missing or unusable inputs stop the check with exit 2.
refuse() { # <case> <pod range> <doorway> [<doorway IPv6>]
  local rc verdict=PASS
  PATH="$scratch/bin:$PATH" FAKE_DIR="$scratch" JF_NETWORK_XML='' JF_SYSTEM_XML='' JF_NAMESPACE='' \
    JF_DEPLOY='' JF_POD_CIDR="$2" JF_DOORWAY_IP="$3" JF_DOORWAY_IP6="${4:-}" bash "$script" >/dev/null 2>&1
  rc=$?
  [[ $rc == 2 ]] || { verdict=FAIL && fail=1; }
  echo "SELFTEST $1 $verdict expected=rc=2 got=rc=$rc"
}
printf '%s\n' "<NetworkConfiguration><LocalNetworkSubnets><string>2001:db8::1</string></LocalNetworkSubnets></NetworkConfiguration>" \
  >"$scratch/network.xml"
refuse no-doorway6-with-v6 "$pod" "$doorway"
refuse doorway6-is-v4 "$pod" "$doorway" "$doorway"
refuse doorway6-with-prefix "$pod" "$doorway" "$doorway6/128"
refuse no-pod-range "" "$doorway"
refuse no-doorway "$pod" ""
refuse pod-range-all "0.0.0.0/0" "$doorway"
refuse pod-range-no-prefix "198.18.0.0" "$doorway"
refuse doorway-with-prefix "$pod" "$doorway/32"

exit "$fail"
