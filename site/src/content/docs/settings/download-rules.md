---
title: Download Rules
description: Quality, Release and Metadata Profiles.
---

**Settings → Download Rules** (Admin). What a search result must be to be
grabbed, and which is best, as Lidarr's profiles. The library uses one of each;
an artist can use others on their page.

- **Quality Profile**: formats in order of preference (best first), with a
  **cutoff** where Cantella stops looking for better. Albums held below the
  cutoff appear under *Wanted → Cutoff Unmet*.
- **Release Profile**: words that are **required** (must have one of), **refused**
  (must not have), and **preferred**, one per line as `word = score`, which raise
  or lower a result's rank.
- **Metadata Profile**: which kinds of release count (albums, EPs, singles…),
  which decides what's in a Discography and what's Wanted.
- **Preferred source**: between results that are otherwise equal, after quality
  and preferred words and before seeders or a Soulseek user's free slot and
  queue.

Create, edit and delete profiles, and choose **Use for the library** for each
kind. Results the rules turn down are still shown in Manual search, with the
reason.
