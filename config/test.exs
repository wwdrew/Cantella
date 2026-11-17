import Config

# Configure your database
#
# The MIX_TEST_PARTITION environment variable can be used
# to provide built-in test partitioning in CI environment.
# Run `mix help test` for more information.
config :song_orbit, SongOrbit.Repo,
  username: "postgres",
  password: "postgres",
  hostname: "localhost",
  database: "song_orbit_test#{System.get_env("MIX_TEST_PARTITION")}",
  pool: Ecto.Adapters.SQL.Sandbox,
  pool_size: System.schedulers_online() * 2,
  # Activity broadcasts are global, so a test's LiveViews also reload on
  # other tests' jobs and briefly share its sandboxed connection. Let them wait.
  queue_target: 5_000

# We don't run a server during test. If one is required,
# you can enable the server option below.
config :song_orbit, SongOrbitWeb.Endpoint,
  http: [ip: {127, 0, 0, 1}, port: 4002],
  secret_key_base: "QqAEjhRj4jv6WNX/1rZAr6MI7tw9lNqJsuZFPRj7F0yUyDoCn5taX0Se5pjei+/c",
  server: false

# In test we don't send emails
config :song_orbit, SongOrbit.Mailer, adapter: Swoosh.Adapters.Test

# Disable swoosh api client as it is only required for production adapters
config :swoosh, :api_client, false

# Print only warnings and errors during test
config :logger, level: :warning

# Initialize plugs at runtime for faster test compilation
config :phoenix, :plug_init_mode, :runtime

# Enable helpful, but potentially expensive runtime checks
config :phoenix_live_view,
  enable_expensive_runtime_checks: true

# Sort query params output of verified routes for robust url comparisons
config :phoenix,
  sort_verified_routes_query_params: true

# Jobs are enqueued but not executed; assert on them with Oban.Testing.
config :song_orbit, Oban, testing: :manual
config :song_orbit, :recover_interrupted_jobs, false

# Lets tests decide when a Storage Root folder check finishes.
config :song_orbit, :storage_check, SongOrbit.GatedStorageCheck

# Cheap password hashing keeps the suite fast.
config :bcrypt_elixir, :log_rounds, 1

# Discogs answers come from Req.Test stubs, without pacing.
config :song_orbit, :discogs,
  interval_ms: 0,
  req_options: [plug: {Req.Test, SongOrbit.Discogs.Client}, retry: false]

# So do MusicBrainz answers.
config :song_orbit, :musicbrainz,
  interval_ms: 0,
  req_options: [plug: {Req.Test, SongOrbit.MusicBrainz.Client}, retry: false]

# So do AcoustID's; fingerprints come from the audio's hash, not fpcalc.
config :song_orbit, :acoustid,
  interval_ms: 0,
  req_options: [plug: {Req.Test, SongOrbit.AcoustID.Client}, retry: false],
  fingerprinter: SongOrbit.FakeFingerprinter

# AccurateRip and CTDB too.
config :song_orbit, :rip_databases,
  req_options: [plug: {Req.Test, SongOrbit.RipLogs.Databases}, retry: false]

config :song_orbit, :artwork,
  req_options: [plug: {Req.Test, SongOrbit.Artwork.Client}, retry: false]
