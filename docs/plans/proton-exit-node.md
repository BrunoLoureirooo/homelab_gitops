# Plan: a Tailscale exit node whose internet traffic leaves through Proton VPN

Audience: the owner, and later a local language model that writes the manifests. This is a DESIGN: it holds no
manifests and changes nothing. Every change it describes lands as its own PR, the owner merges it, then the owner
syncs Argo CD. Where it says STOP, stop and ask the owner.

Written 2026-12-10. Nothing here is deployed. Backlog item: "VPN for the rest of the tailnet" (`docs/BACKLOG.md:27`).

Facts are marked `[verified <url>]` (official documentation, read 2026-12-10), `[repo <path>:<line>]` (this repository
at the commit this branch starts from), `[live]` (read-only `kubectl`/logs against the cluster on 2026-12-10) or
`[UNVERIFIED]` (not confirmed; section 12 lists each one and how to confirm it).

## 0. Purpose, scope, non-goals, definition of done

**Purpose.** The owner's own devices (Mac, work Mac, iPhone, victus, the Arch desktop) can pick one exit node in the
Tailscale app. With it selected, their internet traffic leaves through Proton VPN; tailnet traffic (Jellyfin, Immich,
...) stays on direct tailnet paths; it works from any network. It replaces the router-level Proton VPN, and it solves
iOS allowing only one VPN at a time (the Proton app and Tailscale cannot run together there).

**Non-goals.** The Talos nodes and every other homelab device never use this exit node. No LAN-wide routing (devices
without Tailscale are not covered). No changes to qBittorrent's gluetun. No public exposure. No VPS.

**Done when** the test plan (section 9) passes from the iPhone and one Mac, and the owner has decided D1-D7 (section 11).

## 1. What exists today (checked 2026-12-10)

| Fact | Source |
|---|---|
| qBittorrent runs behind a gluetun native sidecar (init container with `restartPolicy: Always`), ProtonVPN WireGuard, gluetun v3.41.3 pinned by digest, `privileged: true`, `strategy: Recreate`, `dnsPolicy: None` with `127.0.0.1`, exec probes running `/gluetun-entrypoint healthcheck`, a wrapper that deletes stale `table 51820` rules before start | `[repo talos/manifests/arr/qbittorrent.yaml:93,113-118,177-234]` |
| Its secret `gluetun-vpn` holds `WIREGUARD_PRIVATE_KEY` and the pod network range (sealed because the guard rejects private address literals) | `[repo talos/sealed-secrets/kustomization.yaml]`, `[repo talos/manifests/arr/qbittorrent.yaml:208-215]` |
| Its gluetun runs with WireGuard MTU 1320, IPv6 off for DNS, control server on `:8000`, health server on `127.0.0.1:9999` | `[live]` gluetun settings summary in `kubectl -n arr logs deploy/qbittorrent -c gluetun` |
| Tailscale operator and every proxy run v1.102.3; the Talos nodes run the Tailscale extension 1.102.3, untagged, and their node addresses are tailnet addresses | `[live]` `kubectl -n tailscale get deploy,sts -o wide`, `kubectl get nodes -o wide` |
| Pod MTU is 1230 (flannel runs over `tailscale0`, MTU 1280); operator proxies set `TS_DEBUG_MTU=1150` because of it | `[repo argocd/manifests/tailscale-operator/proxyclass.yaml:4-26]` |
| `pod-udp-snat` DaemonSet (plain masquerade for pod UDP, instead of flannel's `fully-random`) is on main and running on all 3 nodes | `[repo talos/manifests-src/cluster-baseline/pod-udp-snat.yaml:1-23]`, `[live]` `kubectl -n kube-system get ds pod-udp-snat` |
| With it, proxies on mini01 mostly report `varies=false` (easy NAT) and `via=direct`; the proxy on mini03 flips between `varies=true` and `false` | `[live]` 24 h of `NetInfo` lines in `ts-jellyfin-*`, `ts-immich-*`, `ts-grafana-*` logs |
| No peer relay is defined anywhere in the repo | `git grep -i -E 'peer.?relay|relay-server'` returned nothing |
| The tailnet policy is NOT in the repo; it lives in the admin console. The repo only documents parts of it (an allow-all grant narrowed to `autogroup:member`, `tag:k8s`, `tag:k8s-operator`; `tag:ci` grants; `hosts` aliases) | `[repo .github/SECRETS.md:52-74]`, `[repo docs/dr/talos-deploy.md:26-36]` |
| AdGuard is the tailnet DNS ("Override local DNS" on), upstream DoH to Quad9 and Cloudflare from the home connection | `[repo talos/manifests/adguard-home/service.yaml:1-3]`, `[repo talos/manifests/adguard-home/configmap.yaml:45-47]` |
| mini03 carries taint `node-role.homeserver/tier=mobile:NoSchedule` and is a VM on victus (macvtap) | `[live]`, `[repo docs/dr/mini03.md:120-133]` |
| Load: mini01 20% CPU / 62% memory used, 71% CPU requested; mini02 3% / 19%, untainted, schedulable; mini03 6% / 45% | `[live]` `kubectl top nodes`, `kubectl describe node` |
| Only storage class: `topolvm-fast` (local-path, `WaitForFirstConsumer`) | `[live]` `kubectl get sc` |
| Home connection: CGNAT, no inbound port forwarding, IPv6 inbound blocked; pods are IPv4-only (each node has one IPv4 pod CIDR) | owner's brief; `[live]` `.spec.podCIDRs` |

## 2. Architecture options

**(a) Own Deployment: `tailscale` container + gluetun native sidecar in one pod (shared network namespace).**
gluetun owns the default route (`tun0` to Proton) and the kill-switch firewall; tailscaled advertises an exit node.
Two sub-variants:

- **(a-userspace) tailscaled in userspace networking (netstack) mode.** Exit traffic is terminated in tailscaled
  and re-opened as ordinary sockets from the pod `[verified https://tailscale.com/docs/reference/kernel-vs-userspace-routers]`,
  so it follows the pod's routing: into `tun0`, through gluetun's firewall. tailscaled's own traffic (control plane,
  DERP, peer UDP) takes the same route. The tailscale container needs no capabilities and no `/dev/net/tun`.
  Userspace mode is the container image default (`TS_USERSPACE`) `[verified https://tailscale.com/docs/features/containers/docker/docker-params]`.
  Cost: TCP and UDP only (ICMP only as reconstructed ping), "acceptable" rather than "best" performance
  `[verified https://tailscale.com/docs/reference/kernel-vs-userspace-routers]`.
