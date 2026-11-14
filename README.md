# SongOrbit

Self-hosted music library management. See `spec.md` for the product specification.

## Development

Postgres runs in Docker; the app runs on the host so code changes reload without rebuilding anything.

```sh
brew install chromaprint ffmpeg taglib    # fpcalc, ffprobe, TagLib
docker compose -f compose.dev.yml up -d   # Postgres on localhost:5432
mix setup                                 # deps, database, assets
mix phx.server                            # http://localhost:4000
```

Run `mix precommit` before committing.

## Production image

`Dockerfile` builds a release image. It's built and checked in CI, not during development.

```sh
docker build -t songorbit .
docker run -p 4000:4000 \
  -e DATABASE_URL=ecto://USER:PASS@HOST/song_orbit \
  -e SECRET_KEY_BASE=$(mix phx.gen.secret) \
  -e PHX_HOST=localhost \
  songorbit
```

## Homelab deployment

`compose.yml` runs SongOrbit with your music on an NFS share, plus a bundled Postgres (optional).

```sh
cp .env.example .env    # then fill it in
docker compose up -d    # builds the image, runs migrations, starts on port 4000
```

Open `http://<PHX_HOST>:4000` and create the first Admin, then add `/music` as a Storage Root.

**Settings** (in `.env`)

- `NFS_SERVER`, `NFS_PATH`: the export holding your music. Docker mounts it as the `music` volume at `/music`; the host doesn't need to mount it. Extra mount options go in `NFS_OPTIONS` (default `nfsvers=4.1,rw`).
- `PUID`, `PGID`: the user and group the app runs as. Use the ids of the share's owner (`id <user>` on the NAS), so SongOrbit can write tags and new files belong to you. With `root_squash`, root can't write either, so don't run as 0.
- `PHX_HOST`: the hostname you browse to. Live pages only connect from this host.
- `SECRET_KEY_BASE`: `openssl rand -base64 48`.
- Database: `COMPOSE_PROFILES=db` starts the bundled Postgres with `POSTGRES_PASSWORD`. To use your own instead, remove `COMPOSE_PROFILES` and set `DATABASE_URL`.

**Data.** The `data` volume holds Tag Snapshots and artwork. Back it up along with the database: Tag Snapshots are how files are restored. It must not be inside a Storage Root.

**Checking access.** On start, the log names every Storage Root the app can't read or write, and the user it runs as:

```text
[warning] Storage Root "Music" (/music): Not writable by the app, so tags can't be written here. Running as user 1000, group 1000.
```

Fix it by matching `PUID`/`PGID` to the share's owner, or by allowing that user in the NFS export. The Storage Roots page shows the same status.

**Using a local folder instead of NFS.** Replace the `music` volume in `compose.yml` with a bind mount, e.g. `- /srv/music:/music` under the app's `volumes`.
