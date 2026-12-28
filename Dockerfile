# This file is based on these images:
#
#   - https://hub.docker.com/r/hexpm/elixir/tags - for the builder image
#     E.g.: docker.io/hexpm/elixir:1.19.5-erlang-28.5-debian-trixie-20260610-slim
#   - https://hub.docker.com/_/debian/tags?name=trixie-20260610-slim - for the runner image
#     E.g.: docker.io/debian:trixie-20260610-slim
#
# Find builder and runner images on Docker Hub or on Hex's Build Server (Bob).
# We recommend using Bob's Web UI to find recent tags:
#
#   - https://bob.hex.pm/docker?repo=hexpm/elixir&os=debian&sort=elixir_version,erlang_version,os_version
#
# We suggest using the same Debian version for both the builder and runner images.
#
# We suggest Debian/Ubuntu instead of Alpine to avoid production compatibility issues
# (such as DNS resolution failures, and dynamically linked NIFs/precompiled binaries).
#
# For finding packages in Debian, search on https://packages.debian.org/.

ARG ELIXIR_VERSION=1.19.5
ARG OTP_VERSION=28.5
ARG DEBIAN_VERSION=trixie-20260610-slim

ARG BUILDER_IMAGE="docker.io/hexpm/elixir:${ELIXIR_VERSION}-erlang-${OTP_VERSION}-debian-${DEBIAN_VERSION}"
ARG RUNNER_IMAGE="docker.io/debian:${DEBIAN_VERSION}"

FROM ${BUILDER_IMAGE} AS builder

# install build dependencies
RUN apt-get update \
  && apt-get install -y --no-install-recommends build-essential git \
  && rm -rf /var/lib/apt/lists/*

# prepare build dir
WORKDIR /app

# install hex + rebar
RUN mix local.hex --force \
  && mix local.rebar --force

# set build ENV
ENV MIX_ENV="prod"

# install mix dependencies
COPY mix.exs mix.lock ./
RUN mix deps.get --only $MIX_ENV
RUN mkdir config

# copy compile-time config files before we compile dependencies
# to ensure any relevant config change will trigger the dependencies
# to be re-compiled.
COPY config/config.exs config/${MIX_ENV}.exs config/
RUN mix deps.compile

# The tailwind package downloads its binary from GitHub with TLS depth: 2,
# and GitHub's certificate chain is now longer than that, so its own download
# fails ("max_path_length_reached"). Fetch the binary here instead, to the path
# the package looks for, so `mix assets.setup` finds it and skips the download.
# Keep TAILWIND_VERSION equal to `config :tailwind, version:` in config.exs; if
# they differ the build fails at assets.setup rather than building wrongly.
ARG TAILWIND_VERSION=4.1.12
RUN apt-get update \
  && apt-get install -y --no-install-recommends curl \
  && rm -rf /var/lib/apt/lists/* \
  && case "$(uname -m)" in x86_64) T=linux-x64 ;; aarch64) T=linux-arm64 ;; *) echo "unsupported architecture" >&2; exit 1 ;; esac \
  && curl -fsSL --retry 3 -o "/app/_build/tailwind-${T}-${TAILWIND_VERSION}" \
       "https://github.com/tailwindlabs/tailwindcss/releases/download/v${TAILWIND_VERSION}/tailwindcss-${T}" \
  && chmod +x "/app/_build/tailwind-${T}-${TAILWIND_VERSION}"

RUN mix assets.setup

COPY priv priv

COPY lib lib

# Compile the release
RUN mix compile

COPY assets assets

# compile assets
RUN mix assets.deploy

# Changes to config/runtime.exs don't require recompiling the code
COPY config/runtime.exs config/

COPY rel rel
RUN mix release

# start a new build stage so that the final image will only contain
# the compiled release and other runtime necessities
FROM ${RUNNER_IMAGE} AS final

RUN apt-get update \
  && apt-get install -y --no-install-recommends libstdc++6 openssl libncurses6 locales ca-certificates \
     libchromaprint-tools ffmpeg python3 python3-venv postgresql-client-17 \
  && rm -rf /var/lib/apt/lists/*

# mutagen reads (and later writes) tags; pinned so tag output is reproducible.
COPY priv/python/requirements.txt /tmp/requirements.txt
RUN python3 -m venv /opt/mutagen \
  && /opt/mutagen/bin/pip install --no-cache-dir -r /tmp/requirements.txt \
  && rm /tmp/requirements.txt
ENV CANTELLA_PYTHON=/opt/mutagen/bin/python

# Set the locale
RUN sed -i '/en_US.UTF-8/s/^# //g' /etc/locale.gen \
  && locale-gen

ENV LANG=en_US.UTF-8
ENV LANGUAGE=en_US:en
ENV LC_ALL=en_US.UTF-8

WORKDIR "/app"

# Tag Snapshots and other app data. Mount a volume here; never a Storage Root.
RUN mkdir /data
ENV CANTELLA_DATA_DIR=/data

# The app runs as PUID:PGID (default nobody), set by the entrypoint, so it
# can't write inside the release; temporary files go to /tmp.
ENV RELEASE_TMP=/tmp HOME=/tmp

# set runner ENV
ENV MIX_ENV="prod"

# Only copy the final release from the build stage
COPY --from=builder /app/_build/${MIX_ENV}/rel/cantella ./

# Starts as root to apply PUID/PGID, then drops privileges.
ENTRYPOINT ["/app/bin/docker-entrypoint"]
CMD ["/app/bin/server"]
