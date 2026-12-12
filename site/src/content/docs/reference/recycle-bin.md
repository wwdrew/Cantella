---
title: "Recycle Bin"
description: Where files go when Cantella removes them, and how they're emptied.
---

## What it does

Cantella **never deletes** your audio. When it needs a file gone (an image after a split, lossy files after an upgrade, originals after a move to another root) it moves the files to the
**Recycle Bin**: one folder outside every Storage Root, so scans never read it. Nothing is emptied by itself. After a delay (30 days by default) the Bin raises a **Needs attention** item,
and a person **empties** it (deleted for good) or **dismisses** the reminder.

Where you see it: **Recycle Bin** (`/recycle-bin`), Needs attention, the Settings → Storage Roots page (location and days), and the actions that fill it.

## How it works

- **Location**: set by an Admin to an absolute folder Cantella can write to. It may not be **inside a Storage Root** (or contain one) or scans would read it. With none set, a `recycle-bin`
  folder inside Cantella's data folder is used (never inside a root). Created when something is first put in it.
- **Batches**: each action files its files as one **batch** with a title ("Overkill – Horrorscope (disc image, split)"), optionally the Release or Download it was for, who did it, and the size.
  Files keep their path under their Storage Root's name, so a file is never lost for want of a name; if a name is taken, `name (2).flac`.
- **In the library**: a recycled file is **gone, not missing**: it isn't offered as missing, and isn't counted. Its track is dropped from the album when the album has other files (so the old disc image doesn't linger in the track list).
- **Moving across filesystems**: a rename that crosses devices is copied then removed.
- **Waiting**: batches older than the days setting (1–3650, default 30), not dismissed, appear in Needs attention.
- **Empty**: deletes the batch's files for good and marks it emptied (an Editor). **Dismiss** stops the reminder; the files stay.
- **Set aside**: files whose Audio File now lives elsewhere (a Release moved to another root) are set aside the same way, and any that can't be moved stay where they are, listed with why.

## Examples

- You split Horrorscope: the 600 MB image sits in the Bin as "Overkill - Horrorscope (disc image, split)". 30 days later Needs attention reminds you; you **Empty** it.
- Remove an upgrade's leftover lossy files: they're recycled as one batch tied to the download.

## Corner cases

| Case | What happens | Test |
|---|---|---|
| Default Bin inside the data folder | Used when none set | ✅ `splitting_flow_test` |
| Split with no Bin | Default; won't start if impossible | ✅ `splitting_flow_test` |
| Recycled files are gone, not missing, until emptied | Yes | ✅ `upgrades_test` |
| Remove lossy leftovers, then empty | Yes | ✅ `upgrades_live_test` |
| Move to another root recycles the original | Yes | ✅ `root_moves_test` |
| Track of a recycled-only file removed with other files present | Yes | ✅ `splitting_flow_test` |
| Path not absolute / not writable / overlaps a root | Rejected with why | ❌ |
| Days outside 1–3650 | Rejected | ❌ |
| Name collision in the Bin | `name (2)` | ❌ |
| Cross-filesystem move | Copy then remove | ❌ |
| Emptying twice | Refused (already emptied) | ❌ |
| Dismiss | Reminder stops; files stay | ❌ |
| Viewers see/empty the Bin | Not allowed | ❌ |
| **Restore** puts a batch back where it was | Nothing overwritten; what can't go back stays listed | ✅ `restore_test` |
| Bin runs out of space | Not specified | ❌ |

## Tests

`splitting_flow_test`, `acquisition/upgrades_test`, `upgrades_live_test`, `library/root_moves_test`.

## Gaps

There is **no dedicated test file for the Recycle Bin**. Its own rules (location validation, collisions, empty and dismiss, permissions, restoring by hand) are tested only incidentally through the features that fill it.
**Restore** puts a batch's files back where they were and scans the Storage Root. A file whose old place is taken, or whose Storage Root can't be reached, stays in the bin with the reason shown.
