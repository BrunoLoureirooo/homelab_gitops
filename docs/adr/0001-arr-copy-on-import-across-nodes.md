# 0001: Arr imports copy over SMB into a library share on mini01

## Status

Superseded by [0002](0002-arr-apps-on-mini01-staging-over-smb.md) (2026-12-01). Originally accepted the same day as owner
decision D1 of `docs/plans/arr-stack.md`; kept for the record.

## Context

The media library lives on two independent XFS disks attached to mini01 (Jellyfin reads them). Sonarr and Radarr run
on mini03, next to the torrent client, which downloads onto mini03's own staging volume. An importer must move a
finished download from staging into the library, and the two sit on different nodes.

## Decision

Downloads land on mini03 staging. Sonarr and Radarr import by copying over SMB into the `library-share` Samba pod on
mini01, which exports both disks as whole-disk shares (`disk1`, `disk2`) to the account `arrimport` (uid 1000).
Hardlinks are not used: they cannot cross filesystems or nodes.

## Alternatives considered

- (c) Run the importers on mini01. It strains mini01, which already runs the other homeserver workloads, and it still
  needs a network hop to fetch downloads from mini03 staging.
- (d) A copy Job that moves files from staging to the library. The apps would lose track of the files they imported, so
  renames, upgrades and library state would break. Rejected.

(The plan has no option (a); the labels (b), (c), (d) are kept from its decision table.)

## Consequences

- Double space during import: a file exists in staging and in the library until the torrent client removes the seed.
- No hardlinks, so seeding is a separate concern: staging keeps the seeding copy and its limits are managed there.
- Every import crosses the network between mini03 and mini01; throughput is measured in WP5 of the plan.
- Blast radius: `arrimport` is uid 1000, the owner of the whole existing library (deliberately chosen, D12), and the
  shares are whole disks, so a misbehaving app can modify or delete anything on them. There is no Samba recycle bin; the
  apps' own recycling bin (7-day cleanup) is the only safety net, and the disks are not backed up.
