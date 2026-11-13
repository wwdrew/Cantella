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
