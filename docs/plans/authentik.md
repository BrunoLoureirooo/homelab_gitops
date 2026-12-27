# Plan: Authentik (single sign-on) for the homelab

Written 2026-10-25, rewritten 2026-12-27 after the owner's new decisions. **Waiting for the owner's approval.** Facts
with a link or a version were read in the official sources; `[UNVERIFIED]` means confirm before relying on it.
Manifests live in `argocd/` and `talos/`, not here.

## 0. Purpose and decisions

**Why.** Today every app has its own accounts and passwords. With Authentik a person has one account for all the apps
they use, made and changed in one place. One rule per app keeps it simple.

**Goals.** The apps in the SSO group accept Authentik accounts and nothing else. Every other app keeps one admin login
and is reachable over the tailnet only. Every step has a way back that was tried before it is needed.

**Not in scope.** SSO for infrastructure apps (Grafana and Argo CD included), a login proxy in front of apps, an SSO
plugin for Jellyfin, a public Authentik page, e-mail and password reset by mail, social login, and the logins of
Kubernetes, Talos, SSH and OPNsense (they are the way back in).

### Decided by the owner (2026-12-27)

1. **SSO only:** Jellyfin, Jellyseerr, Immich, Actual Budget, Vaultwarden, and Paperless from its first deploy.
   Vaultwarden asks for SSO first and the master password second.
2. **Every other app:** its own admin login, reachable over the tailnet only. Authentik's own admin account is one of
   these.
