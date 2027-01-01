# Apps that log in with Authentik (SSO)

```text
browser or phone -> app -> Authentik's login page -> back to the app        everybody with an ordinary account
app's pod -> https://authentik.<tailnet>.ts.net                              names for pods: pod-tailnet-names.md
```

Each app gets two PRs: the first adds SSO **next to** the password login, the second turns the password login off. The
second is merged only when SSO worked on every device in use. Accounts and rules: `authentik-logins.md`.

| Part | File |
|---|---|
| Authentik's side: address, client secret | `talos/manifests/authentik-infra/blueprints/<app>.yaml`, Secret `authentik-<app>` |
| Both halves of the client secret | `talos/scripts/seal-sso-app.sh <app>`; run it again to renew |
| The app's side | below |

**Before the first app:** Authentik runs and `homelab-web-login` is `Successful`; the proof in `pod-tailnet-names.md`
passed.

**Sealing** is done on the Mac, in a fresh clone of the PR's branch, after `main` was brought into it (the PR says how).
`<app>` is the same name as for the script:

```bash
git clone --branch authentik/<app>-sso git@github.com:BrunoLoureirooo/homelab_gitops.git sso-seal
cd sso-seal
```

**The first login decides who owns an account.** The app looks for an existing account with the same e-mail address
(Immich, Vaultwarden) or user name (Actual Budget) and ties it to the Authentik account that came first. From then on
Immich and Vaultwarden refuse any other one with that address. So:

- **You log in to each app first**, before you add other people.
- **Never give two Authentik accounts the same e-mail address**, `akadmin` included. Authentik does not stop you, and
  the wrong one would get the app account if it came first.
- People cannot change their own e-mail address or user name. Leave it that way: "Allow users to change email" and
  "Allow users to change username" stay off in System, Settings.

**Switching a person off in Authentik does not end open sessions** in the apps. End them in the app.

## Immich

Existing accounts are found by e-mail address. An account without a match gets a new, empty library.

All settings come from the sealed file `immich-config` (the chart sets `IMMICH_CONFIG_FILE`). It replaces the
settings in the database, which stay there unused. A setting that is missing in the file falls back to Immich's
default without a warning, so the file is made from your complete live settings.

### Add SSO

1. In Authentik, Directory, Users: one account for each person listed in Immich under Administration, Users, with the
   same e-mail address.
2. Make the clone first (see "Sealing" above). In Immich, Administration, Settings: click "Export as JSON". Your
   browser saves `immich-config.json` in Downloads (delete an older one first); it is for step 7. Then click "Copy to
   Clipboard". Change nothing on that page from here on: it would be missing in the file.
3. In the clone, **type** `bash talos/scripts/seal-sso-app.sh immich`; pasting it would replace the settings on the
   clipboard. It refuses an incomplete export and clears the clipboard. Commit `talos/sealed-secrets/`, push, merge.
   `immich-config-sso-only` is for the second PR.
4. `talos-sealed-secrets` syncs by itself. Go on only when all three are there:

   ```bash
   kubectl -n authentik get secret authentik-immich
   kubectl -n homeserver get secret immich-config immich-config-sso-only
   ```

