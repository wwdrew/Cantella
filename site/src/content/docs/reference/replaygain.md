---
title: "ReplayGain"
description: Measuring loudness in the background, comparing it with your tags, and writing ReplayGain 2.0 (and Sound Check) when you ask.
---

## What it does

Cantella **measures** each Release's loudness in the background (ffmpeg's EBU R128 loudness and true peak against a **−18 LUFS** reference, i.e. ReplayGain 2.0), stores the result, and compares it
with what each file's tags say. Files whose ReplayGain is **missing or out of date** are listed; an Editor **writes** the measured values as an ordinary, previewable, undoable Tag Change.
Measuring only reads; nothing is written to files by the measuring itself.

Where you see it: an album's ReplayGain section, **Albums → ReplayGain** (`/releases/replaygain`), Needs attention, **Settings → ReplayGain** (Admin) and the Finishing stage of an album's issues.

## How it works

### Measuring

- A Release's files are measured in **sets**: one set per **kind of file per Storage Root** (its FLACs; its AAC Copies on the phone). The **album** values are over the whole set, **every disc together**.
- One ffmpeg pass measures each file alone and all of them joined; the last frame's metadata gives loudness to three decimals and true peak as a ratio.
- A set is measured again **only when its audio changes**, or when asked (**force**). A file ffmpeg can't read is an error recorded, not a crash.
- Measuring can be **switched off** (Admin); then nothing is measured and the Finishing check goes away. **How many sets are measured at once**: 1–32.
- Results are stored in the database; a sweep after scans looks for sets to measure.

### Comparing with tags

A set beside its files' tags is:

| Status | Meaning |
|---|---|
| **missing** | No ReplayGain, or only half of it |
| **outdated** | ReplayGain 1 (89 dB reference), or a gain more than **1 dB** from the measurement |
| **current** | Matches |
| **unmeasured** | Not measured yet |

AAC and ALAC with ReplayGain but no **Sound Check** count as missing it (when Sound Check is on).

### Tag spellings (as rsgain writes them)

| Format | Tags |
|---|---|
| FLAC, Ogg Vorbis | `REPLAYGAIN_TRACK_GAIN` (`-8.10 dB`), `REPLAYGAIN_TRACK_PEAK`, album equivalents, `REPLAYGAIN_REFERENCE_LOUDNESS` (`-18.00 LUFS`) |
| MP3, WAV, AIFF | the same names as `TXXX` frames |
| WavPack | the same names in APEv2 |
| M4A (AAC, ALAC) | `----:com.apple.iTunes:replaygain_*`, lower case |
| Opus | `R128_TRACK_GAIN` and `R128_ALBUM_GAIN` (RFC 7845), whole numbers in 1/256 dB against −23 LUFS, no peak |

Values are **read** in any case another tool used and **written** in these spellings, deleting the old ones. **Sound Check** (`iTunNORM`) is added to AAC and ALAC, derived from the track's ReplayGain as beets and Mp3tag derive it, unless switched off.

### Writing

**Write** (or **Write all** on the list) writes the measured values to the files whose tags are missing or out of date, **one Tag Change per Release**, undoable like any other. **Update Copies** writes only Copies' sets;
the Copies' own originals are handled separately. Copies of a lossy format don't inherit ReplayGain from the original; they're measured as their own set.

## Examples

- **A lossless album and its Opus travel Copy.** Two sets: the FLACs (−18 LUFS gains) and the Opus files (R128 whole-number gains against −23 LUFS).
- **A file with ReplayGain 1 from another tool.** Shown as outdated; writing replaces it with ReplayGain 2.0 and removes the old tags.

## Corner cases

| Case | What happens | Test |
|---|---|---|
| Loudness and true peak, track and album | Measured | ✅ `replay_gain_test` |
| File ffmpeg can't read | Error, not a crash | ✅ `replay_gain_test` |
| Per kind of file; album = all tracks of that kind | Yes | ✅ `replay_gain_test` |
| Measured again only on audio change or ask | Yes | ✅ `replay_gain_test` |
| Switched off | Nothing measured | ✅ `replay_gain_test` |
| Read any spelling; RG1 recognised; Opus R128 | Yes | ✅ `replay_gain_test` |
| Written per format; old spellings removed | Yes | ✅ `replay_gain_test` |
| Sound Check encoded and read back | Yes | ✅ `replay_gain_test` |
| Sound Check on AAC/ALAC only, only when on | Yes | ✅ `replay_gain_test` |
| AAC with RG but no Sound Check | Missing | ✅ `replay_gain_test` |
| Missing listed, written as Tag Change, undone | Yes | ✅ `replay_gain_test` |
| Half there is missing; MP3 gets TXXX | Yes | ✅ `replay_gain_test` |
| Copies' sets | Separate; Update Copies | ✅ `replay_gain_copies_test` |
| Page shows measurement beside tags; writes | Yes | ✅ `replay_gain_live_test` |
| List; write all | Yes | ✅ `replay_gain_live_test` |
| Needs attention | Yes | ✅ `replay_gain_live_test` |
| Switch off/on; how many at once | Yes | ✅ settings test |
| Only Admins | Enforced | ✅ settings test |
| Multi-disc album | Album over every disc | ◐ implied |
| Gain exactly 1 dB from measurement | Boundary not tested | ❌ |
| Files not 44.1 kHz stereo (mono, 96 kHz, 24-bit) | Measured by ffmpeg; no special test | ❌ |
| Silent track (−∞ LUFS) | Not specified | ❌ |
| Mixed-resolution album | Not specified | ❌ |
| Measuring huge files | Not specified | ❌ |
| WavPack, WAV, AIFF tags | Written and read back | ✅ `replay_gain/tags_test` |

## Tests

`replay_gain_test`, `replay_gain_copies_test`, `cantella_web/live/replay_gain_live_test`, `settings/replay_gain_live_test`.

## Gaps

1. **Formats**: the tag table covers FLAC, Ogg, MP3, M4A and Opus; WavPack (APE), WAV and AIFF aren't covered or tested.
2. **Edge measurements**: silent tracks, very short tracks, non-CD sample rates and mono files have no tests.
3. **The 1 dB rule** has no boundary test.
4. **Album gain across mixed formats in one folder** isn't specified.
