import Config

if python = System.get_env("CANTELLA_PYTHON") do
  config :cantella, :python, python
end

# What stored passwords and API keys are encrypted with; without it,
# SECRET_KEY_BASE is used.
if encryption_key = System.get_env("CANTELLA_ENCRYPTION_KEY") do
  if encryption_key != "", do: config(:cantella, :encryption_key, encryption_key)
end

# What first-run setup asks for; without it, one is made and logged.
if setup_token = System.get_env("SETUP_TOKEN") do
  config :cantella, :setup_token, setup_token
end

if data_dir = System.get_env("CANTELLA_DATA_DIR") do
  config :cantella, :data_dir, data_dir
end

# The Discogs personal access token; without one, Discogs stays off.
# Tests set their own.
if config_env() != :test do
  config :cantella, :discogs_token, System.get_env("DISCOGS_TOKEN")

  # An email address or URL MusicBrainz can reach the person running
  # Cantella at; without one, MusicBrainz stays off.
  config :cantella, :musicbrainz_contact, System.get_env("MUSICBRAINZ_CONTACT")

  # An AcoustID application key; without one, AcoustID stays off.
  config :cantella, :acoustid_key, System.get_env("ACOUSTID_KEY")

  # A TIDAL app's credentials, from developer.tidal.com; without them, TIDAL stays off.
  config :cantella, :tidal_client_id, System.get_env("TIDAL_CLIENT_ID")
  config :cantella, :tidal_client_secret, System.get_env("TIDAL_CLIENT_SECRET")

  # A MusicKit key from an Apple Developer Program membership: its Team
  # ID, key ID, and the .p8 file's contents. Without them, Apple Music stays off.
  config :cantella, :apple_music_team_id, System.get_env("APPLE_MUSIC_TEAM_ID")
  config :cantella, :apple_music_key_id, System.get_env("APPLE_MUSIC_KEY_ID")
  config :cantella, :apple_music_private_key, System.get_env("APPLE_MUSIC_PRIVATE_KEY")

  # A Last.fm API key, free from last.fm/api; without one, Last.fm stays off.
  config :cantella, :lastfm_key, System.get_env("LASTFM_KEY")
end

# config/runtime.exs is executed for all environments, including
# during releases. It is executed after compilation and before the
# system starts, so it is typically used to load production configuration
# and secrets from environment variables or elsewhere. Do not define
# any compile-time configuration in here, as it won't be applied.
# The block below contains prod specific runtime configuration.

# ## Using releases
#
# If you use `mix release`, you need to explicitly enable the server
# by passing the PHX_SERVER=true when you start it:
#
#     PHX_SERVER=true bin/cantella start
#
# Alternatively, you can use `mix phx.gen.release` to generate a `bin/server`
# script that automatically sets the env var above.
if System.get_env("PHX_SERVER") do
  config :cantella, CantellaWeb.Endpoint, server: true
end

config :cantella, CantellaWeb.Endpoint,
  http: [port: String.to_integer(System.get_env("PORT", "4000"))]

if config_env() == :prod do
  database_url =
    System.get_env("DATABASE_URL") ||
      raise """
      environment variable DATABASE_URL is missing.
      For example: ecto://USER:PASS@HOST/DATABASE
      """

  maybe_ipv6 = if System.get_env("ECTO_IPV6") in ~w(true 1), do: [:inet6], else: []

  config :cantella, Cantella.Repo,
    # ssl: true,
    url: database_url,
    # Background queues may hold up to ~26 connections at once (config.exs),
    # and pages need some left over, or they wait behind jobs.
    pool_size: String.to_integer(System.get_env("POOL_SIZE") || "40"),
    # For machines with several cores, consider starting multiple pools of `pool_size`
    # pool_count: 4,
    socket_options: maybe_ipv6

  # The secret key base is used to sign/encrypt cookies and other secrets.
  # A default value is used in config/dev.exs and config/test.exs but you
  # want to use a different value for prod and you most likely don't want
  # to check this value into version control, so we use an environment
  # variable instead.
  secret_key_base =
    System.get_env("SECRET_KEY_BASE") ||
      raise """
      environment variable SECRET_KEY_BASE is missing.
      You can generate one by calling: mix phx.gen.secret
      """

  host = System.get_env("PHX_HOST") || "example.com"

  # https is forced by default. FORCE_SSL=false is for plain http, such as
  # behind a reverse proxy on a home network that doesn't do TLS.
  force_ssl = System.get_env("FORCE_SSL") not in ~w(false 0 no)
  config :cantella, :force_ssl, force_ssl

  public_url =
    if force_ssl,
      do: [host: host, port: 443, scheme: "https"],
      else: [
        host: host,
        port: String.to_integer(System.get_env("PUBLIC_PORT", "80")),
        scheme: "http"
      ]

  config :cantella, :dns_cluster_query, System.get_env("DNS_CLUSTER_QUERY")

  config :cantella, CantellaWeb.Endpoint,
    url: public_url,
    http: [
      # Enable IPv6 and bind on all interfaces.
      # Set it to  {0, 0, 0, 0, 0, 0, 0, 1} for local network only access.
      # See the documentation on https://hexdocs.pm/bandit/Bandit.html#t:options/0
      # for details about using IPv6 vs IPv4 and loopback vs public addresses.
      ip: {0, 0, 0, 0, 0, 0, 0, 0}
    ],
    secret_key_base: secret_key_base

  # ## SSL Support
  #
  # To get SSL working, you will need to add the `https` key
  # to your endpoint configuration:
  #
  #     config :cantella, CantellaWeb.Endpoint,
  #       https: [
  #         ...,
  #         port: 443,
  #         cipher_suite: :strong,
  #         keyfile: System.get_env("SOME_APP_SSL_KEY_PATH"),
  #         certfile: System.get_env("SOME_APP_SSL_CERT_PATH")
  #       ]
  #
  # The `cipher_suite` is set to `:strong` to support only the
  # latest and more secure SSL ciphers. This means old browsers
  # and clients may not be supported. You can set it to
  # `:compatible` for wider support.
  #
  # `:keyfile` and `:certfile` expect an absolute path to the key
  # and cert in disk or a relative path inside priv, for example
  # "priv/ssl/server.key". For all supported SSL configuration
  # options, see https://hexdocs.pm/plug/Plug.SSL.html#configure/1
  #
  # We also recommend setting `force_ssl` in your config/prod.exs,
  # ensuring no data is ever sent via http, always redirecting to https:
  #
  #     config :cantella, CantellaWeb.Endpoint,
  #       force_ssl: [hsts: true]
  #
  # Check `Plug.SSL` for all available options in `force_ssl`.

  # ## Configuring the mailer
  #
  # In production you need to configure the mailer to use a different adapter.
  # Here is an example configuration for Mailgun:
  #
  #     config :cantella, Cantella.Mailer,
  #       adapter: Swoosh.Adapters.Mailgun,
  #       api_key: System.get_env("MAILGUN_API_KEY"),
  #       domain: System.get_env("MAILGUN_DOMAIN")
  #
  # Most non-SMTP adapters require an API client. Swoosh supports Req, Hackney,
  # and Finch out-of-the-box. This configuration is typically done at
  # compile-time in your config/prod.exs:
  #
  #     config :swoosh, :api_client, Swoosh.ApiClient.Req
  #
  # See https://hexdocs.pm/swoosh/Swoosh.html#module-installation for details.
end
