defmodule Cantella.Application do
  # See https://hexdocs.pm/elixir/Application.html
  # for more information on OTP Applications
  @moduledoc false

  use Application

  @impl true
  def start(_type, _args) do
    started_at = DateTime.utc_now()
    Cantella.Activity.Telemetry.attach()
    Cantella.RateLimit.Lanes.attach()

    children =
      [
        CantellaWeb.Telemetry,
        Cantella.Repo,
        {DNSCluster, query: Application.get_env(:cantella, :dns_cluster_query) || :ignore},
        {Phoenix.PubSub, name: Cantella.PubSub},
        Cantella.Accounts.LoginThrottle,
        Cantella.Media.Mutagen,
        {Cantella.RateLimit, service: :discogs},
        {Cantella.RateLimit, service: :musicbrainz},
        Cantella.RequestCache,
        Cantella.Recent,
        Cantella.AcoustID.Pacer,
        Cantella.Acquisition.Soulseek.Lock,
        {Oban, Application.fetch_env!(:cantella, Oban)}
      ] ++
        recovery(started_at) ++
        [
          # Start to serve requests, typically the last entry
          CantellaWeb.Endpoint
        ]

    # See https://hexdocs.pm/elixir/Supervisor.html
    # for other strategies and supported options
    opts = [strategy: :one_for_one, name: Cantella.Supervisor]
    Supervisor.start_link(children, opts)
  end

  # Jobs and Scans that were running when the app last stopped will never
  # finish; mark them failed so they can be retried. Then report Storage
  # Roots the app can't use, finish any cataloguing left to do, and
  # connect to Discogs.
  defp recovery(started_at) do
    if Application.get_env(:cantella, :recover_interrupted_jobs, true) do
      [
        Supervisor.child_spec(
          {Task,
           fn ->
             Cantella.Activity.recover_interrupted(started_at)
             Cantella.Tagging.resume_interrupted(started_at)
             Cantella.Library.fail_interrupted_scans(started_at)
             Cantella.Renaming.recover_interrupted(started_at)
             Cantella.Library.report_storage_access()
             if Cantella.Accounts.setup_required?(), do: Cantella.Accounts.SetupToken.announce()
             Cantella.Catalogue.resume()
             Cantella.Discogs.connect()
             Cantella.MusicBrainz.connect()
             Cantella.AcoustID.connect()
             Cantella.LastFm.connect()
             Cantella.Tidal.connect()
             Cantella.AppleMusic.connect()
             Cantella.Artwork.start()
             Cantella.Conversion.start()
             Cantella.RipLogs.start()
             Cantella.ReplayGain.start()
           end},
          id: :recover_interrupted
        )
      ]
    else
      []
    end
  end

  # Tell Phoenix to update the endpoint configuration
  # whenever the application is updated.
  @impl true
  def config_change(changed, _new, removed) do
    CantellaWeb.Endpoint.config_change(changed, removed)
    :ok
  end
end
