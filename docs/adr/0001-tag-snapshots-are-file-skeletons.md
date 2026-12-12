# Tag snapshots are file skeletons keyed by an audio-payload hash

A tag snapshot stores every non-audio byte of a file, in order: tag blocks, embedded art and container structure, including the MP4 sample tables. It also stores a SHA-256 of the audio payload. It does not store a list of parsed tag fields. Restoring puts that skeleton back around the file's current audio, and is only allowed when the current audio-payload hash matches the snapshot's. This gives byte-identical recovery of tags we don't understand (spec §6), with no tag-writing tool involved. The audio-payload hash survives tag edits, so it also tells "the tags changed" apart from "the audio changed" (spec §6, §8). The whole-file hash cannot do that.

Validated on 130 real FLAC/MP3/M4A files and on edits by mutagen and TagLib, including edits that grew the metadata past the padding and moved the audio. See issue #1 and the `prototype/tag-io-spike` branch.

## Considered options

- **Snapshot parsed fields only:** loses unknown and format-specific data, so it can't meet "never sacrifice recoverability".
- **Copy the whole file on every write:** simple, but it stores the audio again for every version. Kept as a fallback for formats we can't split.

## Consequences

- Each supported format needs its own container splitter, written in Elixir and kept apart from the tag writer.
- **Ogg Vorbis/Opus** can't use raw audio bytes: growing the comment header renumbers and re-checksums every later page. It needs a packet-level audio hash and re-pagination on restore. `tag_snapshots_test` checks it for both.
- Snapshots cost about 50–350 KB per file per version, mostly embedded art. Content-addressing the skeleton parts is the expected mitigation.
- Parsed tag values are still stored separately for diffs and the UI; they are a view, not the recovery copy.
