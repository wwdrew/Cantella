# PROTOTYPE: tag I/O spike (throwaway)

**Question:** For FLAC, MP3 and M4A, can we (1) capture the complete tag state byte-exactly, (2) restore it to a byte-identical file, and (3) hash the audio independently of tags? Which tool should own tag writing?

**Answer:** Yes to all three, via the *skeleton* model below. Pure Elixir owns snapshots, audio hashing and restore. **mutagen** should own tag reading and writing.

## The skeleton model

Each file is split into **audio payload** and **skeleton** (everything else, in order):

| Format | Audio payload | Skeleton |
|---|---|---|
| FLAC | frames after the last metadata block | `fLaC`, all metadata blocks (STREAMINFO, VORBIS_COMMENT, PICTURE, SEEKTABLE, PADDING…), any leading ID3 or trailing ID3v1/APE |
| MP3 | everything between the leading ID3v2 tag(s) and the trailing ID3v1/Lyrics3v2/APEv2 tags | those tags |
| M4A | `mdat` payload(s) | every other atom (`ftyp`, `moov` with sample tables and `ilst`, `free`…), plus `mdat` headers |

- **Snapshot** = skeleton bytes + layout + SHA-256 of the audio payload.
- **Restore** = put the skeleton back around the current file's audio. Only allowed when the current audio hash matches. The result is byte-identical to the original, with no tag tool involved.
- **Audio-payload hash** stays the same across tag edits, so it separates "the tags changed" from "the audio changed" (spec §6, §8).

## Results (examples/ library: 98 FLAC, 18 MP3, 14 M4A)

- `survey.exs`: all 130 files parse; skeleton + audio reassembles every one exactly.
  - Skeleton size per file: FLAC median 74 KB (max 766 KB with art), MP3 336 KB (embedded art), M4A 58 KB.
- `edit_test.exs`: edits made by each tool (title + custom tag) on copies:

| | FLAC | MP3 (ID3v2.2 sources) | M4A |
|---|---|---|---|
| **mutagen** | audio untouched, nothing lost, restore exact | audio untouched, nothing lost, restore exact; **upgrades v2.2 → v2.4** | audio untouched, nothing lost, restore exact |
| **TagLib** (C API) | same as mutagen | same, but **also appends an ID3v1 tag** | same as mutagen |
| **ffmpeg** `-c copy` | drops SEEKTABLE, GENRE, COMMENT | **changes the audio bytes and the decoded audio**; drops TCOM, TPOS, COMM | drops every iTunes tag, rewrites the encoder field |

- Forced growth (200 KB tag, past the padding), moving the audio about 200 KB in all three formats: audio bytes still identical, restore exact, edited files still decode. For M4A the tools rewrote `stco` correctly, and restoring the original skeleton puts back the original offsets.

## Tool verdict

- **mutagen: owns read/write.** It preserved everything in every format, doesn't add ID3v1, gives explicit control over the ID3 version, and is the library MusicBrainz Picard is built on. Integration: a long-lived Python port speaking JSON over stdio. The image cost is Python plus mutagen (pure Python, no native deps).
- **TagLib: not chosen.** Its write quality is equivalent, but the C API gives no control over ID3v1 or the ID3 version. The C++ API does, but then we'd own a compiled port binary. A NIF is off the table: a crash in it takes down the whole BEAM.
- **ffmpeg/ffprobe: read technical info only. Never write tags.**
- **exiftool: out.** It can't write FLAC or ID3 tags.
- **Pure Elixir writing: not now.** Splitting and inventory took about 300 lines and work well, but rewriting ID3 and MP4 sample tables is a large correctness surface.

## Open questions / not covered

- **ID3 version on write.** Every tool upgrades v2.2 to v2.3 or v2.4; snapshots keep the original. Which version should we write: v2.4 (better Unicode and multi-value) or v2.3 (wider compatibility with older Windows and players)? Probably a setting.
- **Ogg Vorbis/Opus: untested (no samples).** Ogg pages carry sequence numbers and CRCs, so growing the comment header renumbers *every* later page. The audio *bytes* change even though the audio packets don't. That needs a packet-level audio hash and re-pagination on restore.
- **Snapshot storage.** Skeletons are about 50–350 KB per file per version, mostly embedded art. Content-addressing the skeleton parts (art especially) would deduplicate across versions and albums.
- WAV/AIFF (ID3 inside RIFF chunks) are not covered.

## Running

```sh
python3 -m venv $SCRATCH/venv && $SCRATCH/venv/bin/pip install mutagen
cc -O2 taglib_edit.c -I/opt/homebrew/include -L/opt/homebrew/lib -ltag_c -o $SCRATCH/taglib_edit
elixir survey.exs ../../examples
elixir edit_test.exs ../../examples $SCRATCH   # edits copies in $SCRATCH/work, never the originals
```
