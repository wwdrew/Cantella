---
title: "Integrity, backups and export"
description: Proving files are still sound, keeping the database safe, and taking your data elsewhere.
---

## What it does

Three ways Cantella guards your library: it **re-checks** that files are still sound, **backs up** its database, and lets you **export** what only the database knows.

## Integrity check

- Files with a rip log result are checked against it ([Rip logs](/Cantella/reference/rip-logs/)). **Every other file** is checked here, on the same interval (30 days by default; 0 never). A daily sweep queues what's due, 50 files to a job.
- A check: the audio must **hash as it did when first read**, **decode all the way through**, and a **FLAC** must match the MD5 it carries of its own audio.
- A file whose size or date changed is skipped; the next scan reads it, and reading a file afresh clears its old result.
- Failures show in **Needs attention → Damaged audio**, on the file list, and as a *damaged* issue on the album. Nothing is changed or removed.
- **Check everything now** (Settings → Rip verification) includes these files.
- Limit: damage that happened before Cantella first read a file can only be caught in a FLAC.

## Database backup

- Daily, with `pg_dump` (custom format), to the folder set in **Settings → Backups**; by default `backups` in Cantella's data folder, which is **the same disk**, so choose another.
- The newest N are kept (7 by default). Only Cantella's own `cantella-<when>.dump` files are ever removed. The files are readable by their owner only.
- **Back up now** queues one. **Needs attention** (Admins) if the last failed, or none has succeeded for 3 days.
- Restore with Cantella stopped: `pg_restore --clean --if-exists -d cantella <file>`.

## Data export

- **Settings → Backups → Download export** (Admin): a zip with `library.csv` (one line per file), every listed table as JSON and CSV, and a README.
- Only listed tables and columns go in: no passwords, keys, sessions, downloads or blocklist.
- CSV values starting `=`, `+` or `@` get a leading `'` so a spreadsheet doesn't run them. JSON is exact.
- It can't be imported back; that's what a backup is for.

## Corner cases

| Case | What happens | Test |
|---|---|---|
| Rot that keeps size and date (FLAC, MP3) | Caught | ✅ `integrity_test` |
| FLAC already bad when first read | Fails its own checksum | ✅ `integrity_test` |
| File changed since the scan | Left for the scan | ✅ `integrity_test` |
| Checked lately | Not queued again | ✅ `integrity_test` |
| Old backups pruned, others' files kept | Yes | ✅ `backup_test` |
| `pg_dump` fails | No partial file; needs attention | ✅ `backup_test` |
| Folder not writable or not absolute | Refused | ✅ `backup_test` |
| Real `pg_dump` and restore | Restored into a spare database, row counts matched | ✅ by hand, 12 December 2026 |
| Export holds no passwords or keys | Yes | ✅ `export_controller_test` |
| Only Admins export | Yes | ✅ `export_controller_test` |

## Gaps

- No automated restore test; a real backup was restored by hand once.
- Integrity on 24-bit FLAC and on large libraries hasn't been exercised in tests.
- The export of a very large library is built in one request and may take a while.
