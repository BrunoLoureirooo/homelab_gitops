# Plan: Authentik (single sign-on) for the homelab

Written 2026-10-25, rewritten 2026-12-28 with the owner's decisions. **Nothing here is merged or applied yet.** Facts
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

### Decided by the owner (2026-12-27 and 28)

1. **SSO only (final list):** Jellyfin, Immich, Actual Budget, Vaultwarden, and Paperless from its first deploy.
   Vaultwarden asks for SSO first and the master password second.
2. **Every other app:** its own admin login, reachable over the tailnet only. This includes Jellyseerr, and Authentik's
   own admin account, for which one long password is enough.
3. **Nothing else.** All accounts are of the same kind and follow the same rule; every account sees all Jellyfin
   libraries. The network decides what can be reached: only Jellyfin is planned to be public (#82).
4. Prometheus, cp-reserva-bot and Grafana's viewing without a login stay as they are, tailnet only.
5. The meal-card importer for Actual Budget is dropped.
6. All PRs are prepared as drafts first. Merging, and the admin override it needs, is decided later.

Still standing: people log in on Jellyfin's **normal login screen** (LDAP behind it), there is no public Authentik
page, admin accounts log in only through the tailnet, and every change is a PR plus an Argo CD sync, never a live
`kubectl` change. The reason for all of it is simplicity.

### Proposed (the owner may correct)

- Home Assistant is in group 2: it has no SSO of its own, only third-party add-ons.
- A new account may open every SSO app without a further step. The alternative is a list of people per app, which
  rule 3 avoids.
- Jellyfin's admin is an ordinary Authentik account that has the admin right in Jellyfin and remote connections off.
- Authentik's admin account is the built-in `akadmin`. It is not used to open apps.
- Authentik runs on mini01.

### Left out on purpose

A passkey or other second factor, a list of allowed devices, a separate Tailscale tag that closes all admin pages at
once, and three extras of #85: closing Authentik's unused login flows, the rule against new API tokens, and removing
the first admin password after setup. Nothing breaks without them and each can be added later. Section 5 says what is
given up.

## 1. Rules for the executor

1. Change files and open **draft** PRs, nothing else. The operator seals, merges and syncs. Cluster access is read-only;
   never print or decode a secret value.
2. No host details in committed files (addresses, `.ts.net` names, logins, e-mail addresses): they go into sealed
   Secrets or are typed in a web UI.
3. One concern per PR, from the base named in section 7. Run `bash .github/scripts/run-all-guards.sh` before every
   commit; never edit a guard to make it pass. After changing `talos/apps-src/` run `talos/render-apps.sh --force`.
4. **A local login is switched off in a later PR than the one that adds SSO**, and only after SSO worked on every kind
   of client in use (browser, phone, TV).
5. The operator syncs and tests one app at a time. Stop and report when something differs from the plan or a guard
   fails twice.

## 2. Apps

| App | Login after this plan | How the local login goes off | Where that is set | Way back |
|---|---|---|---|---|
| Jellyfin 12.4 | Authentik over LDAP | per account: Authentication Provider = LDAP | its web UI | no PR: repair or restore Authentik |
| Immich 3.0.0 | OIDC | `passwordLogin.enabled: false` | git (sealed config file) | PR: use the config file that still has password login |
| Actual Budget 26.10.0 | OIDC | `ACTUAL_ALLOWED_LOGIN_METHODS=openid` | git | PR: remove it |
| Vaultwarden 1.38.0 | OIDC, then the master password | `SSO_ONLY=true` | git | PR: `SSO_ONLY=false`, keep `SSO_ENABLED=true` |
| Paperless | OIDC | `PAPERLESS_DISABLE_REGULAR_LOGIN=true` | git | PR: remove it |
| Authentik, Argo CD, Grafana, AdGuard, Syncthing, Jellyseerr, Sonarr, Radarr, Prowlarr, Bazarr, qBittorrent, Home Assistant | own admin login, tailnet only (qBittorrent: inside the cluster only) | stays | unchanged | not needed |
| Prometheus, cp-reserva-bot | none today, tailnet only | - | unchanged | - |

Grafana also lets anyone on the tailnet look without a login. That stays: the wall screen shows its dashboard this way
(`ansible/roles/kiosk/README.md`). Jellyseerr also lets in Jellyfin accounts, today as after this plan.

## 3. Approaches

| | For | Against |
|---|---|---|
| Login proxy (outpost) in front of every app | one rule for all, also for apps without SSO | phone and TV apps break; most apps would ask twice; all apps stop with Authentik, the tools for repairing it too |
| SSO added, local logins kept | always a way in | two passwords per app, and the weaker one counts; an account switched off in Authentik still gets in |
| **SSO only for the apps people use, own login for the rest (picked)** | one account per person; Authentik down does not touch the tools for repairing it | no new login to the SSO apps while Authentik is down; needs a tested way back per app |

## 4. How it works

```text
 anyone, later also from the internet -> Jellyfin -> LDAP outpost -> Authentik
 browser or phone on the tailnet      -> Immich, Actual, Vaultwarden, Paperless -> Authentik's login page (OIDC)
                                            Authentik: server, worker, database -> MinIO backups
```

**Authentik 2026.11.1** ([release](https://github.com/goauthentik/authentik/releases/tag/version%2F2026.11.1)), no
Redis; its manifests are in #84. The LDAP outpost must have the server's version: upgrade both in one PR.

**One login for all accounts.** Authentik's shipped login flow (name, password) stays as it is and serves every OIDC
app. An application without a binding admits every account (Authentik's default), so there is none to maintain. Two
details matter:

- Immich and Vaultwarden link an existing account by its **e-mail address**, Jellyfin and Actual Budget go by the
  **user name**. Set both in Authentik before the first login. People cannot change either themselves (Authentik's
  default; leave "Allow users to change email" and "... username" off, or one account could take over another).
- The shipped web login also accepts app passwords, so the one that Jellyfin searches the directory with would open
  it. A deny stage of our own, between name and password (order 15, as in #85), refuses that one account. Changing the
  shipped password stage instead would not last: an upgrade that changes Authentik's own blueprint sets it back.

**LDAP for Jellyfin.** One rule in the bind flow: refuse Authentik's superusers, and refuse an account for 15 minutes
after 5 wrong passwords. Everybody else gets in with the right password. The superuser refusal is needed: without it
Authentik's admin password could be tried on a public Jellyfin. The block is per account because all LDAP logins come
from Jellyfin's address. Bind mode stays "direct", so a changed password or a deactivated account counts at once. The
plugin's admin filter stays **empty**: it then never changes who is an admin in Jellyfin (plugin v24).

**Jellyfin's admin account.** Admin right set by hand in Jellyfin, remote connections off, long random password, a
name that is hard to guess (whoever knows it can keep new logins of it blocked). "Remote connections off" works only
if Jellyfin's *Known proxies* and *Local networks* are right. *Local networks* must list single addresses, not the
whole tailnet: the public doorway is itself on the tailnet and would count as local (runbook of #82). This is the only
address list that remains.

**Lockouts.** Jellyfin has its own: after a set number of wrong passwords it *disables* the account until an admin
turns it on again. On a public login page any stranger could do that to any account, so it is off (`-1`). The LDAP
block above does the job: it touches only new logins and ends by itself.

**Libraries.** The LDAP plugin's "Library Access" is set to all libraries. It counts when an account is created;
accounts that exist already get "all libraries" once by hand (WP4).

**Vaultwarden.** Every Authentik account that logs in gets a vault of its own, empty and separate; what limits this is
that Vaultwarden and Authentik are reachable over the tailnet only.

## 5. Security: what this gives up and what stays

Compared with #85 as it is written today, the plan **loses**:

- **Authentik's admin page:** one password is enough, from any machine on the tailnet. Before: a listed device and a
  passkey as well. Whoever gets in can reset any account's password and so open every SSO app.
- **One password for public and private apps:** the password typed into Jellyfin also opens Immich, Actual Budget and
  Paperless, and the first step of Vaultwarden. A stolen one needs the tailnet to be of use there. A hacked Jellyfin
  sees the passwords that are typed into it.
- **A hacked Jellyfin also holds the LDAP search account.** It can read the names, e-mail addresses and groups of all
  accounts, Authentik's admin included. This is so in #85 too; now everybody with an account is in that list.
- **Ordinary accounts can log in on Authentik's own page** (before: refused). They can make API tokens and app passwords
  there, and so can a thief with a stolen password or the outpost's token. These outlive a new password: after a leak,
  delete them (Directory, Tokens and App passwords).
- **Sessions** end when the browser closes, not after 8 hours, and a copied session cookie works from another address.
- **From inside the cluster:** until the network policies of #76 are on, any pod can try passwords on Authentik.
- **Every account can use Jellyfin** and sees all libraries, not only the members of one group.

It **keeps**: nothing of Authentik is public; its admin is refused over LDAP; the block after 5 wrong passwords on
LDAP; the certificate check between Jellyfin and the outpost; network policies; the second password on Vaultwarden.

What still accepts something other than SSO: API keys of each app; Vaultwarden's `/admin` page (its own token);
Paperless' `/admin` page and its API login
([configuration](https://github.com/paperless-ngx/paperless-ngx/blob/v3.6.3/docs/configuration.md)), so give local
Paperless accounts a long random password.

## 6. When something fails

| What fails | Effect | Way back |
|---|---|---|
| Authentik or its database is down | no new login to SSO apps; Jellyfin sessions and Vaultwarden clients that are logged in go on | Argo CD has its own login: sync, or restore (`docs/dr/authentik.md`). Meanwhile the PR of section 2 per app |
| Authentik's admin password is lost | no account can be changed, logins go on | PR with a sealed temporary admin, removed by a second PR (WP3) |
| LDAP plugin missing or broken after a Jellyfin upgrade | **nobody** gets in to Jellyfin, its admin included | PR back to the old image. Check for a matching plugin before every Jellyfin upgrade |
| A Jellyfin account goes back to the default provider | an account that LDAP created has no password: an **empty** one logs in. An older one has its old password again | set a password first |
| Immich's config file is incomplete | missing settings fall back to defaults; the settings page is read-only | copy the current settings into the file first (Administration, Settings) |
| Pods cannot reach Authentik's name | OIDC logins fail, LDAP goes on | sync `cluster-baseline` (WP2); the PR of section 2 |
| Vaultwarden, Authentik or the cluster is lost for good | the passwords for the repair are in the vault | the offline copy of WP5 |
| #84 has to be undone | - | in Argo CD delete the apps `authentik`, then `authentik-infra`, with their resources, then merge the revert. Reverting first removes only the two app entries and leaves the pods running |

## 7. Work packages

Order: Authentik, names for pods, logins, Jellyfin, Immich, Actual Budget, Vaultwarden. WPs of the same wave share no
files. WPs 7, 9 and 12 each add a line to the three shared lists (`talos/sealed-secrets/kustomization.yaml`,
`talos/manifests/authentik-infra/kustomization.yaml`, `talos/values/authentik.yaml`), so they never share a wave.

| WP | What | Needs | Wave | Files only it edits |
|---|---|---|---|---|
| 1 | Deploy Authentik | - | 1 | the files of #84 |
| 2 | Names for pods, proved with Prometheus | - | 1 | `talos/manifests/tailscale-proxyclasses/`, `talos/manifests/cluster-baseline/coredns.yaml`, `talos/manifests/monitoring/prometheus.yaml`, `check-no-host-details.sh` |
| 3 | Simplify #85, then merge it | 1, the result of 2 | 2 | the files of #85, `authentik-infra/ingress.yaml` |
| 4 | Jellyfin: LDAP next to local logins | 3 | 3 | `talos/manifests/jellyfin/networkpolicy.yaml` (comes with #76) |
| 5 | Offline copy for a repair | 4 | 4 | none |
| 6 | Jellyfin: local logins off | 5 | 5 | `docs/dr/authentik-logins.md` (after 3) |
| 7 | Immich: add SSO | 2, 3 | 6 | `talos/values/immich.yaml`, `blueprints/immich.yaml`, two sealed config files, the seal script for OIDC apps |
| 8 | Immich: password login off | 7 | 7 | `talos/values/immich.yaml` (after 7) |
| 9 | Actual Budget: add SSO, remove the importer | 7 | 7 | `talos/manifests/actual-budget/`, `blueprints/actual-budget.yaml`, its sealed Secret, `docs/plans/actual-budget.md`, `talos/scripts/seal-actual-mealcards.sh`, `talos/test/empty-cluster-expectations.txt` (after 1), `docs/BACKLOG.md` |
| 10 | Actual Budget: password login off | 9 | 8 | `talos/manifests/actual-budget/deployment.yaml` (after 9) |
| 11 | Vaultwarden 1.38.0 | - | 1, or any before 8 | `argocd/values/vaultwarden.yaml` |
| 12 | Vaultwarden: add SSO | 9, 11 | 8 | `talos/values/vaultwarden.yaml`, `blueprints/vaultwarden.yaml`, its sealed Secret |
| 13 | Vaultwarden: SSO only | 10, 12, chore A | 9 | `talos/values/vaultwarden.yaml` (after 12), `docs/BACKLOG.md` (after 9) |

### Pull requests

All are drafts. A PR whose base is another PR's branch shows only its own changes; when the base is squash-merged, merge
`main` into it as in WP3. Sealed files are missing from a draft until the owner runs the seal script on its branch.

| WP | PR | Base | Needs live proof first |
|---|---|---|---|
| 1 | #84 `authentik/deploy` | `main` | no |
| 2 | new, `authentik/pod-names` | `main` | no, merging it is the test |
| 3 | #85 `authentik/config` | `authentik/deploy` | **yes:** WP1 runs and `akadmin` gets in; WP2's proof, for the Ingress annotation |
| 4 | new, `authentik/jellyfin-ldap` (one egress rule) | `security/jellyfin-network-policy` (#76) | no; merge it before network policies are switched on or LDAP is used |
| 5 | none, owner steps | - | - |
| 6 | new, `authentik/jellyfin-sso-only` (guide text; the rest is in Jellyfin) | `authentik/config` | **yes:** WP4 for a week, WP5 read back, Jellyseerr's admin has its own login |
| 7 | new, `authentik/immich-sso` | `authentik/config` | **yes:** WP2 and WP3, a pod reaches Authentik |
| 8 | new, `authentik/immich-sso-only` | `authentik/immich-sso` | **yes:** proof 7 on browser and phone |
| 9 | new, `authentik/actual-sso` | `authentik/immich-sso` | **yes:** WP2 and WP3, a pod reaches Authentik |
| 10 | new, `authentik/actual-sso-only` | `authentik/actual-sso` | **yes:** proof 9, the first SSO login took over the budgets |
| 11 | new, `authentik/vaultwarden-1.38` | `main` | no, but a fresh backup |
| 12 | new, `authentik/vaultwarden-sso` | `authentik/actual-sso` | **yes:** WP2, WP3 and proof 11 |
| 13 | new, `authentik/vaultwarden-sso-only` | `authentik/vaultwarden-sso` | **yes:** proof 12 on every client, chore A, the offline copy |
| A | new, `authentik/backup-copy` | `main` | **yes:** the bucket `authentik-pg` exists (WP1), or the daily copy fails |
| B | new, `authentik/other-plans` | `main` | no |

**WP1, deploy (#84).** Before the merge, fix its guide `docs/dr/authentik.md`: add the undo of section 6; if the
Secrets do not appear, click Sync on `talos-sealed-secrets`; remove "deactivate `akadmin`" and "sync both on the same
day"; drop `homelab-admins` from restore step 4. Owner: the steps in #84 (seal, merge, delete a stale `authentik`
device, sync `authentik-infra`, then `authentik`, log in, change the password). **Do not run
`seal-authentik-logins.sh` before WP3**: it would seal the device list this plan drops. *Proof:* pods Ready, database
healthy, one backup `completed`, `akadmin` gets in.

**WP2, names for pods.** OIDC apps call Authentik under its tailnet name, which pods cannot resolve. This is
Tailscale's own way ([operator
1.102.3](https://github.com/tailscale/tailscale/blob/v1.102.3/k8s-operator/apis/v1alpha1/types_tsdnsconfig.go)),
marked experimental:

1. A `DNSConfig` in the app `tailscale-proxyclasses`: image `tailscale/k8s-nameserver:v1.102.3` pinned by digest, and a
   fixed `service.clusterIP`. It knows only the tailnet names of this cluster's own Ingresses, so nothing loops through
   AdGuard.
2. The ConfigMap `coredns` in the app `cluster-baseline`: today's text plus a `ts.net` block that forwards to that
   address, with the sync options `Prune=false,Delete=false`. Talos has no setting for this text. It leaves the
   ConfigMap alone in daily use, but `upgrade-k8s` may reset it: sync `cluster-baseline` after every Kubernetes
   upgrade.
3. The annotation `tailscale.com/experimental-forward-cluster-traffic-via-ingress: "true"` on the Ingress to be reached:
   first Prometheus, as the test; Authentik's in WP3. Its proxy pod then runs with more rights.

The host-details guard refuses the fixed address, which is an internal Service address: allow exactly this one, as a
reviewed exception. Owner: merge, sync the two apps and `monitoring`. *Proof:* from the Actual Budget pod, Prometheus
answers under its tailnet name with a valid certificate; cluster and internet names still resolve; Prometheus still
opens in a browser. Then a one-line PR takes its annotation off again.

**If the proof fails,** try once to forward `ts.net` to the node's own MagicDNS instead. If that fails too, WP1 and
WP3 to WP6 go on (LDAP needs no tailnet name), Immich, Actual Budget and Vaultwarden keep their own logins, Paperless
waits, and the owner decides.

**WP3, simplify #85.** Before its first sync, because Authentik keeps applied rules in its database.

| Part of #85 | Change |
|---|---|
| `blueprints/admins.yaml` | keep only the deny stage at order 15, now refusing the account `jellyfin-ldap` instead of everybody but admins. The device rule, the passkey, `homelab-admins` and the 8-hour session go |
| `blueprints/ldap.yaml` | drop the group `friends`, both bindings and the check for it, and the rule `no-new-tokens`. What is left is the rule in section 4 |
| `blueprints/unused-flows.yaml` | delete |
| `scripts/authentik-admin-devices.yaml.tmpl`, Secret `authentik-admin-devices` | delete, with its mount in `talos/values/authentik.yaml` |
| `scripts/seal-authentik-logins.sh` | no device question, no Tailscale app needed; the LDAP part stays |
| `way-back` in that script | stays; the temporary admin joins `authentik Admins`; no device step, no passkey |
| `docs/dr/authentik-logins.md` | setup steps 4 to 8 and the device rows go; the search filter loses `memberOf`; Library Access is "all"; never delete `akadmin` stays |
| `ldap-outpost.yaml`, `networkpolicy.yaml` | stay (one comment changes) |

After #84 is squash-merged, #85 conflicts in three files: run `git merge -X ours origin/main` on its branch and
compare with `git diff`. Repeat the rehearsal of #85 in a throwaway Authentik for what changed. Owner: run the seal
script, merge, sync `authentik-infra`, `authentik`, `jellyfin`. *Proof:* blueprints `Successful`; an ordinary account
logs in on the web page; over LDAP it gets in and `akadmin` with the right password does not; `jellyfin-ldap` with its
right password is refused on the web page; a pod reaches Authentik under its tailnet name; the temporary admin was
tried once and removed.

**WP4, Jellyfin, add LDAP.** If #76 is merged, first add its egress rule to the outpost (TCP 6636; text in #85), or
every login fails. Owner: install the plugin and fill it in from the guide. Existing accounts: same name in Authentik,
then switch the provider; the plugin then finds the same Jellyfin account, so its history should stay: try one first
`[UNVERIFIED on the real server]`. For every account: all libraries, "failed logins before lockout" `-1`. Make the
admin account of section 4. *Proof:* one account on web, phone, TV and by Quick Connect; a new account sees all
libraries; after 12 wrong passwords an account is not disabled and gets in 15 minutes later; the admin gets in from an
address in *Local networks* and is refused from a tailnet machine that is not. **The public doorway (#82) stays closed
until this passes.**

**WP5, offline copy.** Owner, before any app depends on Authentik alone. Outside the cluster and readable without it:
the vault export, master password and Vaultwarden's two-step recovery code; the passwords of `akadmin`, of the own
Authentik account and of Argo CD; the logins **and recovery codes** of GitHub and Tailscale; the sealing key, the age
key and the cluster configs. *Proof:* everything was read back once from the copy.

**WP6, Jellyfin, local logins off.** After at least a week. **First Jellyseerr's admin gets a login of its own:**
today it may only have the Jellyfin one. Owner: log in to Jellyseerr as its first account (the one that set it up;
nobody else may set its password), open the profile, Settings, Password, and set a long one. Log out and in again with
the Jellyseerr login, using the account's e-mail address, or its Jellyfin user name if no address was set. "Enable
Local Sign-In" must be on (the default).

Then back up Jellyfin's config and switch every remaining account to LDAP or disable it, the old local admin last.
Jellyseerr scans the library under that old admin's Jellyfin account: run a scan afterwards. If it fails, enable the
old admin again and switch it to LDAP instead. From here Jellyfin has no login without Authentik; write that into the
guide. *Proof:* no enabled Jellyfin account has the default provider; an old local password is refused; Jellyseerr's
admin gets in with its own password and can change settings; the scan works.

**WP7 and WP8, Immich.** Provider and application as a blueprint, redirect addresses and client secret sealed
([guide](https://integrations.goauthentik.io/media/immich/)). Seal **two** complete config files as two Secrets, with
and without password login. The chart takes one by name (`immich.existingConfiguration`, `configurationKind: Secret`)
and sets `IMMICH_CONFIG_FILE` itself, so WP8 and its way back are a one-line PR. *Proof 7:* browser and phone app log
in by SSO and show the same photos; the other settings are unchanged; password still works. *Proof 8:* password
refused; the way back was tried once.

**WP9 and WP10, Actual Budget** ([guide](https://integrations.goauthentik.io/miscellaneous/actual-budget/)). Also set
`ACTUAL_USER_CREATION_MODE=login`. The **first** SSO login becomes the server's admin, takes over the existing budgets
and asks for the old server password once: do it before WP10, with the account that should have them. WP10 sets
`ACTUAL_ALLOWED_LOGIN_METHODS=openid` only: it refuses the password, although the login page still shows it. Not
`ACTUAL_OPENID_ENFORCE`: with it the first SSO login does not need the server password, so anybody could take over the
budgets. The meal-card importer (kept at 0 replicas) goes in WP9: its manifest, seal script and documentation; sync
with Prune ticked, for its objects only. *Proof 9:* budgets are there after SSO; password still works. *Proof 10:* a
login request with the password is refused; the way back was tried once.

**WP11, Vaultwarden 1.38.0** ([release](https://github.com/dani-garcia/vaultwarden/releases/tag/1.38.0)). It has
security fixes and clients from 2026.12.0 need it, so do not wait for the rest. In 1.37.2 any failed token refresh
logs a client out; 1.38.0 tells a server error apart. Owner: backup first, the database only migrates forward.
*Proof:* every client syncs.

**WP12, Vaultwarden, add SSO** ([guide](https://integrations.goauthentik.io/security/vaultwarden/)).
`SSO_ENABLED=true`, `SSO_AUTH_ONLY_NOT_SESSION=true` (clients then stay logged in when Authentik is down),
`SSO_AUTHORITY` with the trailing slash, and a scope mapping that returns `email_verified: true`. Leave
`SSO_TRUSTED_DEVICE_ENCRYPTION` off, or the master password is skipped on trusted devices. Never save settings in
`/admin`: they override the ones in git. *Proof:* SSO, then the master password, opens the **same** vault on every
client.

**WP13, Vaultwarden, SSO only.** Owner, first: bring the offline copy of WP5 up to date. Then the PR `SSO_ONLY=true`:
every client that logged in with the password is logged out and logs in again. *Proof:* password login refused, SSO
works on every client, the way back was tried once. Set `docs/BACKLOG.md` to Done.

### Separate chores

- **A. Second copy of the backups, restore drill** (needs WP3; finish before WP13; not in the wave of 3, 7, 9 or 12,
  which share files with the drill). The backups of `authentik-pg` are on mini02 only. Add the bucket to
  `mirror-cronjob.yaml`, `policy-replica-reader.json`, `policy-replica-writer.json` and the bucket list in
  `replica-setup.sh`. Owner: run `replica-setup.sh --rotate` (without it the script stops, as the Secret exists). It
  changes both live MinIOs and replaces both passwords, so **the daily copy fails until the new
  `talos/sealed-secrets/backup-replica-mirror.yaml` is merged: do it the same day**. Then do the restore of
  `docs/dr/authentik.md` once. *Proof:* the bucket is on mini03; after the restore the same accounts log in.
- **B. Other documents** (any time). `paperless.md`: SSO from the first deploy (needs WP2 and WP3), regular login off
  in the PR after it. `monitoring.md`: drop its WP9 (SSO for Grafana). (`actual-budget.md` is part of WP9.) In #82, on
  its own branch: leave out its old paragraph for this file ("Administrators"), and in the Jellyfin table of
  `docs/dr/edge-doorway.md` change "Failed logins before lockout" from 10 to `-1` and "only the libraries they need"
  to all.

## 8. Running it

- **Add an account:** create it in Authentik with user name, e-mail and password. That is all. **Switch one off:**
  deactivate it in Authentik *and* disable it in Jellyfin, or logged-in devices and Quick Connect go on. Open sessions
  in the other apps last until they expire: end them in the app if it matters.
- **Upgrade (PR):** read the release notes, take a backup, change chart, server and outpost together. Then repeat: an
  ordinary account gets in over LDAP and web, `akadmin` is refused over LDAP, `jellyfin-ldap` is refused on the web
  page.
- **Backups:** the database has a WAL archive and a daily base backup in MinIO; Secrets and blueprints are in git,
  sealed. Repeat the restore drill after each major upgrade of Authentik or CloudNativePG.
- **Memory:** Authentik asks for about 1.2 GiB on mini01. Check `top nodes` before the first sync; above 75 percent,
  stop and ask.

## 9. Report format

```
WP<n>: done | blocked | needs decision
PR: <url or none>
Guards: <all OK, or the failing line>
Verified: <commands and outputs, no secrets>
Differences from the plan: <with evidence>
Needs from the operator: <steps or decisions>
```
