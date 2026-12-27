# Authentik: who can log in where

```text
admin   -> Tailscale Ingress -> Authentik            only from an admin device, with password and passkey
friend  -> Jellyfin's own login page -> LDAP plugin -> LDAP outpost -> Authentik      name and password
```

The rules are code: `talos/manifests/authentik-infra/blueprints/`. People are not: you add them in Authentik's
admin page. Deploy and restore: `authentik.md`.

## Set up (in this order)

1. Deploy Authentik and log in as `akadmin` (`authentik.md`). **Keep that window open until step 6.** The rules
   only count for new logins, so it is your way back if step 4 fails. Do steps 1 to 6 on the same day and create
   no token in between: until step 3, `akadmin` needs only a password.
2. On the Mac: `bash talos/scripts/seal-authentik-logins.sh`. Give the Tailscale names of your admin devices and
   save the LDAP password from the clipboard. Commit `talos/sealed-secrets/` and merge.
3. Argo: sync `authentik-infra`, then `authentik`, then `jellyfin` (it restarts). In Authentik, Customization,
   Blueprints: the four `homelab-` entries are `Successful`. This can take a few minutes.
4. In the open window: Customization, Policies, the test tube next to `admin-device`, your user. It must say
   **Passing: Yes**. If not, log out nowhere: the devices in the Secret are wrong or the Ingress does not send
   your Tailscale login, and nobody could log in.
5. Directory, Users: create your admin account in the group `homelab-admins` and set a password.
6. Log in with it in a private window; Authentik makes you create a passkey. Add a second one on another device
   under Settings, Credentials, Enroll. Log out, log in again, then deactivate `akadmin` (Directory, Users).
   **Never delete it**: Authentik would make it again, active and with its first password.
7. System, Settings, Flags: turn on **Custom permissions** and save. From then on only admins can create or change
   API tokens. Without it, a stolen outpost token could make itself new ones.
8. Later, in a PR of its own: delete `AUTHENTIK_BOOTSTRAP_PASSWORD_HASH` in `talos/values/authentik.yaml` (two
   lines) and in `talos/sealed-secrets/authentik-secrets.yaml` (one line), then sync `authentik`. An `akadmin` that
   comes back then has no password. Put both back before Authentik ever starts on an **empty** database, or its
   setup page is open to the tailnet. A restore is not empty.

An admin without a passkey can create the first one with only the password, from an admin device. So log in
with every new admin account at once. Never create a token or app password for an admin: it skips every rule.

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
| LDAP Admin Filter | **empty**: LDAP can never make an admin |
| Enable User Creation | on |
| Library Access | nothing ticked: a new friend sees no library until you allow one |

```text
(&(memberOf=cn=friends,ou=groups,dc=homelab)(|(cn={username}))(homeDirectory=/home/{username}*))
```

The last part makes a typed `*` match nobody; without it, `a*` stands for a friend whose name starts with a. The
plugin's filter test shows 0 users with this, which is right: use its user test with the name of a friend.

Your Jellyfin admin stays a local account. Give no friend its name.

## Daily use

| | Do this |
|---|---|
| **Add a friend** | Authentik: new user in the group `friends`, set a password. After the first login, in Jellyfin, Users: allow the libraries |
| **Friend who is in Jellyfin already** | the same name in Authentik, then in Jellyfin, Users: Authentication Provider `LDAP-Authentication`. The account stays, the old password ends |
| **New password** | set it in Authentik |
| **Disable a friend** | Authentik: deactivate the user. **And** Jellyfin, Users: "Disable this user". Without the second, devices that are logged in stay so and can let in new ones by Quick Connect. Before you activate the user again: see below |
| **Friend is blocked** | 5 wrong passwords in 15 minutes block that friend only, and it ends by itself. Devices that are logged in go on. Anybody who guesses a name can cause it, and a name built with parentheses can still hit a friend unseen. The second line is the login limit per address of the public doorway |
| **Lock all admins** | Authentik: deactivate every member of **both** groups with admin rights, `homelab-admins` and `authentik Admins`, yourself last. Open sessions end at once |
| **Locked out yourself** | see "Way back in". Jellyfin and Argo CD have their own local admin |
| **Change the admin devices** | delete `talos/sealed-secrets/authentik-admin-devices.yaml`, run the script with all devices, merge |
| **New LDAP password or certificate** | the same with `authentik-ldap.yaml`. Then, in Argo, restart the Deployments `authentik-ldap` and `jellyfin`, and enter the password in Jellyfin. **If it leaked**, also delete in Directory, Tokens and App passwords every token of `jellyfin-ldap` and of the outpost's account (`ak-outpost-...`) except `jellyfin-ldap-bind` and `ak-outpost-...-api`: a thief's own token outlives the new Secret |

**Before you activate an account again** (friend or admin): deactivating only pauses its API tokens and passkeys. On
the user's page, Credentials / Tokens, delete every token and passkey you do not know.

## Way back in

For when no admin can log in: both passkeys lost, a password lost, all admins locked, `akadmin` off. Only a PR;
the rules stay in force, so it needs an admin device.

1. **Admin devices gone, or their Tailscale addresses changed?** Delete
   `talos/sealed-secrets/authentik-admin-devices.yaml` and run `bash talos/scripts/seal-authentik-logins.sh` with
   the devices you have now. If your passkey still works, commit, merge, done.
2. `bash talos/scripts/seal-authentik-logins.sh way-back` makes a temporary admin with a new name. Save the name
   and the password. Commit `talos/sealed-secrets/` and merge: `talos-sealed-secrets` syncs by itself, and a few
   minutes later the account is there.
3. Log in with it from an admin device; you must create a passkey.
4. Repair your own account in Directory, Users. First, under Credentials / Tokens, delete the lost passkeys (MFA
   Authenticators) and every token you do not know. Then set a new password and activate it. Log in with it and
   create two new passkeys.
5. **Deactivate** the temporary admin. Do not delete it yet: while its Secret exists, it could be made again.
6. Second PR: remove `authentik-way-back.yaml` and its line in `kustomization.yaml`. That app never deletes by
   itself: sync `talos-sealed-secrets` once with Prune ticked, for this one resource. Then delete the account.
