---
title: "Tags: editing, writing, history and undo"
description: How Cantella reads and writes tags, snapshots files, records every change, and lets you undo it.
---

## What it does

Cantella edits tags **album-first** (ADR-0009): you edit a Release (or rename an Artist) in plain fields and Cantella writes the values to
every file and Copy involved, each in its own tag format. Every write is previewed first, can be undone, and is **never** done without you.
Edits made in other tools are noticed and recorded, never silently adopted.

Where you see it: the album's **Edit** page, an album or artist **Revert** page, **Tag history** (`/tags/history`), **Metadata** pages, and
**Needs attention** (unwritten changes, changed locks).

## How it works

### Reading and writing

- **mutagen** (a long-lived Python process) reads and writes tags (ADR-0002). Cantella never writes tags itself; ffprobe reads technical info only.
- **ID3 tags are written as v2.4.** Older v2.2/v2.3 tags are upgraded on write; the preview shows a notice when a tag format or version will change.
  No ID3v1 tag is added.
- Each editable field is stored the way Picard does, per format (the **Profile**): FLAC/Ogg as Vorbis comments, MP3/WAV/AIFF as ID3v2.4, M4A as
  MP4 atoms, WavPack as APEv2. For example `album_artist` is `ALBUMARTIST` / `TPE2` / `aART`; several genres are separate Vorbis comments but one
  `; `-joined MP4 value (the preview says when several become one). Clearing a field removes its tag, aliases included.
- Edition details written: label, catalogue number, barcode, media, country, release type and status, plus MusicBrainz IDs.
- Only standard, traceable data goes in files (ADR-0011). App-specific facts stay in the database.

### Tag Snapshots

A **Tag Snapshot** is every non-audio byte of a file (tag blocks, artwork, container structure) keyed by a hash of the **audio payload** (ADR-0001).
The first read of a file takes a **Baseline** snapshot, stored outside the Storage Root. Restoring puts the skeleton back around the file's current
audio, and is refused when the audio no longer matches. Identical skeletons are stored once. Snapshots cost roughly 50–350 KB per file per version.

### The write cycle

For each file, in order: check it hasn't changed since it was last read; make sure a snapshot exists; write a hidden copy; read the copy back and verify;
check the audio payload is untouched; swap it in atomically; record the new snapshot. A file failing any step is left exactly as it was.
A file changed on disk since it was read is **left alone** and the rest are written.

### The editor

