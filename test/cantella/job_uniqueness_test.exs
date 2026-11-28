defmodule Cantella.JobUniquenessTest do
  # Catch-up passes re-queue work that may already be waiting. A waiting job
  # must count as a duplicate however long ago it was queued, or the queue
  # fills with copies (it reached ~100,000 on a first scan).
  use Cantella.DataCase, async: false
  use Oban.Testing, repo: Cantella.Repo

  import Ecto.Query

  @args %{"task" => "match_edition", "release_id" => "r-1", "asked" => false}

  for {source, worker, queue_fun} <- [
        {"Discogs", Cantella.Discogs.Worker, quote(do: &Cantella.Discogs.queue/3)},
        {"MusicBrainz", Cantella.MusicBrainz.Worker, quote(do: &Cantella.MusicBrainz.queue/3)}
      ] do
    test "#{source}: a job still waiting isn't queued again, however old" do
      queue = unquote(queue_fun)
      :ok = queue.(@args, "first", 3)

      # Well past Oban's default 60 second look-back.
      Repo.update_all(
        from(j in Oban.Job),
        set: [inserted_at: DateTime.add(DateTime.utc_now(), -3600)]
      )

      :ok = queue.(@args, "again", 3)

      assert [_] = all_enqueued(worker: unquote(worker))
    end
  end
end
