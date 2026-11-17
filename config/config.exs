# This file is responsible for configuring your application
# and its dependencies with the aid of the Config module.
#
# This configuration file is loaded before any dependency and
# is restricted to this project.

# General application configuration
import Config

config :song_orbit,
  ecto_repos: [SongOrbit.Repo],
  generators: [timestamp_type: :utc_datetime, binary_id: true]

# Every table gets a UUID primary key unless a migration says otherwise.
config :song_orbit, SongOrbit.Repo,
  migration_primary_key: [type: :binary_id],
  migration_foreign_key: [type: :binary_id]

config :song_orbit, Oban,
  engine: Oban.Engines.Basic,
  repo: SongOrbit.Repo,
  queues: [
    default: 10,
    scans: 2,
    inspect: 1,
    catalogue: 1,
    tags: 1,
    discogs: 1,
    musicbrainz: 1,
    acoustid: 1,
    artwork: 1,
    conversion: 2,
    rip_logs: 1,
    rip_verify: 1,
    replaygain: 1
  ],
  plugins: [
    {Oban.Plugins.Pruner, max_age: 7 * 24 * 60 * 60},
    {Oban.Plugins.Cron,
     crontab: [
       {"*/5 * * * *", SongOrbit.Library.RescanScheduler},
       # Discographies over a week old.
       {"17 * * * *", SongOrbit.Discogs.Worker, args: %{"task" => "refresh_due"}},
       {"47 * * * *", SongOrbit.MusicBrainz.Worker, args: %{"task" => "refresh_due"}},
       {"37 * * * *", SongOrbit.Artwork.Worker, args: %{"task" => "sweep"}},
       {"27 * * * *", SongOrbit.RipLogs.Worker, args: %{"task" => "sweep"}},
       # Rips checked again once they're older than the audit's interval.
       {"53 3 * * *", SongOrbit.RipLogs.Worker, args: %{"task" => "audit"}},
       {"7 * * * *", SongOrbit.ReplayGain.Worker, args: %{"task" => "sweep"}}
     ]}
  ]

# Discogs requests go one at a time, spaced to stay under its 60 a minute.
config :song_orbit, :discogs, interval_ms: 1_100, req_options: []

# MusicBrainz requests go one at a time, spaced to stay under its one a second.
config :song_orbit, :musicbrainz, interval_ms: 1_100, req_options: []

# AcoustID lookups are spaced to stay under its three a second.
config :song_orbit, :acoustid,
  interval_ms: 340,
  req_options: [],
  fingerprinter: SongOrbit.AcoustID.Fpcalc

# The Python that runs the mutagen tag reader. `mix setup` creates .venv;
# the release image sets SONGORBIT_PYTHON.
config :song_orbit,
       :python,
       if(File.exists?(".venv/bin/python"), do: Path.expand(".venv/bin/python"), else: "python3")

# SongOrbit's own files (Tag Snapshots). Never inside a Storage Root.
# Releases set SONGORBIT_DATA_DIR.
config :song_orbit, :data_dir, Path.expand("../data/#{config_env()}", __DIR__)

# Configure the endpoint
config :song_orbit, SongOrbitWeb.Endpoint,
  url: [host: "localhost"],
  adapter: Bandit.PhoenixAdapter,
  render_errors: [
    formats: [html: SongOrbitWeb.ErrorHTML, json: SongOrbitWeb.ErrorJSON],
    layout: false
  ],
  pubsub_server: SongOrbit.PubSub,
  live_view: [signing_salt: "0eXC3hD3"]

# Configure the mailer
#
# By default it uses the "Local" adapter which stores the emails
# locally. You can see the emails in your browser, at "/dev/mailbox".
#
# For production it's recommended to configure a different adapter
# at the `config/runtime.exs`.
config :song_orbit, SongOrbit.Mailer, adapter: Swoosh.Adapters.Local

# Configure esbuild (the version is required)
config :esbuild,
  version: "0.25.4",
  song_orbit: [
    args:
      ~w(js/app.js --bundle --target=es2022 --outdir=../priv/static/assets/js --external:/fonts/* --external:/images/* --alias:@=.),
    cd: Path.expand("../assets", __DIR__),
    env: %{"NODE_PATH" => [Path.expand("../deps", __DIR__), Mix.Project.build_path()]}
  ]

# Configure tailwind (the version is required)
config :tailwind,
  version: "4.1.12",
  song_orbit: [
    args: ~w(
      --input=assets/css/app.css
      --output=priv/static/assets/css/app.css
    ),
    cd: Path.expand("..", __DIR__)
  ]

# Configure Elixir's Logger
config :logger, :default_formatter,
  format: "$time $metadata[$level] $message\n",
  metadata: [:request_id]

# Use Jason for JSON parsing in Phoenix
config :phoenix, :json_library, Jason

# Import environment specific config. This must remain at the bottom
# of this file so it overrides the configuration defined above.
import_config "#{config_env()}.exs"
