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
| CoreDNS text, one extra block | `talos/manifests-src/cluster-baseline/coredns.yaml` | `cluster-baseline` |
| Annotation on the Ingress to reach | first `talos/manifests/monitoring/prometheus.yaml` | `monitoring` |

The nameserver knows the names of all Tailscale Ingresses of this cluster, but a proxy answers pods only with the
annotation, which Tailscale calls experimental. That proxy pod then runs privileged. Without the annotation the name
resolves and the connection is refused. Other tailnet machines do not resolve from pods.

## Turn it on (the operator)

Sync in this order and stop when a check fails.

1. `tailscale-proxyclasses`. CoreDNS is not touched yet. The address must be the one in `dnsconfig.yaml`, and the
   pod must be Running:

   ```bash
   kubectl get dnsconfig ts-dns
   kubectl -n tailscale get svc nameserver
   kubectl -n tailscale get pods -l app=nameserver
   ```

2. `cluster-baseline`. Read the diff first: for `coredns` it must show only the `ts.net` block and Argo CD's own
   annotations. No pod restarts; CoreDNS loads the text by itself within about two minutes. Look for
   `Reloading complete` and no error after it:

   ```bash
   kubectl -n kube-system logs -l k8s-app=kube-dns --prefix --tail=200 | grep -i reload
   ```

3. `monitoring`. The Prometheus proxy pod restarts, so its page is away for a moment. Then open it in a browser.

## Proof

This runs a few lines of Node in the Actual Budget pod that is already there. It changes nothing. Node refuses an
invalid certificate, so a `200` proves name, route and TLS together.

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

After the proof, remove the annotation from the Prometheus Ingress in a PR: only the Ingresses that pods call need it.

**If the proof fails**, roll back. Authentik itself, its login rules, Jellyfin and Jellyseerr go on (LDAP needs no
tailnet name). SSO for Immich, Actual Budget and Vaultwarden waits and they keep their own logins; Paperless waits.

## When something breaks

| What | Effect |
|---|---|
| Nameserver pod down | `ts.net` names fail for pods (at once or after some seconds). All other names go on |
| `talosctl upgrade-k8s` ran, also to the same version | Talos put its own CoreDNS text back and `ts.net` names fail for pods: **sync `cluster-baseline`** |
| Talos itself was upgraded | its CoreDNS text may have changed. Compare `upgrade-k8s --dry-run` with `coredns.yaml` first |
| The operator was upgraded | set the same version and its digest in `dnsconfig.yaml` |

## Undo

**Do not just revert the PR.** Argo CD is told never to delete the CoreDNS ConfigMap (no CoreDNS pod could start
without it), so without the file the `ts.net` block simply stays. That harms only `ts.net` names.

1. In a PR: remove the `ts.net` block from `talos/manifests-src/cluster-baseline/coredns.yaml` and run
   `bash talos/render-apps.sh --force`; remove `dnsconfig.yaml` and its line in `kustomization.yaml`; remove the
   annotation from the Ingress.
2. Sync `cluster-baseline` first, then `monitoring`, then `tailscale-proxyclasses` with **Prune** ticked.

`coredns.yaml` stays in git with the original text.

## Network policies

Nothing is needed today: no policy selects CoreDNS, the nameserver, the proxies or the SSO apps, and nothing enforces
policies before `kubeNetworkPoliciesEnabled` is on. When it is:

- A pod that gets an egress policy and calls a tailnet name needs two rules: DNS to `k8s-app: kube-dns` in
  `kube-system` (53, UDP and TCP), and TCP 443 to the proxy pod in namespace `tailscale` with the labels
  `tailscale.com/parent-resource: <ingress>` and `tailscale.com/parent-resource-ns: <namespace>`.
- The app behind the Ingress sees the proxy pod as before, so its ingress rule for that pod is enough.
- If the namespace `tailscale` ever gets policies: CoreDNS to the nameserver on **1053** (UDP and TCP; policies see
  the pod's port, not the Service's 53), and the calling pods to the proxy on TCP 443.
