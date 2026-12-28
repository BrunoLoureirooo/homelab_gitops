# Authentik: who can log in where

```text
person  -> Jellyfin's own login page -> LDAP plugin -> LDAP outpost -> Authentik      user name and password
person  -> an app with SSO -> Authentik's login page                                  the same account
akadmin -> Authentik's login page                                                     administration only
```

All accounts are of the same kind and follow the same rules. The rules are code:
`talos/manifests/authentik-infra/blueprints/`. People are not: you add them in Authentik's admin page. Deploy and
restore: `authentik.md`.

## Set up (in this order)

1. Deploy Authentik and log in as `akadmin` (`authentik.md`).
2. On the Mac: `bash talos/scripts/seal-authentik-logins.sh`, in the version that comes with this guide. **Do not run
   an older one**: it asks for admin devices and seals a list that nothing uses any more. Save the LDAP password from
   the clipboard. Commit `talos/sealed-secrets/` and merge.
3. Argo: sync `authentik-infra`, then `authentik`, then `jellyfin` (it restarts). In Authentik, Customization,
   Blueprints: `homelab-web-login` and `homelab-ldap` are `Successful`. This can take a few minutes.
4. Directory, Users: create an ordinary account with user name, e-mail address and password, and no group. In a
   private window it logs in on Authentik's page.
5. In a private window, enter the name `jellyfin-ldap` there. It must say **Login is not possible here**, without
   asking for a password.
6. Try "Way back in" once, and remove the temporary admin again.

## Jellyfin

Dashboard, Plugins: install **LDAP Authentication**, restart Jellyfin (Dashboard), open the plugin's settings:

| Setting | Value |
|---|---|
| LDAP Server, Port | `authentik-ldap.authentik.svc.cluster.local`, `636` |
| Secure LDAP | on |
| StartTLS, Skip SSL/TLS Verification, Allow Password Change | off |
| LDAP Root CA Path | **empty**: with a path, the plugin accepts any certificate with the right name |
| LDAP Bind User | `cn=jellyfin-ldap,ou=users,dc=homelab` |
| LDAP Bind User Password | from step 2 |
| LDAP Base DN for searches | `ou=users,dc=homelab` |
| LDAP Search Filter | the line below this table |
| LDAP Search Attributes | `cn` |
| LDAP Uid Attribute, Username Attribute | `uid`, `cn` |
| LDAP Admin Filter | **empty**: LDAP then never changes who is an admin in Jellyfin |
| Enable User Creation | on |
| Library Access | all libraries |

```text
(&(|(cn={username}))(homeDirectory=/home/{username}*)(!(cn=jellyfin-ldap)))
```

Copy it exactly. The first part takes capitals too, the second makes a typed `*` match nobody (without it, `a*` stands
for an account whose name starts with a), the third keeps the search account out of Jellyfin. The plugin's filter test
shows 0 users with this, which is right: use its user test with the name of an account.

Then, in Jellyfin, Users:

1. **Accounts that exist already:** make one with the same name in Authentik, then set Authentication Provider to
   `LDAP-Authentication`. The old password ends. Try one first. Allow all libraries.
2. **Every account:** the number of incorrect login tries before lockout is `-1`, which is off. Otherwise Jellyfin
   disables an account after a few wrong passwords until an admin turns it on again, and any stranger could do that.
   The block after 5 wrong passwords is Authentik's.
3. **Jellyfin's admin:** an ordinary Authentik account with a name that is hard to guess and a long random password.
   After its first login give it the admin right here and turn "Allow remote connections to this server" **off**. This
   works only if Dashboard, Networking is right: *Known proxies* names the proxy, and *LAN networks* lists single
   addresses, never the whole tailnet. Test both: it gets in from a listed address and is refused from another one.

## Jellyfin: local logins off

Do this only when all of these hold:

- People have logged in over LDAP for at least a week: web, phone, TV and Quick Connect.
- An account that existed before LDAP still has its watch history.
- The Jellyfin admin from step 3 above logs in with its Authentik password.
- The offline copy for a repair exists and was read back once: the vault export, master password and Vaultwarden's
  recovery code; the passwords of `akadmin`, your own Authentik account and Argo CD; the logins and recovery codes of
  GitHub and Tailscale; the sealing key, the age key and the cluster configs.

