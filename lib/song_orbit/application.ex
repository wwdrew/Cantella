defmodule SongOrbit.Application do
  # See https://hexdocs.pm/elixir/Application.html
  # for more information on OTP Applications
  @moduledoc false

  use Application

  @impl true
  def start(_type, _args) do
    started_at = DateTime.utc_now()
    SongOrbit.Activity.Telemetry.attach()

    children =
      [
        SongOrbitWeb.Telemetry,
        SongOrbit.Repo,
        {DNSCluster, query: Application.get_env(:song_orbit, :dns_cluster_query) || :ignore},
        {Phoenix.PubSub, name: SongOrbit.PubSub},
        SongOrbit.Media.Mutagen,
        SongOrbit.Discogs.Pacer,
        SongOrbit.MusicBrainz.Pacer,
        SongOrbit.AcoustID.Pacer,
        {Oban, Application.fetch_env!(:song_orbit, Oban)}
      ] ++
        recovery(started_at) ++
        [
          # Start to serve requests, typically the last entry
          SongOrbitWeb.Endpoint
        ]

    # See https://hexdocs.pm/elixir/Supervisor.html
    # for other strategies and supported options
    opts = [strategy: :one_for_one, name: SongOrbit.Supervisor]
    Supervisor.start_link(children, opts)
  end

  # Jobs and Scans that were running when the app last stopped will never
  # finish; mark them failed so they can be retried. Then report Storage
  # Roots the app can't use, finish any cataloguing left to do, and
  # connect to Discogs.
  defp recovery(started_at) do
    if Application.get_env(:song_orbit, :recover_interrupted_jobs, true) do
      [
        Supervisor.child_spec(
          {Task,
           fn ->
             SongOrbit.Activity.recover_interrupted(started_at)
             SongOrbit.Library.fail_interrupted_scans(started_at)
             SongOrbit.Renaming.recover_interrupted(started_at)
             SongOrbit.Library.report_storage_access()
             SongOrbit.Catalogue.resume()
             SongOrbit.Discogs.connect()
             SongOrbit.MusicBrainz.connect()
             SongOrbit.AcoustID.connect()
             SongOrbit.Artwork.start()
             SongOrbit.Conversion.start()
             SongOrbit.RipLogs.start()
             SongOrbit.ReplayGain.start()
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
    SongOrbitWeb.Endpoint.config_change(changed, removed)
    :ok
  end
end
