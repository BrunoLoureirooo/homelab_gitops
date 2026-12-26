#!/usr/bin/env bash
# Read-only check of Jellyfin's edge hardening (docs/plans/kiosk-edge-doorway.md section 7, PR-3).
# Run it after the checklist is done in the Jellyfin admin UI and before the kiosk forwards friends in.
# Jellyfin's network.xml and system.xml live on the jellyfin-config PVC and are managed through the UI, so
# the manifests cannot set them; this script only reads them with `kubectl exec` and changes nothing.
#
#   JF_POD_CIDR=<pod-cidr> JF_DOORWAY_IP=<doorway-tailnet-ip> [JF_DOORWAY_IP6=<doorway-tailnet-ipv6>] \
#     jellyfin-edge-check.sh
#
# Prints `<item> PASS|FAIL|INFO`, never a value (the proxy and subnet entries are host details); a failing
# list also gets the reason, naming entries by their position. Entries must be IPv4 addresses or
# address/prefix; host names FAIL. IPv6 FAILs too, except a single address in LocalNetworkSubnets.
#   known-proxies        KnownProxies must cover the whole pod range, with every entry inside it (item 2)
#   local-networks       LocalNetworkSubnets must be set, and no entry may be wider than /24, hold the
#                        doorway address or overlap the pod range; `!` entries only exclude (item 3).
#                        IPv6: one address (bare or /128) per entry, not the doorway's, not loopback,
#                        unspecified, link-local or IPv4-mapped
#   enable-remote-access FAIL unless EnableRemoteAccess is true (item 10)
#   quick-connect        INFO on|off (item 7: leave it on; native apps sign in with Quick Connect)
# Exit 0 when no item FAILs, 1 when one does, 2 when the check cannot run (input, python3, files).
#
# Env: JF_POD_CIDR (required, the range that covers the pods, the address Jellyfin sees its proxy come from),
# JF_DOORWAY_IP (required, the doorway host's tailnet address), JF_DOORWAY_IP6 (its tailnet IPv6 address, required when LocalNetworkSubnets
# has an IPv6 entry), JF_NAMESPACE (default homeserver), JF_DEPLOY (default jellyfin). JF_NETWORK_XML and JF_SYSTEM_XML
# (paths) replace the kubectl reads. Self-test: .github/scripts/check-jellyfin-edge-selftest.sh.
set -uo pipefail

ns="${JF_NAMESPACE:-homeserver}"
dep="${JF_DEPLOY:-jellyfin}"

if [[ -z "${JF_POD_CIDR:-}" || -z "${JF_DOORWAY_IP:-}" ]]; then
  echo "set JF_POD_CIDR (the cluster's pod range) and JF_DOORWAY_IP (the doorway host's tailnet address)" >&2
  exit 2
fi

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

flag() { # <xml> <element>: prints true or false
  printf '%s\n' "$1" | sed -n "s|.*<$2>\([A-Za-z]*\)</$2>.*|\1|p" | head -n1 | tr '[:upper:]' '[:lower:]'
}

rc=0
check() { # <name> <ok 0/1>
  if (($2 == 0)); then echo "$1 PASS"; else echo "$1 FAIL"; rc=1; fi
}

# The two lists are judged on their contents, the way Jellyfin 12.4 reads them (NetworkUtils.TryParseToSubnet).
NET_XML="$net" python3 -I - <<'PY'
import ipaddress as ip
import os
import re
import sys
import xml.etree.ElementTree as ET

IPV4 = re.compile(r"[0-9]+(\.[0-9]+){3}(/[0-9]{1,2})?")
TAILNET = ip.ip_network((0x64400000, 10))  # the CGNAT range Tailscale addresses come from


def parse_v6(text):
    """A single IPv6 address, bare or /128, as (address, None); else (None, why not)."""
    address, slash, prefix = text.partition("/")
    if not re.fullmatch(r"[0-9A-Fa-f:.]+", address) or (slash and not re.fullmatch(r"[0-9]{1,3}", prefix)):
        return None, "is not a valid IPv6 address"
    try:
        ip6 = ip.IPv6Address(address)
    except ValueError:
        return None, "is not a valid IPv6 address"
    if slash and int(prefix) != 128:
        return None, "is an IPv6 range, only one single address is accepted"
    if ip6.is_unspecified or ip6.is_loopback or ip6.is_link_local or ip6.ipv4_mapped:
        return None, "is an unspecified, loopback, link-local or IPv4-mapped IPv6 address"
    return ip6, None


def die(message):
    print(message, file=sys.stderr)
    sys.exit(2)


