---
title: Feature reference
description: Every Cantella feature by area, with how it works, examples, corner cases and what's tested.
---

This is the exhaustive reference: one page per area of Cantella, written from
the code as it runs now. The guides under **Using Cantella** teach; these pages
**specify**. Use them to check that a feature behaves the way you think it does,
that it is tested, and where it isn't.

## How each page is laid out

| Section | What's in it |
|---|---|
| **What it does** | The feature in a paragraph, and where you see it in the app. |
| **How it works** | The rules, in the order Cantella applies them. |
| **Examples** | Concrete cases, mostly from real libraries. |
| **Corner cases** | A table of the awkward situations, what Cantella does, and whether a test covers it. |
| **Tests** | The test files that cover the area and what each proves. |
| **Gaps** | Behaviour that is untested, unclear, or missing, so you can decide what to fill. |

## Reading the coverage marks

| Mark | Meaning |
|---|---|
| ✅ | A test checks this behaviour directly. |
| ◐ | Part of it is tested, or it's only exercised indirectly. |
| ❌ | No test. The behaviour comes from reading the code. |

## Areas

- [Library, Storage Roots and scanning](/Cantella/reference/library-and-scanning/)
- [The catalogue: artists, albums, tracks and grouping](/Cantella/reference/catalogue-model/)
- [Tags: editing, writing, history and undo](/Cantella/reference/tags/)
- [Linking to MusicBrainz and Discogs](/Cantella/reference/linking/)
- [Suggested values, the main source and policies](/Cantella/reference/suggested-values/)
- [Issues, stages and Needs attention](/Cantella/reference/issues-and-stages/)
- [Rip logs and verification](/Cantella/reference/rip-logs/)
- [Disc images and splitting](/Cantella/reference/splitting/)
- [Box sets](/Cantella/reference/box-sets/)
- [Recycle Bin](/Cantella/reference/recycle-bin/)
- [Integrity, backups and export](/Cantella/reference/safekeeping/)
- [Renaming and Naming Patterns](/Cantella/reference/renaming/)
- [Conversion and Copies](/Cantella/reference/conversion/)
- [ReplayGain](/Cantella/reference/replaygain/)
- [Artwork](/Cantella/reference/artwork/)
- [Acquisition: Wanted and Download Rules](/Cantella/reference/acquisition-finding/)
- [Acquisition: import, failures, upgrades](/Cantella/reference/acquisition-importing/)
- [Discover and Gaps](/Cantella/reference/discover/)
- [AcoustID](/Cantella/reference/acoustid/)
- [Your Discogs and the Discography](/Cantella/reference/your-discogs-and-discography/)
- [Overview, search and smart views](/Cantella/reference/overview-search/)
- [Activity, jobs and rate limits](/Cantella/reference/activity-and-rate-limits/)
- [Users, roles and sign-in](/Cantella/reference/users-and-access/)
- [Gaps: the to-do list](/Cantella/reference/gaps/)

The **Gaps** page gathers every area's gaps into one to-do list, ranked by how much each matters.
