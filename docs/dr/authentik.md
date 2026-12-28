# Authentik: first deploy, first login, restore

Single sign-on on mini01, tailnet only (`https://authentik.<tailnet>.ts.net`). Two Argo Applications, both
manual sync: `authentik-infra` (database, backups, Ingress, network policies) and `authentik` (Helm chart:
server and worker). All data is in the database `authentik-pg`; its backups are in the MinIO bucket
`authentik-pg` (WAL archive and a daily base backup, 14 days). Velero is not involved.

## First deploy (in this order)

1. Seal the secrets: `bash talos/scripts/seal-authentik.sh`. You run it, because it writes to the live backup
   MinIO: one bucket, one user, one policy, all for `authentik-pg`. It puts the password of the first admin,
   `akadmin`, on the clipboard: save it in the password manager, it is kept nowhere else. Commit
   `talos/sealed-secrets/` and merge.
2. Delete an old `authentik` device in the Tailscale admin console, if there is one.
3. Argo: `namespaces` and `talos-sealed-secrets` sync by themselves. Check that
   `kubectl -n authentik get secret` lists `authentik-secrets` and `authentik-pg-s3`. If they do not appear,
   click Sync on `talos-sealed-secrets`.
4. Sync `authentik-infra`. Wait until `kubectl -n authentik get cluster,backup` shows a healthy cluster and a
   `completed` backup.
5. Sync `authentik`. The first start takes a few minutes.

Synced too early? Both apps wait for their Secrets and go on by themselves when these arrive.

## First login

Open the address, log in as `akadmin` with the password from step 1 and change it in the user settings.
Nobody can take the account before you: the password is set before the server answers its first request, and
the setup page is closed from then on. Then set System, Settings, Avatars to `initials`.

`akadmin` stays the admin account: a long random password, used for nothing but administration. **Never delete it**:
Authentik would make it again, active and with the first password.

Password lost? "Way back in" in `docs/dr/authentik-logins.md` makes a new admin with a PR. It comes with the
logins as code (the next PR) and works only after that is synced.

## Restore

Only a PR and Argo syncs. CNPG reads `bootstrap` only when it creates a cluster, so the database comes back as a
**new cluster with a new name**, next to the old one if that still exists. The backups follow the name.

1. In a new branch, rename first (the next time from `authentik-pg-r1` to `authentik-pg-r2`):

   ```bash
   old=authentik-pg new=authentik-pg-r1
   perl -pi -e "s/\b$old(-rw|-app|-daily)?(?=,|\s*\$)/$new\$1/" \
     talos/manifests/authentik-infra/*.yaml talos/values/authentik.yaml
   ```

2. In `cluster.yaml`, replace the whole `bootstrap:` block (and an earlier `externalClusters:`) with this.
   `serverName` is the **old** name.

   ```yaml
     bootstrap:
       recovery:
         source: origin
         database: authentik
         owner: authentik
         # recoveryTarget: {targetTime: "2027-01-31 12:00:00+00"} # only to go back to a moment
     externalClusters:
       - name: origin
         barmanObjectStore:
           serverName: authentik-pg
           destinationPath: s3://authentik-pg/
           endpointURL: http://velero-backup-target.velero.svc.cluster.local:9000
           s3Credentials:
             accessKeyId: {name: authentik-pg-s3, key: ACCESS_KEY_ID}
             secretAccessKey: {name: authentik-pg-s3, key: ACCESS_SECRET_KEY}
   ```

3. Merge. Sync `authentik-infra` with Prune **off**. If the old cluster still exists, Argo waits for "Confirm
   Pruning": press it, with Prune off nothing is deleted. Wait until the new cluster is healthy.
4. Sync `authentik`: its pods restart with the new database and password. Log in and check. **A restore brings back
   old accounts, passwords, passkeys and tokens**: in Directory, deactivate again who was disabled since the backup,
   first of all in `authentik Admins`, and delete tokens you do not know.
5. Only then sync `authentik-infra` with Prune **on** and confirm again: this removes the old cluster. Its volume
   and its backups stay.

## Undo the deployment

In Argo delete the app `authentik`, then `authentik-infra`, both **with their resources**. Only then merge the revert:
the other way round only the two app entries go and the pods keep running. The database volume and the MinIO bucket
stay until you delete them by hand.
