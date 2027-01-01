# NetworkPolicy enforcement

Flannel does not enforce NetworkPolicies. Talos can add an agent that does
([docs](https://docs.siderolabs.com/kubernetes-guides/cni/flannel)): `kubeNetworkPoliciesEnabled: true` in
`talos/patches/controlplane.yaml` puts a `kube-network-policies` container next to flannel on every node.

**Applying the machine config is not enough.** Talos creates its bootstrap manifests once and does not update
an existing DaemonSet. `talosctl upgrade-k8s` to the version already running re-applies them. No node reboots.

## Turn it on (the operator)

For the local dry runs, use a `talosctl` of the version in `talos/versions.env`, and always pass `--to` with
`K8S_VERSION` from the same file: the default is a newer Kubernetes.

1. Merge. The Talos deploy workflow starts and waits for approval. While it waits, any other run of this workflow
   stays pending, so **reject the waiting run first** (open the run, Review deployments, Reject). Then:

   1. Actions, Talos deploy, Run workflow: `mode: check`, `scope: config`. It changes nothing. Expect
      `result=CHANGES changed_lines=1` for mini01 and `result=NOCHANGE` for mini02 and mini03.
   2. If that is what you see, run it again with `mode: apply` and approve it.

   The log gives only the number of changed lines, never the lines. With any other result, do not apply; to see
   the real difference, run this on your own machine (needs the age key; the output is private):

   ```bash
   d=$(mktemp -d)
   bash talos/render.sh mini01 --out "$d"
   talosctl -n mini01 -e mini01 apply-config -f "$d/mini01.yaml" --mode=auto --dry-run
   rm -rf "$d"
   ```

2. Look at the plan. Only `ClusterRole/flannel` and `DaemonSet/kube-system/kube-flannel` may say `configured`,
   and no component may show a version change. Stop if there is more. (The workflow's `k8s-upgrade` check hides this diff.)
   If the `ts.net` zone for CoreDNS is live, `ConfigMap/coredns` is listed too; that line is expected.

   ```bash
   talosctl -n mini01 upgrade-k8s --to 1.36.4 --dry-run
   ```

3. If that is what you see: Actions, Talos deploy, Run workflow: `mode: apply`, `scope: k8s-upgrade`, and approve
   it. It runs `upgrade-k8s` to `K8S_VERSION`, also when that version is already running. The flannel pods restart
   one node at a time.

   If the `ts.net` zone was live, the run removed it: then sync `cluster-baseline` in Argo CD. Until then pods cannot
   resolve `ts.net` names; everything else works.
4. Check: three pods with `2/2`, and Argo CD can still refresh and sync an app.

   ```bash
   kubectl -n kube-system get pods -l k8s-app=flannel
   ```

## Jellyfin's policy

1. In Jellyfin, open the Jellyfin Enhanced plugin and check its Seerr URL (and any Sonarr or Radarr URL). Seerr
   must be `http://jellyseerr.arr.svc.cluster.local:5055`; a tailnet address stops working. Server-side calls to
   Sonarr or Radarr are blocked.
2. Sync the `jellyfin` app in Argo CD. This restarts Jellyfin and ends running streams.
3. Check: play a film, sign in to Jellyseerr, refresh the metadata of one title. This must time out:

   ```bash
   kubectl -n homeserver exec deploy/jellyfin -- curl -m 5 http://grafana.monitoring.svc.cluster.local:3000
   ```

Something is blocked that should not be? The agent logs every decision:

```bash
kubectl -n kube-system logs -l k8s-app=flannel -c kube-network-policies --tail=-1 | grep -B 12 'verdict="drop"'
```

## Undo

**One policy.** The pull request route:

1. Merge a PR that deletes `talos/manifests/jellyfin/networkpolicy.yaml` and its line in `kustomization.yaml`.
2. In Argo CD's page, sync the `jellyfin` app with **Prune** ticked. Without it the policy stays in the cluster.

For an emergency only, when this cannot wait for a PR: in Argo CD's page, open the `jellyfin` app and delete the
`jellyfin` NetworkPolicy from its menu. This is still a live change. The app syncs by hand, so Argo CD does not put
it back by itself, but the next sync does: merge the PR above before anyone syncs.

**All enforcement:**

1. Merge a PR that sets `kubeNetworkPoliciesEnabled: false` in `talos/patches/controlplane.yaml`.
2. Apply the machine config with the Talos deploy workflow (step 1 of "Turn it on").
3. The agent is still running. Remove it with step 3 of "Turn it on" (`scope: k8s-upgrade`). That runs
   `upgrade-k8s` to `K8S_VERSION`, so first make sure that is the version running. The same applies to the `ts.net`
   zone: if it was live, sync `cluster-baseline` afterwards.

## What a policy does not stop

- Pods with `hostNetwork`, and anyone with root on a node.
- The first second or so of a container's life: the agent learns the pod address from the API server.
- Anything while the agent is down: it fails open.
- For Jellyfin: any public address on TCP 443, name lookups through CoreDNS, Jellyseerr, and Authentik's LDAP outpost (TCP 6636).