def parse(text):
    """Returns (network, None), or (None, why the entry cannot be judged)."""
    if ":" in text:
        return None, "is IPv6, which this check does not accept"
    if not IPV4.fullmatch(text):
        return None, "is not an IPv4 address or address/prefix"
    try:
        net = ip.ip_network(text)
    except ValueError:
        return None, "is invalid (bad number or prefix, or host bits set)"
    if text == "0.0.0.0":  # Jellyfin reads a bare 0.0.0.0 as every address
        net = ip.ip_network((0, 0))
    return net, None


pod_text = os.environ["JF_POD_CIDR"]
pod = parse(pod_text)[0]
if pod is None or "/" not in pod_text or pod.overlaps(TAILNET):
    die("JF_POD_CIDR must be the IPv4 pod range as address/prefix (no host bits, not a tailnet range)")
doorway_text = os.environ["JF_DOORWAY_IP"]
doorway = parse(doorway_text)[0]
if doorway is None or "/" in doorway_text or doorway.prefixlen != 32:
    die("JF_DOORWAY_IP must be one IPv4 address, without a prefix")
doorway6_text = os.environ.get("JF_DOORWAY_IP6", "")
doorway6 = parse_v6(doorway6_text)[0]
if doorway6_text and (doorway6 is None or "/" in doorway6_text):
    die("JF_DOORWAY_IP6 must be one IPv6 address, without a prefix")

try:
    root = ET.fromstring(os.environ["NET_XML"])
except ET.ParseError:
    die("cannot parse Jellyfin's network.xml")
if root.tag != "NetworkConfiguration":
    die("network.xml is not a NetworkConfiguration")


def entries(name):
    return [(e.text or "").strip() for e in root.findall(name + "/string")]


def known_proxies():
    values = entries("KnownProxies")
    if not values:
        return ["is empty, so Jellyfin ignores X-Forwarded-For"]
    problems, nets = [], []
    for number, text in enumerate(values, 1):
        net, why = parse(text)
        if net is not None:
            if net.prefixlen == 0:
                why = "is every address"
            elif net.supernet_of(TAILNET):
                why = "contains the whole tailnet range"
            elif net.prefixlen < pod.prefixlen:
                why = "is wider than the pod range"
            elif not net.subnet_of(pod):
                why = "is outside the pod range"
            nets.append(net)
        if why:
            problems.append(f"entry {number} {why}")
    if not problems and not any(pod.subnet_of(n) for n in ip.collapse_addresses(nets)):
        problems.append("the entries do not cover the pod range")
    return problems


def local_networks():
    values = entries("LocalNetworkSubnets")
    if not values:
        return ["is empty, so Jellyfin counts every private address as local"]
    problems, included = [], 0
    for number, text in enumerate(values, 1):
        excluded = text.startswith("!")
        body = text[1:] if excluded else text
        included += not excluded
        if ":" in body:
            if doorway6 is None:
                die("set JF_DOORWAY_IP6 (the doorway host's tailnet IPv6 address): Local Networks has IPv6 entries")
            ip6, why = parse_v6(body)
            if not excluded and ip6 == doorway6:
                why = "is the doorway address"
            if why:
                problems.append(f"entry {number} {why}")
            continue
        net, why = parse(body)
        reasons = [why] if why else []
        # A `!` entry only takes addresses out of the local set, so it just has to parse.
        if not excluded and net is not None:
            if net.prefixlen < 24:
                reasons.append("is wider than /24")
            if doorway.subnet_of(net):
                reasons.append("contains the doorway address")
            if net.overlaps(pod):
                reasons.append("overlaps the pod range")
        if reasons:
            problems.append(f"entry {number} " + " and ".join(reasons))
    if not included:
        problems.append("has only ! entries, so Jellyfin counts every private address as local")
    return problems


failed = False
for item, problems in (("known-proxies", known_proxies()), ("local-networks", local_networks())):
    failed = failed or bool(problems)
    print(f"{item} FAIL: {'; '.join(problems)}" if problems else f"{item} PASS")
sys.exit(3 if failed else 0)
PY
case $? in
  0) ;;
  3) rc=1 ;;
  *) exit 2 ;;
esac
remote=1
[[ "$(flag "$net" EnableRemoteAccess)" != true ]] || remote=0
check enable-remote-access "$remote"

case "$(flag "$sys" QuickConnectAvailable)" in
  true) echo "quick-connect INFO on" ;;
  false) echo "quick-connect INFO off" ;;
  *) echo "quick-connect INFO unknown" ;;
esac
exit "$rc"
