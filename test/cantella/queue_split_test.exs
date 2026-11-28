defmodule Cantella.QueueSplitTest do
  use Cantella.DataCase, async: false

  import Ecto.Query

  alias Cantella.RateLimit.Lanes

  # Every kind of job each service runs: its `perform` clauses.
  @discogs ~w(identify sweep link_release search name match_edition release_details versions
              discography collection related refresh_due)
  @musicbrainz ~w(sweep link_release release_details match_edition discography collaborations
                  related cross_link versions refresh_due)

  setup do
    before = Application.get_env(:cantella, :queue_split)
    Application.put_env(:cantella, :queue_split, true)
    on_exit(fn -> Application.put_env(:cantella, :queue_split, before) end)
  end

  defp configured, do: Application.fetch_env!(:cantella, Oban)[:queues] |> Keyword.keys()

  test "every kind of job goes in a queue that runs" do
    for {service, tasks} <- [discogs: @discogs, musicbrainz: @musicbrainz], task <- tasks do
      queue = Lanes.queue(service, %{"task" => task})
      assert queue in configured(), "#{service} #{task} -> #{queue} isn't a configured queue"
      assert queue != service
    end
  end

  test "what a job does decides its queue" do
    assert Lanes.queue(:discogs, %{"task" => "match_edition"}) == :discogs_identity
    assert Lanes.queue(:discogs, %{"task" => "discography"}) == :discogs_detail
    assert Lanes.queue(:discogs, %{"task" => "refresh_due"}) == :discogs_refresh
    assert Lanes.queue(:musicbrainz, %{"task" => "cross_link"}) == :musicbrainz_detail
    assert Lanes.queue(:musicbrainz, %{"task" => "sweep"}) == :musicbrainz_identity
  end

  test "a job an Editor asked for goes in the identity queue, whatever it is" do
    assert Lanes.queue(:discogs, %{"task" => "discography", "asked" => true}) ==
             :discogs_identity
  end

  test "an unknown kind of job is the lowest" do
    assert Lanes.queue(:discogs, %{"task" => "something_new"}) == :discogs_refresh
  end

  test "the hourly refreshes are queued in the refresh queues" do
    crontab =
      Application.fetch_env!(:cantella, Oban)[:plugins]
      |> Enum.find_value(fn
        {Oban.Plugins.Cron, opts} -> opts[:crontab]
        _ -> nil
      end)

    for {_expr, worker, opts} <- crontab,
        worker in [Cantella.Discogs.Worker, Cantella.MusicBrainz.Worker] do
      service = if worker == Cantella.Discogs.Worker, do: :discogs, else: :musicbrainz
      assert opts[:queue] == Lanes.queue(service, opts[:args])
    end
  end

  test "work is queued where it says, and counted wherever it is" do
    :ok = Cantella.Discogs.queue(%{"task" => "discography", "artist_id" => "a-1"}, "x", 2)
    :ok = Cantella.Discogs.queue(%{"task" => "match_edition", "release_id" => "r-1"}, "y", 1)

    queues = Repo.all(from j in Oban.Job, select: j.queue) |> Enum.sort()
    assert queues == ["discogs_detail", "discogs_identity"]
    assert Cantella.Discogs.Connection.queued() == 2
  end

  describe "the migration" do
    unless Code.ensure_loaded?(Cantella.Repo.Migrations.SplitDiscogsMusicbrainzQueues),
      do:
        Code.require_file(
          "priv/repo/migrations/20261128120000_split_discogs_musicbrainz_queues.exs"
        )

    @migration Cantella.Repo.Migrations.SplitDiscogsMusicbrainzQueues

    defp insert_job(queue, worker, args, state \\ "available") do
      Repo.insert!(%Oban.Job{queue: queue, worker: worker, args: args, state: state})
    end

    test "moves waiting jobs to their lane's queue, and leaves finished ones" do
      match = insert_job("discogs", "Cantella.Discogs.Worker", %{"task" => "match_edition"})
      disco = insert_job("discogs", "Cantella.Discogs.Worker", %{"task" => "discography"})
      due = insert_job("discogs", "Cantella.Discogs.Worker", %{"task" => "refresh_due"})

      asked =
        insert_job("discogs", "Cantella.Discogs.Worker", %{"task" => "related", "asked" => true})

      done =
        insert_job(
          "discogs",
          "Cantella.Discogs.Worker",
          %{"task" => "match_edition"},
          "completed"
        )

      mb = insert_job("musicbrainz", "Cantella.MusicBrainz.Worker", %{"task" => "cross_link"})
      other = insert_job("artwork", "Cantella.Artwork.Worker", %{"task" => "sweep"})

      for service <- ~w(discogs musicbrainz), do: Repo.query!(@migration.move_up_sql(service))

      queue = fn job -> Repo.reload!(job).queue end
      assert queue.(match) == "discogs_identity"
      assert queue.(disco) == "discogs_detail"
      assert queue.(due) == "discogs_refresh"
      assert queue.(asked) == "discogs_identity"
      assert queue.(done) == "discogs"
      assert queue.(mb) == "musicbrainz_detail"
      assert queue.(other) == "artwork"

      for service <- ~w(discogs musicbrainz), do: Repo.query!(@migration.move_down_sql(service))
      assert queue.(match) == "discogs"
      assert queue.(mb) == "musicbrainz"
    end
  end
end
