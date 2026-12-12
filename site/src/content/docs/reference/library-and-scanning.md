---
title: Library, Storage Roots and scanning
description: How Cantella finds, reads and tracks audio files, and what happens when they move, change or disappear.
---

## What it does

A **Storage Root** is a folder Cantella manages. Cantella walks it, finds the audio files, reads each file's
technical details and tags, and remembers every file by its **audio**, not its path. That memory is what lets a
file be renamed, moved to another root or retagged without losing its history, and what lets Cantella notice
when audio has quietly changed.

Where you see it: **Settings → Storage Roots** (Admin), **Library → Files** (`/library/files`), a file's own page,
the **Overview** totals and Needs attention, and the **Activity** drawer while scans run.

## How it works

### Storage Roots

- Adding a root needs a readable, absolute folder. A **read-only** folder is allowed (Cantella can read and
  catalogue it, but can't write tags or move files there).
- Roots may not **overlap**: a root can't sit inside, or around, another. A sibling whose name only shares a
  prefix (`/music` and `/music2`) is fine.
- A root's **name** and **path** are unique. Only the name can be edited later.
- Writability is tested by creating and deleting a probe file, because file mode bits lie on network shares.
- At startup Cantella logs a warning for each root it can't read or write, naming the user it runs as, so a wrong
  `PUID`/`PGID` or share permission shows straight away.
- **What it holds** (Lossless, Lossy or Any): files of the other kind already in the root aren't moved, only
  flagged, and an Editor can move a release's wrong files to a root that holds its kind (see
  [Moving between roots](#moving-between-roots)).
- **Rescan interval**: Never, hourly, every 6 hours (the default), daily or weekly. Cantella checks every few
  minutes and starts a scan of any root whose interval has passed since its last scan began.

### Scanning

A scan walks the root and records what it finds. It only reads **filesystem metadata** (ADR-0004: stat first),
never contents, and never writes.

Recognised audio: `.flac`, `.mp3`, `.m4a`, `.ogg`/`.oga`, `.opus`, `.wav`, `.aif`/`.aiff`/`.aifc` and `.wv`.
(A WavPack `.wvc` correction file isn't audio.) Extensions are case-insensitive.

The walk skips:

- **Dotfiles** and dot-folders, so macOS AppleDouble `._track.flac` files aren't mistaken for audio.
- **Symbolic links**, which are reported as a problem and not followed.
- Folders whose **names aren't valid UTF-8**, which are reported and skipped.

Files are matched on their path, so repeating a scan is safe. A file no longer found is marked **missing**, but
only when the whole tree was readable: an unreadable folder records a problem and marks nothing missing, so a
flaky mount never makes your library look deleted. A missing file that comes back is cleared automatically.

One scan runs at a time per root, and never while that root's files are being renamed.

### Reading files

After a scan, each new or changed file is read: technical details (ffprobe: format, codec, bit depth, sample
rate, channels, length, bitrate) and tags (mutagen), and its **audio payload hash** is taken. Cantella never
writes during this step. A file that can't be read records an `inspection_error` (or a snapshot error) and the
job still succeeds. A rescan only re-reads files whose size or date changed.

The first read of a file also takes a **baseline Tag Snapshot**: a skeleton of the file's tags kept outside the
root (ADR-0001), so original tags can always be restored.

### What changed between reads

The audio payload hash decides what happened (ADR-0001):

| Same audio? | Same place? | Cantella decides |
|---|---|---|
| Yes | Yes | **Tags changed** (if tags differ): a new Tag Snapshot. Nothing at all if untouched. |
| No | Yes | **Audio changed**: flagged for review, with a new snapshot. Never treated as the same recording automatically. |
| Yes | No, and one missing file matches | **Moved**: the old file takes the new path and keeps its identity and history. |
| Yes | No, and several or none match | A **possible move**, left for a person. |
| New | New | **First seen**. |

Moves are only joined automatically when there is exactly one candidate, first seen within the last **30 days**,
and the missing file wasn't seen alongside it (a file seen beside the missing one is a copy).

### Moving between roots

Adding a new root and scanning it before the old one is fine: the new copy is joined when the old root is scanned.
Adding the new root and then removing the old one keeps every file's history.

To fix a root holding the wrong kind of file, an Editor reviews a **preview**: each file keeps its path in the other
root, the audio is copied, the copy is verified identical, the file is pointed at its new place (history, Tag
Snapshots and Recording kept) and the original goes to the Recycle Bin. Only audio moves; artwork and logs stay.
A file is skipped when something is already at its place.

### Removing a root

Removing a root **detaches** it: scanning stops, its files are marked missing and leave the catalogue, but their
history, snapshots and Recordings are kept and nothing on disk is touched. Adding the folder again re-attaches it;
if it's added under a new path, files are matched back by audio. Only **Forget** (confirmed by typing the root's name)
deletes the history for good.

### File types

A file's **type** is its format plus, for lossless, its resolution; lossless is FLAC, WavPack, WAV/AIFF PCM and ALAC
in M4A. Types sort best first: lossless before lossy, lossless by resolution, lossy by average bitrate. Two files of one
Track with the **same** type are a **Duplicate**; with different types, **Copies**.

## Examples

- **Renamed a folder.** The files appear at new paths and the old ones go missing. Each new file's audio matches exactly one
  missing file, so they are joined as moves and keep their history.
- **Copied an album to a second root.** No file is missing, so the new files are copies, not moves.
- **NAS unmounted at 3 a.m.** The scan fails to read the root (or a folder in it); nothing is marked missing.
- **A track re-ripped over the original, same name.** Same path, different audio: *audio changed*, flagged to accept or review.

## Corner cases

| Case | What happens | Test |
|---|---|---|
| Relative, root, missing or unreadable path | Rejected | ✅ `library_test` "rejects relative, root, missing and unreadable paths" |
| Read-only folder | Allowed; flagged as read-only | ✅ `library_test`, `storage_check_test` |
| Root nested in or around another | Rejected | ✅ `library_test` "rejects roots nested..." |
| Sibling sharing a name prefix | Not an overlap | ✅ `library_test` |
| Duplicate name or path | Rejected | ✅ `library_test` |
| Editor tries to add, rename, remove or scan | Not authorised | ✅ `library_test`, `scan_test` |
| Scan already queued | Only one at a time per root | ✅ `scan_test` "queues one Scan per Storage Root" |
| Rescan keeps file ids | Yes | ✅ `scan_test` |
| File deleted, then returns | Missing, then cleared | ✅ `scan_test`, `file_history_test` |
| Unreadable folder | Problem recorded; nothing marked missing | ✅ `scan_test`, `scanner_test` |
| Root itself gone | Scan fails cleanly | ✅ `scan_test`, `scanner_test` |
| Dotfiles / AppleDouble | Skipped | ✅ `scanner_test` |
| Symlinks | Reported, not followed | ✅ `scanner_test` |
| Folder name not valid UTF-8 | Skipped with a problem | ❌ |
| Extensions in capitals; `.aifc`, `.oga` | Recognised | ◐ `ogg_test`, `wav_formats_test` cover some formats; capitals untested |
| `.wvc` correction file | Ignored | ❌ |
| Ogg Vorbis / Opus / WAV / AIFF / WavPack | Scanned, snapshotted, catalogued | ✅ `ogg_test`, `wav_formats_test` |
| Untagged WAV | Still gets a Recording and audio hash | ✅ `wav_formats_test` |
| Unreadable file | Error recorded; job succeeds | ✅ `inspection_test` |
| Touched but unchanged file | Records nothing | ✅ `file_history_test` |
| Tags edited outside Cantella | New Tag Snapshot | ✅ `file_history_test` |
| Different audio at the same path | Flagged for review | ✅ `file_history_test` |
| Moved file | Keeps identity and history | ✅ `file_history_test` |
| Copy of a file | New file, not a move | ✅ `file_history_test`, `cross_root_moves_test` |
| New file matches several identical missing files | Not guessed | ✅ `cross_root_moves_test` |
| Only files first seen in the last 30 days are joined | Yes | ✅ `cross_root_moves_test` |
| Move seen at the new root first | Joined later | ✅ `cross_root_moves_test` |
| Removing a root | History kept, catalogue left | ✅ `remove_storage_root_test` |
| Scan queued before removal | Doesn't bring files back | ✅ `remove_storage_root_test` |
| Re-adding a folder / a new path | Re-attached / matched by audio | ✅ `remove_storage_root_test` |
| Forget | Only when the name is typed | ✅ `remove_storage_root_test` |
| Root holding the wrong kind | Flagged, not moved | ✅ `misplaced_test` |
| Moving to a root that doesn't hold the kind, or itself | Refused | ✅ `root_moves_test` |
| Something already at the destination path | File skipped | ✅ `root_moves_test` |
| Rescan intervals other than the five offered | Rejected | ✅ `file_history_test` |
| Scheduled scans start when due | Yes | ✅ `file_history_test` "scheduled rescans" |
| Interval "never" | No scheduled scans | ◐ implied; no direct test |
| Scan while a rename is running | Waits | ✅ `collision_safety_test` |
| Two renames aimed at one name | The second is skipped; nothing overwritten | ✅ `collision_safety_test` |

## Tests

| File | Proves |
|---|---|
| `test/cantella/library_test.exs` | Adding, renaming, removing roots; directory picker; startup warnings |
| `test/cantella/library/scanner_test.exs` | The walk: formats, dotfiles, unreadable folders, symlinks |
| `test/cantella/library/scan_test.exs` | Scans, missing and returned files, one at a time |
| `test/cantella/library/inspection_test.exs` | Reading files, baseline snapshots, unreadable files |
| `test/cantella/library/file_history_test.exs` | What happened to a file between reads; scheduled rescans |
| `test/cantella/library/cross_root_moves_test.exs` | Joining moves across roots |
| `test/cantella/library/remove_storage_root_test.exs` | Detach, re-attach, forget |
| `test/cantella/library/root_moves_test.exs`, `misplaced_test.exs` | Moving files to a root that holds their kind |
| `test/cantella/library/storage_check_test.exs` | The writability probe |
| `test/cantella/library/ogg_test.exs`, `wav_formats_test.exs` | Format support |
| `test/cantella/library/overview_test.exs` | Overview counts and Files filters |

## Gaps

1. **Odd file names**: folder names that aren't valid UTF-8, and file names with unusual characters, have no tests.
2. **Format coverage** is by example: `.aifc`, `.oga`, upper-case extensions and the `.wvc` exclusion aren't checked.
3. **Concurrency**: a scan starting while a rename or a move runs, and two Storage Root moves to one destination, are described in
   code comments but not tested.
4. **"Never rescan"** has no explicit test.
5. **Supported formats are fixed.** Common ones not read at all: `.wma`, `.ape`, `.dsf`/`.dff`. Decide if those matter.
