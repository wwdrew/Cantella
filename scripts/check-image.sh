#!/bin/sh
# Builds the image (or checks an existing one) and confirms that what the app
# reads from the image at run time is there: shipped files, ffprobe, Python's
# mutagen. Catches "works from source, fails in the image" before it ships.
#
#   scripts/check-image.sh            # build, then check
#   scripts/check-image.sh my/image   # check an image you already have
set -eu

image="${1:-}"
if [ -z "$image" ]; then
  image=cantella:check
  docker build -q -t "$image" "$(dirname "$0")/.."
fi

# Dummy settings: the check doesn't touch the database.
exec docker run --rm \
  -e DATABASE_URL=ecto://check:check@localhost/check \
  -e SECRET_KEY_BASE="$(openssl rand -hex 48)" \
  -e PHX_HOST=localhost \
  --entrypoint /app/bin/cantella \
  "$image" eval Cantella.Release.check
