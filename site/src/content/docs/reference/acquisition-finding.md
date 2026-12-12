---
title: "Acquisition: Wanted, search and Download Rules"
description: How Cantella decides what to look for, where it searches, and which result it grabs.
---

## What it does

You mark an album **Wanted**. Cantella searches every music indexer (and Soulseek, if connected) for it straight away, judges each result against your **Download Rules**, and sends the best allowed one to a **Download Client**. Nobody is asked: wanting it counts as approval. It then keeps looking: indexer feeds are read every 15 minutes, and Soulseek is searched again on a schedule.

Where you see it: **Wanted** (Missing and Cutoff Unmet), **Downloads → Search** (Manual search), an artist's page (Wanted mode, profiles), **Add Artist**, and Settings → Acquisition and Download Rules. This page covers finding and choosing; [Importing and failures](/Cantella/reference/acquisition-importing/) covers what happens after the grab.

## How it works

### Where it searches
- **Prowlarr** is used only for **searching**, through each indexer's Torznab/Newznab endpoint. Cantella talks to the download clients itself. Indexers Prowlarr has switched off, or that list no music, are skipped. The list is re-read hourly or on **Read indexers again**.
- **Direct indexers**: add a Torznab or Newznab address, API path and priority (1 is preferred) without Prowlarr.
- **Soulseek** through **slskd** is searched alongside. Each user's answer is split into one result per folder. Discs in their own folders ("CD1", "Disc 2") stay one result. Searches queue one at a time.
- A failing indexer is **backed off** and shown as failed; the others carry on.
- Connecting Prowlarr, or adding a client, searches for everything that was Wanted before there was anywhere to search.

### Download clients
qBittorrent, Transmission, Deluge (torrents), SABnzbd, NZBGet (Usenet), slskd (Soulseek). Each has an address, credentials or key, a **category** (default `cantella`, so only its own downloads are touched), a priority and an on/off switch. **Save and check** tests it and shows the version; all are re-checked hourly. A blank password on save keeps the old one. **Remote Path Mappings** translate the client's folder names to where Cantella sees them ("`/downloads` is `/mnt/downloads`"); a health check says so when it can't see the folder. SABnzbd without Cantella's category is reported.

### Wanted
- **Want** an album, or one edition of it, from its Discography. Wanting twice is harmless. An entry stays Wanted until an import brings it into the library. An album that both Discogs and MusicBrainz list is one entry.
- **Wanted mode** per artist: **all** (every missing entry their Metadata Profile counts), **future** (only what appears from now on), **latest** (only the newest). Entries marked *Not interested* are skipped. The mode is re-applied whenever their Discography is fetched.
- **Search** (one entry), **Find** (one artist's entries), **Find all** (everything missing or below cutoff). Viewers can't search.
- **Add Artist** finds an artist by name on Discogs and MusicBrainz and adds them with nothing in the library; what's Wanted is chosen as they're added. An artist already in the library is that artist, not a second one.
- **Soulseek sweep**: each Wanted entry is searched again daily for its first week, every 3 days up to a month, then weekly.

### How a result is judged (Download Rules)
A result must be a quality its **Quality Profile** accepts, have one of the **Release Profile**'s required words (if any), and none of its refused ones. Passing results are ranked by:
1. the Quality Profile's order,
2. preferred words (`word = score`),
3. the **Preferred source** (Soulseek unless changed),
4. health: seeders for torrents; a free slot, short queue and speed for Soulseek,
5. the indexer's priority.
For one edition, a result that names its catalogue number ranks first among equals. Quality is read from the title ("FLAC 24bit", "[MP3 V0]", "320"); the real files confirm it after download.
A **Soulseek folder** must also match the tracklist: as many audio files as tracks, one format, each title in a filename. The tracklist comes from the wanted edition, else each MusicBrainz edition of the album, else the Discogs master.
**Profiles**: library-wide, with per-artist overrides (most specific wins). Quality (formats best first, plus a **cutoff**), Release (required, refused, preferred words), Metadata (which release kinds count). The last profile of a kind can't be deleted.

## Examples

- You add **Dälek** with mode *all*. Their missing albums become Wanted; each is searched at once; the best FLAC result is grabbed and the others stay in Manual search.
- Quality Profile is FLAC first then MP3 V0, cutoff FLAC. A result titled "[MP3 V0]" passes and is grabbed if nothing better exists; the album then shows under **Cutoff Unmet** and is searched again.
- A Soulseek folder with 9 files for a 10-track edition is turned down with that reason, shown in Manual search.

## Corner cases

| Case | What happens | Test |
|---|---|---|
| Prowlarr connected: reads music indexers | Yes | ✅ `acquisition_test` |
| Connecting or adding a client searches what was Wanted before | Yes | ✅ `acquisition_test` |
| Only Admins connect Prowlarr; Viewers can't search | Enforced | ✅ `acquisition_test` |
| Indexer fails | Backed off, reported | ✅ `acquisition_test` |
| Direct Torznab indexer | Added without Prowlarr | ✅ `direct_indexers_test`, `acquisition_live_test` |
| Results ranked by Download Rules, refusals shown with reason | Yes | ✅ `wanted_test` |
| Wanted modes all / future / latest | Applied on set and on re-fetch | ✅ `wanted_test` |
| Wanted entry already on its way | Not sent twice | ✅ `acquisition_test` |
| A failed result can be grabbed again | Yes | ✅ `acquisition_test` |
| No client for the result's protocol | Nothing sent, says why | ✅ `acquisition_test`, `acquisition_live_test` |
| Magnet link | Passed through as is | ✅ `acquisition_test` |
| Each client type (qBittorrent, Deluge, Transmission, SABnzbd, NZBGet, slskd) | Own tests per client | ✅ `*_test` per client |
| Remote Path Mapping | Health check finds the folder | ✅ `acquisition_test` |
| Add Artist: existing artist, either source | One artist | ✅ `add_artist_test` |
| Soulseek tracklist match | Folder rejected on mismatch | ✅ `soulseek_test` |
| Title parsing ("24bit", "V0", "320") | Yes | ✅ `parsing_test` |
| Artist-level profile overrides | Most specific wins | ◐ `wanted_test` |
| Soulseek sweep schedule (daily/3-day/weekly) | As described | ◐ no direct test of the back-off steps |
| RSS sync every 15 minutes | Runs on a schedule | ◐ job logic tested, not the timing |

## Tests

`acquisition_test`, `wanted_test`, `direct_indexers_test`, `parsing_test`, `soulseek_test`, `add_artist_test`, one test per client, `acquisition_live_test`, `wanted_live_test`.

## Gaps

- Soulseek back-off timing and RSS timing aren't tested as schedules.
- Per-artist profile overrides have thin coverage.
- Quality comes from titles first, so a mislabelled result is only caught after download (the fake-lossless check helps for FLAC).
