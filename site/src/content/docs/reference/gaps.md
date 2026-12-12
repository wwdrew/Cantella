---
title: "Gaps: the to-do list"
description: Every gap found while writing the reference, gathered and ordered by what matters most.
---

Each area page ends with its own **Gaps**. This page pulls them into one list so you can choose what to fix, test or decide. The order is a judgement: contradictions with decisions first, then safety promises with no test, then missing features, then edge-case tests.

## 1. Behaviour that contradicts a decision

- **Health score vs "done"** ([Issues](/Cantella/reference/issues-and-stages/)): the health score's *links* check wants both MusicBrainz and Discogs, but ADR-0015 says one source is enough. An album can be done and still lower the score.
- **Locked fields as "your value"** ([Suggested values](/Cantella/reference/suggested-values/)): in ADR-0015, not built.
- **Library-wide stage counts** on the Overview: in ADR-0015, not built.

## 2. Safety promises with no test

- **Split proof failing** never recycles the disc image: no test forces a failure ([Splitting](/Cantella/reference/splitting/)).
- **Tag write failing mid-way** (disk full, permissions, killed process) ([Tags](/Cantella/reference/tags/)).
- **Atomic conversion write and restart recovery** ([Conversion](/Cantella/reference/conversion/)).
- **Ogg byte-exact restore** is recorded as untested in ADR-0001 ([Tags](/Cantella/reference/tags/)).
- **Concurrent edits, scans and moves**: two Editors on one Release, a scan during a rename, two moves to one destination ([Tags](/Cantella/reference/tags/), [Library](/Cantella/reference/library-and-scanning/)).
- **Cataloguing lock** against creating the same artist twice, and the **concurrent search lock** for Discogs ([Catalogue](/Cantella/reference/catalogue-model/), [Linking](/Cantella/reference/linking/)).

## 3. Features that aren't built, or are undecided

- **Restore from the Recycle Bin** in the app ([Recycle Bin](/Cantella/reference/recycle-bin/)).
- **Rip-log search** only looks in the release's own folders; no `Logs/` subfolder or `.txt` ([Rip logs](/Cantella/reference/rip-logs/)).
- **Formats not read**: `.wma`, `.ape`, `.dsf`/`.dff`; non-FLAC disc images can't be split ([Library](/Cantella/reference/library-and-scanning/), [Splitting](/Cantella/reference/splitting/)).
- **Naming functions** missing against Picard: `$set`, `$get`, `$rreplace`, `$substr`, `$title`, `$initials`, `$sortname` ([Renaming](/Cantella/reference/renaming/)).
- **Case-only renames** and long path limits ([Renaming](/Cantella/reference/renaming/)).
- **ReplayGain** for WavPack, WAV and AIFF ([ReplayGain](/Cantella/reference/replaygain/)).
- **Login throttling**, single sign-on, self-service password change ([Users](/Cantella/reference/users-and-access/)).
- **"Done" is not recorded**, so no "finished this week" list ([Issues](/Cantella/reference/issues-and-stages/)).
- **Your Discogs** can't Want a wantlist item.
- **Other Policies**: only one exists ([Suggested values](/Cantella/reference/suggested-values/)).
- **Pregap as its own track** when splitting; **several images in one folder** ([Splitting](/Cantella/reference/splitting/)).

## 4. Thin test coverage

- **Needs attention items**: missing, unreadable, audio changed, duplicates, copies, scan problems have no individual tests ([Issues](/Cantella/reference/issues-and-stages/)).
- **Recycle Bin** has no dedicated test file ([Recycle Bin](/Cantella/reference/recycle-bin/)).
- **Conversion Upkeep**, planner rules, encoded output and cover resizing ([Conversion](/Cantella/reference/conversion/)).
- **Acquisition timing**: Soulseek back-off, RSS, stall thresholds, the 7-day user exclusion, per-client seeding ([finding](/Cantella/reference/acquisition-finding/), [importing](/Cantella/reference/acquisition-importing/)).
- **Artwork** image formats, outages, read-only roots, and one flaky test ([Artwork](/Cantella/reference/artwork/)).
- **ReplayGain** edge measurements and the 1 dB boundary ([ReplayGain](/Cantella/reference/replaygain/)).
- **Rip logs**: EAC re-rips, setting limits, hidden track 0, retry timing, dBpoweramp insecure rips ([Rip logs](/Cantella/reference/rip-logs/)).
- **Linking**: malformed source answers, merged or deleted releases, unusual artist names, score thresholds ([Linking](/Cantella/reference/linking/)).
- **Text handling**: Unicode name comparison, Title Case, odd file names, exotic Unicode ([Catalogue](/Cantella/reference/catalogue-model/), [Suggested values](/Cantella/reference/suggested-values/), [Library](/Cantella/reference/library-and-scanning/)).
- **Discover, search, AcoustID**: sidebar count, global search grouping, missing `fpcalc` ([Discover](/Cantella/reference/discover/), [Overview](/Cantella/reference/overview-search/), [AcoustID](/Cantella/reference/acoustid/)).
- **Large or odd albums**: box sets of many discs, hidden tracks, track 0 ([Catalogue](/Cantella/reference/catalogue-model/)).
