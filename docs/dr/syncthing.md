# Syncthing: game save sync hub

Syncthing runs on mini01 in the namespace `homeserver` as an always-on hub, so a Mac and a Linux
laptop (victus) can sync game save files without being online at the same time. It is reachable on
the tailnet only. Manifests: `talos/manifests/syncthing/`; Argo Application `syncthing` (manual sync).

Last tested: never. Revise this runbook after the first real use.

## What is where

| Piece | Where | Backed up? |
|---|---|---|
| Syncthing config, keys, index, and the synced folders | PVC `syncthing-data` (2Gi, class `topolvm-fast`) mounted at `/var/syncthing` | Yes: Velero `homeserver-nightly` (daily), through the pod annotation `backup.velero.io/backup-volumes: data` |
| Sync protocol, port 22000 TCP+UDP | tailnet device `syncthing` (Tailscale LoadBalancer Service `syncthing-sync`) | n/a |
| Web GUI | `https://syncthing-ui.<tailnet>.ts.net` (Tailscale Ingress `syncthing-ui`) | n/a |

Local discovery (21027/UDP) is not exposed: it is a LAN broadcast and does not cross Tailscale. Devices
find the hub by the explicit address below.

## First login

1. Merge the PR, make sure the sealed-secrets app has synced (`kubectl -n homeserver get secret syncthing-gui`),
   then sync the `syncthing` app by hand in Argo CD. Check the pod is Ready:
   `kubectl -n homeserver get pods -l app.kubernetes.io/name=syncthing`.
2. Read the GUI login from the cluster (the Secret `syncthing-gui` comes from the SealedSecret
   `talos/sealed-secrets/syncthing-gui.yaml`; the password is random and never in git in clear):
   `kubectl -n homeserver get secret syncthing-gui -o jsonpath='{.data.password}' | base64 -d` (user:
   `... -o jsonpath='{.data.username}'`). Open `https://syncthing-ui.<tailnet>.ts.net` and log in.
3. The GUI is never open without a password: an init container sets the user and password from the Secret
   on every pod start, and the pod does not start while the Secret is missing. A password changed in the
   GUI is therefore reset to the Secret's value at the next restart; to rotate it, re-seal the Secret
   (below) instead.
4. Actions > Settings > General: turn off "Anonymous Usage Reporting" if you do not want it.
5. Actions > Show ID: this is the hub's device ID. Keep it for the clients. Device IDs are not secret
   but are not committed here either.

## Add the Mac and Victus (Linux) devices

Install Syncthing on each laptop (Mac: the macOS app or `brew install syncthing`; Linux: the distro package
or the official repo) and open its GUI on `http://127.0.0.1:8384`. Set a GUI password there too.

On each laptop:

1. Actions > Show ID, copy the laptop's device ID.
2. Add Remote Device: paste the hub's device ID, name it `hub`. Under Advanced set Addresses to
   `tcp://syncthing.<tailnet>.ts.net:22000` (the hub's tailnet name), tick "Introducer" off, and save.
   The laptop must be connected to Tailscale to reach it.

On the hub GUI, accept the pending device request for each laptop (or add it with Add Remote Device and
the laptop's ID). Name them `mac` and `victus`. Leave addresses as `dynamic`.

## Create the `botw-saves` folder

The folder ID is what links the three copies together; the local path may differ on each machine.

1. On the hub: Add Folder.
   - General: Folder Label `botw-saves`, Folder ID `botw-saves`, Folder Path `/var/syncthing/botw-saves`.
   - Sharing: tick `mac` and `victus`.
   - File Versioning: Staggered File Versioning, Maximum Age `30` days, Cleanup Interval `3600` s.
   - Folder Type: Send & Receive. Save.
2. On each laptop a prompt "hub wants to share folder botw-saves" appears. Accept it and choose the local
   path for that machine (next section). Folder ID stays `botw-saves`. Optionally enable the same staggered
   versioning on the laptop too, so a bad sync is recoverable on either side.

### Map each client to its own save path

The save location differs per platform; set it as the folder path when accepting the share:

| Machine | Folder path to choose |
|---|---|
| Mac | the folder where the game keeps its saves on macOS (for example the emulator's save directory) |
| Victus (Linux) | the equivalent directory on Linux |

Only the path differs; the ID `botw-saves` is identical. Point each client at an existing save directory
or an empty one. If both already contain different saves, copy the one you want to keep into place on
the first machine, let it finish syncing to the hub, and only then accept the share on the other machine
with its folder empty (or its old saves moved aside).

## The rule: one machine at a time

Syncthing syncs files, it does not merge them. If you play on both machines before a sync finishes, you
get a conflict (`.sync-conflict-*` file) and one save wins.

1. Before playing: open the GUI and wait until the folder shows "Up to Date" on this machine.
2. Play on this machine only.
3. After quitting the game: wait until the folder shows "Up to Date" and the hub shows the same, before
   closing the laptop or starting on the other machine.

## Restore a version

Staggered versioning keeps old copies of changed or deleted files for 30 days (plus thinning: hourly for the
first day, daily for 30 days).

1. Open the GUI of the machine that has the versions (the hub keeps the ones from changes it received).
2. Click the `botw-saves` folder, then Actions > Versions (the button appears when versions exist).
3. Tick the file and pick the version time to restore, then Restore. The file is put back (a restored file
   keeps its name) and syncs to the other devices.
4. Pause playing on the other machine until it finishes syncing.

Versions live in the folder's `.stversions` directory on the volume. If the whole volume is lost, restore
the `syncthing-data` PVC from Velero (`docs/dr/talos-backups.md`, section "Velero"): the device ID and
keys come back with it, so clients reconnect without re-pairing.

## Notes

- Image `docker.io/syncthing/syncthing`, pinned by digest in `deployment.yaml`; bump the tag and digest
  together to upgrade.
- Anyone on the tailnet can open the GUI login page; the password is the random one in the Secret.
- Rotate the GUI password: create a Secret manifest with a new `password` (`kubectl create secret generic
  syncthing-gui -n homeserver --from-literal=username=admin --from-literal=password=... --dry-run=client
  -o json`, add the annotation `sealedsecrets.bitnami.com/managed: "true"`), pipe it to `kubeseal
  --controller-name sealed-secrets --controller-namespace kube-system --format yaml`, replace
  `talos/sealed-secrets/syncthing-gui.yaml`, merge, then restart the pod (the init container applies it).
- No NetworkPolicy: the cluster uses flannel, which does not enforce them, and the repo has none. The
  password is the only protection against other pods and tailnet devices reaching port 8384.
