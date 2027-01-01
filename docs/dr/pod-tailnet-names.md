# Tailnet names for pods

An app that logs in through Authentik must call it under the same `https://<host>.<tailnet>.ts.net` address
as the browser. Pods could not resolve those names. Now:

```text
pod -> CoreDNS -> (only ts.net) -> Tailscale nameserver: "that Ingress = this proxy pod"
pod -> proxy pod :443 (the Ingress's real certificate) -> app
```

| Part | File | Argo CD app |
|---|---|---|
| Nameserver (`DNSConfig`), fixed Service address | `talos/manifests/tailscale-proxyclasses/dnsconfig.yaml` | `tailscale-proxyclasses` |
| CoreDNS text, one extra block | `talos/manifests/cluster-baseline/coredns.yaml` | `cluster-baseline` |
| Annotation on the Ingress to reach | first `talos/manifests/monitoring/prometheus.yaml` | `monitoring` |

The nameserver knows the names of all Tailscale Ingresses of this cluster, but a proxy answers pods only with the
annotation, which Tailscale calls experimental. That proxy pod then runs privileged. Without the annotation the name
resolves and the connection is refused. Other tailnet machines do not resolve from pods.

## Turn it on (the operator)

The DNS change comes last. Do the steps in this order and stop when a check fails.

1. Merge, then sync `tailscale-proxyclasses`. The address must be the one in `dnsconfig.yaml`, and the pod must be
   Running:

   ```bash
   kubectl get dnsconfig ts-dns
   kubectl -n tailscale get svc nameserver
   kubectl -n tailscale get pods -l app=nameserver
   ```

2. Sync `monitoring`. This replaces the Prometheus proxy pod. Open Prometheus in a browser, then wait two minutes:
   the nameserver reads the addresses from a mounted file that is refreshed about once a minute.

3. Run the pre-check below. CoreDNS is still untouched, so a failure here costs nothing.

4. Sync `cluster-baseline`. Read the diff first: for `coredns` it must show only the `ts.net` block and Argo CD's own
   annotations. No pod restarts; CoreDNS loads the text by itself within about two minutes. Then:

   ```bash
   kubectl -n kube-system logs -l k8s-app=kube-dns --prefix --since=10m --tail=-1 | grep -i reload
   ```

   **Both** pods must say `Reloading complete`, and neither may say `reload failed` or `parse failed`. If one does,
   undo at once (see Undo) and restart nothing: CoreDNS still answers with the old text, but would not start again
   with the new one.

5. Run the proof. When it passes, remove the annotation from the Prometheus Ingress in a PR: only the Ingresses that
   pods call need it.

## Pre-check

It runs in the Actual Budget pod and changes nothing. It asks the nameserver directly, not through CoreDNS, and
fetches Prometheus at the address it gets.

```bash
host=$(kubectl -n monitoring get ingress prometheus -o jsonpath='{.status.loadBalancer.ingress[0].hostname}')
ns=$(kubectl get dnsconfig ts-dns -o jsonpath='{.status.nameserver.ip}')
kubectl -n homeserver exec deploy/actual-budget -- node -e '
const dns = require("dns").promises, https = require("https"), [h, ns] = process.argv.slice(1);
const fail = e => { console.error("FAILED", e.code ?? "", e.message); process.exit(1); };
(async () => {
  const r = new dns.Resolver({ timeout: 3000, tries: 2 });
  r.setServers([ns]);
  const [ip] = await r.resolve4(h);
  console.log(h, ip);
  https.get({ host: ip, servername: h, headers: { host: h }, path: "/-/ready", signal: AbortSignal.timeout(10000) },
    async res => { let t = ""; for await (const c of res) t += c; console.log(res.statusCode, t.trim()); }).on("error", fail);
})().catch(fail);' "$host" "$ns"
```

Expect the name with the address of the Prometheus proxy pod, then `200 Prometheus Server is Ready.` After a failure
wait two minutes and try once more. If it still fails, do not sync `cluster-baseline`.

## Proof

The same through CoreDNS, as an app would do it. Node refuses an invalid certificate, so a `200` proves name, route
and TLS together.

