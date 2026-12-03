---
title: Configuration
description: The settings in .env and what each one does.
---

Secrets and deployment settings live in `.env`. Everything else is set inside
the app. Each outside source stays off until you give it its key.

## Core settings

| Setting | What it does |
| --- | --- |
| `SECRET_KEY_BASE` | Signs sessions. Generate with `openssl rand -base64 48`. Required. |
| `PHX_HOST` | The hostname you browse to. Live pages only connect from this host. |
| `PORT` | The port the app listens on. Default `4000`. |
| `PUID`, `PGID` | The user and group the app runs as. Use the ids of your music files' owner, so Cantella can write tags and new files belong to you. On a share with `root_squash`, root can't write either, so don't run as `0`. |
| `TZ` | Time zone, such as `Europe/London`. |
| `FORCE_SSL` | `false` by default, so Cantella is served over plain http. Set `true` when something in front terminates https and sends `X-Forwarded-Proto`; Cantella then redirects http to https. |
| `PUBLIC_PORT` | The port people browse to, when a proxy serves it on a port other than 80 (or 443). |

:::tip
Put Cantella behind a reverse proxy that does TLS and set `FORCE_SSL=true`.
Over plain http, passwords and session cookies cross your network unencrypted.
:::

## Database

`COMPOSE_PROFILES=db` starts the bundled Postgres, using `POSTGRES_PASSWORD`.
To use your own instead, remove `COMPOSE_PROFILES` and set `DATABASE_URL`
(`ecto://USER:PASS@HOST/cantella`).

## Outside sources

Each of these turns a source on; without one it stays off.

| Setting | Source |
| --- | --- |
| `DISCOGS_TOKEN` | Discogs personal access token (Settings → Developers on discogs.com). |
| `MUSICBRAINZ_CONTACT` | An email address or URL MusicBrainz can reach you at. Their rule for API use. |
| `ACOUSTID_KEY` | An AcoustID application key, free from acoustid.org. |
| `LASTFM_KEY` | A Last.fm API key, free from last.fm/api. |
| `TIDAL_CLIENT_ID`, `TIDAL_CLIENT_SECRET` | A TIDAL app's credentials, from developer.tidal.com. |
| `APPLE_MUSIC_TEAM_ID`, `APPLE_MUSIC_KEY_ID`, `APPLE_MUSIC_PRIVATE_KEY` | An Apple MusicKit key: team ID, key ID, and the `.p8` file's contents. |
