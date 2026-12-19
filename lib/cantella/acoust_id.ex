defmodule Cantella.AcoustID do
  @moduledoc """
  AcoustID, switched on by `ACOUSTID_KEY` (#66, decisions 2 and 8). It
  works alone or beside MusicBrainz and Discogs (ADR-0011).

  Each audio payload is fingerprinted once, on this machine, by `fpcalc`;
  only the lookup goes to AcoustID.   A sure match (a score of at least 0.9
  naming one MusicBrainz recording) identifies the audio: its Tracks join
  that Recording (ADR-0003), and the recording and AcoustID IDs become
  Suggested values for its files. Anything less is doubtful: the
  alternatives wait for an Editor to confirm one or choose None of these.
  Identified audio with no album yet waits for the Editor to pick which
  MusicBrainz release AcoustID listed; that places tags through a Tag
  Change. No file changes until an Editor accepts.

  Lookups go through the one `:acoustid` queue (`Worker`), paced by
  `Pacer`. Changes are broadcast on the `"acoustid"` topic.
  """

  import Ecto.Query

  alias Cantella.{Authorization, Repo, Settings}
  alias Cantella.Accounts.Scope
  alias Cantella.AcoustID.{Client, Fingerprint, Worker}
  alias Cantella.Library.{AudioFile, StorageRoot}

  @topic "acoustid"
  @sure 0.9

  ## Connection

  @doc "The application key, or nil when AcoustID isn't switched on."
  def key do
    case Application.get_env(:cantella, :acoustid_key) do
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
  # any not looked up (a lost job or a refusal). What AcoustID answered is
  # kept, even when it was nothing to show: asking again returns the same.
  defp sweep do
    hashes =
      Repo.all(
        from f in AudioFile,
          as: :f,
          where:
            is_nil(f.missing_since) and not is_nil(f.audio_hash) and
              (not is_nil(f.track_id) or not is_nil(f.recording_id)),
          where:
            not exists(from p in Fingerprint, where: p.audio_hash == parent_as(:f).audio_hash),
          distinct: true,
          select: f.audio_hash
      )

    now = DateTime.utc_now(:second)

    Repo.insert_all(
      Fingerprint,
      Enum.map(
        hashes,
        &%{
          audio_hash: &1,
          releases: [],
          alternatives: [],
          inserted_at: now,
          updated_at: now
        }
      ),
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

        if Cantella.MusicBrainz.configured?(),
          do: Cantella.MusicBrainz.Editions.reconsider(print.audio_hash)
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

    fingerprinter = Application.fetch_env!(:cantella, :acoustid)[:fingerprinter]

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
  # one recording. Anything else with results keeps its alternatives for
  # an Editor.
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
          releases: releases(hd(best["recordings"])),
          alternatives: []
        }

      {score, _} ->
        %{
          outcome: :doubtful,
          score: score,
          acoustid_id: nil,
          recording_mbid: nil,
          releases: [],
          alternatives: alternatives(results)
        }
    end
  end

  def outcome(_answer),
    do: %{
      outcome: :unknown,
      score: nil,
      acoustid_id: nil,
      recording_mbid: nil,
      releases: [],
      alternatives: []
    }

  # Every recording AcoustID offered, highest score first, one row per
  # recording id.
  defp alternatives(results) do
    for result <- results,
        recording <- result["recordings"] || [],
        is_binary(recording["id"]),
        reduce: %{} do
      acc ->
        score = result["score"] || 0
        id = recording["id"]

        case acc[id] do
          %{score: previous} when previous >= score ->
            acc

          _ ->
            Map.put(acc, id, %{
              "recording_id" => id,
              "title" => recording["title"],
              "artists" => artists(recording),
              "duration_ms" => duration_ms(recording),
              "score" => score,
              "acoustid_id" => result["id"],
              "releases" => releases(recording)
            })
        end
    end
    |> Map.values()
    |> Enum.sort_by(&(-&1["score"]))
  end

  defp artists(recording) do
    case for(%{"name" => name} <- recording["artists"] || [], is_binary(name), do: name) do
      [] -> nil
      names -> Enum.join(names, ", ")
    end
  end

  defp duration_ms(%{"duration" => seconds}) when is_number(seconds), do: round(seconds * 1000)
  defp duration_ms(_recording), do: nil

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
  defp recatalogue(audio_hash), do: recatalogue_hash(audio_hash)

  @doc false
  def recatalogue_hash(audio_hash) do
    Repo.update_all(
      from(f in AudioFile, where: f.audio_hash == ^audio_hash and is_nil(f.missing_since)),
      set: [catalogued_at: nil]
    )

    Cantella.Catalogue.resume()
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

  @doc "The IDs AcoustID identified, by audio hash: `hash => %{recording_mbid, acoustid_id}`."
  def identified(hashes) do
    # Only these: the fingerprints themselves are large.
    Repo.all(
      from p in Fingerprint,
        where: p.audio_hash in ^hashes and p.outcome == :identified,
        select: {p.audio_hash, map(p, [:recording_mbid, :acoustid_id])}
    )
    |> Map.new()
  end

  @doc """
  What needs attention: doubtful matches waiting for an Editor, identified
  audio that still has no Release to place on, and (for Admins) a refused
  key or a failing connection.
  """
  def attention(scope) do
    editor? = Authorization.can?(scope, :edit_library)

    doubtful = if editor?, do: doubtful_summary(), else: %{count: 0, examples: []}
    unplaced = if editor?, do: unplaced_summary(), else: %{count: 0, examples: []}

    %{
      doubtful: doubtful,
      unplaced: unplaced,
      failing: Authorization.can?(scope, :manage_settings) and failing?()
    }
  end

  @doc """
  Doubtful fingerprints with alternatives, for an Editor to confirm or
  dismiss. Each row is `%{fingerprint, file, release, track}`.
  """
  def waiting(%Scope{} = scope) do
    with :ok <- Authorization.authorize(scope, :edit_library) do
      {:ok, waiting_rows()}
    end
  end

  @doc """
  Identified audio that still has no Track or Release: the Editor picks
  which MusicBrainz release AcoustID listed. Each row is
  `%{fingerprint, file, release, track}` with release and track nil.
  """
  def unplaced(%Scope{} = scope) do
    with :ok <- Authorization.authorize(scope, :edit_library) do
      {:ok, unplaced_rows()}
    end
  end

  defdelegate place(scope, fingerprint_id, release_mbid), to: Cantella.AcoustID.Place

  # Every field but the raw fingerprint, which is big and which nothing
  # that lists doubtful or unplaced matches reads.
  @light_fields Fingerprint.__schema__(:fields) -- [:fingerprint]

  defp waiting_query do
    from p in Fingerprint,
      where:
        p.outcome == :doubtful and is_nil(p.dismissed_at) and
          fragment("cardinality(?) > 0", p.alternatives),
      order_by: [desc: p.score, asc: p.looked_up_at]
  end

  defp unplaced_query do
    from p in Fingerprint,
      where: p.outcome == :identified and fragment("cardinality(?) > 0", p.releases),
      order_by: [desc: p.looked_up_at]
  end

  defp waiting_rows,
    do: waiting_query() |> select([p], struct(p, ^@light_fields)) |> Repo.all() |> rows_for()

  defp unplaced_rows do
    prints = unplaced_query() |> select([p], struct(p, ^@light_fields)) |> Repo.all()
    for %{file: %{track_id: nil}} = row <- rows_for(prints), do: row
  end

  # What Needs attention shows: how many, and the first few in full. The
  # count doesn't need every row built.
  defp doubtful_summary do
    count = Repo.aggregate(waiting_query() |> exclude(:order_by), :count)

    examples =
      waiting_query() |> limit(3) |> select([p], struct(p, ^@light_fields)) |> Repo.all()

    %{count: count, examples: rows_for(examples)}
  end

  defp unplaced_summary do
    prints = unplaced_query() |> select([p], struct(p, [:id, :audio_hash])) |> Repo.all()

    # Each print is judged by its first present file.
    firsts =
      Repo.all(
        from f in AudioFile,
          where: f.audio_hash in ^Enum.map(prints, & &1.audio_hash) and is_nil(f.missing_since),
          order_by: [asc: f.first_seen_at],
          select: {f.audio_hash, f.track_id}
      )
      |> Enum.uniq_by(&elem(&1, 0))
      |> Map.new()

    unplaced =
      Enum.filter(
        prints,
        &(Map.has_key?(firsts, &1.audio_hash) and is_nil(firsts[&1.audio_hash]))
      )

    examples =
      case Enum.take(unplaced, 3) do
        [] ->
          []

        first ->
          ids = Enum.map(first, & &1.id)

          unplaced_query()
          |> where([p], p.id in ^ids)
          |> select([p], struct(p, ^@light_fields))
          |> Repo.all()
          |> rows_for()
      end

    %{count: length(unplaced), examples: examples}
  end

  defp rows_for(prints) do
    hashes = Enum.map(prints, & &1.audio_hash)

    files =
      Repo.all(
        from f in AudioFile,
          where: f.audio_hash in ^hashes and is_nil(f.missing_since),
          preload: [:storage_root, track: [release: :artist]],
          order_by: [asc: f.first_seen_at]
      )
      |> Enum.group_by(& &1.audio_hash)

    for print <- prints do
      file = files |> Map.get(print.audio_hash, []) |> List.first()
      track = file && file.track
      release = track && track.release

      %{fingerprint: print, file: file, track: track, release: release}
    end
  end

  ## Confirming

  @doc """
  An Editor chooses one of a doubtful fingerprint's alternatives. The
  audio is identified as that recording; its files are catalogued again
  so their Tracks join it.
  """
  def confirm(%Scope{} = scope, fingerprint_id, recording_mbid) do
    with :ok <- Authorization.authorize(scope, :edit_library),
         %Fingerprint{outcome: :doubtful, dismissed_at: nil} = print <-
           Repo.get(Fingerprint, fingerprint_id),
         %{} = chosen <- Enum.find(print.alternatives, &(&1["recording_id"] == recording_mbid)) do
      print =
        print
        |> Ecto.Changeset.change(
          outcome: :identified,
          recording_mbid: chosen["recording_id"],
          acoustid_id: chosen["acoustid_id"],
          score: chosen["score"],
          releases: chosen["releases"] || [],
          alternatives: [],
          dismissed_at: nil
        )
        |> Repo.update!()

      recatalogue(print.audio_hash)

      if Cantella.MusicBrainz.configured?(),
        do: Cantella.MusicBrainz.Editions.reconsider(print.audio_hash)

      broadcast()
      {:ok, print}
    else
      nil -> {:error, :not_found}
      %Fingerprint{} -> {:error, :not_found}
      error -> error
    end
  end

  @doc """
  Confirms the best-scoring alternative of each of these doubtful
  fingerprints at once. Returns `{:ok, confirmed}`, the number that were
  still waiting.
  """
  def confirm_best(%Scope{} = scope, fingerprint_ids) do
    with :ok <- Authorization.authorize(scope, :edit_library) do
      confirmed =
        for id <- fingerprint_ids,
            %Fingerprint{outcome: :doubtful, dismissed_at: nil, alternatives: [best | _]} <-
              [Repo.get(Fingerprint, id)],
            {:ok, _} <- [confirm(scope, id, best["recording_id"])],
            reduce: 0,
            do: (n -> n + 1)

      {:ok, confirmed}
    end
  end

  @doc "None of these: the alternatives are dismissed and leave Needs attention."
  def dismiss(%Scope{} = scope, fingerprint_id) do
    with :ok <- Authorization.authorize(scope, :edit_library),
         %Fingerprint{outcome: :doubtful, dismissed_at: nil} = print <-
           Repo.get(Fingerprint, fingerprint_id) do
      print
      |> Ecto.Changeset.change(dismissed_at: DateTime.utc_now(:second))
      |> Repo.update!()

      broadcast()
      :ok
    else
      nil -> {:error, :not_found}
      %Fingerprint{} -> {:error, :not_found}
      error -> error
    end
  end

  ## Updates

  def subscribe, do: Cantella.Events.subscribe(@topic)

  @doc false
  def broadcast do
    Cantella.Events.broadcast(@topic, {:acoustid, :changed})
    :ok
  end
end
