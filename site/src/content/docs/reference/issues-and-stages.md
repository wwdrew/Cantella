---
title: "Issues, stages and Needs attention"
description: What "done" means for an album, the three stages it works through, and the Overview's health score and Needs attention list.
---

## What it does

Cantella's job is to get every album to **done**, and done means **its page raises no issues** (ADR-0015). Issues are grouped into three **stages** worked in order,
because each depends on the one before. The Overview adds two library-wide views: a **health score** and a **Needs attention** list of everything that
wants a person.

Where you see it: an album's page (issue chips and the stage strip), an artist's or album's **Issues** tab, **Overview** (`/`), **Metadata** (health and
completeness) and the sidebar.

## How it works

### The three stages

| Stage | Question | Issues |
|---|---|---|
| **1. Files** (shape) | Are these the right files, grouped correctly? | Files in its folder that can't be read; a disc ripped as one file that a cue sheet can split; other Releases that may be the same album; rip check problems |
| **2. Tags** | Are the tags right? | Not linked to MusicBrainz or Discogs yet; links that disagree with the tags or the rip log; track tags a source would fill or change; locked values the files no longer match; tag changes waiting to be written; and any **fields to fix** |
| **3. Finishing** | What's built from the tags? | Files not named by the Naming Pattern; files that can't be named yet (no track number); artwork problems; ReplayGain missing or out of date |

A later stage's issues are still listed, marked **"waits for X first"**, and aren't put forward as the next thing to do. The release's current stage is the first one with
something to do. Rip checks sit in Files because a bad rip means re-ripping before tagging is worth doing. Every stage counts towards done; Finishing isn't optional, it's last.

**Linking.** "Not linked yet" is an issue only when **no source** is linked (an edition, an album, or a Master) and at least one source is configured. One source
linked is enough; the other **stands in or fills gaps** (see Suggested values). A link in conflict also counts as present for this check.

**Viewers** don't see problems only an Editor can act on (disc image, track tags, linking, grouping), nor the fixes.

### Fixing in place

Most issue lines open **in the row**: set a field across the whole artist or album, settle a link conflict, answer "same album?", choose an edition ("None of these"), keep or put back
a locked value, preview and write track tags, rename files, read rip logs again. You don't leave the page (the app prefers inline fixes over separate preview screens).
"How many things to fix" totals fields plus problems.

### Overview

The Overview shows what's in the library (present files; missing ones counted apart) and a **Needs attention** list. Each item links to a filtered list and shows the first few
examples then "N more". An item appears only when its count is above zero:

| Item | Meaning |
|---|---|
| Missing audio files | A scan no longer finds them; history kept |
| Unreadable audio files | Details couldn't be read |
| Audio changed | Same path, different audio; waiting for review |
| Possible moves | A new file that may be a missing one, for a person to decide |
| Duplicates | Files of a Track held more than once as the same type |
| Files in the wrong library | A root holding the other kind |
| Files in no album | No album tag (reason shown: no tags at all, or no album tag) |
| Interrupted renames | A rename that didn't finish |
| Artwork problems | See Artwork |
| Rip problems / unread logs / Audio differs from its rip log / other rips disagree | See Rip logs |
| Upgraded downloads, Recycle Bin waiting, downloads needing a person | See Acquisition and Recycle Bin |
| ReplayGain missing / out of date | See ReplayGain |
| Copies | Releases held in several file types |
| No snapshot | Files with no Tag Snapshot |
| Scan problems | Folders or files a scan couldn't read |
| Plus: unwritten Tag Changes, changed locks, edition searches and Artist candidates waiting, grouping disagreements, conflicts to settle | See their pages |

The list loads asynchronously and reloads after a burst of changes (once, then once more after a cool-down).

### Health score

Each Release passes or fails each check that applies to it; its score is the share it passes, and the library's score is the average (0–100). Checks:
**tags** (every Track has a title, artist and number; the Release has a date, genre and album artist), **links** (linked to a MusicBrainz **and** a Discogs release),
**artwork**, **ReplayGain** (unless switched off) and **rips** (no file differs from its log, for Releases with logs). Uncatalogued Releases skip the links check.
Each failing check links to the Releases that fail it. Nothing is stored; it reads from what the other checks hold.

### Completeness

**Metadata** also counts, for each field, which Releases **lack** it and, for fields held in every file, which hold it **differently from file to file** (mixed). It reads tags as they are on disk.
Track fields count a Release when any Track lacks it. Each count links to the Releases it covers.

### Duplicates