3. **Nothing else.** All accounts are of the same kind and follow the same rule. The network decides what can be
   reached: only Jellyfin is planned to be public (#82).

Still standing: people log in on Jellyfin's **normal login screen** (LDAP behind it), there is no public Authentik
page, admin accounts log in only through the tailnet, and every change is a PR plus an Argo CD sync, never a live
`kubectl` change. The reason for all of it is simplicity.

### Proposed (the owner may correct)

- Home Assistant is in group 2: it has no SSO of its own, only third-party add-ons.
- A new account may open every SSO app without a further step (Immich, Actual Budget and Vaultwarden create it at the
  first login). The alternative is a list of people per app, which rule 3 avoids.
- Jellyfin's admin is an ordinary Authentik account that has the admin right in Jellyfin and remote connections off.
- Authentik's admin is the built-in `akadmin` with a long random password. It is not used to open apps.
- Authentik runs on mini01.

### Left out on purpose

A passkey or other second factor, a list of allowed devices, and a separate Tailscale tag that closes all admin pages at
once. Each can be added later without changing the rest. Section 5 says what is given up.

## 1. Rules for the executor

1. Change files and open **draft** PRs, nothing else. The operator seals, merges and syncs. Cluster access is read-only;
   never print or decode a secret value.
2. No host details in committed files (addresses, `.ts.net` names, logins, e-mail addresses): they go into sealed
   Secrets or are typed in a web UI.
3. One concern per PR, from `origin/main`. Run `bash .github/scripts/run-all-guards.sh` before every commit; never edit
   a guard to make it pass. After changing `talos/apps-src/` run `talos/render-apps.sh --force`.
4. **A local login is switched off in a later PR than the one that adds SSO**, and only after SSO worked on every kind
   of client in use (browser, phone, TV).
5. One app at a time. Stop and report when something differs from the plan or a guard fails twice.

## 2. Apps

| App | Login after this plan | How the local login goes off | Where that is set | Way back |
|---|---|---|---|---|
| Jellyfin 12.4 | Authentik over LDAP | per account: Authentication Provider = LDAP | its web UI | no PR: repair or restore Authentik |
| Jellyseerr 3.5.2 | the Jellyfin account | "Enable Local Sign-In" off | its web UI | no PR: as Jellyfin |
| Immich 3.0.0 | OIDC | `passwordLogin.enabled: false` | git (sealed config file) | PR: use the config file that still has password login |
| Actual Budget 26.10.0 | OIDC | `ACTUAL_OPENID_ENFORCE=true` **and** `ACTUAL_ALLOWED_LOGIN_METHODS=openid` | git | PR: remove both |
| Vaultwarden 1.38.0 | OIDC, then the master password | `SSO_ONLY=true` | git | PR: `SSO_ONLY=false`, keep `SSO_ENABLED=true` |
| Paperless | OIDC | `PAPERLESS_DISABLE_REGULAR_LOGIN=true` | git | PR: remove it |
| Authentik, Argo CD, Grafana, AdGuard, Syncthing, Sonarr, Radarr, Prowlarr, Bazarr, qBittorrent, Home Assistant | own admin login, tailnet only (qBittorrent: inside the cluster only) | stays | unchanged | not needed |
| Prometheus | none, tailnet only | - | unchanged | - |

## 3. Approaches

| | For | Against |
|---|---|---|
| Login proxy (outpost) in front of every app | one rule for all, also for apps without SSO | phone and TV apps break; most apps would ask twice; all apps stop with Authentik, the tools for repairing it too |
| SSO added, local logins kept | always a way in | two passwords per app, and the weaker one counts; an account switched off in Authentik still gets in |
| **SSO only for the apps people use, own login for the rest (picked)** | one account per person; Authentik down does not touch the tools for repairing it | no new login to the SSO apps while Authentik is down; needs a tested way back per app |

## 4. How it works

```text
 anyone, later also from the internet -> Jellyfin (Jellyseerr asks Jellyfin) -> LDAP outpost -> Authentik
 browser or phone on the tailnet      -> Immich, Actual, Vaultwarden, Paperless -> Authentik's login page (OIDC)
                                            Authentik: server, worker, database -> MinIO backups
```

**Authentik 2026.11.1** ([release](https://github.com/goauthentik/authentik/releases/tag/version%2F2026.11.1)), no Redis;
#84 has the manifests. The LDAP outpost must have the server's version: upgrade both in one PR.

**One login for all accounts.** Authentik's shipped login flow (name, password) stays as it is and serves every OIDC app.
An application without a binding admits every account (Authentik's default), so there is none to maintain. Two details matter:

- Immich and Vaultwarden link an existing account by its **e-mail address**, Jellyfin and Actual Budget go by the
  **user name**. Set both in Authentik before the first login. People cannot change either themselves (Authentik's
  default; leave "Allow users to change email" and "... username" off, or one account could take over another).
- The password step of the web login must not accept app passwords (the shipped one does). Otherwise the password that
  Jellyfin uses to search the directory would also open the web login.

**LDAP for Jellyfin.** One rule in the bind flow: refuse Authentik's superusers, and refuse an account for 15 minutes
after 5 wrong passwords. Everybody else gets in with the right password. The superuser refusal is needed: without it
Authentik's admin password could be tried on a public Jellyfin. The block is per account because all LDAP logins come
from Jellyfin's address. Bind mode stays "direct", so a changed password or a deactivated account counts at once. The
plugin's admin filter stays **empty**: it then never changes who is an admin in Jellyfin (plugin v24).

**Jellyfin's admin account.** Admin right set by hand in Jellyfin, remote connections off, long random password, a name
that is hard to guess (who knows it can keep it blocked). "Remote connections off" works only if Jellyfin's *Known
proxies* and *Local networks* are right. *Local networks* must list single addresses, not the whole tailnet: the public
doorway is itself on the tailnet and would count as local (runbook of #82). This is the only address list that remains.

**Vaultwarden.** Every Authentik account that logs in gets a vault of its own, empty and separate; what limits this is
that Vaultwarden and Authentik are reachable over the tailnet only.

## 5. Security: what this gives up and what stays

Compared with #85 as it is written today, the plan **loses**:

- **Authentik's admin page:** one password is enough, from any machine on the tailnet. Before: a listed device and a
  passkey as well. Whoever gets in can reset any account's password and so open every SSO app.
- **One password for public and private apps:** the password typed into Jellyfin also opens Immich, Actual Budget and
  Paperless, and the first step of Vaultwarden. A stolen one needs the tailnet to be of use there. A hacked Jellyfin
  sees the passwords that are typed into it.
- **Ordinary accounts can log in on Authentik's own page** (before: refused) and see their own settings.
- **Sessions** end when the browser closes, not after 8 hours, and a copied session cookie works from another address.
- **From inside the cluster:** until the network policies of #76 are on, any pod can try passwords on Authentik.
- **Every account can use Jellyfin**, not only the members of one group.

It **keeps**: nothing of Authentik is public; its admin is refused over LDAP; the block after 5 wrong passwords on
LDAP; the certificate check between Jellyfin and the outpost; no new API tokens except by an admin; network policies;
the second password on Vaultwarden.

What still accepts something other than SSO: API keys of each app; Vaultwarden's `/admin` page (its own token);
Paperless' `/admin` page and its API login
([configuration](https://github.com/paperless-ngx/paperless-ngx/blob/v3.6.3/docs/configuration.md)), so give local
Paperless accounts a long random password.

## 6. When something fails

| What fails | Effect | Way back |
|---|---|---|
| Authentik or its database is down | no new login to SSO apps; Jellyfin sessions and Vaultwarden clients that are logged in go on | Argo CD has its own login: sync, or restore (`docs/dr/authentik.md`). Meanwhile the PR of section 2 per app |
| Authentik's admin password is lost | no account can be changed, logins go on | PR with a sealed temporary admin, removed by a second PR (WP2) |
| LDAP plugin missing or broken after a Jellyfin upgrade | **nobody** gets in to Jellyfin, its admin included | PR back to the old image. Check for a matching plugin before every Jellyfin upgrade |
| A Jellyfin account goes back to the default provider | an account that LDAP created has no password: an **empty** one logs in. An older one has its old password again | set a password first |
| Immich's config file is incomplete | missing settings fall back to defaults; the settings page is read-only | copy the current settings into the file first (Administration, Settings) |
| Pods cannot reach Authentik's name | OIDC logins fail, LDAP goes on | WP7; the PR of section 2 |
| Vaultwarden, Authentik or the cluster is lost for good | the passwords for the repair are in the vault | the offline copy of WP14 |
| #84 has to be undone | - | in Argo CD delete the apps `authentik`, then `authentik-infra`, with their resources, then merge the revert. Reverting first removes only the two app entries and leaves the pods running |

## 7. Work packages

Order: Authentik, logins, Jellyfin, Jellyseerr, the path from pods to Authentik, Immich, Actual Budget, Vaultwarden.
WPs of the same wave can run side by side. Every OIDC WP also adds one line to `talos/sealed-secrets/kustomization.yaml`,
`talos/manifests/authentik-infra/kustomization.yaml` and `talos/values/authentik.yaml`; this is why 8, 10 and 13 never
share a wave.

| WP | What | Needs | Wave | Files only it edits |
|---|---|---|---|---|
| 1 | Deploy Authentik (#84) | - | 1 | the files of #84 |
| 2 | Simplify #85, then merge it | 1 | 2 | the files of #85 |
| 3 | Second copy of the backups, restore drill | 2 | 3 | `talos/manifests/backup-replica/mirror-cronjob.yaml`, `talos/dr/minio/policy-replica-reader.json`, `replica-setup.sh`; for the drill the database name in `authentik-infra/` |
| 4 | Jellyfin: LDAP next to local logins | 3 | 4 | `talos/manifests/jellyfin/networkpolicy.yaml` (comes with #76) |
| 5 | Jellyfin: local logins off | 4 | 5 | `docs/dr/authentik-logins.md` (after 2) |
| 6 | Jellyseerr: local login off | 5 | 6 | none |
| 7 | Path from pods to Authentik | 2 | 6, or earlier | `talos/manifests/authentik-infra/ingress.yaml` and the cluster DNS setting it picks |
| 8 | Immich: add SSO | 7 | 7 | `talos/values/immich.yaml`, `blueprints/immich.yaml`, two sealed config files, the seal script for OIDC apps |
| 9 | Immich: password login off | 8 | 8 | `talos/values/immich.yaml` (after 8) |
| 10 | Actual Budget: add SSO | 8 | 8 | `talos/manifests/actual-budget/`, `blueprints/actual-budget.yaml`, its sealed Secret |
| 11 | Actual Budget: password login off | 10 | 9 | `talos/manifests/actual-budget/deployment.yaml` (after 10) |
| 12 | Vaultwarden 1.38.0 | - | 1, or any time before 13 | `argocd/values/vaultwarden.yaml` |
| 13 | Vaultwarden: add SSO | 7, 10, 12 | 9 | `talos/values/vaultwarden.yaml`, `blueprints/vaultwarden.yaml`, its sealed Secret |
| 14 | Vaultwarden: offline copy, then SSO only | 11, 13 | 10 | `talos/values/vaultwarden.yaml` (after 13), `docs/BACKLOG.md` |
| 15 | Bring the other plans in line | approval | 1 | `docs/plans/paperless.md`, `monitoring.md`, `actual-budget.md` |

**WP1, deploy (#84).** Before the merge, fix its guide `docs/dr/authentik.md`: add the undo of section 6; if the Secrets
do not appear, click Sync on `talos-sealed-secrets`; remove "deactivate `akadmin`" and "sync both on the same day". Owner:
the steps in #84 (seal, merge, delete a stale `authentik` device, sync `authentik-infra`, then `authentik`, log in,
change the password). *Proof:* pods Ready, database healthy, one backup `completed`, `akadmin` gets in.

**WP2, simplify #85.** Before its first sync, because Authentik keeps applied rules in its database.

| Part of #85 | Change |
|---|---|
| `blueprints/admins.yaml` | delete: device rule, superuser-only login, passkey, group `homelab-admins`, 8-hour session. In its place one short blueprint: the web login's password step accepts passwords only |
| `blueprints/ldap.yaml` | drop the group `friends`, its binding and its check; the rule is then the one in section 4. With no binding left, the search account needs none either |
| `scripts/authentik-admin-devices.yaml.tmpl`, Secret `authentik-admin-devices` | delete, with its mount in `talos/values/authentik.yaml` |
| `scripts/seal-authentik-logins.sh` | no device question, no Tailscale app needed; the LDAP part stays |
| `way-back` in that script | stays; the temporary admin joins `authentik Admins`; no device step, no passkey |
| `docs/dr/authentik-logins.md` | setup steps 4 to 6 and the device rows go; the LDAP search filter loses `memberOf`; "add an account" is: create it in Authentik, allow its libraries in Jellyfin |
| `ldap-outpost.yaml`, `networkpolicy.yaml`, `unused-flows.yaml` | stay (one comment changes) |

After #84 is squash-merged, #85 conflicts in three files: run `git merge -X ours origin/main` on its branch and compare
with `git diff`. Repeat the rehearsal of #85 in a throwaway Authentik for what changed. Owner: run the seal script, merge,
sync `authentik-infra`, `authentik`, `jellyfin`; turn on the flag "Custom permissions". *Proof:* blueprints `Successful`;
an ordinary account logs in on the web page; over LDAP it gets in and `akadmin` with the right password does not; the LDAP
search password is refused on the web page; the temporary admin was tried once and removed.

**WP3, backups.** The backups of `authentik-pg` are on mini02 only; the daily copy to mini03 names three buckets and this
is not one of them. Add it to the job, to the read-only policy and to the replica's buckets. Owner: run
`replica-setup.sh` (it writes to both live MinIOs), then do the restore of `docs/dr/authentik.md` once, now, while nobody
depends on Authentik. *Proof:* the bucket is on mini03; after the restore the same accounts log in.

**WP4, Jellyfin, add LDAP.** If #76 is merged, first add its egress rule to the outpost (TCP 6636; text in #85), or every
login fails. Owner: install the plugin and fill it in from the guide. Existing accounts: same name in Authentik, then
switch the provider; the plugin then finds the same Jellyfin account, so its history should stay: try one first
`[UNVERIFIED on the real server]`. Make the admin account of section 4. *Proof:* one account on web, phone, TV and by
Quick Connect; the admin gets in from an address in *Local networks* and is refused from a tailnet machine that is not.
**The public doorway (#82) stays closed until this passes.**

**WP5, Jellyfin, local logins off.** After at least a week. Owner: back up Jellyfin's config, switch every remaining
account to LDAP or disable it, the old local admin last. From here Jellyfin has no login without Authentik. Write that
into the guide. *Proof:* no enabled account has the default provider; an old local password is refused.

**WP6, Jellyseerr.** Owner: "Enable Local Sign-In" off
([settings](https://github.com/seerr-team/seerr/blob/v3.5.2/docs/using-seerr/settings/users.md)). *Proof:* the login page
offers Jellyfin only; an ordinary account and the Jellyfin admin both get in (Jellyseerr passes the visitor's address on,
so the admin needs an address in *Local networks*).

**WP7, pods to Authentik.** OIDC apps call Authentik under its tailnet name, which pods cannot resolve (seen 2026-10-25).
Do it once, for `ts.net` names only: sending all cluster DNS to the tailnet's resolver would loop through AdGuard, which
runs in this cluster. First choice: Tailscale's own way, a `DNSConfig` name server plus the annotation
`tailscale.com/experimental-forward-cluster-traffic-via-ingress` on Authentik's Ingress
([source](https://github.com/tailscale/tailscale/blob/v1.102.3/k8s-operator/apis/v1alpha1/types_tsdnsconfig.go)).
It is marked experimental and gives that proxy more rights. Fallback: forward `ts.net` to the node's MagicDNS. Both need a
`ts.net` block in CoreDNS, whose config Talos manages: find out how to keep it in git `[UNVERIFIED]`. *Proof:* from a pod
in `homeserver`, Authentik's discovery address answers with a valid certificate; other names still resolve with AdGuard
stopped.

**WP8 and WP9, Immich.** Provider and application as a blueprint, redirect addresses and client secret sealed
([guide](https://integrations.goauthentik.io/media/immich/)). Seal **two** complete config files as two Secrets, with and
without password login. The chart takes one by name (`immich.existingConfiguration`, `configurationKind: Secret`) and sets
`IMMICH_CONFIG_FILE` itself, so WP9 and its way back are a one-line PR. *Proof 8:* browser and phone app log in by SSO and
show the same photos; the other settings are unchanged; password still works. *Proof 9:* password refused; the way back
was tried once.

**WP10 and WP11, Actual Budget** ([guide](https://integrations.goauthentik.io/miscellaneous/actual-budget/)). Also set
`ACTUAL_USER_CREATION_MODE=login`. The **first** SSO login becomes the server's admin, takes over the existing budgets and
asks for the old server password once: do it before WP11, with the account that should have them. `ENFORCE` alone only
hides the password login, so WP11 sets both variables. The drafted meal-card importer (0 replicas) logs in with the
server password and will not work after WP11: remove it there. *Proof 10:* budgets are there after SSO; password still
works. *Proof 11:* a login request with the password is refused; the way back was tried once.

**WP12, Vaultwarden 1.38.0** ([release](https://github.com/dani-garcia/vaultwarden/releases/tag/1.38.0)). It has security
fixes and clients from 2026.12.0 need it, so do not wait for the rest. In 1.37.2 any failed token refresh logs a client
out; 1.38.0 tells a server error apart. Owner: backup first, the database only migrates forward. *Proof:* every client
syncs.

**WP13, Vaultwarden, add SSO** ([guide](https://integrations.goauthentik.io/security/vaultwarden/)). `SSO_ENABLED=true`,
`SSO_AUTH_ONLY_NOT_SESSION=true` (clients then stay logged in when Authentik is down), `SSO_AUTHORITY` with the trailing
slash, and a scope mapping that returns `email_verified: true`. Leave `SSO_TRUSTED_DEVICE_ENCRYPTION` off, or the master
password is skipped on trusted devices. Never save settings in `/admin`: they override the ones in git. *Proof:* SSO, then
the master password, opens the **same** vault on every client.

**WP14, Vaultwarden, SSO only.** Owner, first: an offline copy, outside the cluster, of the vault export, master password,
two-step recovery code, the passwords of `akadmin` and of the own Authentik account, the logins of GitHub, Tailscale and
Argo CD, the sealing key and the cluster configs. Read it back once. Then the PR `SSO_ONLY=true`: every client that logged
in with the password is logged out and logs in again. *Proof:* password login refused, SSO works on every client, the way
back was tried once. Set `docs/BACKLOG.md` to Done.

**WP15, other plans.** Paperless: SSO from the first deploy (needs WP7), regular login off in the PR after it. Monitoring:
drop its WP9 (SSO for Grafana). Actual Budget: point its WP5 here. The doorway PR #82 carries an older paragraph for this
file ("Administrators", passkeys and device list): leave it out when #82 is brought up to date.

## 8. Running it

- **Add an account:** create it in Authentik with user name, e-mail and password. **Switch one off:** deactivate it in
  Authentik *and* disable it in Jellyfin, or logged-in devices and Quick Connect go on. Open sessions in the other apps
  last until they expire: end them in the app if it matters.
- **Upgrade (PR):** read the release notes, take a backup, change chart, server and outpost together. Then repeat: an
  ordinary account gets in over LDAP and web, `akadmin` is refused over LDAP.
- **Backups:** the database has a WAL archive and a daily base backup in MinIO; Secrets and blueprints are in git, sealed.
  Repeat the restore drill after each major upgrade of Authentik or CloudNativePG.
- **Memory:** Authentik asks for about 1.2 GiB on mini01. Check `top nodes` before the first sync; above 75 percent, stop
  and ask.

## 9. Report format

```
WP<n>: done | blocked | needs decision
PR: <url or none>
Guards: <all OK, or the failing line>
Verified: <commands and outputs, no secrets>
Differences from the plan: <with evidence>
Needs from the operator: <steps or decisions>
```
