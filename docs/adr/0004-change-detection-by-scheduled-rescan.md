# External changes are detected by scheduled rescans, not filesystem events

A Storage Root is a folder mounted into the container, and Cantella can't know what's behind it. Libraries commonly live on a NAS that the host mounts over NFS or SMB, and network filesystems don't deliver inotify events to clients. Changes made outside Cantella are therefore found by scheduled rescans. Each rescan stats every file (size and mtime), which is cheap over the network, and only reads and hashes files whose stat changed. Filesystem events may be added later as an optional speed-up for local Storage Roots, but correctness never depends on them.

## Consequences

- Detection latency is the rescan interval, not seconds.
- A change that keeps size and mtime unchanged goes unnoticed until a periodic full-hash audit. That audit should exist, run rarely.
- Tag writes use a temporary file in the same directory and an atomic rename, which is safe on network filesystems. Tag Snapshots live on the app's own data volume, never on a Storage Root, so history survives a library being wiped or re-synced.
