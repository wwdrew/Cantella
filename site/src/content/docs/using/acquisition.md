---
title: Wanted and Downloads
description: How Cantella finds, downloads and imports music.
---

Cantella searches for what you **Want**, sends the best result that meets your
Download Rules to a Download Client, then checks and imports it. It works the
way Lidarr does, using Prowlarr (or Torznab/Newznab indexers) for search and
qBittorrent, Transmission, Deluge, SABnzbd, NZBGet or slskd to download. Set
these up in [Acquisition](/Cantella/settings/acquisition/).

## Wanted

**Wanted** lists everything Cantella should download and doesn't hold yet. It
searches by itself when something becomes Wanted, and reads the indexers'
feeds every 15 minutes for new uploads. Soulseek has no feed, so Wanted albums
are searched there again on a schedule, with back-off.

Two views:

- **Missing**: Wanted and not held.
- **Cutoff Unmet**: albums held below your quality cutoff, still searched for
  something better.

Per item: **Search** asks again now, **Manual search** shows the results to
pick from, **Unwant** takes it off. **Find all** searches everything. Items
group by artist; *Expand all* / *Collapse all* help in a long list.

## Manual search

Searches every music indexer (and Soulseek) for one album or edition, with
results **ranked by your Download Rules**, best first. Results the rules turn
down are shown after, with the reason. Columns include title, quality, source,
size and peers; Soulseek results show whether the user has a free slot.
**Grab** sends one to the client. You can also search for any music from the
**Search** button on Downloads. What you grab is identified once it has
downloaded, and can be imported as an Uncatalogued Release.

## Downloads

- **Queue**: what's being downloaded, with progress and time left as the
  client reports them (refreshed every few seconds while the page is open),
  plus finished downloads being imported or waiting for you.
- **History**: what was imported, ignored, failed or removed.
- **Blocklist**: results never grabbed again, each with why. **Take off**
  releases one. A failed download goes on the Blocklist and out of its client,
  and if it's Wanted the next-best result is tried (Soulseek files are asked
  for again up to a set number of times first).

## What happens to a finished download

It's checked against what it was grabbed for. **A sure match** is copied
(torrents, which keep seeding) or moved (Usenet, Soulseek) into the Storage
Root for its kind of audio, named by its Naming Pattern, tagged from
MusicBrainz, and given its cover and ReplayGain. **Anything else waits for
you.** The downloaded files themselves are never changed, and nothing is ever
overwritten.

Lossless and lossy files go to different libraries (set what each Storage Root
holds). A download with both waits so you can import them separately.

### Manual Import

Open a waiting download to see its files beside the edition it was matched to
(identified by sound, not by sound, not on this edition, missing). You can:

- **Import** with the matched edition anyway,
- match it to **another MusicBrainz release** (paste its address),
- **Import as it is** (as an ordinary Release, named from its own tags),
- **Ignore** it (nothing is imported and it stays in the client), or
- **Check again** if it's stuck.

### Upgrades

A better version of an album held below its cutoff is imported alongside what
you have. Then you choose: **Keep both**, or **Remove lossy files**, which
moves the lossy files to the [Recycle Bin](/Cantella/using/files-and-history/#recycle-bin).
