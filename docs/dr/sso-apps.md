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
| Both halves of the client secret | `talos/scripts/seal-sso-app.sh <app>`; delete the sealed files first to renew |
| The app's side | below |

**Before the first app:** Authentik runs and `homelab-web-login` is `Successful`; the proof in `pod-tailnet-names.md`
passed. Every person who uses the app already has an Authentik account with the **same e-mail address** (Immich,
Vaultwarden) and **user name** (Actual Budget) as the first login needs. People cannot change these two themselves:
leave "Allow users to change email" and "... username" off in System, Settings.

**Switching a person off in Authentik does not end open sessions** in the apps. End them in the app.

## Immich

Existing accounts are found by e-mail address. An account without a match gets a new, empty library.

All settings come from the sealed file `immich-config` (the chart sets `IMMICH_CONFIG_FILE`). It replaces the
settings in the database, which stay there unused. A setting that is missing in the file falls back to Immich's
default without a warning, so the file is made from your complete live settings. Unlike Authentik's worker, this
Secret cannot be `optional` in the chart: Immich does not start until it is sealed and synced, so seal before the
first sync of `immich`.

### Add SSO

1. In Authentik: an account with the same e-mail address for every Immich account (Administration, Users).
2. In Immich, Administration, Settings: "Export as JSON" and keep the file for step 7. Then "Copy to clipboard". Change
   nothing on that page from here on.
3. On the branch of the PR: `bash talos/scripts/seal-sso-app.sh immich`. It refuses an incomplete export and clears the
   clipboard. Commit `talos/sealed-secrets/`, push, merge. `immich-config-sso-only` is for the second PR.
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

6. Sync `immich`. The old pod runs until the new one is ready.
7. Export the settings again and compare: `diff <first file> <second file>` shows only lines of `oauth`. Delete both
   files, they hold passwords.
8. "Log in with Authentik" in a browser **and** in the phone app shows the same photos and albums. The password still
   works. Your account is still the admin.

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
  editor, copy the result, run the script, commit, merge. Then restart the Deployment `immich-server` in Argo.
- **Before every Immich upgrade:** look in the release notes for changed settings. With a value in the file that is
  not valid any more, Immich does not start.

## Actual Budget

Existing accounts are matched by **user name** (Immich and Vaultwarden use the e-mail address).
`ACTUAL_USER_CREATION_MODE=login` is set in the Deployment, so the first OpenID login of an account also creates it
with the matching user name.

The OIDC settings are environment variables, all four in the sealed Secret `actual-budget-secrets` in `homeserver`
(`ACTUAL_OPENID_DISCOVERY_URL`, `ACTUAL_OPENID_CLIENT_ID`, `ACTUAL_OPENID_CLIENT_SECRET`,
`ACTUAL_OPENID_SERVER_HOSTNAME`). The Deployment reads them with `envFrom` and `optional: true`, so the pod starts
and the password login keeps working until the Secret is sealed and synced.

### Add SSO

1. **Export a backup first.** In Actual, Settings, Export data: keep the zip. It is the way back if the first SSO
   login goes wrong.
2. In Authentik: an account with the same user name for every person who uses Actual (Administration, Users).
3. On the branch of the PR: `bash talos/scripts/seal-sso-app.sh actual`. Commit `talos/sealed-secrets/`, push, merge.
4. `talos-sealed-secrets` syncs by itself. Go on only when both are there:

   ```bash
   kubectl -n authentik get secret authentik-actual
   kubectl -n homeserver get secret actual-budget-secrets
   ```

5. Argo: sync `authentik-infra` (the proxy restarts), then `authentik`. In Authentik, Customization, Blueprints:
   `homelab-actual` is `Successful`. Then ask from Actual's pod; `200` is right:

   ```bash
   host=$(kubectl -n authentik get ingress authentik -o jsonpath='{.status.loadBalancer.ingress[0].hostname}')
   kubectl -n homeserver exec deploy/actual-budget -- node -e '
   fetch(process.argv[1]).then(r => console.log(r.status), e => console.error("FAILED", e.cause ?? e))' \
     "https://$host/application/o/actual/.well-known/openid-configuration"
   ```

6. Sync `actual-budget` so the new pod picks up the Secret. The old pod runs until the new one is ready.
7. **First login through Authentik.** Open Actual and "Sign in with OpenID". The first OpenID login on a server that
   has a password becomes the server's admin and takes over the existing budgets, and asks for the old server
   password once: "The first user to log in with OpenID/OAuth2 will be granted admin permissions and become the
   server owner" and "the first OpenID login on a server that has a password will always prompt for it"
   (actualbudget.org/docs/config/oauth-auth). Do it with the account that should own the budgets. The password login
   still works afterwards.
8. Test on every device in use (browser, phone): the same budgets open, and the password still works.

### Password login off

A later PR, only after step 8 passed for everybody. It sets `ACTUAL_OPENID_ENFORCE=true` **and**
`ACTUAL_ALLOWED_LOGIN_METHODS=openid` in the Deployment; neither is set in this PR.

### Way back

| | PR | After syncing `actual-budget` |
|---|---|---|
| Without SSO | revert this PR | the server password is the only login, as before |
| Authentik down | none (while `ACTUAL_OPENID_ENFORCE` is unset) | the password login still works |