Files holding a track already there in the same format and quality are a **Files** issue on the album. It only points them out; other formats of
a track aren't duplicates. Test: `duplicate_issues_test`.

### Tracks missing from an album

A **Files** issue when the linked edition lists tracks no present file holds. With only the album linked, the shortest edition Cantella has seen
decides. Releases that are parts of one album in one album folder are counted together; an edition shared by differently titled Releases (a box
set) says nothing; a whole disc not held is one line, unless its songs are all held anyway; with no track list, nothing is said. Tracks are matched by recording, then title, then place, so retitled tracks don't count and a bonus
track doesn't hide a gap. **This is all I have** (Editors) quiets it until something else goes missing; the album page offers **Undo**. The
Overview counts these albums and links to them. A DVD or bonus disc you never ripped shows as missing until accepted. Tests: `missing_tracks_test`,
`missing_tracks_live_test`.

## Examples

- **Horrorscope after a split.** Files: nothing. Tags: not linked until MusicBrainz is linked; once it is, Discogs stands in or fills, and issues clear. Finishing: file names and ReplayGain.
  The page says "waits for Files first" on rename until the rip and split are done.
- **A Release with a bad rip and no links.** The first thing to do is the rip; the link and tag issues are listed but dimmed.

## Corner cases

| Case | What happens | Test |
|---|---|---|
| Each Release with something wrong; fields and problems together | Listed; clean Releases omitted | ✅ `issues_test` |
| Renaming waits until tags are done | Stage order | ✅ `issues_test`, `issues_fixes_live_test` |
| Drilling to one Release | Only its issues | ✅ `issues_test` |
| Viewers don't see editor-only problems | Hidden; strangers see nothing | ✅ `issues_test`, `issues_live_test` |
| One source linked is enough | No "unlinked" issue | ✅ `issues_fixes_live_test` |
| Link conflict settled in its line | Yes | ✅ `issues_fixes_live_test` |
| Edition candidates; "None of these" | Shown; settles it | ✅ `issues_fixes_live_test` |
| Same album? answered inline | Yes | ✅ `issues_fixes_live_test` |
| Changed lock: keep or put back | Previewed, then written | ✅ `issues_fixes_live_test` |
| Rip problems; re-read from the line | Yes | ✅ `issues_fixes_live_test` |
| Track tags previewed then written | Yes | ✅ `issues_fixes_live_test` |
| Fix a field across the Artist | Shows in every card | ✅ `issues_live_test` |
| Rename from a card, without leaving | Yes | ✅ `issues_live_test` |
| Library naming pattern saved in a card | Files follow | ✅ `issues_live_test` |
| Cards' lines open independently | Yes | ✅ `issues_live_test` |
| Empty library message | Shown | ✅ `overview_live_test` |
| Health score and link to fixes | Yes | ✅ `overview_live_test`, `health_test` |
| No Releases: no score | Yes | ✅ `overview_live_test` |
| First few files of each problem then "N more" | Yes | ✅ `overview_live_test` |
| Live update on scan; bursts reload once | Yes | ✅ `overview_live_test` |
| Wrong-library message | Says what to do | ✅ `overview_live_test` |
| Health: uncatalogued skip links; ReplayGain off removes check | Yes | ✅ `health_test` |
| Completeness counts missing and mixed | Yes | ✅ `metadata_live_test` |
| Stage with no issues skipped as "current" | Yes | ◐ `issues_test` stage test |
| Overview "Needs attention" every item | Each listed | ◐ some items tested (rips, wrong library), many not |
| Health "links" passes with one source | Yes | ✅ `health_test` |
| Issue counts for very large artists (hundreds of Releases) | Slow? | ❌ |

## Tests

`issues_test`, `cantella_web/live/issues_live_test`, `issues_fixes_live_test`, `issues_artwork_live_test`, `overview_live_test`, `metadata_live_test`, `catalogue/health_test`, `catalogue/completeness_test`.

## Counting what's left

The Overview shows how many albums wait at **Files**, **Tags** and **Finishing**, and how many are done. Each album counts once, at the first
stage it still needs work in. It takes minutes on a big library, so it is counted in the background every three hours and on **Count again**.

## Gaps

1. **Overview items**: most Needs attention entries are only tested for a few kinds (rips, wrong library). Missing, unreadable, audio changed, duplicates, copies and scan problems have no individual test.
2. **Performance** of issue counting for an artist with hundreds of Releases is untested.
3. **Finished this week** is worked out from one count to the next (every three hours), so an album fixed and broken again in between doesn't show.
