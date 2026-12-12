---
title: "Conversion and Copies"
description: Making lossy or alternative-format copies of lossless releases into another Storage Root, and keeping them up to date.
---

## What it does

**Conversion** makes **Copies** of a Release in another format (for the car, a phone, a server that can't play FLAC), written into another Storage Root, named by that root's Naming Pattern. Your
lossless originals are never touched. A Copy and its original are the same Release in Cantella: **Copies** are different file types of one Track, so the album shows both and the library
stays one catalogue (the lossless/lossy split lives in separate roots, see Library).

Where you see it: an album's **Convert** page (`/releases/:id/convert`), **Convert many** (`/releases/convert`), an artist's Releases, **Conversions** and **Copies** (`/conversions/...`), Needs attention (out-of-date Copies),
and **Settings → Conversion** (Admin).

## How it works

### Formats

| Format | Notes | Default quality |
|---|---|---|
| **AAC (.m4a)** | Best encoder the ffmpeg has: Apple AudioToolbox (true VBR), else Fraunhofer FDK (VBR), else ffmpeg's own AAC (fixed bitrate; its VBR is experimental) | AudioToolbox: true VBR level 64, 256 kbps ceiling · FDK: VBR 4 · built-in: 160 kbps |
| **Opus** | `libopus` | 128 kbps, VBR on |
| **MP3** | `libmp3lame` | VBR quality 2 (320 ceiling) |
| **ALAC (.m4a)** | Lossless | none |
| **FLAC** | Lossless | compression 5; optional **reduce** to 16-bit 44.1 kHz *only* when the source is above that, never raised |

Settings (**Admin**): the **ffmpeg** to use (a path or a name on PATH; must really be an ffmpeg; the stock Debian build has only the built-in AAC, so point Cantella at another build for AudioToolbox or FDK), each
format's quality (**out-of-range values refuse the whole change**), and **how many Copies are made at once** (1–32; default one fewer than the cores). **Reset** returns every format to defaults. Formats whose encoder the ffmpeg lacks are shown missing.

### The plan

For a Release and a destination Storage Root and format, the plan lists each file's Copy with **from → to**, the action, and the bytes, plus notices, free space and tags **not carried**. Rules:

- A **lossless** original is **converted**, unless it's already in that format **at or under** its quality.
- A **lossy** original is **copied as it is**: converting lossy to another lossy format only loses more.
- Named by the **destination root's** Naming Pattern.
- **Nothing is overwritten.** A name taken by a file on disk, a missing file, or another file in the plan is skipped with why; a file already holding this original's Copy is "Already converted".
- Into the originals' **own root**: every file is skipped with why (Copies need another root); with only one Storage Root the page says so.

### Making a Copy

Each Copy is written to a **hidden name** beside its destination (scans skip hidden files) and **linked into place only when complete**, which fails rather than overwrite anything that appeared meanwhile. A converted Copy is encoded **without the original's tags**, then gets its tags and its **front cover** (shrunk to the format's embedded size). A copied one is the original exactly. The folder's images come along, never over a file already there.

**Tags**: between Vorbis comments (FLAC → FLAC/Opus) every tag is copied as it is. Across formats, the editable fields go through the tag writer's Profile and common extras (script, ASIN) are named as Picard names them; anything else is named in the preview as **not carried**.
**ReplayGain** is carried only lossless → lossless; a lossy encode changes levels.

### Many at once

Select Releases (or an Artist's Releases), convert them together as one **batch**, and **cancel** what's left: Copies not yet started aren't made, the one being encoded finishes, and what was made is scanned in as usual.

### Keeping Copies up to date

Each Copy's latest record says what its original was when it was made. **Nothing happens to a Copy by itself.** States:

| State | Meaning | What you do |
|---|---|---|
| `tags` | The original's tags or cover changed | **Update Copies**: brings tags and cover in line as a Tag Change, without encoding again |
| `audio` | The original's audio changed (a better rip) | Converted again, replacing the Copy in place |
| `settings` | Made with quality settings that have since changed | Not a problem; converted again only if you ask |
| `original_gone` | Original missing or deleted | Left as it is |
| `current` | Nothing to do | — |

A run left running by a restart is queued again at startup. A made Copy is linked to the Audio File a scan finds at its path, so it stays linked when renamed.

## Examples

- **Make an Opus travel library.** Add a lossy Storage Root, pick Opus 128, select all Releases by an artist, preview (bytes and free space shown), convert, watch progress, cancel the rest if the disk fills.
- **You fixed tags on the FLAC.** Needs attention lists the Copy as out of date; *Update Copies* rewrites its tags and cover only.

## Corner cases

| Case | What happens | Test |
|---|---|---|
| Stock ffmpeg: only built-in AAC | Others shown missing | ✅ `conversion_test` |
| AAC uses the best encoder | Yes | ✅ `conversion_test` |
| Only a real ffmpeg, only by an Admin | Enforced | ✅ `conversion_test` |
| Quality defaults, changes, out of range refused | Yes | ✅ `conversion_test` |
| Concurrency default and override | Yes | ✅ `conversion_test` |
| ffmpeg options for each format | Yes | ✅ `conversion_test` |
| Valid ISRC carried to AAC | Yes | ✅ `tags_test` |
| Unwritable value named, not dropped | Yes | ✅ `tags_test` |
| Vorbis to Vorbis copies every tag | Yes | ✅ `tags_test` |
| Preview, convert, watch | Yes | ✅ `release_convert_live_test` |
| Into the same root: skipped with why | Yes | ✅ `release_convert_live_test` |
| Only one root | Says Copies need another | ✅ `release_convert_live_test` |
| Many at once; cancel what's left | Yes | ✅ `release_convert_live_test` |
| Artist's Releases from its page | Yes | ✅ `release_convert_live_test` |
| Viewers can't convert | Enforced | ✅ `release_convert_live_test` |
| Needs attention leads to Copies; updated | Yes | ✅ `copies_live_test` |
| Lossless already in format at/under quality | Skipped | ◐ planner logic untested directly |
| Lossy original copied as is | Yes | ◐ via LV test |
| FLAC reduce never raises | Per `encoder_args` | ◐ options test |
| Name taken on disk / in plan | Skipped | ◐ rename tests share logic |
| Upkeep states (tags, audio, settings, original_gone) | As described | ❌ no direct test of `Upkeep` |
| Hidden-name write, atomic link, refusing to overwrite | As described | ❌ |
| Cover shrinking to the format's embedded size | Yes | ❌ |
| Free-space shortfall | Shown | ❌ |
| Restart mid-conversion | Queued again | ❌ |
| ALAC/Opus/MP3 round trips play | Not tested; ffmpeg flags only | ❌ |
| Cancelling an in-flight encode | Finishes | ❌ |

## Tests

`conversion_test`, `conversion/tags_test`, `cantella_web/live/release_convert_live_test`, `copies_live_test`.

## Gaps

1. **Upkeep** (keeping Copies current) has no direct tests, only a Needs attention flow.
2. **The atomic write** (hidden name then link, never overwriting) and **restart recovery** aren't tested.
3. **Planner rules** (already in format, lossy copied as-is, free-space shortage) are exercised only through the page.
4. **Encoded output** isn't checked: nothing verifies the Copy has the right duration, tags and cover beyond what ffmpeg flags are built.
5. **Cover resizing** isn't tested.
