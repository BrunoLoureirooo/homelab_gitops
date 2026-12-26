# 0003: Friends reach Jellyfin through a rented VPS and a tunnel that ends on the home firewall

## Status

Accepted, 2026-12-26 (owner decision). Nothing is exposed until the owner works through
[the runbook](../dr/edge-doorway.md): every switch is off by default.

It narrows the rule "Tailscale only, no public exposure" in [the brief](../homelab-brief.md). It replaces two
earlier plans that were never built: a Talos virtual machine on mini04 as the doorway, and a VPS that joins the
tailnet and forwards to mini04.

## Context

A few friends should watch Jellyfin without joining the tailnet (our private VPN). TV apps cannot run
Tailscale.

The home line is behind the provider's shared address (CGNAT: many customers share one public address).
Nobody outside can open a connection to the house, so a router port forward cannot work. Something with its
own public address has to sit in front, and home has to dial out to it.

## Decision

```text
friend -- tcp 443 --> VPS -- WireGuard --> OPNsense -- DMZ --> mini04 nginx -- Tailscale --> Jellyfin
```

- **The VPS only relays.** nginx reads the requested name (SNI), forwards the one known name and closes
  everything else. It does not decrypt. It holds no certificate, no password and no user data.
- **TLS ends on mini04 only.** mini04 holds the certificate, the login rate limit, the bans and the list of
  requests that are allowed in.
- **The tunnel is plain WireGuard and ends on OPNsense**, the home firewall. Home dials out. The firewall,
  not the VPS, decides what the VPS may reach: mini04 on tcp 443, nothing else.
- **The VPS is not on the tailnet.** It has no tailnet identity and does not trust the CI deploy key. It is
  deployed by hand from the owner's Mac. SSH to it goes through a second WireGuard peer (the Mac).
- **One wildcard certificate and a hard-to-guess host name.** Certificates are published in public logs, so
  the name itself never appears there. Only the Ansible vault holds it.
- **The VPS takes tcp 443 only from addresses registered in Portugal or Romania.**

### mini04 is the doorway, and it is not a cluster node

mini04 is a small Debian host that already shows the Grafana dashboard on a screen. A cluster node holds
credentials that read the secrets of its pods, sees pod traffic and is trusted by the Kubernetes and Talos
APIs, and a virtual machine belongs to whoever owns its host. So the machine that strangers reach is not a
node and hosts none: losing it must not cost more than a reinstall. It holds no cluster, Git or vault
credential.

The tailnet policy lets mini04 (`tag:edge`) reach Jellyfin and Grafana on tcp 443 and nothing else. The
destination machines enforce that, so root on mini04 cannot widen it. Only Jellyfin is exposed: no Grafana,
Argo CD, other app, SSH or router page is reachable from the internet. Game servers would need their own design.

- **A login before Jellyfin.** Several Jellyfin routes answer strangers: they hand out files and create
  records. mini04 asks Jellyfin whether a request's login is valid (`edge_require_login`) and passes only a
  short list without one. `500` = that question could not be asked. Sign-out takes up to about 11 seconds at
  the edge; API keys never work from outside. Apps that fetch files without a token (by reading their source,
  not tested: Android TV, Findroid, external players) need `edge_stream_requires_login: false`, which opens
  static direct play to whoever knows an id. The pre-login list is re-checked at each Jellyfin upgrade.

## Alternatives considered

| Alternative | Why not |
|---|---|
| Port forwarding on the router | Impossible behind the provider's shared address |
| VPS joins the tailnet and forwards over it | A hacked VPS would hold a tailnet identity, and only the tailnet policy would stand between it and the rest |
| Cloudflare proxy or tunnel in front | Cloudflare would end TLS and see logins and video |
| TLS and certificates on the VPS | A hacked VPS would read every password |
| Friends join the tailnet | Needs Tailscale on every device; TV apps cannot |

## Consequences

- The homelab has one public port for the first time. Its updates, logs and bans are the owner's to watch.
- The OPNsense rules are made by hand and are not in git. Only the tests in the runbook show that they still
  hold. Run them after every firewall update or rule change.
- An exposed machine now talks to the firewall's own WireGuard code. Keep OPNsense updated.
- **What a hacked VPS can still do:** cut the service; see friends' addresses; send anything to mini04:443,
  with a forged client address, which defeats per-address bans (left are Jellyfin's per-user lockout, the login check and a
  server-wide limit on mini04, which only bounds the damage);
  talk to the Mac while the admin tunnel is up.
- **A hacked VPS could try to get its own certificate** for the name, because the name points at it. CAA
  records (DNS entries that say who may issue certificates, and how) limit this to validation through DNS
  with the owner's account, which the VPS cannot do.
- **A hacked mini04** sees logins as they happen, holds the certificate key and the DNS token (which can edit
  the whole zone), and can reach Jellyfin. It is not a cluster node and holds no cluster credentials.
- The provider of the VPS sees friends' addresses and the requested name.

## What stays possible

- Replacing the VPS: new machine, run the playbook, change one public key on OPNsense and on the Mac, change
  one DNS record.
- Another service under the same domain: the wildcard certificate already covers it. It needs its own nginx
  rules.
- A public login page for Authentik later, on a second name.
- Game servers later. They need their own design; this one carries HTTPS only.
- Closing everything again: one switch on OPNsense, or unplugging mini04.
