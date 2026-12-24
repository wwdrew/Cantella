import Config

# Configure your database
#
# The MIX_TEST_PARTITION environment variable can be used
# to provide built-in test partitioning in CI environment.
# Run `mix help test` for more information.
config :cantella, Cantella.Repo,
  username: "postgres",
  password: "postgres",
  hostname: "localhost",
  database: "cantella_test#{System.get_env("MIX_TEST_PARTITION")}",
  pool: Ecto.Adapters.SQL.Sandbox,
  pool_size: System.schedulers_online() * 2,
  queue_target: 5_000,
  # Each test is a transaction never committed, so tests run at once that
  # write the same unique value (the "shining" artist key, a Storage Root
  # named Music, an audio hash, a setting) wait for each other to roll
  # back. Behind a slow test that's more than the default 15s, and the
  # timeout's cancel then failed other tests. A real deadlock still fails
  # at once: Postgres detects it.
  timeout: 120_000

# We don't run a server during test. If one is required,
# you can enable the server option below.
config :cantella, CantellaWeb.Endpoint,
  http: [ip: {127, 0, 0, 1}, port: 4002],
  secret_key_base: "QqAEjhRj4jv6WNX/1rZAr6MI7tw9lNqJsuZFPRj7F0yUyDoCn5taX0Se5pjei+/c",
  server: false

# In test we don't send emails
config :cantella, Cantella.Mailer, adapter: Swoosh.Adapters.Test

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
config :cantella, Oban, testing: :manual
config :cantella, :recover_interrupted_jobs, false

# The Release page reloads on a library-wide change at once, not batched.
config :cantella, :release_page_reload_ms, 0
# The Release page looks for what to fix as it opens, not in a task.
config :cantella, :release_fixes_async, false

# LiveViews finish what they're doing before a test stops them (GracefulStop).
config :cantella, :graceful_live_stop, true

# Each test hears only its own broadcasts (Cantella.Events).
config :cantella, :scope_events_to_tests, true

# A field being written looks again quickly, so tests see it finish.
config :cantella, :bulk_fields_refresh_ms, 50

# Lets tests decide when a Storage Root folder check finishes.
config :cantella, :storage_check, Cantella.GatedStorageCheck

# Cheap password hashing keeps the suite fast.
config :bcrypt_elixir, :log_rounds, 1

# One queue per service, so tests drain `:discogs` and `:musicbrainz`; the
# routing has its own test.
config :cantella, :queue_split, false

# Tests that want the default Recycle Bin say so.
config :cantella, :recycle_bin_default, false

# Every question is asked afresh, so tests see each request; the cache has
# its own tests.
config :cantella, :request_cache, ttl_ms: 0

# Discogs answers come from Req.Test stubs, without pacing.
config :cantella, :discogs,
  interval_ms: 0,
  req_options: [plug: {Req.Test, Cantella.Discogs.Client}, retry: false]

# So do MusicBrainz answers.
config :cantella, :musicbrainz,
  interval_ms: 0,
  req_options: [plug: {Req.Test, Cantella.MusicBrainz.Client}, retry: false]

# And ListenBrainz's.
config :cantella, :listenbrainz,
  req_options: [plug: {Req.Test, Cantella.ListenBrainz.Client}, retry: false]

# And Deezer's.
config :cantella, :deezer, req_options: [plug: {Req.Test, Cantella.Deezer.Client}, retry: false]

# And TIDAL's.
config :cantella, :tidal, req_options: [plug: {Req.Test, Cantella.Tidal.Client}, retry: false]

# And Apple Music's.
config :cantella, :apple_music,
  req_options: [plug: {Req.Test, Cantella.AppleMusic.Client}, retry: false]

# And Last.fm's.
config :cantella, :lastfm, req_options: [plug: {Req.Test, Cantella.LastFm.Client}, retry: false]

# So do AcoustID's; fingerprints come from the audio's hash, not fpcalc.
config :cantella, :acoustid,
  interval_ms: 0,
  req_options: [plug: {Req.Test, Cantella.AcoustID.Client}, retry: false],
  fingerprinter: Cantella.FakeFingerprinter

# AccurateRip and CTDB too.
config :cantella, :rip_databases,
  req_options: [plug: {Req.Test, Cantella.RipLogs.Databases}, retry: false]

config :cantella, :artwork, req_options: [plug: {Req.Test, Cantella.Artwork.Client}, retry: false]

# Prowlarr and the Download Clients answer from one Req.Test stub, by
# host; downloaded files are fingerprinted by name.
config :cantella, :acquisition,
  req_options: [plug: {Req.Test, Cantella.Acquisition}],
  fingerprinter: Cantella.FakeImportFingerprinter,
  # Soulseek searches without waiting between them.
  soulseek_interval_ms: 0,
  soulseek_poll_ms: 0,
  soulseek_search_seconds: 1

# The Activity drawer's finished lines stay until a test removes them.
config :cantella, CantellaWeb.ActivityLive, linger_ms: 600_000

config :cantella, :setup_token, "test-setup-code"

# Image hosts in tests are made up: they all resolve to a public address.
config :cantella, :resolver, &Cantella.TestResolver.getaddrs/2

# Pages' remembered answers are app-wide: tests would see each other's.
config :cantella, :recent_results, false

# Severity answers are kept for a minute in the running app; tests ask afresh.
config :cantella, :severity_ttl_ms, 0
