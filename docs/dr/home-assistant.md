# Home Assistant

Home Assistant runs on mini01 in the namespace `homeserver`, reachable on the tailnet only at
`https://home-assistant.<tailnet>.ts.net`. Manifests: `talos/manifests/home-assistant/`; Argo
Application `home-assistant` (manual sync). `/config` is the PVC `home-assistant-config` (5Gi, class
`topolvm-fast`), in the daily Velero `homeserver-nightly` backup. The backup copies the live SQLite
database, so also keep Home Assistant's own backups if the history matters.

Last tested: never. Revise this runbook after the first real use.

## First start

1. Merge the PR (the `root` app then creates the Application by itself), then sync `home-assistant` by hand in
   Argo CD.
2. Open the URL at once and create the owner account: until then anyone on the tailnet can.
3. Add the WiZ bulb: Settings > Devices & services > Add integration > WiZ, and type the bulb's IP.
   In the WiZ app, "Allow local communication" must be on. Give the bulb a DHCP reservation.

## WiZ firewall rules

| From | To | Port | Purpose |
|---|---|---|---|
| cluster nodes (pod traffic leaves with the node address) | bulb | UDP 38899 | commands and state polling; allow the replies (stateful) |

Nothing has to be opened from the bulb to the cluster. The bulb's push updates (UDP 38900, bulb to
Home Assistant) cannot work here: Home Assistant announces its pod address, which the IoT VLAN
cannot reach. State changed outside Home Assistant (WiZ app, wall switch) therefore shows up at the
next poll (every 15 seconds) instead of at once. The rule must name the nodes' addresses: update it
when the nodes move to another VLAN.

## Reverse proxy settings

The init container seeds `.storage/http` on the first start only, trusting `X-Forwarded-For` from the
pod network. Later changes belong in the UI (Settings > System > Network > HTTP server); do not add
an `http:` block to `configuration.yaml`. If every request through the Ingress returns 400, check the
log for `untrusted proxy` and fix the trusted proxy list there, or delete `/config/.storage/http` and
restart the pod to seed it again.

## Mushroom cards

The `install-mushroom` init container downloads `mushroom.js` from the
[Mushroom releases](https://github.com/piitaya/lovelace-mushroom/releases) into `/config/www`, without
HACS. It checks a pinned sha256; if the download or the check fails, Home Assistant still starts with
whatever file is already there (see the init container's log).

One-time UI step, as an administrator: Settings > Dashboards > the three-dot menu (top right) >
Resources > Add resource. URL `/local/mushroom.js?v=5.5.1`, Resource type "JavaScript module", Create.
Then reload the browser page.

To bump the version:

1. Check the release notes for the minimum Home Assistant version.
2. In `talos/manifests/home-assistant/deployment.yaml`, change the version in `url` and set `sha` to the
   output of `curl -fsSL <url> | shasum -a 256`.
3. Merge and sync.
4. Edit the resource in the UI and change `?v=` to the new version, so browsers drop the cached file.
