---
title: What Cantella is
description: One self-hosted app for acquiring, identifying, tagging and organising a music library, compared with the tools it replaces.
---

Most people who care about their music library end up running several tools:
**Lidarr** (with Prowlarr and a download client) to find and download,
**MusicBrainz Picard** to identify and tag, **bliss** or **beets** to keep the
library tidy. Each keeps its own idea of what's in your library, so they don't
agree with each other.

Cantella is a single self-hosted app, with one database and one interface, that
does all of it, and **keeps the history** of every change so you can undo it.
It sits underneath your player (Plex, Jellyfin, Navidrome and so on); it manages
the files, it doesn't play them.

## What's built

- **Library:** scan folders (Storage Roots), read every file's tags and
  technical details, catalogue into artists, releases and tracks, and track
  files through renames and moves.
- **Identify:** match to **MusicBrainz** and **Discogs** (by IDs, barcode and
  catalogue number), and fingerprint with **AcoustID**.
- **Tag safely:** edit a release album-first with a preview, lock fields you've
  curated, accept suggested values from sources, and undo any change. Every file
  has a **Tag Snapshot** so tags come back byte for byte.
- **Organise:** rename and move files by a Picard-syntax Naming Pattern, with
  previews, no overwriting, and undo.
- **Artwork and loudness:** find and fix covers, measure and write ReplayGain.
- **Convert:** make lossy Copies (Opus, AAC, ALAC, FLAC) in another library.
- **Check rips:** read EAC, XLD and whipper logs, verify files against them and
  against AccurateRip and CTDB, and split a one-file disc with its cue sheet.
- **Acquire:** monitor artists, search indexers (via Prowlarr or directly) and
  Soulseek, download through qBittorrent, Transmission, Deluge, SABnzbd, NZBGet
  or slskd, then import with checks and a manual-import fallback.
- **Discover:** new albums by artists you hold, gaps in their discographies, and
  similar artists.
- **Run it:** multiple users with roles, a background-job view, a Recycle Bin,
  and Docker deployment.

## What's not built yet

Honesty matters here, so: there are **no playback-server integrations** yet
(Jellyfin, Plex, Navidrome library refresh), **no playlists**, **no
Subsonic/OpenSubsonic API**, and it is **alpha software**. These are planned,
not available.

## How it compares

✅ yes · ◐ partly, or via a plugin or extra tool · ❌ no · ? couldn't confirm

| Feature | Cantella | Lidarr | Picard | bliss | beets |
| --- | :---: | :---: | :---: | :---: | :---: |
| Runs as a self-hosted web app | ✅ | ✅ | ❌ desktop | ❌ desktop | ◐ CLI, small web plugin |
| Multiple users with roles | ✅ | ◐ | ❌ | ❌ | ❌ |
| **Acquisition** | | | | | |
| Monitor artists and wanted albums | ✅ | ✅ | ❌ | ❌ | ❌ |
| Search indexers (torrent and Usenet) | ✅ | ✅ | ❌ | ❌ | ❌ |
| Soulseek search and download | ✅ | ❌ | ❌ | ❌ | ❌ |
| Download client integration | ✅ | ✅ | ❌ | ❌ | ❌ |
| Quality profiles and upgrades | ✅ | ✅ | ❌ | ❌ | ❌ |
| Manual import with matching | ✅ | ✅ | ❌ | ❌ | ◐ |
| Discover similar artists | ✅ | ❌ | ❌ | ❌ | ◐ plugin |
| **Identification** | | | | | |
| MusicBrainz matching | ✅ | ✅ | ✅ | ◐ | ✅ |
| Discogs matching | ✅ | ❌ | ◐ plugin | ◐ | ◐ plugin |
| AcoustID fingerprinting | ✅ | ◐ | ✅ | ? | ◐ plugin |
| Never links on a name alone (confirm unsure matches) | ✅ | ◐ | ◐ | ? | ◐ |
| **Tagging** | | | | | |
| Edit tags by album, with a preview | ✅ | ❌ | ✅ | ✅ | ◐ |
| Lock fields against changes | ✅ | ❌ | ❌ | ◐ | ❌ |
| Suggested values from several sources | ✅ | ❌ | ◐ | ✅ | ◐ |
| Full tag history and undo, for any change | ✅ | ❌ | ❌ | ◐ | ❌ |
| Byte-exact restore of unknown tags | ✅ | ❌ | ❌ | ❌ | ❌ |
| Detects edits made by other tools | ✅ | ❌ | ❌ | ◐ | ❌ |
| **Organising** | | | | | |
| Rename and move by a naming script | ✅ | ◐ | ✅ | ◐ | ✅ |
| Preview and undo for renames | ✅ | ❌ | ❌ | ◐ | ❌ |
| Follows a file through a move | ✅ | ❌ | ❌ | ◐ | ❌ |
| Duplicate detection | ✅ | ❌ | ❌ | ✅ | ◐ plugin |
| **Quality and extras** | | | | | |
| Album art finding and fixing | ✅ | ◐ | ✅ | ✅ | ◐ plugin |
| ReplayGain | ✅ | ❌ | ◐ plugin | ? | ◐ plugin |
| Convert to lossy Copies | ✅ | ❌ | ❌ | ❌ | ◐ plugin |
| Rip log reading and verification | ✅ | ❌ | ❌ | ❌ | ❌ |
| Split a disc image by cue sheet | ✅ | ❌ | ❌ | ❌ | ❌ |
| Recycle Bin for removed files | ✅ | ◐ | ❌ | ❌ | ❌ |
| **Not yet in Cantella** | | | | | |
| Playback-server integrations | ❌ | ◐ | ❌ | ❌ | ◐ plugin |
| Playlists | ❌ | ❌ | ❌ | ❌ | ◐ plugin |
| Free and open source | planned¹ | ✅ | ✅ | ❌ paid | ✅ |

¹ The repository is private for now and may go public.

:::caution[Check the other columns]
The Cantella column reflects what's in the code. The other columns come from
each project's public documentation as best I could tell, and tools change and
differ by version, plugin and setup. Where I couldn't confirm a bliss feature I
marked it `?`. Treat them as a guide, and verify before you rely on them. bliss
details are from [its own site](https://www.blisshq.com/) and its
[tag-fixing tour](https://www.blisshq.com/tour/fix-tags.html).
:::

## Where the others still win

- **Lidarr** has years of polish and a large community, a calendar, and wide
  indexer and notification support. Cantella's acquisition follows Lidarr's
  model on purpose, so it should feel familiar.
- **Picard** is the reference MusicBrainz tagger, with a large plugin
  ecosystem and very fine control for one-off album fixes.
- **bliss** has a mature rules engine for keeping a library compliant, and years
  of refinement.
- **beets** is scriptable, with a huge plugin library for automation.

Cantella's bet is that having them in **one place, sharing one history and one
set of decisions**, is worth more than any single feature.
