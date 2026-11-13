# mutagen reads and writes tags, run as a Python port process

Tag values are read and written by mutagen, in a long-lived Python process the app talks to over a port with JSON on stdio. Elixir does not write tags itself. In the spike, mutagen preserved every tag in FLAC, MP3 and M4A, never touched audio bytes, doesn't add ID3v1 tags, and lets us choose the ID3 version. It is the library MusicBrainz Picard is built on. The cost is Python plus mutagen in the production image (pure Python, no native dependencies).

ID3 tags are written as **v2.4** by default. Older v2.2 and v2.3 tags are upgraded on write, because no current tool writes v2.2. The original stays recoverable through the snapshot (ADR-0001), and the write preview shows a non-blocking notice when the tag format or version will change.

## Considered options

- **TagLib:** wrote tags as well as mutagen, but its C API silently adds an ID3v1 tag to MP3s and can't choose the ID3 version. The C++ API would mean owning a compiled helper binary, and a NIF is ruled out because a crash takes down the whole BEAM.
- **ffmpeg `-c copy`:** changed MP3 audio bytes and dropped tags in every format. Used for technical info (ffprobe) only.
- **exiftool:** can't write FLAC or ID3 tags.
- **Pure Elixir writer:** reading and splitting worked well in the spike, but rewriting ID3 frames and MP4 sample tables is a large correctness surface to own.
