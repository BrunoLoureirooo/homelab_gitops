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

## Vaultwarden

Existing accounts are found by e-mail address. An account without a match gets a new, empty vault, so an empty vault
after the first login means the e-mail address did not match: stop.

The SSO settings are environment variables in `talos/values/vaultwarden.yaml`. The client secret and the authority
(the Authentik address with the trailing slash, which holds the tailnet name) come from the sealed Secret
`vaultwarden-sso`; the blueprint half is `authentik-vaultwarden`. Unlike Authentik's worker, these `secretKeyRef`s
cannot be optional: with the Secret missing, Vaultwarden's pod never becomes Ready, so **seal before the first sync
of `vaultwarden`**.

### Add SSO

1. In Authentik: an account with the same e-mail address for every existing Vaultwarden account (Administration,
   Users).
2. Make a password-protected vault export and keep it outside Vaultwarden (Web Vault, Tools, Export Vault). Then wait
   for the nightly backup to finish. A way back exists before anything is sealed or synced.
3. On the branch of the PR: `bash talos/scripts/seal-sso-app.sh vaultwarden`. Commit `talos/sealed-secrets/`, push,
   merge.
4. `talos-sealed-secrets` syncs by itself. Go on only when both Secrets are there:

   ```bash
   kubectl -n authentik get secret authentik-vaultwarden
   kubectl -n homeserver get secret vaultwarden-sso
   ```

5. Argo: sync `authentik-infra` (the proxy restarts, Authentik's page is away for a moment), then `authentik`. In
   Authentik, Customization, Blueprints: `homelab-vaultwarden` is `Successful`.
6. Sync `vaultwarden`. The old pod runs until the new one is ready.
7. Log in with "Use single sign-on", then the master password. The SAME vault must open on every client in use
   (browser, phone, desktop app). An empty vault means the e-mail address did not match: stop and check step 1.
8. Never save settings on the `/admin` page: they override the ones in git.

### Way back

| | PR | After syncing `vaultwarden` |
|---|---|---|
| Without SSO, master-password login only | set `SSO_ENABLED: "false"` in `talos/values/vaultwarden.yaml` | the SSO button is gone; the master-password login works as before |
