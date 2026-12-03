---
title: Integrations
description: Connect Discogs, MusicBrainz, AcoustID and the similar-artist sources.
---

**Settings → Integrations** (Admin) shows how Cantella is connected to each
outside source, live as requests go: connected or not, last refresh, queued
requests, and whether the source refused the key. Keys are secrets, so they're
set in `.env` and need a restart. Each source works on its own.

| Source | Used for | Needs |
| --- | --- | --- |
| **Discogs** | Linking artists and editions, discographies, your collection | `DISCOGS_TOKEN` |
| **MusicBrainz** | Linking releases and artists, identifying recordings, discographies | `MUSICBRAINZ_CONTACT`; no account |
| **AcoustID** | Identify recordings by sound. Fingerprints are made on your machine; only the lookup goes out | `ACOUSTID_KEY` |
| **ListenBrainz** | Similar artists for Discover | No key. On by default; switch off here |
| **Deezer** | Similar artists for Discover | No key. On by default; switch off here |
| **Last.fm** | Similar artists for Discover | `LASTFM_KEY`. From 1 December 2026 a key works only while its account has Pro |
| **TIDAL** | Similar artists for Discover | `TIDAL_CLIENT_ID`, `TIDAL_CLIENT_SECRET` |
| **Apple Music** | Similar artists for Discover | `APPLE_MUSIC_TEAM_ID`, `APPLE_MUSIC_KEY_ID`, `APPLE_MUSIC_PRIVATE_KEY` |

Similar-artist sources only ask which artists are similar to yours. None reads
anyone's listens or scrobbles. TIDAL and Apple Music use a **catalogue
country** (a two-letter code such as `GB`), set on this page, because streaming
catalogues differ by country.

All requests to a service go through one paced queue, in lanes, so a long
fetch can't hold up release matching. Discogs is limited to about 60 requests
a minute and MusicBrainz to one a second.