- **(a-kernel) tailscaled in kernel mode** (`TS_USERSPACE=false`, `/dev/net/tun`, `NET_ADMIN`). Best throughput, all
  IP protocols. But two routing and firewall owners then share one network namespace: gluetun's policy rule that sends
  everything unmarked to table 51820 (`tun0`), its `OUTPUT`/`FORWARD`/`INPUT` chains, and tailscaled's own ip rules,
  table 52 and netfilter rules. Replies to tailnet clients would have to beat gluetun's rule to reach `tailscale0`, and
  forwarding `tailscale0 -> tun0` needs extra rules in gluetun's firewall (gluetun's firewall only allows the VPN
  endpoint out of `eth0` and all traffic on `tun0` `[verified https://github.com/qdm12/gluetun-wiki/blob/main/faq/firewall.md]`).
  Rule priorities and chain behaviour are `[UNVERIFIED]`; every hand-made rule is a place where a leak could open.

**(b) Operator `Connector` with `exitNode: true` plus a gluetun sidecar through a `ProxyClass`.** `Connector` does
support `exitNode: true`, `tags`, `hostname` and `proxyClass` `[verified https://tailscale.com/docs/kubernetes-operator/manage-and-configure/multi-tailnet]`,
`[live]` CRD fields. But a `ProxyClass` cannot add containers or volumes: its pod fields are `affinity, annotations,
dnsConfig, dnsPolicy, imagePullSecrets, labels, nodeName, nodeSelector, priorityClassName, securityContext,
tailscaleContainer, tailscaleInitContainer, tolerations, topologySpreadConstraints` `[live]` CRD schema of
`proxyclasses.tailscale.com` (v1.102.3); proxy pods have only a `tailscale` container and an init container
`[verified https://tailscale.com/docs/kubernetes-operator/reference/rbac]`. **(b) cannot put gluetun in the pod. Rejected.**

**(c) Other options considered.**

- *Host-level exit node* (a VM or box running `wg-quick` to Proton plus Tailscale): outside GitOps, another machine to
  patch, and the same home-upload limit. Rejected.
- *Tailscale's Mullvad exit nodes add-on*: no home hairpin, so no home-upload limit, many countries; but a second paid
  VPN instead of the Proton subscription. Not designed here; listed as D7 because it removes the biggest cost of this
  design (section 7).
