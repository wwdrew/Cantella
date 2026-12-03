---
title: Install
description: Run Cantella with Docker Compose.
---

Cantella runs in Docker with a Postgres database. You need Docker with the
Compose plugin, and your music folders on the same machine (a local disk, or a
network share the host has mounted).

## Steps

1. Get the code and copy the example settings:

   ```sh
   git clone https://github.com/wwdrew/Cantella.git
   cd Cantella
   cp .env.example .env
   ```

2. Edit `.env`. At minimum set `SECRET_KEY_BASE` (`openssl rand -base64 48`),
   `POSTGRES_PASSWORD`, and `PUID`/`PGID` to the owner of your music files
   (`id <user>`). See [Configuration](/Cantella/guides/configuration/).

3. In `compose.yml`, edit the music volumes to point at your folders. See
   [Libraries](/Cantella/guides/libraries/).

4. Start it:

   ```sh
   docker compose up -d    # builds the image, runs migrations, starts on port 4000
   ```

5. Open `http://<PHX_HOST>:4000` and create the first Admin. Then go to
   **Settings → Storage Roots** and add each library folder.

:::caution
Whoever opens the page first while no user exists becomes the Admin, so create
yours straight away, and don't expose a new install to the internet before that.
:::

## Checking it works

`GET /health` answers `ok` when the app is up and can reach its database (503
when it can't). The container's healthcheck uses it, and a reverse proxy can
too.

On start, the log names every Storage Root the app can't read or write, and the
user it runs as:

```text
[warning] Storage Root "Music" (/music): Not writable by the app, so tags can't be written here. Running as user 1000, group 1000.
```

Fix it by matching `PUID`/`PGID` to the files' owner, or, on a network share,
by allowing that user on the share. The Storage Roots page shows the same
status.
