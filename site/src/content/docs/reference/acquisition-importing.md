---
title: "Acquisition: Downloads, import, failures and upgrades"
description: What happens from the grab to the library, when a download goes wrong, and how upgrades work.
---

## What it does

After a grab, Cantella **watches** the client, then **checks** the finished files against what you asked for, and **imports** them: placed in the right library, tagged from MusicBrainz, given a cover and ReplayGain. A sure match is imported by itself; anything less waits for an Editor. A failed download goes on the **Blocklist** and the next-best result is tried. An album held below its quality cutoff is searched again for an **upgrade**.

Where you see it: **Downloads** (Queue, History, Blocklist), a waiting download's page (Manual Import), **Wanted → Cutoff Unmet**, and Needs attention.

## How it works

- **Watching**: progress and time left are polled while the page is open. A download ends as finished (files mapped through any Remote Path Mapping) or gone.
- **Check (step 1)**: the files are fingerprinted with AcoustID and compared to the wanted MusicBrainz edition (track count, titles, lengths within 5 seconds). A check that crashes waits with what went wrong; it never sticks on "Checking". **Check again** is a job and also works on a stuck one.
- **Place (step 2)**: **copied** for torrents (they keep seeding) and **moved** for Usenet and Soulseek, into the Storage Root for its kind (lossless vs lossy). A download holding **both** kinds waits so you can import them separately. With no suitable root, it waits. **Nothing is overwritten.**
- **Tag (step 3)**: one Tag Change, from MusicBrainz. "Import as it is" skips tagging and names from the files' own tags.
- **Finish (step 4)**: cover and ReplayGain. Usenet is cleared from the client straight away; torrents once the client stops them after seeding; Soulseek transfers are cleared from slskd.
- **A sure match** imports itself. **Missing tracks, a different count, or an unreadable match** wait. Open the download to see its files beside the edition (identified by sound / not on this edition / missing). You can **Import** with the matched edition, point it at **another MusicBrainz release** (paste its address), **Import as it is**, **Ignore**, or **Check again**.
- **Format guard**: files in a format the Quality Profile doesn't accept wait, whatever the title said. A FLAC made from a low-bitrate MP3 never imports without an Editor.

### Failures
- A torrent that hasn't finished after **24 hours** is stalled. A Soulseek download queued remotely stalls after **6 hours**, or with **no bytes for 1 hour**.
- Soulseek files are **retried up to 3 times** (setting; 0 = never) before the download fails.
- A failed download goes on the **Blocklist** (never grabbed again, with why) and out of its client; if Wanted, the next-best result is tried. **Take off** releases an entry. A Soulseek **user** who failed is left out of automatic grabs for **7 days** and marked in Manual search.
- **Fake lossless**: for lossless files, an ffmpeg pass over the first 90 seconds measures three bands (12–15.5, 16.5–19, 19.8–21 kHz). A drop of **25 dB or more** between bands is a lossy encoder's cliff, and the download waits and is flagged. Too quiet or a low sample rate: can't tell, passes. High-bitrate MP3s can't be detected this way.

### Upgrades
- An album's held quality is its best present file. Below the **cutoff**, it stays Wanted under **Cutoff Unmet** and keeps being searched. For albums not downloaded through Cantella, wanting an upgrade is opt-in (from the Release page).
- The upgrade imports **alongside** what you have; old files are never deleted by Cantella. Needs attention then offers **Keep both** or **Remove lossy files** (to the Recycle Bin).
- An upgrade that reaches the cutoff marks the entry fulfilled.

## Examples

- A torrent for *Horrorscope* finishes: the check matches 11 of 11 tracks, files are copied into the Lossless root, tagged, cover and ReplayGain added, seeding continues.
- A Soulseek user's folder stalls in their queue for 6 hours: it fails, they're set aside for a week, and the next result is tried.
- You hold an MP3 V0 album, cutoff FLAC: a FLAC is imported next to it; Needs attention asks whether to recycle the MP3s.

## Corner cases

| Case | What happens | Test |
|---|---|---|
| Sure match | Copied in, named, tagged, download left as it was | ✅ `acquisition_import_test` |
| Seeding finished, client stops it | Taken out with its files | ✅ `acquisition_import_test` |
| A missing track | Waits; Editor imports with edition or as is | ✅ `acquisition_import_test` |
| Import as it is | Named from own tags, not tagged | ✅ `acquisition_import_test` |
| Nothing overwritten | Existing file kept | ✅ `acquisition_import_test` |
| Cantella can't see the files | Says to add a Remote Path Mapping | ✅ `acquisition_import_test` |
| Check crashes | Waits with the reason | ✅ `acquisition_import_test` |
| Usenet / Soulseek import | Moved, client cleared | ✅ `acquisition_import_test` |
| FLAC made from MP3 | Waits for an Editor | ✅ `acquisition_import_test`, `failures_test` |
| Format not accepted by the profile | Waits | ✅ `acquisition_import_test` |
| Lossless vs lossy library routing; both kinds | Routed; both wait | ✅ `acquisition_import_test` |
| Stalled torrent | Fails, blocklisted, next result | ✅ `failures_test` |
| Soulseek retries | Up to the setting | ✅ `failures_test` |
| Blocklist list and take off | Yes | ✅ `acquisition_live_test` |
| Check again; one stuck Checking | Yes | ✅ `acquisition_live_test` |
| Viewers see but can't choose | Enforced | ✅ `acquisition_live_test` |
| Upgrade: want from Release page | Under Cutoff Unmet | ✅ `upgrades_live_test` |
| Upgrade: remove lossy files then empty | Yes | ✅ `upgrades_live_test`, `upgrades_test` |
| Soulseek 6-hour / 1-hour stall rules | As described | ◐ retries tested, exact thresholds not |
| Failed Soulseek user left out for 7 days | As described | ◐ |
| Seeding/ratio handling per client | Client-dependent | ◐ qBittorrent only |

## Tests

`acquisition_import_test`, `failures_test`, `upgrades_test`, `acquisition_live_test`, `upgrades_live_test`, plus one test per client.

## Gaps

- Stall thresholds and the 7-day user exclusion lack exact-boundary tests.
- Seeding-goal handling is tested for qBittorrent only.
- The fake-lossless check can't catch good MP3s transcoded to FLAC; a known limit, not a bug.