- *Peer relay / static endpoints*: both need a UDP port reachable from outside; the home is behind CGNAT. Rejected
  until a VPS exists (deferred).

**Recommendation: (a-userspace).** It is the qBittorrent pattern that already works in this cluster, gluetun stays
the only thing that touches routing and firewall, and the throughput limit is the home upload (section 7), well below
what userspace mode can push. (a-kernel) is a later optimisation only if measurements show tailscaled CPU-bound.

## 3. Recommended design

One Argo CD app `proton-exit`, namespace `proton-exit`, one Deployment `proton-exit`:

- `replicas: 1`, `strategy: Recreate` (two gluetuns in one pod would fight over the shared ip rules
  `[verified https://github.com/qdm12/gluetun-wiki/blob/main/setup/advanced/kubernetes.md]`).
- `automountServiceAccountToken: false`. The pod never talks to the Kubernetes API (see state, below).
- `dnsPolicy: None`, nameserver `127.0.0.1` (gluetun's DNS forwarder), as qBittorrent does.
- Init container `gluetun` as a native sidecar, copied from qBittorrent: same image and digest, same stale-rule wrapper,
  same `privileged: true` and probes. Env in section 4.
- Container `tailscale` (`tailscale/tailscale:v1.102.3`, the version already running, pinned by digest at build time),
  no capabilities, `runAsNonRoot`, read-only root filesystem. It starts after gluetun's startupProbe passes, so the
  tunnel exists before tailscaled first connects. Env:

| Variable | Value | Why |
|---|---|---|
| `TS_USERSPACE` | `true` | variant (a-userspace) |
| `TS_EXTRA_ARGS` | `--advertise-exit-node --advertise-tags=tag:exit-proton` | exit node + its tag `[verified https://tailscale.com/docs/features/containers/docker/docker-params]` |
| `TS_HOSTNAME` | `proton-exit` | the name shown in the apps' exit node list |
| `TS_AUTHKEY` | from the sealed secret | section 6 |
| `TS_AUTH_ONCE` | `true` | log in only if not already authenticated |
| `TS_KUBE_SECRET` | `""` | do not keep state in a Kubernetes Secret (that would need API egress through the kill switch) |
| `TS_STATE_DIR` | `/var/lib/tailscale` on a 1Gi PVC | keeps the device identity across restarts `[verified https://tailscale.com/docs/features/containers/docker/docker-params]` |
| `TS_DEBUG_MTU` | `1090` | section 4.4 |
| `TS_TAILSCALED_EXTRA_ARGS` | `--port=41641` | fixed UDP port, so gluetun can let peers in on it (below) `[verified https://tailscale.com/docs/reference/tailscaled]` |
| `TS_ENABLE_HEALTH_CHECK` | `true` | `/healthz` for the readiness probe |
| `TS_LOCAL_ADDR_PORT` | `127.0.0.1:9002` | default is all interfaces `[verified https://tailscale.com/docs/features/containers/docker/docker-params]` |

- Probes: readiness `exec` of `wget -qO- http://127.0.0.1:9002/healthz` (exec, because kubelet probes come from the
  node address, which gluetun's firewall drops; `[repo talos/manifests/arr/qbittorrent.yaml:257]`). No liveness probe
  on `/healthz`: Tailscale warns that it restarts and re-registers a node that only lost its address briefly
  `[verified https://tailscale.com/docs/solutions/connect-kubernetes-pods-to-tailnet-using-sidecar]`.
- No Service and no Ingress. Nothing in the cluster talks to this pod.

**How tailscaled reaches peers (the hard-NAT question).** In this design all of tailscaled's traffic leaves through
`tun0`, so the home CGNAT and flannel's `fully-random` masquerade are not in its path at all (`pod-udp-snat` only
touches the one gluetun WireGuard flow, which needs no special NAT behaviour). The NAT that matters is Proton's:

- Proton's default "strict NAT" randomly maps connections; "moderate NAT" "disables randomization of the mapping",
  allowing direct connections; it is chosen when generating a manual WireGuard config, paid plans only
  `[verified https://protonvpn.com/support/moderate-nat]`. **Generate the key with Moderate NAT on** (D3).
- With moderate NAT, the exit node has a stable endpoint on the Proton server, so most clients should get `via=direct`
  `[UNVERIFIED]`. Where hole punching fails (both sides hard NAT, or strict NAT kept), traffic falls back to DERP over
  TCP 443. DERP is the accepted fallback: it works from any network but is slower and adds latency. Section 8 adds a
  check for how much traffic goes over DERP.
- gluetun's firewall only accepts new inbound connections from the VPN side on `FIREWALL_VPN_INPUT_PORTS`
  `[verified https://github.com/qdm12/gluetun-wiki/blob/main/setup/options/firewall.md]`. Peer packets that do not
  match a flow tailscaled opened (a peer whose NAT changed its port) would be dropped there and push the path to DERP.
  So set `FIREWALL_VPN_INPUT_PORTS=41641` (tailscaled's fixed port). It opens an inbound port on the tunnel side
  only, never `eth0`, so it does not weaken the kill switch. How much it helps is `[UNVERIFIED]`.
- Side effect: devices at home also reach the exit node through the Proton server (the pod has no LAN address that a
  laptop can reach), never on the LAN.

Rejected alternative for the underlay: let tailscaled's own UDP leave through `eth0` (home CGNAT, easy NAT thanks to
`pod-udp-snat`). It would need a hole in gluetun's kill switch for tailscaled's packets, so a mistake there would leak
exit traffic through the home IP. Not worth it: the throughput limit is the same (section 7).

## 4. Leak safety

### 4.1 Kill switch

gluetun's firewall blocks everything out of `eth0` except the WireGuard flow to the chosen Proton server, and acts as
the kill switch when the VPN goes down `[verified https://github.com/qdm12/gluetun-wiki/blob/main/faq/firewall.md]`.
The rules live in the pod's network namespace and survive a gluetun crash `[repo talos/manifests/arr/qbittorrent.yaml:4-5]`.
Because tailscaled in userspace mode only opens ordinary sockets, there is no forwarding path that bypasses the firewall.

gluetun env for this pod (differences from qBittorrent in bold):

| Variable | Value |
|---|---|
| `VPN_SERVICE_PROVIDER`, `VPN_TYPE`, `VPN_INTERFACE` | `protonvpn`, `wireguard`, `tun0` |
| `WIREGUARD_PRIVATE_KEY` | from Secret `proton-exit-vpn` (section 6) |
| `SERVER_COUNTRIES` | D1 |
| **`PORT_FORWARD_ONLY`, `VPN_PORT_FORWARDING`** | **not set (off)**: no P2P needed |
| **`FIREWALL_VPN_INPUT_PORTS`** | **`41641`** (tailscaled's peer port, inbound from the tunnel only; section 3) |
| **`FIREWALL_INPUT_PORTS`, `FIREWALL_OUTBOUND_SUBNETS`** | **not set**: no inbound from the pod network, no exceptions out of `eth0` (these options open the default interface `[verified https://github.com/qdm12/gluetun-wiki/blob/main/setup/options/firewall.md]`) |
| **`WIREGUARD_MTU`** | **`1170`** (section 4.4) |
| `DNS_UPSTREAM_RESOLVER_TYPE`, `DNS_UPSTREAM_RESOLVERS` | `dot`, D2 (recommended `quad9,cloudflare`) |
| **`BLOCK_ADS`, `BLOCK_SURVEILLANCE`** | **D2 (recommended `on`)** `[verified https://github.com/qdm12/gluetun-wiki/blob/main/setup/options/dns.md]` |
| `HEALTH_RESTART_VPN` | `on` |

### 4.2 IPv6

- The pod has only an IPv4 address on `eth0` and no IPv6 default route (`[live]`: one IPv4 pod CIDR per node; the
  qBittorrent gluetun log shows only a link-local IPv6 network). So no IPv6 can leave through `eth0`.
- An exit node advertises both IPv4 and IPv6 default routes; clients send their IPv6 internet traffic to it too.
  In userspace mode the exit node opens the IPv6 socket itself: either Proton gave `tun0` an IPv6 address (then it
  leaves through Proton, not a leak) or there is no IPv6 route and the connection fails fast, so clients fall back to
  IPv4. Either way nothing leaves on the home IPv6. Which of the two happens depends on the Proton config `[UNVERIFIED]`.
- The client side matters more: the iPhone and Macs must send IPv6 into Tailscale while an exit node is selected
  `[UNVERIFIED]` per platform; test 9.3 checks it on each device.

### 4.3 DNS

When a device uses an exit node, it uses the exit node as its DNS resolver for all domains, regardless of global
nameservers, unless a nameserver has "Use with exit node" on `[verified https://tailscale.com/docs/features/exit-nodes/use]`,
`[verified https://tailscale.com/docs/reference/dns-in-tailscale]`. MagicDNS names still resolve on the device.

| Option | Who sees queries, from which IP | Ad blocking | Leak test |
|---|---|---|---|
| **gluetun forwarder (recommended)**: exit node resolves through `127.0.0.1`, DoT to Quad9/Cloudflare through `tun0`; AdGuard keeps "Use with exit node" off | resolver sees the Proton IP | gluetun's lists (`BLOCK_ADS`) | resolvers appear at the Proton location |
| Proton's in-tunnel resolver (with NetShield) via `DNS_UPSTREAM_PLAIN_ADDRESSES` | Proton | NetShield level chosen at key generation | Proton |
| AdGuard with "Use with exit node" on | Quad9/Cloudflare see the HOME IP asking for every name; sites see the Proton IP | AdGuard lists (better) | resolvers appear at the home location, reported as a DNS leak |

Recommendation: the gluetun forwarder. It cannot leak (it only works through the tunnel), it is the pattern already in
use, it works when mini01 or AdGuard is down, and it does not link the browsing names to the home IP. gluetun's author
advises against the provider's DNS (the provider sees all queries; plain DNS) `[verified https://github.com/qdm12/gluetun-wiki/blob/main/setup/options/dns.md]`;
Proton already sees the traffic, so that option is still acceptable if the owner prefers NetShield. **The backlog says
"DNS stays on AdGuard" (`docs/BACKLOG.md:27`). That conflicts with leak-free DNS, so it is decision D2.**

### 4.4 MTU (nested tunnels)

Packets from tailscaled travel inside Proton's WireGuard, which travels inside the pod's 1230-byte `eth0`.

| Layer | Overhead | Value |
|---|---|---|
| pod `eth0` | | 1230 `[repo argocd/manifests/tailscale-operator/proxyclass.yaml:4-5]` |
| gluetun `tun0` (WireGuard over IPv4: 20 IP + 8 UDP + 32 WireGuard) | 60 | `WIREGUARD_MTU=1170` |
| tailscaled tunnel MTU (the repo's existing ~80-byte allowance for Tailscale's WireGuard) | 80 | `TS_DEBUG_MTU=1090` |

The smaller tailscaled MTU also lowers the TCP MSS that netstack offers clients, so client TCP fits without
fragmentation. Larger client UDP (QUIC) will be fragmented on the node before it enters the pod `[UNVERIFIED]`; test
9.6 checks that HTTP/3 sites load. Note: qBittorrent's gluetun runs with MTU 1320 today `[live]`, above this budget;
out of scope here, but the same arithmetic applies to it.

## 5. Tailnet policy (the owner applies it in the admin console)

Two facts drive this:

1. The Talos nodes are untagged, so they are devices of the owner's user `[repo .github/SECRETS.md:70-71]`. A grant
   with `src` = the owner's login or `autogroup:member` would include them. So the grant names the five devices.
2. Any rule whose destination includes a public address makes exit nodes available to its sources
   `[verified https://tailscale.com/docs/reference/targets-and-selectors]`. The existing allow-all grant (`src`
   `autogroup:member`, `tag:k8s`, `tag:k8s-operator`; `dst` presumably `*`) therefore already offers every exit node to
   every member device, Talos nodes included `[UNVERIFIED: the live policy was not read]`. It also lets those sources
   reach the exit node's own tailnet address, where netstack forwards incoming connections to local ports such as
   gluetun's control server `[UNVERIFIED]`. **Narrow that grant's `dst`** to the tailnet devices it is meant for
   (tags, `autogroup:self`, host aliases), so that it no longer contains `*`. STOP and let the owner do this.

Snippet (placeholders only; real addresses stay in the console, never in git):

```json
{
  "tagOwners": {
    "tag:exit-proton": ["<owner-login>"]
  },
  "hosts": {
    "dev-mac":      "100.x.y.z",
    "dev-work-mac": "100.x.y.z",
    "dev-iphone":   "100.x.y.z",
    "dev-victus":   "100.x.y.z",
    "dev-arch":     "100.x.y.z"
  },
  "grants": [
    {
      "src": ["dev-mac", "dev-work-mac", "dev-iphone", "dev-victus", "dev-arch"],
      "dst": ["autogroup:internet"],
      "via": ["tag:exit-proton"],
      "ip":  ["*"]
    }
  ],
  "autoApprovers": {
    "exitNode": ["tag:exit-proton"]
  }
}
```

- `via` limits these devices to exit nodes tagged `tag:exit-proton`; without `via` every exit node is offered
  `[verified https://tailscale.com/docs/features/access-control/grants/grants-via]`. Host aliases are allowed in grant
  `src` `[verified https://tailscale.com/docs/reference/targets-and-selectors]`.
- `autoApprovers.exitNode` approves the advertisement without a click `[verified https://tailscale.com/docs/reference/syntax/policy-file]`.
- No grant has `tag:exit-proton` as `src`: the exit node reaches nothing on the tailnet.
- Nodes never use an exit node unless told to; the Talos extension config in the repo sets only `TS_HOSTNAME`
  `[repo talos/patches/tailscale.yaml:9-10]` (production configs are SOPS-encrypted and were not read). The policy is
  the second lock.
- Later improvement already noted in the repo: tag the Talos nodes `tag:talos` `[repo .github/SECRETS.md:76-78]`;
  then `src` could be the owner's login instead of five aliases.

**Auth key.** A one-time (not reusable), pre-approved auth key tagged `tag:exit-proton`, created by the owner in the
admin console right before sealing. After the first login the identity lives on the PVC and the key is spent;
tagged devices have no key expiry. Rejected: reusing the operator's OAuth client (spreads a credential that can mint
keys for every operator tag) and an OAuth client of its own (a long-lived secret to protect for a once-a-year event).

## 6. Secret

A **dedicated** Proton WireGuard key: not the one in `gluetun-vpn`. Two endpoints with one key replace each other's
session on Proton's side. In the Proton account (WireGuard configuration): platform "Router" or "GNU/Linux", the
country of D1, **Moderate NAT on**, NAT-PMP off, VPN Accelerator per Proton's default, NetShield per D2. Copy only the
`PrivateKey` line (gluetun picks the server itself; the key works for all Proton servers
`[verified https://github.com/qdm12/gluetun-wiki/blob/main/setup/providers/protonvpn.md]`). Check the plan's device
limit: this is one more connection.

Shape (placeholders; the owner seals, nobody commits plaintext):

```yaml
apiVersion: bitnami.com/v1alpha1
kind: SealedSecret
metadata:
  name: proton-exit-vpn
  namespace: proton-exit
spec:
  encryptedData:
    WIREGUARD_PRIVATE_KEY: <ciphertext>
    TS_AUTHKEY: <ciphertext>
  template:
    metadata:
      name: proton-exit-vpn
      namespace: proton-exit
```

Steps for the owner (from the repo root, `kubeseal` and `jq` installed, kube context `admin@<cluster>`):

```bash
kubeseal --fetch-cert > /tmp/sealed-secrets-live.pem   # the LIVE controller cert (diff it against argocd/sealed-secrets/pub-cert.pem)
read -rsp "Proton WireGuard PrivateKey: " K; echo
read -rsp "Tailscale one-time auth key: " A; echo
jq -n --arg k "$K" --arg a "$A" '{apiVersion:"v1",kind:"Secret",
   metadata:{name:"proton-exit-vpn",namespace:"proton-exit"},type:"Opaque",
   data:{WIREGUARD_PRIVATE_KEY:($k|@base64),TS_AUTHKEY:($a|@base64)}}' |
 KUBECONFIG=/dev/null kubeseal --cert /tmp/sealed-secrets-live.pem --format yaml \
   > talos/sealed-secrets/proton-exit-vpn.yaml
unset K A; rm /tmp/sealed-secrets-live.pem
grep -c 'kind: SealedSecret' talos/sealed-secrets/proton-exit-vpn.yaml   # expect 1
```

Then list the file in `talos/sealed-secrets/kustomization.yaml` (`resources:` and the header table), as the guard
`check-backups-06.sh` requires. The auth key must still be valid when the app is first synced (section 10).

## 7. Placement and resources

**Node: mini02.** It is always on, untainted and nearly idle (3% CPU, 19% memory). mini01 is the control plane and
already has 71% of its CPU requested. mini03 is a VM on victus: it depends on a laptop that is itself one of the
clients, and its tailnet proxy shows unstable NAT behaviour `[live]`. Pin with `nodeSelector: kubernetes.io/hostname: mini02`;
the local-path PVC pins it anyway. Known risk: mini02's boot disk is on watch; if mini02 is lost, the exit node is
down until the PVC is recreated elsewhere with a new auth key (section 8).

Namespace `proton-exit` with Pod Security `privileged` (gluetun is privileged, as in `arr`), created by the
`namespaces` app.

| Container | Requests | Limits |
|---|---|---|
| gluetun | 50m CPU, 48Mi | 500m CPU, 256Mi (as qBittorrent) |
| tailscale | 50m CPU, 64Mi | 1 CPU, 512Mi (netstack memory grows with open flows) `[UNVERIFIED]` |

**Throughput.** Every byte a client downloads arrives at home from Proton (home download), then leaves home again
towards the client inside Tailscale (home upload); client uploads cross the home link in both directions too. So:

- Remote use: speed is at most the **home upload** speed, minus WireGuard overhead twice. DERP lowers it further.
- At home: the same limit, because the path hairpins through the Proton server. A device at home on this exit node is
  slower than today's router-level Proton whenever the connection is asymmetric (D6).
- qBittorrent shares the same home upload.

## 8. Failure modes and operations

| Event | What happens | What the user sees |
|---|---|---|
| Proton server down or tunnel broken | gluetun's health check fails, it reconnects (`HEALTH_RESTART_VPN`); the firewall keeps blocking `eth0` | pages stop loading; nothing leaks. tailscaled loses its own path too, so after a while the exit node shows offline in the apps `[UNVERIFIED]` |
| gluetun container restart | native sidecar restarts in place; firewall rules stay in the namespace; stale-rule wrapper handles `table 51820` | a short outage |
| tailscale container restart | same identity from the PVC | a short outage |
| Node mini02 down | pod cannot move (local PVC) | exit node offline; clients must switch it off. Restore: new PVC on another node, new one-time auth key, re-seal, delete the old device in the console |
| PVC lost | new device on first start (needs a new auth key) | a second `proton-exit` device; delete the old one |
| Tailscale control plane unreachable | existing sessions continue | none at first |

Whether a client with an unreachable exit node blocks or bypasses internet traffic is per platform `[UNVERIFIED]`;
test 9.5 checks it.

**Monitoring.** Existing rules already cover the Deployment: `DeploymentUnavailable` and `PodCrashLooping`
`[repo talos/manifests/monitoring/rules-core.yml:163-186]`, sent to Discord. Readiness includes `/healthz`, and gluetun's
startupProbe gates the pod, so a dead tunnel at start shows up as unavailable. Later (optional) PR: scrape tailscaled's
`/metrics` (`tailscaled_outbound_bytes_total{path="derp"}` versus `direct_ipv4` shows the DERP share
`[verified https://tailscale.com/docs/reference/tailscale-client-metrics]`). Scraping needs an inbound port and the pod
network range in gluetun's firewall, like qBittorrent; left out of phase 1 to keep zero exceptions.

**Rollback.** Revert the app PR and sync (pod gone, clients see the exit node offline), remove the device in the
console, revert the policy snippet. The Proton key can be revoked in the Proton account. Nothing else depends on it.

## 9. Test plan (the owner, after merge and sync)

Run each from the iPhone (on mobile data, not home Wi-Fi) and from one Mac (on another network if possible, then at home).

1. **Exit IP.** Select `proton-exit`. `curl -4 ifconfig.me` (Mac) or a "what is my IP" page (iPhone) shows a Proton
   address in the D1 country, not the home address. `kubectl -n proton-exit logs deploy/proton-exit -c gluetun` shows
   the same public IP.
2. **Direct or DERP.** On the Mac: `tailscale status` and `tailscale ping proton-exit`. Note `via` direct or DERP.
   Repeat from the iPhone's network. Record the result; DERP is acceptable but write down the speed.
3. **IPv6 leak.** `curl -6 ifconfig.me` must fail or show a Proton address; test-ipv6.com shows no home IPv6.
4. **DNS leak.** dnsleaktest.com extended test: only resolvers of the D2 choice, seen from Proton, none at the home ISP.
5. **Kill switch.** Break the tunnel without touching the cluster: deactivate this key's WireGuard configuration in
   the Proton account for a few minutes (or watch a real gluetun reconnect in the logs) `[UNVERIFIED: that Proton
   drops the live session when a config is deactivated]`. While the tunnel is down: pages do not load, and `curl ifconfig.me` never returns the home
   address. Re-enable; traffic resumes. Note what the iPhone does while the exit node is offline.
6. **Tailnet stays direct.** With the exit node on: open Jellyfin and Immich by their tailnet names; `tailscale ping`
   to their devices shows a direct path not through `proton-exit`. Load an HTTP/3 site (MTU check). Run a speed test
   and compare with the home upload speed.
7. **Nodes do not use it.** Admin console: no Talos node shows "using exit node"; `proton-exit` is approved as exit
   node with tag `tag:exit-proton`; another tailnet device (not in the grant) does not get it offered.
8. **No tailnet access to the pod.** From a tailnet device, a connection to `proton-exit` on port 8000 (gluetun control
   server) fails.

## 10. Work breakdown and merge order

| # | Change | Who | Notes |
|---|---|---|---|
| 1 | Tailnet policy: tag owner, host aliases, grant, `autoApprovers`, and narrow the allow-all grant | owner, admin console | before 4; nothing in git |
| 2 | PR: namespace `proton-exit` (Pod Security `privileged`) in the `namespaces` app | executor | sync `namespaces` |
| 3 | PR: `talos/sealed-secrets/proton-exit-vpn.yaml` + kustomization line | owner seals, executor prepares | sealed against the live cert; auto-syncs; generate the one-time key with a validity that covers step 4 |
| 4 | PR: Argo app `talos/apps-src/proton-exit.yaml` (manual sync) + `talos/manifests/proton-exit/` (Deployment, PVC, ServiceAccount) | executor | images pinned by digest; render with `talos/render-apps.sh`; run all guards |
| 5 | Owner syncs `proton-exit`, runs section 9 | owner | STOP on any failed test |
| 6 | Docs PR: ADR `0003` recording the decisions (ADRs here record accepted owner decisions), backlog row in `docs/BACKLOG.md` to Done | executor | after D1-D7 |
| 7 | Optional PR: metrics scrape and a DERP-share alert | executor | after a week of use |

## 11. Open decisions for the owner

- **D1 Proton server country** (`SERVER_COUNTRIES`). Nearest country keeps latency low; another country for geo needs.
- **D2 DNS**: gluetun forwarder with its ad/surveillance lists (recommended) or AdGuard with "Use with exit node"
  (better ad blocking, but resolvers see the home IP and leak tests flag it) or Proton's resolver with NetShield.
- **D3 Moderate NAT** on the new key (recommended: on, for direct paths; slightly less privacy per Proton).
- **D4 Devices allowed**: the five above? Is the work Mac in this tailnet under the owner's user, and is routing
  work traffic through a personal VPN allowed by the employer?
- **D5 Placement**: mini02 (recommended) or mini01.
- **D6 At home**: keep the router-level Proton for home use (faster on an asymmetric line) and use the exit node only
  away from home, or switch everything to the exit node. Home upload speed decides.
- **D7** Tailscale's Mullvad add-on instead (no home bottleneck, second subscription), or Proton as designed.
- The allow-all grant must be narrowed (section 5); the owner decides the new `dst` list.

## 12. UNVERIFIED items and how to confirm them

| Claim | How to confirm |
|---|---|
| Moderate NAT gives mostly direct paths | test 9.2 |
| `FIREWALL_VPN_INPUT_PORTS` for tailscaled's port improves direct paths | test 9.2, with and without it |
| (a-kernel) rule priority and chain conflicts with gluetun | only if (a-kernel) is ever tried: read `ip rule` and `iptables-save` in a test pod |
| tailscaled's exit DNS uses the pod resolver (`127.0.0.1`) | test 9.4 |
| IPv6: Proton config gives `tun0` IPv6 or not; clients send IPv6 into Tailscale | test 9.3, gluetun settings summary |
| Large client UDP is fragmented and still works | test 9.6 (HTTP/3 site) |
| Exit node shows offline when the tunnel is down; per-platform client behaviour | test 9.5 |
| Netstack forwards tailnet connections to local ports (gluetun control server reachable) | test 9.8 |
| Live tailnet policy contents (allow-all `dst`) | owner reads the console |
| Production Talos Tailscale configs set no exit node | test 9.7 |
| Deactivating a Proton config drops the live session (kill-switch test method) | test 9.5 |
| tailscale container memory under load | watch `kubectl top pod` during 9.6 |
| `wget` exists in the `tailscale/tailscale` image (readiness probe) | check while writing PR 4 |