```bash
host=$(kubectl -n monitoring get ingress prometheus -o jsonpath='{.status.loadBalancer.ingress[0].hostname}')
kubectl -n homeserver exec deploy/actual-budget -- node -e '
const dns = require("dns").promises, h = process.argv[1];
(async () => {
  for (const n of ["kubernetes.default.svc.cluster.local", "github.com", h])
    console.log(n, (await dns.lookup(n)).address);
  const r = await fetch("https://" + h + "/-/ready");
  console.log(r.status, (await r.text()).trim());
})().catch(e => { console.error("FAILED", e.message, e.cause ?? ""); process.exit(1); });' "$host"
```

Expect three addresses, the last one equal to the pod address of
`kubectl -n tailscale get pods -l tailscale.com/parent-resource=prometheus -o wide`, then
`200 Prometheus Server is Ready.`

**If it fails**, wait two minutes and try again: the proxy pod may have restarted and its old address can linger that
long. If it still fails, roll back. Authentik itself, its login rules, Jellyfin and Jellyseerr go on (LDAP needs no
tailnet name). SSO for Immich, Actual Budget and Vaultwarden waits and they keep their own logins; Paperless waits.

## When something breaks

| What | Effect |
|---|---|
| Nameserver pod down | `ts.net` names fail for pods (at once or after some seconds). All other names go on |
| The proxy pod of a called Ingress restarted, for example Authentik's | pods may get its old address for up to about two minutes: logins through it can fail that long |
| `talosctl upgrade-k8s` ran, also to the same version | Talos put its own CoreDNS text back and `ts.net` names fail for pods: **sync `cluster-baseline`** |
| Talos itself was upgraded | its CoreDNS text may have changed. Compare `upgrade-k8s --dry-run` with `coredns.yaml` first |
| The operator was upgraded | set the same version and its digest in `dnsconfig.yaml` |

## If cluster DNS is lost completely

CoreDNS keeps its old text in memory when it cannot load a new one, so a broken text can stay hidden until its pods
restart, for example at a reboot. They then do not start and **no** name resolves in the cluster. Argo CD finds its own
Redis and repo server by name, so it cannot sync a repair. AdGuard finds its upstream servers through CoreDNS, so
tailnet devices that use it may lose DNS too. The log check in step 4 exists to catch this while everything still works.

No repair through Argo is possible in this case; emergency step: owner decision pending.

## Undo

**Do not just revert the PR.** Argo CD is told never to delete the CoreDNS ConfigMap (no CoreDNS pod could start
without it), so without the file the `ts.net` block simply stays. That harms only `ts.net` names.

1. In a PR: remove the `ts.net` block from `talos/manifests/cluster-baseline/coredns.yaml`;
   remove `dnsconfig.yaml` and its line in `kustomization.yaml`; remove the
   annotation from the Ingress.
2. Sync `cluster-baseline` first, then `monitoring`, then `tailscale-proxyclasses` with **Prune** ticked.

`coredns.yaml` stays in git with the original text.

## Network policies

Policies take effect only once `kubeNetworkPoliciesEnabled` is on (pull request 76). Authentik and its database
already have policies (`talos/manifests/authentik-infra/networkpolicy.yaml`). For an app pod that calls Authentik
by its tailnet name:

| Hop | Policy | Result |
|---|---|---|
| App pod to CoreDNS (53), CoreDNS to the nameserver (1053) | none | allowed |
| App pod to Authentik's proxy pod (443) | none in `tailscale`; none on the app pod, except Jellyfin's | allowed |
| Proxy pod to `authentik-server` (9000) | `authentik` lets in exactly this proxy | allowed |

Jellyfin is the exception: its policy (pull request 76) blocks the way to the proxy pod. That is intended,
because Jellyfin logs people in through the LDAP outpost, not the tailnet name. The Authentik Ingress still needs
the annotation before any of this works
(pull request 90 adds it). This comes from reading the manifests; it was not tried with enforcement on.

When policies change:

- A pod that gets an egress policy and calls a tailnet name needs two rules: DNS to `k8s-app: kube-dns` in
  `kube-system` (53, UDP and TCP), and TCP 443 to the proxy pod in namespace `tailscale` with the labels
  `tailscale.com/parent-resource: <ingress>` and `tailscale.com/parent-resource-ns: <namespace>`.
- The app behind the Ingress sees the proxy pod as before, so its ingress rule for that pod is enough.
- If the namespace `tailscale` ever gets policies: CoreDNS to the nameserver on **1053** (UDP and TCP; policies see
  the pod's port, not the Service's 53), and the calling pods to the proxy on TCP 443.
