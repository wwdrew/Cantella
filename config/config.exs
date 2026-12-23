# This file is responsible for configuring your application
# and its dependencies with the aid of the Config module.
#
# This configuration file is loaded before any dependency and
# is restricted to this project.

# General application configuration
import Config

config :cantella,
  ecto_repos: [Cantella.Repo],
  generators: [timestamp_type: :utc_datetime, binary_id: true]

# Every table gets a UUID primary key unless a migration says otherwise.
config :cantella, Cantella.Repo,
  migration_primary_key: [type: :binary_id],
  migration_foreign_key: [type: :binary_id]

config :cantella, Oban,
  engine: Oban.Engines.Basic,
  repo: Cantella.Repo,
  queues: [
    default: 10,
    scans: 2,
    inspect: 1,
    catalogue: 1,
    tags: 1,
    # One queue per lane for each service (ADR-0014), so a long fetch can't
    # hold up release matching. Their requests take turns in the limiter.
    discogs_identity: 2,
    discogs_detail: 1,
    discogs_refresh: 1,
    musicbrainz_identity: 2,
    musicbrainz_detail: 1,
    musicbrainz_refresh: 1,
    acoustid: 1,
    artist_profiles: 1,
    artwork: 1,
    conversion: 2,
    rip_logs: 1,
    rip_verify: 1,
    integrity: 1,
    backup: 1,
    replaygain: 1,
    acquisition: 2
  ],
  plugins: [
    {Oban.Plugins.Pruner, max_age: 7 * 24 * 60 * 60},
    {Oban.Plugins.Cron,
     crontab: [
       {"*/5 * * * *", Cantella.Library.RescanScheduler},
       # What's left to do, for the Overview.
       {"17 */3 * * *", Cantella.StageCounts.Worker},
       # Discographies over a week old.
       {"17 * * * *", Cantella.Discogs.Worker,
        args: %{"task" => "refresh_due"}, queue: :discogs_refresh},
       {"47 * * * *", Cantella.MusicBrainz.Worker,
        args: %{"task" => "refresh_due"}, queue: :musicbrainz_refresh},
       {"37 * * * *", Cantella.Artwork.Worker, args: %{"task" => "sweep"}},
       # Photos and summaries for artists without one, a few at a time.
       {"7,37 * * * *", Cantella.ArtistProfiles.Worker, args: %{"task" => "queue_due"}},
       {"27 * * * *", Cantella.RipLogs.Worker, args: %{"task" => "sweep"}},
       # Rips checked again once they're older than the audit's interval.
       {"53 3 * * *", Cantella.RipLogs.Worker, args: %{"task" => "audit"}},
       # The database, backed up (#212).
       {"2 2 * * *", Cantella.Backup.Worker},
       # Files with no rip log, checked again for rot (#210).
       {"11 4 * * *", Cantella.Integrity.Worker},
       {"7 * * * *", Cantella.ReplayGain.Worker, args: %{"task" => "sweep"}},
       # Standing Policies propose Tag Changes; never write by themselves.
       {"13 * * * *", Cantella.Policies.Worker},
       # How Cantella's downloads are going, while any are under way.
       {"* * * * *", Cantella.Acquisition.Worker, args: %{"task" => "refresh"}},
       # Prowlarr's indexers read again, and every Download Client checked.
       {"41 * * * *", Cantella.Acquisition.Worker, args: %{"task" => "check"}},
       # New uploads on the indexers' feeds, for anything Wanted (RSS Sync).
       {"*/15 * * * *", Cantella.Acquisition.Worker, args: %{"task" => "rss_sync"}},
       # Soulseek has no feed: Wanted searched on it again, with back-off.
       {"23 * * * *", Cantella.Acquisition.Worker, args: %{"task" => "soulseek_sweep"}}
     ]}
  ]

# Discogs requests go one at a time, spaced to stay under its 60 a minute.
# The lanes (ADR-0014) share a service's requests by these weights; the
# request cache keeps good answers for ten minutes.
config :cantella, :rate_limit, weights: %{identity: 6, detail: 3, refresh: 1}
config :cantella, :request_cache, ttl_ms: 10 * 60_000, max_entries: 500

config :cantella, :discogs, interval_ms: 1_100, req_options: []

# MusicBrainz requests go one at a time, spaced to stay under its one a second.
config :cantella, :musicbrainz, interval_ms: 1_100, req_options: []

# ListenBrainz shares MusicBrainz's pacing.
config :cantella, :listenbrainz, req_options: []

# Deezer is asked once or twice per refresh, well under its 50 every 5 seconds.
config :cantella, :deezer, req_options: []

# TIDAL is asked once per refresh, for artists MusicBrainz links to it.
config :cantella, :tidal, req_options: []

# Apple Music is asked once or twice per refresh.
config :cantella, :apple_music, req_options: []

# Last.fm is asked once per refresh, well under its five a second.
config :cantella, :lastfm, req_options: []

# AcoustID lookups are spaced to stay under its three a second.
config :cantella, :acoustid,
  interval_ms: 340,
  req_options: [],
  fingerprinter: Cantella.AcoustID.Fpcalc

# The Python that runs the mutagen tag reader. `mix setup` creates .venv;
# the release image sets CANTELLA_PYTHON.
config :cantella,
       :python,
       if(File.exists?(".venv/bin/python"), do: Path.expand(".venv/bin/python"), else: "python3")

# Cantella's own files (Tag Snapshots). Never inside a Storage Root.
# Releases set CANTELLA_DATA_DIR.
config :cantella, :data_dir, Path.expand("../data/#{config_env()}", __DIR__)

# Configure the endpoint
config :cantella, CantellaWeb.Endpoint,
  url: [host: "localhost"],
  adapter: Bandit.PhoenixAdapter,
  render_errors: [
    formats: [html: CantellaWeb.ErrorHTML, json: CantellaWeb.ErrorJSON],
    layout: false
  ],
  pubsub_server: Cantella.PubSub,
  live_view: [signing_salt: "0eXC3hD3"]

# Configure the mailer
#
# By default it uses the "Local" adapter which stores the emails
# locally. You can see the emails in your browser, at "/dev/mailbox".
#
# For production it's recommended to configure a different adapter
# at the `config/runtime.exs`.
config :cantella, Cantella.Mailer, adapter: Swoosh.Adapters.Local

# Configure esbuild (the version is required)
config :esbuild,
  version: "0.25.4",
  cantella: [
    args:
      ~w(js/app.js --bundle --target=es2022 --outdir=../priv/static/assets/js --external:/fonts/* --external:/images/* --alias:@=.),
    cd: Path.expand("../assets", __DIR__),
    env: %{"NODE_PATH" => [Path.expand("../deps", __DIR__), Mix.Project.build_path()]}
  ]

# Configure tailwind (the version is required)
config :tailwind,
  version: "4.1.12",
  cantella: [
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
