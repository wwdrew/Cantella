# External changes are detected by scheduled rescans, not filesystem events

The expected deployment mounts a host NFS share into the container as a Storage Root, and NFS does not deliver inotify events to clients. Changes made outside SongOrbit are therefore found by scheduled rescans. Each rescan stats every file (size and mtime), which is cheap over the network, and only reads and hashes files whose stat changed. Filesystem events may be added later as an optional speed-up for local Storage Roots, but correctness never depends on them.

## Consequences

- Detection latency is the rescan interval, not seconds.
- A change that keeps size and mtime unchanged goes unnoticed until a periodic full-hash audit. That audit should exist, run rarely.
- Tag writes use a temporary file in the same directory and an atomic rename, which is safe on NFS. Tag Snapshots live on the app's own data volume, never on a Storage Root, so history survives the share being wiped or re-synced.
