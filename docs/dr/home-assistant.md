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
