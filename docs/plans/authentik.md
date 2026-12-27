# Plan: Authentik (single sign-on) for the homelab

Written 2026-10-25, revised 2026-12-27 after the owner's decisions. Facts marked with a link were read in the
official sources; `[UNVERIFIED]` means confirm before relying on it. The manifests themselves live in
`argocd/` and `talos/`, not here.

## 0. Purpose, scope, decisions

**Purpose.** One identity provider for the homelab. Friends get one account for Jellyfin; the operator signs in
to several apps with one admin account, only from the tailnet.

**Decided by the owner (final):**

- Friends log in on the **normal Jellyfin login screen**. Jellyfin checks the password against Authentik with
  Jellyfin's official [LDAP plugin](https://github.com/jellyfin/jellyfin-plugin-ldapauth), through an Authentik
  **LDAP outpost inside the cluster**. Quick Connect stays on.
- No SSO plugin for Jellyfin, no public Authentik page, no login page in front of Jellyfin.
- **Administrator accounts of all apps log in only through the tailnet.** One admin group, so that all can be
  locked at once.
- Every change goes through a PR and a manual Argo sync.

**Not confirmed by the owner (defaults, section 5):** the admin devices are his laptop and phone, admins use
passkeys only with two enrolled, `akadmin` is deactivated after setup, and the local admins of Jellyfin and Argo CD
stay as emergency access.

**Not in scope:** e-mail/SMTP, password reset by mail, social login, Kubernetes, Talos, SSH and OPNsense logins
(they are the way back in), and Vaultwarden (it holds what is needed to repair Authentik).

**Done when:** the pods and the database are healthy with a tested restore; an admin signs in from an admin device
and is refused from anywhere else; a friend signs in to Jellyfin on web, phone and TV; an admin name is refused
there; both lock switches were practised once.

## 1. Rules for the executor

1. Change files and open **draft** PRs. **Nothing else.** The operator merges and syncs in the Argo web UI. Never
   change the live cluster. Commands that change state are written down for the operator.
2. Cluster access is read-only (`get`, `describe`, `logs`, `top`), always with `--context admin@<cluster>`. Never
   print or decode a secret value.
3. No host details in committed files: no addresses, tailnet or `.ts.net` names, logins or e-mail addresses.
   Settings that need them go into **sealed Secret keys** or are typed by the operator in a web UI.
4. One concern per PR, branched from `origin/main`. Run `bash .github/scripts/run-all-guards.sh` before every
   commit; never edit a guard to make it pass. After changing `talos/apps-src/` run `talos/render-apps.sh --force`
   and add the app to `talos/test/empty-cluster-expectations.txt`.
5. Every volume uses `topolvm-fast`, every container has explicit `resources`, images are pinned by tag and digest.
6. Stop and report when output differs from the plan, a guard fails twice, or a needed decision is missing.
7. Change logins for **one app at a time**, and test in a private window while an admin session stays open.

## 2. Facts

### 2.1 Version

