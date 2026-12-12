---
title: "Disc images and splitting"
description: Finding a disc ripped as one file with a cue sheet, and splitting it into tracks losslessly and provably.
---

## What it does

A disc ripped as **one audio file plus a cue sheet** is catalogued as an album, flagged **"disc ripped as one file"**, and an Editor can **split** it into per-track FLAC
files. The split is exact (cut at the sample), written beside the image, **proved** to join back into exactly the image, and only then is the image moved to the
Recycle Bin. Nothing is written in the album's folder if the proof fails.

Where you see it: the **Files** stage of an album's issues, an inline **Split** line showing the tracks the cue gives, and the Recycle Bin.

## How it works

### Detecting

A Release is a splittable disc image when it has **one FLAC** with a cue sheet beside it that names it (or is the only one in the folder) and gives two or more tracks. The check reads the folder and the cue
sheet, not the audio. A disc ripped to one file often has no tags; the cue's title, performer, date and genre place it (see the catalogue page).

### Cue sheets that are refused (with why, never guessed)

- it names **several audio files**, not one
- it has **no tracks**
- it has a **data track**
- a track has **no `INDEX 01`**
- audio **before track 1** (a hidden track), not supported yet
- tracks **aren't in order**, or a track starts past the end of the audio
- the audio **isn't CD audio** (16-bit, 44.1 kHz stereo), or can't be read

A refusal shows as "Cantella can't split it: …" on the album.

### The plan

A track runs from its `INDEX 01` to the next track's, the way AccurateRip and CTDB read a disc's table of contents, so a **gap before a track stays at the end of the previous
one** ("appended to previous track"). Cuts are at exact samples in a single pass.

### The preview

The Split line previews each track (number, title, length), the folder, and whether a Recycle Bin is set. If none is set, Cantella uses a `recycle-bin` folder inside its own data folder; an
Admin can choose another.

### Doing it

An Editor presses **Split**. A background job (in the tags queue, so it never runs while tags are being written to the same files):

1. writes `NN - Title.flac` files with tags from the cue into the image's folder (never overwriting: if any name exists, nothing is split);
2. **proves** the tracks: their audio, joined in order, hashes the same as the image's, else it removes them and says why;
3. moves the image to the **Recycle Bin**;
4. scans the folder, so the new tracks join the album and any rip log is placed on them.

A second press while queued adds nothing.

### After the split

The album keeps its identity (and links and locks). Cantella's rip log check now matches a whole-disc log to the tracks, in order, and verifies the joined audio against the log's
checksum (see Rip logs). The image's old track is removed from the track list. Searches that were turned down on track count are made again.

## Examples

- **Overkill – Horrorscope**: one FLAC, a cue, an EAC "Selected range" log. Split into 11 tracks; the log is placed and verifies (CRC E957997D); the album links to MusicBrainz and Discogs by catalogue number AMCY-287.
- **A double-album image with two files named in the cue**: refused, "its cue sheet names 2 audio files, not one".

## Corner cases

| Case | What happens | Test |
|---|---|---|
| Cue read: tracks, starts, disc tags | Yes | ✅ `splitting_test` |
| Gap before a track | Stays with the previous track | ✅ `splitting_test` |
| Unsupported cue sheets | Refused with why | ✅ `splitting_test` |
| Each track exactly its samples, with tags | Yes | ✅ `splitting_test` |
| Never overwrites | Yes | ✅ `splitting_test` |
| Track checksums equal the image's slices | Yes | ✅ `splitting_test` |
| Flagged; tracks from the cue | Yes | ✅ `splitting_flow_test` |
| No Recycle Bin set | Default folder used; won't start otherwise | ✅ `splitting_flow_test` |
| Split writes, proves, recycles, clears the flag | Yes | ✅ `splitting_flow_test` |
| Second press queues nothing more | Yes | ✅ `splitting_flow_test` |
| Album survives a cleanup between recycle and rescan | Yes | ✅ `splitting_flow_test` |
| Album lists only the tracks afterwards | Yes | ✅ `splitting_flow_test` |
| Viewers | Don't see it | ✅ `disc_image_live_test` |
| Line shows cue tracks; needs a Bin | Yes | ✅ `disc_image_live_test` |
| Untagged image placed by cue | Yes | ✅ `files_outside_catalogue_test` |
| Log verifies after the split | Yes | ✅ `rip_verification_test` |
| Proof fails (tracks differ from image) | Tracks removed; nothing recycled | ❌ |
| Disk full halfway | Not specified | ❌ |
| Image is not FLAC (WAV, APE) | Not detected; APE unsupported | ❌ |
| Several discs' images in one folder | Not specified | ❌ |
| `INDEX 00` pregap handling | Gap kept with previous track | ◐ gap test covers `INDEX 00`/`01` shape only |
| Cue with `REM` genre/date; non-UTF-8 cue | Read; encoding handling unspecified | ❌ |
| Hidden track before track 1 | Refused | ◐ in the refusal list; not individually asserted |

## Tests

`splitting_test`, `splitting_flow_test`, `cantella_web/live/disc_image_live_test`, `files_outside_catalogue_test`, `rip_verification_test` (split rips).

## Gaps

1. **The proof failing** is the safety guarantee (the image is never recycled unless tracks equal it) and has no test that forces a failure.
2. **Non-FLAC images** (WAV, APE) and **hidden tracks** aren't split; the first is only detected for FLAC, and there's no plan for APE.
3. **Cue encodings**: cue sheets in legacy encodings (Latin-1, Shift-JIS) aren't tested.
4. **Multiple images in one folder** (a box set ripped as image-per-disc) is unspecified.
5. **Gaps**: a pregap handled as a separate track (prepended) isn't an option.