1. **Jellyseerr first.** Its first account (the one that set it up) may only have the Jellyfin login. Log in as that
   account, open the profile, Settings, Password, and set a long one; nobody else can set it. In Settings, Users,
   "Enable Local Sign-In" stays on. Log out, then log in with the **Jellyseerr** login: the account's e-mail address
   (or its Jellyfin user name, if no address was set) and the new password.
2. Wait for the nightly Velero backup (10:00 UTC) to complete: it holds Jellyfin's config.
3. In Jellyfin, Users, as the admin that logs in through Authentik: every account that still has the default provider
   is switched to `LDAP-Authentication` (same name in Authentik first) or disabled. The old local admin is last.
4. Jellyseerr scans the library with that old admin's Jellyfin account: run a full library scan. If it fails, enable
   the old admin again and switch it to `LDAP-Authentication` instead.
5. Check: no enabled account has the default provider, an old local password is refused, Jellyseerr's first account
   logs in with its own password and can change settings, and the scan works.

From here **nobody gets in to Jellyfin without Authentik**, its admin included; devices already logged in stay so.

- Authentik down: repair or restore it (`authentik.md`). Argo CD has its own login.
- Before every Jellyfin upgrade, check that there is an LDAP plugin for that version. If the plugin breaks after one,
  go back to the old image by PR, and restore the config volume if the upgrade changed the database.
- Never put an account back on the default provider without setting a password first: an account that LDAP created
  has none, and an **empty** one would log in. An older account gets its old password again.

## Daily use

| | Do this |
|---|---|
| **Add a person** | Authentik: new user with user name, e-mail address and password, no group. Nothing else |
| **New password** | set it in Authentik |
| **Switch a person off** | Authentik: deactivate the user. **And** Jellyfin, Users: "Disable this user". Without the second, devices that are logged in stay so and can let in new ones by Quick Connect. Before you activate the user again, delete the tokens you do not know on the user's page: deactivating only pauses them |
| **Blocked in Jellyfin** | 5 wrong passwords in 15 minutes block that account for new logins in Jellyfin only, and it ends by itself. Devices that are logged in and Authentik's own page go on. Anybody who knows a name can cause it |
| **`akadmin`** | one long random password. Do not open apps with it, and create no token for it. **Never delete it**: Authentik would make it again, active and with its first password |
| **New LDAP password or certificate** | delete `talos/sealed-secrets/authentik-ldap.yaml`, run the script, merge. When `homelab-ldap` was applied again (Customization, Blueprints), restart the Deployments `authentik-ldap` and `jellyfin` in Argo and enter the password in Jellyfin |
| **The outpost's token or the LDAP password leaked** | the same, then Directory, Tokens and App passwords: search for `ak-outpost-` and for `jellyfin-ldap` and delete every token of these two accounts except `ak-outpost-...-api` and `jellyfin-ldap-bind`. Whoever had the outpost's token could make more, and they outlive the new Secret |

## After every upgrade of Authentik

Chart, server and outpost change together, in one PR. Then test, with the right password each time:

1. An ordinary account gets in on Authentik's page and in Jellyfin.
2. `akadmin` is refused in Jellyfin.
3. `jellyfin-ldap` is refused on Authentik's page, before the password. If it is asked for one, Authentik changed its
   login flow: fix `blueprints/web-login.yaml`.

## What this does not stop

- Until Kubernetes network policies are switched on (#76), any pod in the cluster can reach Authentik directly and try
  passwords there.
- An outpost's token can claim any client address, so no rule in Authentik may depend on an address.
- Jellyfin holds the search account, which can read the names, e-mail addresses and groups of all accounts.

## Way back in

For when `akadmin` cannot log in any more. Only a PR.

1. `bash talos/scripts/seal-authentik-logins.sh way-back` makes a temporary admin with a new name. Save the name and
   the password. Commit `talos/sealed-secrets/` and merge: `talos-sealed-secrets` syncs by itself, and a few minutes
   later the account is there.
2. Log in with it on Authentik's page. In Directory, Users, open `akadmin`: delete every token and MFA device you do
   not know, set a new password, activate it. Log in as `akadmin`.
3. **Deactivate** the temporary admin. Do not delete it yet: while its Secret exists, it could be made again.
4. Second PR: remove `authentik-way-back.yaml` and its line in `kustomization.yaml`. That app never deletes by itself:
   sync `talos-sealed-secrets` once with Prune ticked, for this one resource. Then delete the account.
