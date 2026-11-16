defmodule SongOrbit.AcoustID do
  @moduledoc """
  AcoustID, switched on by `ACOUSTID_KEY` (#66, decisions 2 and 8). It
  works alone or beside MusicBrainz and Discogs (ADR-0011).

  Each audio payload is fingerprinted once, on this machine, by `fpcalc`;
  only the lookup goes to AcoustID. A sure match (a score of at least 0.9
  naming one MusicBrainz recording) identifies the audio: its Tracks join
  that Recording (ADR-0003), and the recording and AcoustID IDs become
  Suggested values for its files. Anything less identifies nothing. No
  file changes until an Editor accepts.

  Lookups go through the one `:acoustid` queue (`Worker`), paced by
  `Pacer`. Changes are broadcast on the `"acoustid"` topic.
  """

  import Ecto.Query

  alias SongOrbit.{Authorization, Repo, Settings}
  alias SongOrbit.AcoustID.{Client, Fingerprint, Worker}
  alias SongOrbit.Library.{AudioFile, StorageRoot}

  @pubsub SongOrbit.PubSub
  @topic "acoustid"
  @sure 0.9

  ## Connection

  @doc "The application key, or nil when AcoustID isn't switched on."
  def key do
    case Application.get_env(:song_orbit, :acoustid_key) do
      key when is_binary(key) and key != "" -> key
      _ -> nil
    end
  end

  def configured?, do: key() != nil

  @doc "At startup: forgets a refusal (the key may have changed) and looks for audio to identify."
  def connect do
    if configured?() and migrated?() do
      update_status(%{"refused" => false})
      queue_sweep()
    end

    :ok
  end

  defp migrated? do
    Ecto.Migrator.migrations(Repo) |> Enum.all?(fn {status, _, _} -> status == :up end)
  end

  @doc """
  The connection as last seen: the last answer, whether the key was
  refused, since when AcoustID hasn't answered, and how much audio is
  fingerprinted and identified.
  """
  def status do
    stored = Settings.get("acoustid_status", %{})

    counts =
      Repo.all(
        from f in Fingerprint,
          group_by: f.outcome,
          select: {f.outcome, count()}
      )
      |> Map.new()

    %{
      configured: configured?(),
      last_ok_at: datetime(stored["last_ok_at"]),
      failing_since: datetime(stored["failing_since"]),
      refused: stored["refused"] == true,
      looked_up: counts |> Map.delete(nil) |> Map.values() |> Enum.sum(),
      identified: Map.get(counts, :identified, 0)
    }
  end

  @doc "AcoustID jobs waiting to go."
  def queued do
    Repo.aggregate(
      from(j in Oban.Job,
        where: j.queue == "acoustid" and j.state in ["available", "scheduled", "retryable"]
      ),
      :count
    )
  end

  @doc "Whether Admins should hear about the connection: refused, or failing for over an hour."
  def failing?(status \\ status()) do
    status.configured and
      (status.refused or
         (status.failing_since != nil and
            DateTime.diff(DateTime.utc_now(), status.failing_since) > 3600))
  end

  # A refusal is retried at most every five minutes, without asking
  # AcoustID in between.
  defp lookup(duration, fingerprint) do
    status = Settings.get("acoustid_status", %{})
    checked = datetime(status["checked_at"])

    if (status["refused"] == true and checked) &&
         DateTime.diff(DateTime.utc_now(), checked) < 300 do
      {:error, :refused}
    else
      result = Client.lookup(key(), duration, fingerprint)
      record(result)
      result
    end
  end

  defp record(result) do
    now = DateTime.to_iso8601(DateTime.utc_now())
    before = Settings.get("acoustid_status", %{})

    changes =
      case result do
        {:error, :refused} ->
          %{"refused" => true, "failing_since" => before["failing_since"] || now}

        {:error, :unavailable} ->
          %{"failing_since" => before["failing_since"] || now}

        _answered ->
          %{"refused" => false, "failing_since" => nil, "last_ok_at" => now}
      end

    update_status(Map.put(changes, "checked_at", now))

    if Map.take(before, ["refused", "failing_since"]) !=
         Map.take(Settings.get("acoustid_status"), ["refused", "failing_since"]),
       do: broadcast()
  end

  defp update_status(changes),
    do: Settings.put("acoustid_status", Map.merge(Settings.get("acoustid_status", %{}), changes))

  defp datetime(nil), do: nil

  defp datetime(iso) do
    {:ok, dt, _} = DateTime.from_iso8601(iso)
    dt
  end

  ## Jobs

  @doc "After cataloguing: looks for audio not yet fingerprinted."
  def after_cataloguing do
    if configured?(), do: queue_sweep()
    :ok
  end

  defp queue_sweep, do: queue(%{"task" => "sweep"}, "AcoustID · look for audio to identify")

  defp queue(args, label, priority \\ 0) do
    {:ok, _} = args |> Worker.new(meta: %{label: label}, priority: priority) |> Oban.insert()
    :ok
  end

  @doc false
  def perform(%{"task" => "sweep"}), do: sweep()
  def perform(%{"task" => "identify", "fingerprint_id" => id}), do: identify(id)

  # Every present, catalogued audio payload with no fingerprint yet, and
  # any not looked up (a lost job, or a refusal).
  defp sweep do
    hashes =
      Repo.all(
        from f in AudioFile,
          as: :f,
          where: is_nil(f.missing_since) and not is_nil(f.track_id) and not is_nil(f.audio_hash),
          where:
            not exists(from p in Fingerprint, where: p.audio_hash == parent_as(:f).audio_hash),
          distinct: true,
          select: f.audio_hash
      )

    now = DateTime.utc_now(:second)

    Repo.insert_all(
      Fingerprint,
      Enum.map(hashes, &%{audio_hash: &1, releases: [], inserted_at: now, updated_at: now}),
      on_conflict: :nothing
    )

    for id <- Repo.all(from p in Fingerprint, where: is_nil(p.looked_up_at), select: p.id),
        do: queue(%{"task" => "identify", "fingerprint_id" => id}, "AcoustID · identify a track")

    :ok
  end

  defp identify(id) do
    with %Fingerprint{looked_up_at: nil} = print <- Repo.get(Fingerprint, id),
         {:ok, print} <- fingerprinted(print),
         {:ok, answer} <- lookup(print.duration, print.fingerprint) do
      print =
        print
        |> Ecto.Changeset.change(
          Map.merge(outcome(answer), %{looked_up_at: DateTime.utc_now(:second)})
        )
        |> Repo.update!()

      if print.outcome == :identified do
        recatalogue(print.audio_hash)

        if SongOrbit.MusicBrainz.configured?(),
          do: SongOrbit.MusicBrainz.Editions.reconsider(print.audio_hash)
      end

      broadcast()
    else
      {:error, reason} when reason in [:refused, :unavailable] -> {:error, reason}
      _ -> :ok
    end
  end

  # Fingerprints a present copy of the audio, once.
  defp fingerprinted(%Fingerprint{fingerprint: text} = print) when is_binary(text),
    do: {:ok, print}

  defp fingerprinted(print) do
    path =
      Repo.one(
        from f in AudioFile,
          join: r in StorageRoot,
          on: r.id == f.storage_root_id,
          where: f.audio_hash == ^print.audio_hash and is_nil(f.missing_since),
          limit: 1,
          select: fragment("? || '/' || ?", r.path, f.relative_path)
      )

    fingerprinter = Application.fetch_env!(:song_orbit, :acoustid)[:fingerprinter]

    case path && fingerprinter.fingerprint(path) do
      {:ok, %{duration: duration, fingerprint: fingerprint}} ->
        {:ok,
         print
         |> Ecto.Changeset.change(duration: duration, fingerprint: fingerprint, error: nil)
         |> Repo.update!()}

      {:error, reason} ->
        print
        |> Ecto.Changeset.change(error: reason, looked_up_at: DateTime.utc_now(:second))
        |> Repo.update!()

        :error

      nil ->
        :error
    end
  end

  @doc false
  # What an answer says: identified only by a sure match naming exactly
  # one recording.
  def outcome(%{"results" => results}) when is_list(results) and results != [] do
    best = Enum.max_by(results, &(&1["score"] || 0))
    recordings = (best["recordings"] || []) |> Enum.map(& &1["id"]) |> Enum.uniq()

    case {best["score"] || 0, recordings} do
      {score, [recording]} when score >= @sure ->
        %{
          outcome: :identified,
          score: score,
          acoustid_id: best["id"],
          recording_mbid: recording,
          releases: releases(hd(best["recordings"]))
        }

      {score, _} ->
        %{outcome: :doubtful, score: score, acoustid_id: nil, recording_mbid: nil, releases: []}
    end
  end

  def outcome(_answer),
    do: %{outcome: :unknown, score: nil, acoustid_id: nil, recording_mbid: nil, releases: []}

  # The MusicBrainz releases holding the recording, with where on each it
  # sits, for matching editions.
  defp releases(recording) do
    for release <- recording["releases"] || [], is_binary(release["id"]) do
      %{
        "id" => release["id"],
        "title" => release["title"],
        "country" => release["country"],
        "track_count" => release["track_count"],
        "positions" =>
          for(
            medium <- release["mediums"] || [],
            track <- medium["tracks"] || [],
            do: [medium["position"], track["position"]]
          )
      }
    end
  end

  # Catalogues the audio's files again, so their Tracks join the Recording.
  defp recatalogue(audio_hash) do
    Repo.update_all(
      from(f in AudioFile, where: f.audio_hash == ^audio_hash and is_nil(f.missing_since)),
      set: [catalogued_at: nil]
    )

    SongOrbit.Catalogue.resume()
  end

  ## Reading

  @doc "The MusicBrainz recording AcoustID identified an Audio File's audio as, or nil."
  def recording_for(%AudioFile{audio_hash: nil}), do: nil

  def recording_for(%AudioFile{audio_hash: hash}) do
    Repo.one(
      from p in Fingerprint,
        where: p.audio_hash == ^hash and p.outcome == :identified,
        select: p.recording_mbid
    )
  end

  @doc "What AcoustID identified, by audio hash: `hash => %Fingerprint{}`."
  def identified(hashes) do
    Repo.all(from p in Fingerprint, where: p.audio_hash in ^hashes and p.outcome == :identified)
    |> Map.new(&{&1.audio_hash, &1})
  end

  @doc "What needs attention: (for Admins) a refused key or a failing connection."
  def attention(scope),
    do: %{failing: Authorization.can?(scope, :manage_settings) and failing?()}

  ## Updates

  def subscribe, do: Phoenix.PubSub.subscribe(@pubsub, @topic)

  @doc false
  def broadcast do
    Phoenix.PubSub.broadcast(@pubsub, @topic, {:acoustid, :changed})
    :ok
  end
end
