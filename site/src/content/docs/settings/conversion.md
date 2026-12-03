---
title: Conversion
description: ffmpeg and the quality of each target format.
---

**Settings → Conversion** (Admin; others can view). How Copies in other formats
are encoded.

- **ffmpeg**: the path or name of the ffmpeg to use. The image's stock ffmpeg
  has only ffmpeg's own AAC encoder (a fixed bitrate). A build with Apple
  AudioToolbox or Fraunhofer FDK AAC gives true VBR AAC. The best encoder found
  is used, and the page says which. **Check again** after changing it.
- **Encodes at once**: 1 to 32 conversions in parallel.
- **Quality** for each target: **Opus** (kbps; VBR or CBR), **AAC** (VBR mode,
  or a bitrate), **ALAC** (lossless, nothing to set), **FLAC** (compression
  level and an option to reduce hi-res to 16-bit/44.1 kHz). **Back to defaults**
  resets them.

Lossy files are never converted to another lossy format, and nothing is ever
raised above its source: those are copied as they are.
