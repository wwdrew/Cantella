---
title: Acquisition
description: Prowlarr, indexers, Download Clients and what happens to finished downloads.
---

**Settings → Acquisition** (Admin). Where Cantella searches for music, and what
downloads it.

## Prowlarr

Enter its address and API key. Cantella **only searches** through it (using each
indexer's Torznab/Newznab endpoint); it talks to each Download Client itself.
**Read indexers again** refreshes them (also done hourly). **Disconnect**
stops all searching until reconnected.

## Indexers

The list shows each indexer, where it's from (Prowlarr or direct), kind,
what it searches by, priority and health. Indexers that Prowlarr has switched
off, or that list no music, aren't searched. You can also add a **Torznab or
Newznab indexer directly** with its address, API path and priority (1 is
preferred).

## Download Clients

qBittorrent, Transmission, Deluge, SABnzbd, NZBGet, and **slskd** (Soulseek, which
is also searched alongside the indexers). For each: address, credentials or
API key, a **category** (default `cantella`, so Cantella only touches its own
downloads), priority (1 is tried first), and whether to send downloads to it.
**Save and check** tests the connection and shows its version; every client is
checked hourly.

### Remote Path Mappings

If the client reports paths differently from where Cantella sees the same
folders, add a mapping: *when the client reports `/downloads`, Cantella sees
`/mnt/downloads`.* Mount the client's finished-downloads folder in
`compose.yml` too.

## Importing and failures

- **Import into**: which Storage Root takes lossless and lossy downloads.
  Without one that can take a download, it waits.
- **Take downloads out of their client once imported**: Usenet straight away,
  torrents once they reach the client's seeding goal and it has stopped them.
- **Search Soulseek for Wanted albums too**, not only in Manual search.
- **When downloads fail**: a failed download goes on the Blocklist and out of
  its client, and the next-best result is tried. Soulseek files are asked for
  again up to a number of times first (0 means never).
