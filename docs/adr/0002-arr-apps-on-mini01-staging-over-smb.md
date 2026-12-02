# 0002: Arr apps run on mini01, downloads come over SMB from staging

## Status

Accepted, 2026-12-01 (owner decision D1 of `docs/plans/arr-stack.md`, layout A). Supersedes
[0001](0001-arr-copy-on-import-across-nodes.md).

## Context

The library is on two XFS disks attached to mini01. Downloads finish on mini03's staging volume. ADR 0001 put Sonarr and
Radarr on mini03 and wrote the library through a writable `library-share` Samba pod on mini01. The owner wants mini03
minimal (torrenting only, and possibly a smaller VM later). mini01 has headroom: about 20% CPU and about 4.9 of
11.5 GiB in use, memory requests at 48%. mini02 is cordoned.

## Decision

mini03 runs qBittorrent, gluetun and a small Samba pod `staging-share` that exports the staging folder. Sonarr, Radarr,
Prowlarr, Bazarr and Jellyseerr run on mini01 in namespace `arr` and write the library through static local PVs on
`/var/mnt/media` and `/var/mnt/media2` (local PVs, not hostPath, so `arr` stays Pod Security baseline). Sonarr and
Radarr mount `staging-share` over SMB at `/downloads`, the path qBittorrent uses, so no Remote Path Mapping is needed.
`library-share` is dropped. Each import is one copy over SMB; there are no hardlinks.

## Alternatives considered

- The old all-on-mini03 layout (ADR 0001): importers on mini03 and a writable `library-share` on mini01. It keeps
  mini01 light but needs the extra Samba pod, a writable network path to the whole library, and a bigger mini03.
- A split layout with Sonarr/Radarr on mini03 and the other apps on mini01: still needs `library-share` and spreads
  one stack over two nodes, so it removes none of the cost of 0001.

## Consequences

- About 1.3 GiB more memory on mini01, the busiest node and the control plane. WP0 and WP3 of the plan re-measure it.
- The library is written by local filesystem access, with no SMB in that path; the blast radius (uid 1000 can modify
  the whole library, D12) is unchanged and accepted. The only SMB path carries downloads.
- Staging holds the seeding copy until the client removes it, so imports still need space twice, briefly.
- If mini03 is down or `staging-share` is unavailable, imports stall while the apps and library keep working.
- `library-share-credentials` no longer needs sealing; `staging-share` may need its own account (D12, decided in code).