Target **2026.11.1**: chart `authentik` from `https://charts.goauthentik.io`, chart version equals app version
([Chart.yaml](https://github.com/goauthentik/helm/blob/main/charts/authentik/Chart.yaml),
[release](https://github.com/goauthentik/authentik/releases/tag/version%2F2026.11.1)). This is a first install, so
nothing has to be migrated. What still matters from the [2026.11 release notes](https://github.com/goauthentik/authentik/blob/version%2F2026.11.1/website/docs/releases/2026/v2026.11/index.mdx):

- **Base URL is now required.** Set `AUTHENTIK_WEB__BASE_URL` before the first start (sealed key, it holds the
  tailnet name); without it an automated install fails
  ([configuration](https://github.com/goauthentik/authentik/blob/version%2F2026.11.1/website/docs/install-config/configuration/configuration.mdx)). Use the internal Ingress name:
  passkeys are bound to the name they were enrolled on.
- **Property mappings must return a dictionary** (or `None`), or the login fails.
- **Outposts must run the same version as the server**: upgrade the LDAP outpost in the same PR.
- **The read-only role can now open the Admin interface**: give it to nobody.
- Passwords are stored as authenticator devices: scripts must not call `user.set_password()`.
- Multi-tenancy is removed, RAC endpoints and the applications list API changed: none of them is used here.

**Redis is still not needed.** It was removed in [2025.10](https://docs.goauthentik.io/releases/2025.10/), and the
2026.11 notes and configuration page name no Redis setting. PostgreSQL holds everything, so give it
`max_connections` 200 and watch it.

### 2.2 Configuration and ports

| Item | Value |
|---|---|
| Images | `ghcr.io/goauthentik/server` (server and worker), `ghcr.io/goauthentik/ldap` (outpost) |
| Server | port 9000 HTTP, 9443 HTTPS, 9300 metrics; health `/-/health/live/`, `/-/health/ready/` |
| LDAP outpost | container ports 3389 (LDAP) and 6636 (LDAPS), served as 389 and 636 |
| Sealed `authentik-secrets` | `AUTHENTIK_SECRET_KEY` (never rotate casually), `AUTHENTIK_BOOTSTRAP_PASSWORD`, `AUTHENTIK_BOOTSTRAP_EMAIL`, `AUTHENTIK_WEB__BASE_URL` |
| Database password | from the Secret `authentik-pg-app` that CloudNativePG generates |
| `AUTHENTIK_POSTGRESQL__SSLMODE` | `require` `[UNVERIFIED that it connects to CloudNativePG]` |
| `AUTHENTIK_OUTPOSTS__DISABLE_EMBEDDED_OUTPOST` | `true`, the embedded proxy outpost is not used `[UNVERIFIED name]` |
| `AUTHENTIK_BOOTSTRAP_TOKEN` | not set |

`AUTHENTIK_BOOTSTRAP_*` is read on the first start
([automated install](https://docs.goauthentik.io/install-config/automated-install/)).

### 2.3 LDAP

- **Bind mode "direct"**, not "cached": a cached bind is kept in the outpost's memory, so it survives a password
  change and a revoked session ([LDAP provider](https://github.com/goauthentik/authentik/blob/version%2F2026.11.1/website/docs/add-secure-apps/providers/ldap/index.mdx)). Search mode
  may stay cached.
- The provider uses its **own bind flow** (identification, password, login), not `default-authentication-flow`, so
  the admin rules of section 3 do not touch it. LDAP cannot do passkeys.
- A user must have access to the LDAP application before binding: bind it to the group `friends` and the service
  account only. The service account binds with an app password (the password stage needs the backend "User
  database + app passwords") and needs "Search full LDAP directory" on this provider
  ([setup](https://github.com/goauthentik/authentik/blob/version%2F2026.11.1/website/docs/add-secure-apps/providers/ldap/create-ldap-provider.mdx)).
- Jellyfin side ([integration guide](https://github.com/goauthentik/authentik/blob/version%2F2026.11.1/website/integrations/media/jellyfin/index.mdx)): LDAPS on 636 to the outpost
  Service (self-signed certificate: give the plugin the CA, or skip verification inside the cluster), search filter
  `memberOf` the friends group, **LDAP Admin Filter empty**, so LDAP can never make an admin. The plugin is
  official, not archived, and [v24](https://github.com/jellyfin/jellyfin-plugin-ldapauth/releases/tag/v24) targets
  Jellyfin 12.0; test it on the running version.
- Friends change no passwords themselves; the operator sets them in Authentik. Disabling a friend stops new
  logins only: also disable the Jellyfin user to end open sessions and Quick Connect devices. While Authentik is
  down, new friend logins fail.

## 3. Admin accounts: tailnet only

Built as blueprints (section 6, WP4). Where this section and another differ, this one counts.

- **One group**, `homelab-admins` (superuser). Each person has an everyday account (in `friends`) and a separate
  admin account.
- **One policy** in the login flow refuses members of the group **before the password step**, unless the request
  came through the internal Tailscale Ingress (identity header of a personal device) from a listed admin device.
  An error in the policy must deny. The same group and policy are bound to every application that grants admin
  rights.
- Admins use a **passkey**, with no fallback; sessions are short and bound to the client address.
- **No API tokens or app passwords for admins**: no login rule sees them.
- `akadmin` is **deactivated** once the admin account works; only a command from the cluster re-enables it.
- The blueprint names devices and logins, so it is a **sealed** Secret.
- Jellyfin's admin stays a **local** account with remote access off, never in LDAP. Argo CD keeps its local `admin`
  and gets no SSO.

**Two switches to lock all admins:**

1. **Network** (works without Authentik, covers apps without SSO): admin-only Ingresses get their own Tailscale
   tag, allowed for the admin devices by **one** line of the tailnet policy. Commenting it out closes them all.
2. **Authentik**: deactivate the members of `homelab-admins` (with `save()`, which also ends their sessions; a bulk
   `update()` does not). App sessions already open last until they expire: use switch 1 as well.

**Way back in:** the app's local admin over the tailnet, or `kubectl` from the home network if the tailnet is down;
in Authentik, the recovery commands in section 7.

## 4. Architecture and resources

```
 admin device -> Tailscale Ingress "authentik" -> authentik-server :80 --+
 friend -> Jellyfin -> LDAP outpost :636 -> authentik-server             +-> authentik-pg (CNPG) -> MinIO backups
                                            authentik-worker ------------+
```

Namespace `authentik` (Pod Security `restricted`; if a sync is refused, stop and ask), node mini01, apps with
manual sync. The only volume is the database (5Gi); Velero does not need the namespace.

| Container | CPU request / limit | Memory request / limit |
|---|---|---|
| server | 200m / 1 | 512Mi / 1Gi |
| worker | 100m / 1 | 384Mi / 1Gi |
| authentik-pg | 100m / 1 | 256Mi / 768Mi |
| LDAP outpost | 25m / 250m | 64Mi / 256Mi |
| **Total** | **425m / 3250m** | **1216Mi / 3072Mi** |

All values are estimates `[UNVERIFIED, measure]`. Check `top nodes` before the sync; above 75 percent memory on
mini01, stop and ask.

## 5. Open owner decisions

| Decision | Default used until the owner says otherwise |
|---|---|
| Admin devices | the owner's laptop and phone (not confirmed) |
| Admin second factor | passkeys only, two enrolled (not confirmed) |
| `akadmin` | deactivated after setup (not confirmed) |
| Local admins of Jellyfin and Argo CD | stay as emergency access (not confirmed) |
| Own Tailscale tag for admin-only pages (switch 1) | yes; each such device is re-created once |
| Live lock command in an emergency (switch 2) | allowed, despite the PR-only rule |
| Which apps get OIDC | Grafana, then Immich, then Paperless and Actual Budget; no Argo CD |
| How pods reach Authentik for OIDC | decide after the WP7 test; leaning to node DNS |
| Node | mini01 |

## 6. Work packages

| WP | What | Needs | Wave | Check |
|---|---|---|---|---|
| 1 | Deploy: namespace, sealed secrets, database with backups, chart 2026.11.1, tailnet Ingress | MinIO bucket and sealing by the operator | 1 | pods Ready, `authentik-pg` healthy, one backup `completed` |
| 2 | Lock what needs no Authentik: Jellyfin admin local with remote access off; admin Tailscale tag (switch 1) | none | 1 | admin refused from outside, works on an admin device; another device cannot open an admin page |
| 3 | First login, admin account with two passkeys, recovery practised | 1 | 2 | sign-in works; recovery link tested |
| 4 | Configuration as blueprints: groups, admin rules, LDAP flow, provider, application, outpost; then deactivate `akadmin` | 3 | 3 | blueprint status successful; admin refused from a non-admin device; friend and admin still as expected |
| 5 | Restore drill | 1 | 2 | row counts match |
| 6 | LDAP outpost, Jellyfin network rule and plugin, one test friend | 2, 4 | 4 | friend signs in on web, phone, TV and by Quick Connect; admin name refused |
| 7 | Test how pods reach Authentik (read-only) | 1 | 2 | evidence per option |
| 8 | OIDC: Grafana | 4 | 4 | SSO and local login both work; admin refused from a non-admin device |
| 9 | OIDC: Immich, then Paperless and Actual Budget | 7, 8 | 5 | same, per app |
| 10 | Lock drill and docs, BACKLOG row | 6, 9 | 6 | both switches and the way back timed and written down |

### WP1: deploy

- Secrets: the operator creates the MinIO bucket `authentik-pg` and a user limited to it (policy template
  `talos/dr/minio/policy.json.tmpl`), then seals `authentik-secrets` and `authentik-pg-s3` with
  `kubeseal --cert argocd/sealed-secrets/pub-cert.pem` (method: `docs/dr/talos-backups.md`). Keep every value in
  the password manager; nothing prints it later.
- App `authentik-infra`: CloudNativePG cluster `authentik-pg` (PostgreSQL 17, one instance, 14 days retention,
  daily backup), Tailscale Ingress `authentik`. App `authentik`: the chart, with the Secret as
  `authentik.existingSecret` and the bundled PostgreSQL off. Render the chart and check service and deployment
  names before the PR.
- A stale Tailscale device `authentik` makes the new one `authentik-1`: delete it first.

### WP3 and WP4: first login and blueprints

- Log in as `akadmin` with the bootstrap password, change it, create the admin account, enroll two passkeys.
- **Right after the deploy, configuration is written as blueprints**, not clicked. Files are sealed keys of the
  Secret `authentik-blueprints`, listed in the chart value `blueprints.secrets`; only keys ending in `.yaml` are
  read ([blueprints](https://docs.goauthentik.io/customize/blueprints/)). Rehearse them first in a throwaway
  Authentik 2026.11.1 with one admin and one friend. Each refusal is tested next to the same login that works.

### WP6: LDAP and Jellyfin

- The outpost is a plain Deployment and Service in git, not one that Authentik creates through the cluster API.
  Env: `AUTHENTIK_HOST` (the in-cluster server Service), `AUTHENTIK_TOKEN` (copied from the outpost object,
  sealed), `AUTHENTIK_INSECURE`
  ([manual deployment](https://github.com/goauthentik/authentik/blob/version%2F2026.11.1/website/docs/add-secure-apps/outposts/manual-deploy-kubernetes.mdx), shown there for the proxy
  outpost).
- Jellyfin's NetworkPolicy needs a new egress rule to the outpost (port 6636).
- Existing friend accounts in Jellyfin must be switched to the LDAP provider, or they keep the old password.
  `[UNVERIFIED: test with one account that history is kept]`
- Rollback: set the accounts back to the default provider and remove the plugin.

### WP7 to WP9: OIDC apps

- LDAP needs no tailnet name, OIDC does: apps call Authentik from a pod, and pods cannot resolve tailnet names
  (observed 2026-10-25). Options: CoreDNS or node DNS forwarding to MagicDNS, or, where the app allows separate
  server-side URLs (Grafana), the in-cluster Service.
- Follow the official guide per app: [Grafana](https://integrations.goauthentik.io/monitoring/grafana/),
  [Immich](https://integrations.goauthentik.io/media/immich/),
  [Paperless-ngx](https://integrations.goauthentik.io/documentation/paperless-ngx/),
  [Actual Budget](https://integrations.goauthentik.io/miscellaneous/actual-budget/). Redirect URIs hold the tailnet
  name: seal them or type them in the UI. Admin rights come from `homelab-admins`; bind group and policy to the
  application.
- Keep each app's local login until SSO works. Apps without OIDC stay as they are, behind switch 1; a proxy outpost
  is built only when an app needs it.

## 7. Recovery

Operator only ([login troubleshooting](https://docs.goauthentik.io/troubleshooting/login/)). Re-activate a
deactivated account first (`ak shell`, set `is_active`, `save()`).

```bash
kubectl --context admin@<cluster> -n authentik exec -it deployment/authentik-worker -c worker -- ak create_recovery_key 10 <user>
kubectl --context admin@<cluster> -n authentik exec -it deployment/authentik-server -c server -- ak changepassword <user>
```

The recovery link logs straight in and skips every rule: treat it as a password.

## 8. Backup and restore

The database (users, providers, flows, events, passkeys) has WAL archiving and a daily base backup to MinIO.
Secrets and blueprints are sealed files in git; keep the secret key in the password manager too.

**Drill** (after the first deploy and after each CNPG or Authentik major upgrade): add
`talos/dr/authentik-pg-recovery.yaml`, modelled on `talos/dr/immich-pg-recovery.yaml`, creating a second cluster
`authentik-pg-restore`; the operator applies it, compares row counts with `authentik-pg`, deletes it. A real
recovery must archive under a new `serverName` (`docs/dr/talos-backups.md`).

## 9. Security

- Nothing of Authentik is public: one Tailscale Ingress and an LDAP Service inside the cluster. A NetworkPolicy
  that admits only the Tailscale proxy, the outpost and the SSO apps is recommended.
- Friends have a password only, so Jellyfin's public login needs its rate limit and bans at the edge.
- Secrets are sealed; image pinned by digest, chart by version.
- Telemetry/error reporting: chart default `authentik.error_reporting.enabled: false` `[verified values.yaml]`.

## 10. Operations

- **Upgrade (PR):** read the release notes of every major release in between, take a CNPG backup, change chart
  version and server and outpost digests together, render, guards; the operator syncs after Diff. Then repeat the
  refusal tests of section 3.
- **Health and logs:** `get pods,cluster,backup` and `logs deploy/authentik-server`, `authentik-worker`, the
  outpost, in namespace `authentik`.

| Symptom | Likely cause |
|---|---|
| Server not Ready at first start | migrations still running, database unreachable, or Base URL missing |
| `password authentication failed` | database password not taken from `authentik-pg-app` |
| Friend login fails for everyone | outpost token or version, the network rule, or Authentik down |
| Admin refused on an admin device | device address changed, or the request did not come through the Ingress |
| "invalid issuer" or `ENOTFOUND` in an app | pods cannot reach the Authentik name (WP7) |
| "redirect_uri mismatch" | the URI differs from the provider's strict entry |

## 11. Report format

```
WP<n>: done | blocked | needs decision
PR: <url or none>
Guards: <all OK, or the failing line>
Verified: <commands and outputs, no secrets>
Differences from the plan: <with evidence>
Needs from the operator: <steps or decisions>
```