5. Argo: sync `authentik-infra` (the proxy restarts, Authentik's page is away for a moment), then `authentik`. In
   Authentik, Customization, Blueprints: `homelab-immich` is `Successful`. Then ask from Immich's pod; `200` is right:

   ```bash
   host=$(kubectl -n authentik get ingress authentik -o jsonpath='{.status.loadBalancer.ingress[0].hostname}')
   kubectl -n homeserver exec deploy/immich-server -- node -e '
   fetch(process.argv[1]).then(r => console.log(r.status), e => console.error("FAILED", e.cause ?? e))' \
     "https://$host/application/o/immich/.well-known/openid-configuration"
   ```

6. Sync `immich`. The old pod runs until the new one is ready. Synced too early, without the Secret, the new pod
   waits for it and the old one goes on.
7. Click "Export as JSON" once more. The browser calls this file `immich-config (1).json`. This prints the names of
   all settings that differ, and no values:

   ```bash
   cd ~/Downloads && python3 -c '
   import json
   def flat(d, p=""):
       for k, v in d.items():
           yield from flat(v, p + k + ".") if isinstance(v, dict) else [(p + k, v)]
   a, b = (dict(flat(json.load(open(f)))) for f in ("immich-config.json", "immich-config (1).json"))
   print(*sorted(k for k in a | b if k not in a or k not in b or a[k] != b[k]), sep="\n")'
   ```

   Right is: `oauth.buttonText`, `oauth.clientId`, `oauth.clientSecret`, `oauth.enabled`, `oauth.issuerUrl`. Any name
   that does not start with `oauth.` is a setting that changed by mistake: revert the PR, sync `immich` and start again
   at step 2. Then delete both files, they hold passwords.
8. You first, then the others: "Log in with Authentik" in a browser **and** in the phone app shows the same photos and
   albums. The password still works. Your account is still the admin.

### Password login off

Only when step 8 passed for everybody. The PR changes one line: `immich-config-sso-only` instead of `immich-config`.
Sync `immich`. A login with the password now says that it is disabled; devices that are logged in go on.

### Way back

| | PR | After syncing `immich` |
|---|---|---|
| Password login again, also when Authentik is down | `existingConfiguration: immich-config` | the old passwords work. Who came in by SSO only has none: an admin sets one |
| Without SSO | revert the first PR | Immich uses the settings in its database again, as they were in step 2 |

### Later

- **Change a setting:** the settings page is read-only. Copy the settings to the clipboard, change them in a text
  editor for code (others change the quotation marks), copy the whole text, run the script, commit, merge. Then
  restart the Deployment `immich-server` in Argo.
- **Before every Immich upgrade:** look in the release notes for changed settings. With a value in the file that is
  not valid any more, Immich does not start.

## Actual Budget

Accounts go by user name. Actual has none yet, only the server password. The **first** person who logs in with
Authentik becomes the "Server Owner": an admin, who sees and edits all budgets. The budgets made so far stay where
they are and show "Owner: Server". Everybody after that starts with an empty list and sees only their own budgets and
those shared with them.

The settings come from the Secret `actual-budget-secrets`. Without it Actual runs as before, with the password.

### Add SSO

1. In Actual, for each budget: Settings, Export data. Keep the zip files outside the cluster. Have the server
   password at hand.
2. In a fresh clone (see "Sealing" above): `bash talos/scripts/seal-sso-app.sh actual`. Commit `talos/sealed-secrets/`, push, merge.
3. `talos-sealed-secrets` syncs by itself. Go on only when both are there:

   ```bash
   kubectl -n authentik get secret authentik-actual
   kubectl -n homeserver get secret actual-budget-secrets
   ```

4. Argo: sync `authentik-infra`, then `authentik`. In Authentik, Customization, Blueprints: `homelab-actual` is
   `Successful`. Then ask from Actual's pod; `200` is right:

   ```bash
   host=$(kubectl -n authentik get ingress authentik -o jsonpath='{.status.loadBalancer.ingress[0].hostname}')
   kubectl -n homeserver exec deploy/actual-budget -- node -e '
   fetch(process.argv[1]).then(r => console.log(r.status), e => console.error("FAILED", e.cause ?? e))' \
     "https://$host/application/o/actual/.well-known/openid-configuration"
   ```

5. Sync `actual-budget` with Prune ticked. Only `actual-mealcards` (Deployment) and `actual-mealcards-config`
   (ConfigMap) may be marked for removal. Actual is away for a moment.
6. **You first**, with your own account, not `akadmin`: open Actual, type the server password, click "Start using
   OpenID". Your budgets are listed; open one and compare the balance. `https://actual.<tailnet>.ts.net/user-directory`
   shows your user name with a tick under "Server Owner". If there is no OpenID button, Actual could not reach
   Authentik when it started: restart the Deployment `actual-budget` in Argo.
7. On every device: sign out (click "Server online"), then "Sign in with OpenID". The password still works, under
   "Select the login method".

Do not turn OpenID off in Actual's own settings: that deletes all accounts except the one of the server password.
After a new run of the script, sync and then restart the Deployment `actual-budget` in Argo.

### Password login off

Only when step 7 passed on every device. The PR sets `ACTUAL_ALLOWED_LOGIN_METHODS`. Sync `actual-budget`.

- The login page **still shows "Password"** under "Select the login method", but Actual refuses it with "Invalid
  redirect URL".
- A device that is still signed in with the password stays signed in, as an admin and without an end date. That is why
  step 7 says to sign out everywhere.
- Do not add `ACTUAL_OPENID_ENFORCE`. It would hide "Password", but while there is no "Server Owner", for example
  after restoring an older backup, the first person to log in would get all budgets without the server password.

### Way back

| | PR | After syncing `actual-budget` |
|---|---|---|
| Password login again, also when Authentik is down | remove the setting | the server password works, under "Select the login method", and shows all budgets |
| Without SSO | revert the first PR | the password works. The OpenID button stays, because Actual keeps that setting in its database |

## Vaultwarden

Authentik only opens the door: after it every client still asks for the **master password**, which Authentik never
sees. Existing accounts are found by e-mail address. An account without a match gets a new, empty vault.

`SSO_ENABLED`, Authentik's address and the client secret come from the Secret `vaultwarden-sso`. Without it
Vaultwarden runs with the normal login (e-mail address and master password).

### Add SSO

1. **First the way back:** in the web vault, Tools, Export vault, file type `.json (Encrypted)`, "Password protected".
   Keep the file and its password outside the cluster, together with your master password, the two-step recovery code
   and the passwords for Authentik, Argo CD and GitHub. Open it once to see that it is not empty.
2. In Authentik, your account has exactly the e-mail address that you use in Vaultwarden.
3. Settings that were once saved on Vaultwarden's `/admin` page win over git. `No such file` is right here; with a
   file there, stop and look at it first. **Never save settings on that page.**

   ```bash
   kubectl -n homeserver exec deploy/vaultwarden -c main -- ls /data/config.json
   ```

4. In a fresh clone (see "Sealing" above): `bash talos/scripts/seal-sso-app.sh vaultwarden`. Commit
   `talos/sealed-secrets/`, push, merge.
5. `talos-sealed-secrets` syncs by itself. Go on only when both are there:

   ```bash
   kubectl -n authentik get secret authentik-vaultwarden
   kubectl -n homeserver get secret vaultwarden-sso
   ```

6. Argo: sync `authentik-infra`, then `authentik`. In Authentik, Customization, Blueprints: `homelab-vaultwarden` is
   `Successful`. Then ask from Vaultwarden's pod; `200` is right:

   ```bash
   host=$(kubectl -n authentik get ingress authentik -o jsonpath='{.status.loadBalancer.ingress[0].hostname}')
   kubectl -n homeserver exec deploy/vaultwarden -c main -- curl -sS -o /dev/null -w '%{http_code}\n' \
     "https://$host/application/o/vaultwarden/.well-known/openid-configuration"
   ```

7. Sync `vaultwarden`. It is away for a moment; apps that are logged in keep working offline.
8. **You first**, in a private window: type your e-mail address, "Use single sign-on", Authentik, master password.
   Your items are there. If it asks you to **set** a master password instead, the e-mail address did not match: close
   the window, nothing happened to your vault, and check step 2.
9. On every client (browser extension, phone, desktop): log out, then log in with single sign-on. If a client asks for
   an "SSO identifier", type `vaultwarden`. The normal login still works.

### Password login off

Only when all of this is true:

- SSO worked for a week on **every** client, after logging out and in again (step 9). A client that logged in the
  normal way is logged out by this PR, and its offline copy of the vault goes with it.
- The export of step 1 is up to date.
- The second copy of Authentik's database backups runs (`backup-replica` mirrors `authentik-pg`).
- You tried it with Authentik stopped: a PR with `replicas: 0` under `server:` in `talos/values/authentik.yaml`, sync
  `authentik`. A client that is logged in unlocks and syncs. Then revert that PR and sync again.
- One device is logged in, unlocked and offline (flight mode) until the check is done.

The PR sets `SSO_ONLY` to `"true"`. Sync `vaultwarden`. The normal login now says "SSO sign-in is required". Clients
that came in by SSO go on, also while Authentik is down.

### Way back

| | PR | After syncing `vaultwarden` |
|---|---|---|
| Normal login again, also when Authentik is down | `SSO_ONLY: "false"`, nothing else | e-mail address and master password work, and nobody is logged out |
| Without SSO | revert the first PR | the normal login works. Clients that came in by SSO must log in again |

If only the normal login is needed, leave SSO on: switching it off logs out exactly the clients that still work.

### Later

- **After a new run of the script:** sync, then restart the Deployment `vaultwarden` in Argo.
- **An account was made again in Authentik**, or Authentik was rebuilt without its database: Vaultwarden refuses it,
  because it knows the old one. On `/admin`, Users: "Delete SSO Association" for that person. The vault stays.
