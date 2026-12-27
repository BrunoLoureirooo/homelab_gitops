# Authentik: first deploy, first login, restore

Single sign-on on mini01, tailnet only (`https://authentik.<tailnet>.ts.net`). Two Argo Applications, both
manual sync: `authentik-infra` (database, backups, Ingress, network policies) and `authentik` (Helm chart:
server and worker). All data is in the database `authentik-pg`; its backups are in the MinIO bucket
`authentik-pg` (WAL archive and a daily base backup, 14 days). Velero is not involved.

## First deploy (in this order)

1. Seal the secrets: `bash talos/scripts/seal-authentik.sh`. It creates the MinIO bucket and its user, and puts
   the password of the first admin, `akadmin`, on the clipboard: save it in the password manager, it is kept
   nowhere else. Commit `talos/sealed-secrets/` and merge.
2. Delete an old `authentik` device in the Tailscale admin console, if there is one.
3. Argo: `namespaces` and `talos-sealed-secrets` sync by themselves. Check that
   `kubectl -n authentik get secret` lists `authentik-secrets` and `authentik-pg-s3`.
4. Sync `authentik-infra`. Wait until `kubectl -n authentik get cluster,backup` shows a healthy cluster and a
   `completed` backup.
5. Sync `authentik`. The first start takes a few minutes.

Synced too early? `authentik` just waits for its Secrets. The database starts without `authentik-pg-s3`, but its
backups then fail even after the Secret arrives: `kubectl -n authentik delete pod authentik-pg-1` fixes that.

## First login

Open the address, log in as `akadmin` with the password from step 1 and change it in the user settings.
Nobody can take the account before you: the password is set before the server answers its first request, and
the setup page is closed from then on. Then set System, Settings, Avatars to `initials`.

Lost the password: `kubectl -n authentik exec -it deploy/authentik-worker -- ak changepassword akadmin`.

## Restore

A logical dump, to move or copy the data, uses the Immich scripts with other names:

```bash
bash talos/dr/immich-dump.sh --context CONTEXT --out FILE \
  --namespace authentik --cluster authentik-pg --database authentik
bash talos/dr/immich-restore.sh --context CONTEXT --dump FILE \
  --namespace authentik --cluster authentik-pg --database authentik --owner authentik
```

Stop server and worker before restoring a dump. If the database is gone, recover it from the backups. The new
cluster must archive under a new name. Next time, use the name the lost cluster had (`authentik-pg-r1`) for
`externalClusters` and `-r2` for the new one:

```bash
kubectl kustomize talos/manifests/authentik-infra | yq 'select(.kind == "Cluster")
  | .spec.externalClusters = [{"name": "origin", "barmanObjectStore": .spec.backup.barmanObjectStore}]
  | .spec.externalClusters[0].barmanObjectStore.serverName = "authentik-pg"
  | .spec.backup.barmanObjectStore.serverName = "authentik-pg-r1"
  | .spec.bootstrap = {"recovery": {"source": "origin", "database": "authentik", "owner": "authentik"}}' |
  kubectl -n authentik apply -f -
```

Then put the same `serverName` into `cluster.yaml` through a PR before the next sync of `authentik-infra`, and
restart server and worker, because CNPG makes a new database password.
