# argocd/: shared material the Talos app set references

The cluster runs Talos, and its App-of-Apps root (`talos/root.yaml`) watches
`talos/apps/` (hand-edited, one Application per workload). The Applications there point at parts
of this directory; this directory is not itself an app set and is never applied as a whole.

## What is here

| Path | Contents |
|---|---|
| `values/` | Helm value files the `talos/apps/*.yaml` Applications list as `$values/argocd/values/...` (immich, vaultwarden, velero, tailscale-operator, cp-reserva-bot) |
| `manifests/` | plain manifests those Applications deploy: `tailscale-operator` (ProxyClass), `vaultwarden-pvc`, and the `immich-infra` base the Talos overlay builds from |
| `sealed-secrets/` | SealedSecrets (ciphertext) and the controller's public certificate `pub-cert.pem`, deployed by `talos/apps/sealed-secrets-set.yaml`; see `sealed-secrets/README.md` |
| `OPERATIONS.md` | the operator's checklist for changes and syncs |

Talos-specific additions live in `talos/`: `talos/values/*.yaml` are appended after the value
files above in the same Application, and `talos/manifests/` holds the Talos-only workload
manifests.

## Conventions

- **Manual sync.** An Application starts with no `syncPolicy.automated` block and is synced by
  the operator in the Argo CD UI after reading the diff. `.github/scripts/check-argocd-safety.sh`
  fails the build if `automated:` appears without a `# automated-sync: reviewed ...` comment
  directly above it, so turning it on is always a deliberate, reviewed decision. Apps that hold
  data (Immich, Vaultwarden, their PVCs) stay manual permanently.
- **Never commit a raw `Secret`.** `.github/scripts/check-no-raw-secrets.sh` rejects it. Seal the
  value with `kubeseal` against the public certificate and commit the `SealedSecret`
  (`argocd/sealed-secrets/` for shared apps, `talos/sealed-secrets/` for Talos-only ones). Read the
  value into a hidden prompt (`read -rs`) rather than a command line, and never paste it anywhere.
- **Pin versions.** Chart `targetRevision`s and image tags are explicit. Renovate watches
  `argocd/**` and `talos/apps/**` (`renovate.json`) for image tags. It does not
  track chart `targetRevision`s.
- **Back up what matters.** Velero's file-system backup is opt-in per volume: a pod whose PVC
  must be backed up needs the annotation `backup.velero.io/backup-volumes: <volume name>` in its
  values. After adding an app, confirm the first backup produced a PodVolumeBackup for it.
- **Host details stay out.** Comments and docs use placeholders (`<tailnet>`, `<lan-ip>`); a few
  value files still carry the tailnet hostname of an app (see the PR that scrubbed this repo
  for the list and the intended fix).

## Adding or changing an app

1. Add or edit `talos/apps/<app>.yaml`, and its values or manifests (here in `argocd/values/`
   or `argocd/manifests/` for shared material, `talos/values/` or `talos/manifests/` for
   Talos-only material).
2. Run `bash .github/scripts/run-all-guards.sh`.
3. Open a PR, merge, and follow `OPERATIONS.md` to sync.

To publish a project that ships its own GHCR image, use `docs/templates/ghcr-app/README.md`.

## CI that covers this directory

- `validate.yaml`: helm lint and `kubeconform -strict -ignore-missing-schemas` on the manifests.
- `guards.yaml`: every `.github/scripts/check-*.sh`, including the safety and raw-secret
  checks above.
- `lint.yaml`: whole-repo yamllint and gitleaks.
