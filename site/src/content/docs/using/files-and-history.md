---
title: Files, history and recovery
description: Audio Files, Tag Snapshots, Tag History, Rename history and the Recycle Bin.
---

## Files

Every Audio File Cantella knows about, with path, root, format, length and size.
Page through or filter; **Show all** includes missing files. Shortcuts to
**Rename history** and the **Recycle Bin** sit at the top.

An Audio File has an identity that **survives renames, moves and tag edits**.
A file a complete scan no longer finds is marked *missing*, never forgotten.

### One file's page

Identity, track and recording (with MusicBrainz and AcoustID links), copies,
**technical facts** (format, duration, bitrate, sample rate, bit depth,
channels, size), **Tag Snapshots**, the track's values, every tag, its
**history**, and embedded pictures. Also **Revert tags…**, field **locks**, and
for a file that's gone:

- *A Scan couldn't find this file.*
- *Was this file moved?* If another file has the same audio, **It's this one**
  joins them and keeps the missing file's history. Cantella only suggests this
  when it can't tell for sure.
- *Audio changed*: **It's fine** accepts the new audio.

## Tag Snapshots

Before Cantella first changes a file it keeps a **Tag Snapshot**: a complete
copy of everything in the file except the audio (tag blocks, embedded art and
container structure), plus a SHA-256 of the audio. The first one, the
**Baseline**, is never replaced, so the file as it was found can always be
restored. Restoring puts the snapshot back around the file's current audio and
is refused unless that audio is identical. Because it stores bytes rather than
parsed fields, even tags Cantella doesn't understand come back exactly.

## Tag History

Every change to your files' tags, from Cantella **or from other tools**. Open
one to see what it did to each file, field by field, which files don't have it
yet, and **Undo this change**, previewed before anything is written. Undoing is
itself a Tag Change. A change that couldn't be written to a file stays
*Unwritten* until an Editor writes or discards it.

## Rename history

Every time Cantella renamed files to their Naming Pattern. Open one to see
what moved where and what stayed, live while it runs. **Undo…** puts files back;
**Finish renaming** completes one Cantella was interrupted in (the files still
waiting are exactly where they were).

## Recycle Bin

Files Cantella removes (for example after splitting a disc image, or removing
lossy files after an upgrade) go to one folder outside every Storage Root,
keeping their place in their root. **Nothing is deleted until you Empty it.**
An Admin sets the folder (it defaults to a folder inside Cantella's data
folder) and how many days before what's in it is listed in Needs attention.
**Dismiss** hides the reminder.
