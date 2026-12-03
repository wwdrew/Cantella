---
title: Storage Roots
description: The folders Cantella manages, and the Recycle Bin.
---

**Settings → Storage Roots** (Admin). A **Storage Root** is a top-level folder
whose Audio Files Cantella manages, as seen from *inside the container*.

## Adding one

Give it a **name** and a **path** (type it, or use **Browse…** to pick from the
folders the app can see), then save. Roots can't overlap each other or
Cantella's own data folder. If the path isn't readable the form says why.

## Per-root settings

- **Holds**: *Any*, *Lossless only* (FLAC, ALAC…), or *Lossy only* (MP3, AAC,
  Opus…). Imports go to the library for their kind, so keep lossless masters
  and lossy stopgaps in separate roots. Files of the wrong kind show under
  Needs attention as *Files in the wrong library*, and can be
  [moved](#files-in-the-wrong-root).
- **Rescan**: Never, every hour, every 6 hours, daily or weekly. Cantella
  doesn't watch folders live; scheduled rescans find changes.
- **Scan now** rescans immediately. **Recheck** tests access again.
- **Rename** changes the root's display name.
- **Naming Pattern**: a root may override the library's pattern (see
  [Metadata rules](/Cantella/settings/metadata-rules/)).

Each root shows its status, such as *Never scanned*, *Scan queued…*,
*Scanning…*, or why it can't be read or written (usually `PUID`/`PGID` not
matching the files' owner). **Scan Problems** (an unreadable folder, a symbolic
link that wasn't followed) are recorded and never fatal.

## Files in the wrong root

When a root set to *Lossless only* has lossy files in it (or the reverse), a
warning section appears on this page, listing the Releases affected with their
file counts. It also says so on the Overview.

- If **no other root holds that kind**, the warning says so: add a root, or set
  an existing one to hold it (or *Any*), and you can then move the files.
- Otherwise pick the destination beside a Release and choose **Preview move**.
  You see each file and where it will go (the same path in the other root),
  and any that will stay with the reason (a read-only root, or a file already
  at that place). Nothing happens until you confirm.
- Confirming queues a job (see Activity). For each file it copies it, checks
  the copy is identical, then points the Audio File at its new place, so its
  history, Tag Snapshots and Recording come with it, and puts the original in
  the Recycle Bin. The move waits while either root is being scanned.

Only audio files move. Artwork, rip logs and other files in the folder stay
where they are, and files not yet in a Release aren't offered.

## Removing a root

**Remove** detaches it. Cantella keeps the history and Tag Snapshots of its
files; add the same folder again to re-attach it, or **Forget** it to delete
that history for good (you must type to confirm).

## What a scan does

A scan records which Audio Files a root contains. A file it no longer finds is
marked missing, never forgotten, and if a file may have simply moved Cantella
asks you rather than guessing. Files are then read for tags and technical
details, snapshotted, and catalogued.
