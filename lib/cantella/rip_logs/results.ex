defmodule Cantella.RipLogs.Results do
  @moduledoc false
  # Rip-log verdicts, mismatches, problems, and Needs-attention counts.

  import Ecto.Query

  alias Cantella.Repo
  alias Cantella.RipLogs
  alias Cantella.RipLogs.{Accuracy, Check, Log, Lookup, Verification}

  def lookups(release_id) do
    keys =
      release_id |> for_release() |> Enum.map(&RipLogs.lookup_key/1) |> Enum.reject(&is_nil/1)

    Repo.all(from l in Lookup, where: l.toc in ^keys) |> Map.new(&{&1.toc, &1})
  end

  @doc """
  Whether other rips agree with one file a log describes: `Accuracy`'s
  answer for its track, or nil when there's nothing to go on.
  """
  def accuracy(%Log{} = log, track, %Verification{} = verification, lookups) do
    case lookups[RipLogs.lookup_key(log)] do
      nil -> nil
      lookup -> Accuracy.track(verification.computed, track["position"], log.audio_tracks, lookup)
    end
  end

  def accuracy(_log, _track, _verification, _lookups), do: nil

  @doc "What other rips say of one file, from its verdict's log, or nil."
  def file_accuracy(%Verification{rip_log: %Log{} = log} = verification) do
    track = Enum.find(log.tracks, &(verification.audio_file_id in (&1["audio_file_ids"] || [])))

    with key when is_binary(key) <- RipLogs.lookup_key(log),
         %Lookup{} = lookup <- Repo.get(Lookup, key),
         %{} <- track do
      accuracy(log, track, verification, %{key => lookup})
    else
      _ -> nil
    end
  end

  def file_accuracy(_verification), do: nil

  @doc "Files whose disc the databases know, but whose audio no one else's rip agrees with."
  def disagreements(preload \\ [audio_file: :storage_root]) do
    logs = Repo.all(from l in Log, where: not is_nil(l.disc_number), preload: [release: :artist])
    keys = logs |> Enum.map(&RipLogs.lookup_key/1) |> Enum.reject(&is_nil/1) |> Enum.uniq()
    lookups = Repo.all(from l in Lookup, where: l.toc in ^keys) |> Map.new(&{&1.toc, &1})
    ids = for log <- logs, t <- log.tracks, id <- t["audio_file_ids"] || [], do: id

    verifications =
      Repo.all(
        from v in Verification,
          join: f in assoc(v, :audio_file),
          where: v.audio_file_id in ^ids and is_nil(f.missing_since),
          preload: ^preload
      )
      |> Map.new(&{&1.audio_file_id, &1})

    for log <- logs,
        track <- log.tracks,
        id <- track["audio_file_ids"] || [],
        v = verifications[id],
        %{verdict: :disagrees} <- [accuracy(log, track, v, lookups)],
        uniq: true do
      {log.release, v}
    end
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Enum.sort_by(fn {release, _} -> {release.artist && release.artist.name, release.title} end)
  end

  # Present lossless files with their Track's place, by Release.

  @doc "A Release's logs, placed ones by disc first."
  def for_release(release_id) do
    Repo.all(
      from l in Log,
        where: l.release_id == ^release_id,
        order_by: [asc_nulls_last: l.disc_number, asc: l.path, asc: l.session]
    )
  end

  @doc "A Release's files' verdicts, by Audio File ID."
  def verifications(release_id) do
    Repo.all(from v in Verification, where: v.release_id == ^release_id)
    |> Map.new(&{&1.audio_file_id, &1})
  end

  @doc "One Audio File's verdict, with the log it rests on, or nil."
  def verification(audio_file_id) do
    Repo.one(from v in Verification, where: v.audio_file_id == ^audio_file_id, preload: :rip_log)
  end

  @doc "Files whose audio differs from their rip log, with their Release, by Release."
  def mismatches do
    Repo.all(
      from v in Verification,
        join: f in assoc(v, :audio_file),
        where: v.verdict == :mismatch and is_nil(f.missing_since),
        preload: [:rip_log, audio_file: :storage_root, release: :artist]
    )
    |> Enum.group_by(& &1.release)
    |> Enum.sort_by(fn {release, _} -> {release.artist && release.artist.name, release.title} end)
  end

  @doc "Releases whose logs say something went wrong, with those logs."
  def with_problems do
    Repo.all(
      from l in Log,
        where: fragment("cardinality(?) > 0", l.problems),
        order_by: [l.release_id, l.disc_number, l.path, l.session],
        preload: [release: :artist]
    )
    |> Enum.group_by(& &1.release)
    |> Enum.sort_by(fn {release, _} -> {release.artist && release.artist.name, release.title} end)
  end

  @doc "Releases with `.log` files that couldn't be read as rip logs, with their paths."
  def unread do
    Repo.all(
      from c in Check,
        where: fragment("cardinality(?) > 0", c.unread),
        preload: [release: :artist]
    )
    |> Enum.map(&{&1.release, &1.unread})
    |> Enum.sort_by(fn {release, _} -> {release.artist && release.artist.name, release.title} end)
  end

  @doc """
  For Needs attention: Releases whose logs show problems, and files whose
  audio differs from their log, with a few Releases of each.
  """
  def attention do
    rows = with_problems()
    mismatches = mismatches()
    unread = unread()
    # Only counted here, so the files themselves, tags and all, stay unread.
    disagreements = disagreements([])

    %{
      count: length(rows),
      examples: rows |> Enum.take(3) |> Enum.map(&elem(&1, 0)),
      mismatches: mismatches |> Enum.map(&length(elem(&1, 1))) |> Enum.sum(),
      mismatch_examples: mismatches |> Enum.take(3) |> Enum.map(&elem(&1, 0)),
      disagreements: disagreements |> Enum.map(&length(elem(&1, 1))) |> Enum.sum(),
      disagreement_examples: disagreements |> Enum.take(3) |> Enum.map(&elem(&1, 0)),
      unread: unread |> Enum.map(&length(elem(&1, 1))) |> Enum.sum(),
      unread_examples: unread |> Enum.take(3) |> Enum.map(&elem(&1, 0))
    }
  end
end