The editor shows each field's value from the **best copy** first; more than one value across files is **Mixed**. Tags Cantella doesn't edit are shown
and kept. A save is a **plan** (per file, which fields change, notices, files that can't be written) you review, then it becomes a **Tag Change**, written in
the background. Track totals are written when a Release is renumbered; a total a file already has is never replaced, and a missing total is only filled in
once the disc is complete.

### Unwritten Tag Changes

If a file can't be written (read-only Storage Root, no snapshot, missing), the edit still stands in the catalogue as an **Unwritten Tag Change**, and rescans
don't undo it. Cantella **never** writes it by itself, even once the file becomes writable: it waits in **Needs attention** for an Editor to **Write** or
**Discard**. If another tool edited the file meanwhile it is a **conflict**; Cantella doesn't guess which wins.

### Edits from other tools

A scan that finds changed tags records an **outside edit** as a Tag Change with a field diff (the file is the truth, but never silent). Outside edits to one
Release within a few minutes are one change, so retagging an album elsewhere reads as one. They can be undone like any other.

### History, undo and revert

Each Tag Change is kept, and the provenance of a field (accepted suggestion, edited, outside, import, move, restored) is read from them. Undo/Revert
work on a **file, a Release or an Artist**:

| Mode | Effect |
|---|---|
| Undo one change | Reverses that Tag Change |
| Undo the last | Reverses the newest in scope |
| Back to before a change | Reverses that change and every later one |
| Back to how it was found | Restores Baseline snapshots byte for byte |

The first three work **field by field**: a field goes back only if it still holds what the change wrote, so later edits (in Cantella or elsewhere) and every
other tag survive, and the preview says which fields were skipped. Edits that never reached their file are simply discarded. Each undo is itself a new,
undoable Tag Change. Nothing in history is ever erased.

### Locks

An Editor can **lock** a Release field or a Track's own field. Cantella never suggests or changes a locked field; the editor shows it read-only until unlocked,
and bulk fixes keep a locked file's value. A lock remembers the value when locked: if the files later hold something else (another tool), it's listed as **Locked
field changed** so you can **put it back** (previewed, then written) or **keep the new value**. Locks live in the database only.

### Bulk fixes

**Metadata → fix** sets one field across a whole level: an Artist's names, sort names and IDs on every Release they're album artist of; an album's title, dates
and type across its editions; one Release's own fields. Each field lists every value held with counts and what MusicBrainz and Discogs say. A fix writes one value
to every file that doesn't have it (locks keep theirs), as a single Tag Change. An Artist's credit fields are never set on a guest's track.

### Renaming an artist

Only the artist and album-artist fields holding **exactly** that name change, on every Release and Copy; genres, dates and titles never do. Joint credits like
"Shining feat. Ihsahn" are separate artists and are left alone (the preview names them). Renaming to an existing artist's name joins the two.

### Moving tracks between Releases

Merge a Release into another, split tracks into a new Release, or move some across. The moved files get the destination's album, album artist, date and
compilation flag and its release-level MusicBrainz IDs (or lose theirs when it has none). Track titles, artists and track IDs stay. Where moved tracks would
share a position with different tracks, the preview warns; tracks matching one already there become Copies. An optional disc number places them on that disc.
A new Release that would land back in its source can't be written.

## Examples

- **Fix a misspelt album title across both editions.** Edit once; the preview lists each file and Copy, FLAC as `ALBUM`, MP3 as `TALB`, M4A as `©alb`.
- **You retagged in Mp3tag overnight.** The next scan records one Tag Change "from outside Cantella" listing each field's old and new value; undo it if you didn't mean it.
- **A locked date.** You locked `date` at `1991-09-25`. MusicBrainz says 1991-09; suggestions skip it. Another tool changes it, and Needs attention offers *put it back*.

## Corner cases

| Case | What happens | Test |
|---|---|---|
| Edit written to every file and Copy in its own format | Yes | ✅ `tagging_test` |
| Rescan after Cantella's own write | Not seen as an outside change | ✅ `tagging_test` |
| Renaming the album | Same Release | ✅ `tagging_test` |
| Renumbering | Track totals written | ✅ `tagging_test` |
| Total already in a file / partial album | Never replaced / not filled | ✅ `tagging_test` |
| File changed on disk since read | Left alone; others written | ✅ `tagging_test` |
| Read-only root | Listed unwritable, skipped | ✅ `tagging_test` |
| Mixed values; best copy first | Shown | ✅ `tagging_test` |
| Tags Cantella doesn't edit | Shown and kept | ✅ `tagging_test` |
| Edit can't be written | Stands without splitting the album | ✅ `tagging_test` |
| File becomes writable | Nothing written until an Editor does | ✅ `tagging_test` |
| Discarding an unwritten change | Catalogue returns to the files | ✅ `tagging_test` |
| Edit made elsewhere meanwhile | Conflict, never auto-resolved | ✅ `tagging_test` |
| Only Editors may edit / revert / rename / move | Enforced | ✅ each file |
| Snapshot before write restores the file | Yes | ✅ `tagging_test` |
| Snapshot restores exact bytes (FLAC/MP3/M4A) | Yes | ✅ `tag_snapshots_test` |
| Restore keeps permissions | Yes | ✅ `tag_snapshots_test` |
| Restore when audio changed | Refused | ✅ `tag_snapshots_test` |
| Identical skeletons | Stored once | ✅ `tag_snapshots_test` |
| Damaged skeleton | Won't restore | ✅ `tag_snapshots_test` |
| Why a file can't be snapshotted | Says so | ✅ `tag_snapshots_test` |
| Each field round-trips in each format | Yes | ✅ `profile_test` |
| Edited catalogue number replaces file's own spelling | Yes | ✅ `profile_test` |
| Edition details in other tools' spellings; placeholders | Read; ignored | ✅ `profile_test` |
| Clearing removes tag and aliases | Yes | ✅ `profile_test` |
| M4A several genres → one | Noted | ✅ `profile_test` |
| ISRC normalised | Yes | ✅ `profile_test` |
| Outside edit → Tag Change with diff | Yes | ✅ `outside_edit_test` |
| Outside edits minutes apart | One change | ✅ `outside_edit_test` |
| Outside edit undone | Yes | ✅ `outside_edit_test` |
| Undo puts back only its fields on every Copy | Yes | ✅ `revert_test` |
| Field changed since | Kept; preview says so | ✅ `revert_test` |
| Back to before / last / baseline | Yes; baseline byte-exact, undoable | ✅ `revert_test` |
| Unwritten edits on revert | Discarded | ✅ `revert_test` |
| Artist revert covers all Releases | Yes | ✅ `revert_test` |
| Artist rename touches only that name | Yes | ✅ `artist_edit_test` |
| Rename to an existing name | Joins | ✅ `artist_edit_test` |
| Same name or none | Nothing | ✅ `artist_edit_test` |
| Bulk fix across an Artist / album / Release | Yes | ✅ `bulk_fields_test` |
| A field being written keeps its place | Yes | ✅ `bulk_fields_test` |
| Credit fields never on a guest's track | Yes | ✅ `bulk_fields_test` |
| Nothing to change, empty value, Viewer | Refused | ✅ `bulk_fields_test` |
| Merge: destination's album and IDs; tracks become Copies | Yes | ✅ `move_test` |
| Split: new Release, MusicBrainz IDs removed | Yes | ✅ `move_test` |
| Only chosen file type moves | Yes | ✅ `move_test` |
| Position clash warning; lands back in source | Warns; blocked | ✅ `move_test` |
| New Release matching another | Joins | ✅ `move_test` |
| Undo a merge | Release returns | ✅ `move_test` |
| Locked field read-only; left out of edits | Yes | ✅ `release_edit_test` |
| Locked field changed outside | Keep or put back | ✅ `release_edit_test`, `issues_fixes_live_test` |
| Locked field never suggested | Yes | ✅ `suggested_values_live_test` |
| Provenance (accepted/edited/outside/import/move/restored) | Shown | ◐ UI tests cover some kinds |
| Ogg Vorbis/Opus tag writes and snapshots | Writes tested in `ogg_test`; restore on Ogg noted untested in ADR-0001 | ◐ |
| Policy-proposed Tag Changes (scheduled) | Held as Unwritten | ❌ |
| Two Editors editing one Release at once | Not specified | ❌ |
| Cover art embedded/removed by an edit | See Artwork page | ◐ |
| Very long field values; unusual Unicode in tags | Not specified | ❌ |
| Write fails halfway (disk full) | File left as it was | ❌ |
| ID3 v2.2/v2.3 upgrade notice | Shown | ❌ |

## Tests

`tagging_test`, `tag_snapshots_test`, `tagging/profile_test`, `tagging/revert_test`, `tagging/outside_edit_test`, `tagging/bulk_fields_test`,
`tagging/move_test`, `tagging/artist_edit_test`, `cantella_web/live/catalogue/release_edit_test`, `metadata_live_test`, `issues_fixes_live_test`.

## Gaps

1. **Failure injection**: a write failing mid-way (disk full, permissions change, process killed) is the safety promise of the write cycle but isn't tested.
2. **The ID3 upgrade notice** (v2.2/v2.3 → v2.4) isn't asserted.
3. **Ogg snapshots**: ADR-0001 records restore for Ogg as untested; the tests cover tagging Ogg but not byte-exact restore.
4. **Concurrent edits** to one Release by two Editors.
5. **Policy-proposed changes** (the scheduled path into Unwritten) have no test.
6. **Odd content**: very long values, exotic Unicode, multi-value fields with delimiters.
