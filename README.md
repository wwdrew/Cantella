# Cantella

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
docker build -t cantella .
docker run -p 4000:4000 \
  -e DATABASE_URL=ecto://USER:PASS@HOST/cantella \
  -e SECRET_KEY_BASE=$(mix phx.gen.secret) \
  -e PHX_HOST=localhost \
  cantella
```

Before shipping an image, run `scripts/check-image.sh`. It builds the image and checks that the files, ffprobe and mutagen the app reads at run time are really in it. Tests run from source and can't see that kind of problem.

## Releasing

Releases are made by [release-please](https://github.com/googleapis/release-please). It reads the [Conventional Commits](https://www.conventionalcommits.org/) on `main` and keeps one release PR open with the next version, `mix.exs` bumped to it, and the new entry in [CHANGELOG.md](CHANGELOG.md): `fix:` gives a patch, `feat:` a minor version, a `!` or `BREAKING CHANGE:` a major one. While Cantella is in alpha each release is the next `-alpha.N` instead.

To release: run the checks locally (compile, format, credo, full `mix test`), then merge the release PR. That tags `vX.Y.Z` (`v1.0.0-alpha.2` and so on), makes the GitHub release, and builds and publishes the image to `ghcr.io/wwdrew/cantella`.

To leave alpha, set `"release-as": "1.0.0"` and remove the three prerelease lines in `release-please-config.json`. Take `release-as` out again after that release.

## Homelab deployment

`compose.yml` runs Cantella with your music folders bind-mounted into the container, plus a bundled Postgres (optional).

```sh
cp .env.example .env    # then fill it in
# edit the music volumes in compose.yml
docker compose up -d    # builds the image, runs migrations, starts on port 4000
```

Open `http://<PHX_HOST>:4000` (by default it listens on this machine only: set `BIND_ADDRESS=0.0.0.0` in `.env` to reach it from other devices) and create the first Admin (it asks for the setup code Cantella writes to its log: `docker compose logs app`), then go to Settings → Storage Roots and add each library folder under `/music`.

**Settings** (in `.env`)

- `BIND_ADDRESS`: which address the port is published on. Default `127.0.0.1` (this machine only). Use `0.0.0.0` to open it to your network. Don't put Cantella directly on the internet; reach it over a private VPN such as Tailscale.
- `PUID`, `PGID`: the user and group the app runs as. Cantella refuses to start if either is 0. Use the ids of your music files' owner (`id <user>`), so Cantella can write tags and new files belong to you. On a network share with `root_squash`, root can't write either, so don't run as 0.
- `PHX_HOST`: the hostname you browse to. Live pages only connect from this host.
- `FORCE_SSL`: `false` by default in `compose.yml`, so Cantella is served over plain http, directly or behind a reverse proxy that doesn't do TLS. Set it to `true` when something in front terminates https and sends `X-Forwarded-Proto`; Cantella then redirects http to https. If a proxy serves it on a port other than 80 (or 443), set `PUBLIC_PORT`.
- `SECRET_KEY_BASE`: `openssl rand -base64 48`.
- Database: `COMPOSE_PROFILES=db` starts the bundled Postgres with `POSTGRES_PASSWORD`. To use your own instead, remove `COMPOSE_PROFILES` and set `DATABASE_URL`.

**Libraries.** Each library is a Storage Root, and you can have as many as you like, for example lossless and lossy kept apart. Mount them in `compose.yml` under the app's `volumes`, either one line per library (`- /srv/music/lossless:/music/lossless`) or one parent folder (`- /srv/music:/music`) whose subfolders you add separately. Cantella only sees paths inside the container, so it doesn't matter what's behind them on the host: a local disk, or an NFS or SMB share the host has mounted.

**Data.** The `data` volume holds Tag Snapshots and artwork. Back it up along with the database: Tag Snapshots are how files are restored. It must not be inside a Storage Root.

**Checking access.** On start, the log names every Storage Root the app can't read or write, and the user it runs as:

```text
[warning] Storage Root "Music" (/music): Not writable by the app, so tags can't be written here. Running as user 1000, group 1000.
```

Fix it by matching `PUID`/`PGID` to the files' owner, or, on a network share, by allowing that user on the share. The Storage Roots page shows the same status.

**Downloads.** If you use Acquisition, also bind-mount the Download Client's finished-downloads folder (see the commented line in `compose.yml`). If the client reports paths that differ from where they appear in Cantella, add a Remote Path Mapping in Settings → Acquisition.

**Health.** `GET /health` answers `ok` when the app is up and can reach its database (503 when it can't). The container's healthcheck uses it, and a reverse proxy can too.

## Alpha

Cantella is alpha: it works, but expect rough edges, and take backups.

**Updating.** The image is built on the server; nothing is published yet.

```sh
git pull
docker compose up -d --build   # migrations run on start
docker compose logs -f app     # watch it come up; Ctrl-C leaves it running
```

**On brains.** The running copy uses its own hand-kept `compose.yml` in `/srv/docker/compose/media/cantella`, not this repo's. It builds from `~/cantella` (`CANTELLA_SRC` in its `.env`). The nginx-proxy-manager host `cantella.example.com` forwards to `192.0.2.5:4000`, so `BIND_ADDRESS` there is the LAN address, not `0.0.0.0` or `127.0.0.1`. If the LAN address changes, update both. Before each deploy, check there is no running tag write (no `oban_jobs` executing or available, no `tag_changes` pending or running); a restart discards one.

**Backing up.** Two things hold your state, and both are needed to restore tags: the database and the `data` volume.

```sh
docker compose exec db pg_dump -U cantella cantella > cantella-$(date +%F).sql
docker run --rm -v cantella_data:/data -v "$PWD":/backup debian:trixie-slim \
  tar czf /backup/cantella-data-$(date +%F).tgz -C /data .
```

The volume is named `<project>_data` (the folder name by default); `docker volume ls` shows it. Your music files are never in either; Cantella only changes them when you approve a change.

**Restoring.** Put both halves back, then start Cantella.

1. Stop it: `docker compose stop cantella`.
2. Restore the database. For a dump Cantella made itself (`cantella-<when>.dump` in the Backup folder):
   `docker compose exec -T db pg_restore -U cantella --clean --if-exists --no-owner -d cantella < cantella-<when>.dump`
   For a `pg_dump` file as above: `docker compose exec -T db psql -U cantella cantella < cantella-<date>.sql` into an empty database.
3. Restore the `data` volume from its tarball into the (empty) volume: `tar xzf` into `/data`, the reverse of the command above.
4. Start it: `docker compose start cantella`. Migrations run on start.

Tag Snapshots live half in the database and half in `data/skeletons`. Restore one without the other and files can't be put back, so Cantella can check a backup without touching anything live. It restores the dump into a scratch database, confirms every Tag Snapshot's skeleton is in the data folder, whole and the right size, and drops the scratch database:

```sh
docker compose exec cantella bin/cantella rpc 'IO.inspect(Cantella.Backup.Verify.run("/data/backups/cantella-<when>.dump"))'
```

`{:ok, %{problem_count: 0, ...}}` means it can be restored; otherwise `problems` says which skeletons are missing or damaged, and a missing `data` volume is named as such. The database user needs permission to create databases (the default `cantella` user in `compose.yml` has it).

**Rolling back.** `git checkout <earlier commit>`, then `docker compose up -d --build`. A migration that has already run isn't undone, so restore the database dump too if you go back past one.

## Licence

Cantella is free software under the [GNU Affero General Public License v3.0](LICENSE). Dependency and bundled-tool licences are listed in [LICENSES.md](LICENSES.md).
