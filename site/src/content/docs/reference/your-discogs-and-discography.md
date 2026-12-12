---
title: "Your Discogs and the Discography"
description: Comparing your Discogs collection and wantlist with the library, and the checklist of what an artist released.
---

## What it does

Set your Discogs username in **Your settings** and **Your Discogs** shows your **Collection** and **Wantlist** against the library. Separately, each linked artist's **Discography** is a checklist of what they released, with how you own each item.

## How it works

### Your Discogs (read only)
- Read with the app's Discogs token under the username you give. **Cantella never changes your Discogs account**, and never touches files because of it. Fetched **daily** or on **Refresh now**; kept as last fetched, so what leaves Discogs leaves Cantella on the next fetch. Each user has their own.
- Copies of one release are **one item** with all their folders. Long box-set titles are handled.
- A private collection or unknown username reads as **nothing, with the reason shown**. Discogs not answering changes nothing and the job waits. A username is checked when set; an empty one forgets the account and everything read with it. Discogs must be connected by an Admin first.
- **Status** is compared on hard evidence only: **same edition** (a Release linked to exactly that Discogs release, directly or through MusicBrainz), else **same album** (a Release linked to or tagged with its Master, or another edition of its Release Group), else **none**. Titles never count, nor do Uncatalogued Releases. The collection puts what isn't here first; the wantlist puts what is.
- A **download** (digital) can't be ripped, so it reads like the wantlist does.
- Filter by status, and the collection by folder.

### The Discography checklist
- Every official item of a linked artist, by kind (kinds come from formats; "live" from the title). Discogs and MusicBrainz items for the same album are **one entry**.
- Ownership shows by colour, by how you hold it (rip, shelf, none). An edition with no owner of its own takes its Release Group's.
- **Match to…** and **Not on Discogs** are remembered. **Not interested** is each user's own. Viewers can mark Not interested but can't match or refresh. An unlinked artist has no checklist.
- A refresh only asks about **new Masters**; links older than a week are refreshed.
- **Want** (one, several together, or a whole artist's missing albums of the kinds counted) and **Manual search** appear once Acquisition is set up. Wanted items show on the Wanted page and can be un-wanted.
- A version's own page shows details, tracks and your copies. An Uncatalogued Release never counts as owned.

## Examples

- You own *Horrorscope* on CD on Discogs and ripped it: the collection shows "in the library"; an LP you only own on Discogs shows "not ripped yet".
- A Discogs master and a MusicBrainz release group for one album appear as one checklist line.

## Corner cases

| Case | What happens | Test |
|---|---|---|
| Every page fetched, copies as one item | Yes | ✅ `discogs_collection_test` |
| Box set with long title | Fits | ✅ `discogs_collection_test` |
| Removed from Discogs → removed here | Next fetch | ✅ `discogs_collection_test` |
| Discogs down | No change, job waits | ✅ `discogs_collection_test` |
| Private / unknown username | Nothing, says why | ✅ `discogs_collection_test` |
| Empty username forgets account | Yes | ✅ `discogs_collection_test` |
| Each user has their own | Yes | ✅ `discogs_collection_test` |
| Daily fetch | Yes | ✅ `discogs_collection_test` |
| Same edition through MusicBrainz link | Matches | ✅ `your_discogs_live_test` |
| Uncatalogued never counts | Yes | ✅ `your_discogs_live_test` |
| Without a username, sent to Your settings | Yes | ✅ `your_discogs_live_test` |
| Checklist by kind; owned shown | Yes | ✅ `discogs_checklist_test` |
| Match to / Not on Discogs remembered | Yes | ✅ `discogs_checklist_test` |
| Not interested per user | Yes | ✅ `discogs_checklist_test` |
| Only new Masters asked on refresh | Yes | ✅ `discogs_checklist_test` |
| Viewer can't match or refresh | Yes | ✅ `discography_live_test` |
| Want one/several/all; un-want | Yes | ✅ `discography_live_test` |
| Wantlist items you could Want in Cantella | **Want**, when the artist is in the library | ✅ `your_discogs_live_test` |
| Folder filter on wantlist | N/A | ❌ |

## Tests

`discogs_collection_test`, `discogs_checklist_test`, `discogs_completionist_test`, `merged_discography_test`, `discography_live_test`, `your_discogs_live_test`.

## Gaps

- A wantlist item by an artist who isn't in the library can't be Wanted until they're added.
- It only reads; adding what you rip back to your Discogs collection isn't built.
