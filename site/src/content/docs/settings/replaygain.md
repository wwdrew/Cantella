---
title: ReplayGain
description: Loudness measurement settings.
---

**Settings → ReplayGain** (Admin).

- **Measure Releases**: measure each Release's files in the background
  (ReplayGain 2.0: EBU R128 loudness against −18 LUFS, with true peaks). A
  Release's files are measured in sets, one per kind of file and Storage Root,
  and the album is the whole set across discs. Measuring only reads files.
- **Write Sound Check to AAC and ALAC**: Apple's own levelling tag, which Apple
  players read instead of ReplayGain.
- **Measurements at once**: 1 to 32.

Tags change only when you approve a write in
[Metadata → ReplayGain](/Cantella/using/metadata/#replaygain).
