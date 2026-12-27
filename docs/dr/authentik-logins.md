# Authentik: who can log in where

```text
admin   -> Tailscale Ingress -> Authentik         only from an admin device, password and passkey
friend  -> Jellyfin's own login page -> LDAP plugin -> LDAP outpost -> Authentik   name and password
```

The rules are code: `talos/manifests/authentik-infra/blueprints/`. People are not: you add them in Authentik's
admin page. Deploy and restore: `authentik.md`.

## Set up (in this order)

1. Deploy Authentik and log in as `akadmin` (`authentik.md`). **Stay logged in in that window until step 6.**
   The new rules only count for new logins, so this window is your way back.
2. On this Mac: `bash talos/scripts/seal-authentik-logins.sh`. Give the Tailscale names of your admin devices
   (laptop and phone) and save the LDAP password from the clipboard. Commit `talos/sealed-secrets/`, merge.
3. Argo: sync `authentik-infra`, then `authentik`, then `jellyfin` (it restarts). In Authentik, Customization,
   Blueprints: the four `homelab-` entries are `successful`.
4. Customization, Policies, `admin-device`, Test, with your own user: **Passing: Yes**. If not, stop here: the
   devices in the Secret are wrong, or the Ingress does not send your login. Nobody could log in.
5. Directory, Users: create your admin account, put it in the group `homelab-admins`, set a password.
6. In a private window on the laptop, log in with it. Authentik asks you to create a passkey. Then, in the user
   settings, MFA Devices, add a second one (the phone, or a security key).
   Log out and in again. If that works, deactivate `akadmin` (Directory, Users).

An admin account without a passkey can create its first one with only the password, from an admin device. So
log in with every new admin account right away.

## Jellyfin

Dashboard, Plugins, Catalog: install **LDAP Authentication**, restart Jellyfin, then open its settings:

| Setting | Value |
|---|---|
| LDAP Server / Port | `authentik-ldap.authentik.svc.cluster.local` / `636` |
| Secure LDAP | on |
| StartTLS, Skip SSL/TLS Verification | off |
| LDAP Bind User | `cn=jellyfin-ldap,ou=users,dc=homelab` |
| LDAP Bind User Password | from step 2 |
| LDAP Base DN for searches | `ou=users,dc=homelab` |
| LDAP User Filter | `(memberOf=cn=friends,ou=groups,dc=homelab)` |
| LDAP Admin Filter | empty |
| LDAP Attributes | `cn` |
| LDAP Uid Attribute / Username Attribute | `uid` / `cn` |
| Allow password change | off |
| Enable User Creation | on |
| Library Access | nothing ticked: new friends see no library until you give them one |

Leave the Root CA field empty.

Your own Jellyfin admin stays a local account: no Authentik user should have its name.

## Daily use

| | Do this |
|---|---|
| **Add a friend** | Authentik: new user, group `friends`, set a password. After the first login: Jellyfin, Users, give the libraries |
| **Friend already in Jellyfin** | same name in Authentik, then Jellyfin, Users, the friend, Authentication Provider: LDAP |
| **Forgotten password** | set a new one in Authentik |
| **Disable a friend** | Authentik: deactivate the user. **And** Jellyfin, Users: "Disable this user". Without the second, devices that are logged in stay logged in |
| **Too many wrong passwords** | 5 in 15 minutes block that friend only; it ends by itself |
| **Lock all admins** | Authentik: deactivate every member of `homelab-admins`. If you cannot get in, remove the Ingress `authentik` in a PR |
| **New admin device** | delete `talos/sealed-secrets/authentik-admin-devices.yaml`, run the script again with all devices, merge |
| **New LDAP password or certificate** | the same with `authentik-ldap.yaml`; restart outpost and Jellyfin, enter the password in Jellyfin |
