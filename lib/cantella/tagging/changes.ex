defmodule Cantella.Tagging.Changes do
  @moduledoc false
  # Record and perform Tag Changes.

  import Ecto.Query

  alias Cantella.{Authorization, Catalogue, Repo}
  alias Cantella.Accounts.Scope
  alias Cantella.Catalogue.Release

  alias Cantella.Tagging.{
    Fields,
    History,
    Pending,
    TagChange,
    TagChangeFile,
    TagWriteWorker,
    Unwritten,
    Writer
  }

  @doc """
  Records an approved Release edit as a Tag Change and queues writing it.
  `details` may note where accepted values came from: `%{"accepted" =>
  %{field => [source]}}`.
  """
  def create_change(%Scope{} = scope, %Release{} = release, plan, opts \\ []) do
    fields = Enum.sort_by(plan.edited, fn f -> Enum.find_index(Fields.fields(), &(&1 == f)) end)

    record_change(scope, plan,
      kind: :release_edit,
      summary: "#{release.title}: #{Enum.map_join(fields, ", ", &Fields.label/1)}",
      release_id: release.id,
      label: release.title,
      details: Keyword.get(opts, :details, %{})
    )
  end

  @doc """
  Records a proposed Release edit as a Tag Change that waits to be written
  (Policies, never silent overwrite). Every file stays `:unwritten`; an
  Editor writes them through Unwritten. `user_id` may be nil when a
  scheduled Policy proposed it.
  """
  def propose_change(%Release{} = release, plan, opts),
    do: propose_change(nil, release, plan, opts)

  def propose_change(scope, %Release{} = release, plan, opts) do
    with :ok <- propose_allowed(scope) do
      fields = Enum.sort_by(plan.edited, fn f -> Enum.find_index(Fields.fields(), &(&1 == f)) end)

      record_change(scope, plan,
        kind: :release_edit,
        summary: "#{release.title}: #{Enum.map_join(fields, ", ", &Fields.label/1)}",
        release_id: release.id,
        label: release.title,
        details: Keyword.get(opts, :details, %{}),
        propose?: true
      )
    end
  end

  defp propose_allowed(%Scope{} = scope), do: Authorization.authorize(scope, :edit_library)
  defp propose_allowed(nil), do: :ok

  @doc false
  # Records an approved plan as a Tag Change of `kind`, discards the waiting
  # edits it lists (`plan.discard`), and queues writing the rest — unless
  # `propose?: true`, in which case every file waits as unwritten.
  def record_change(scope, plan, opts) do
    with :ok <- record_allowed(scope, opts) do
      propose? = Keyword.get(opts, :propose?, false)

      {:ok, change} =
        Repo.transact(fn ->
          change =
            Repo.insert!(%TagChange{
              kind: Keyword.fetch!(opts, :kind),
              summary: Keyword.fetch!(opts, :summary),
              release_id: opts[:release_id],
              artist_id: opts[:artist_id],
              details: Keyword.get(opts, :details, %{}),
              user_id: user_id(scope)
            })

          if propose? do
            for entry <- plan.files ++ plan.unwritable do
              insert_file!(change, entry, :unwritten, Map.get(entry, :reason))
            end
          else
            for entry <- plan.files, do: insert_file!(change, entry, :pending, nil)

            for entry <- plan.unwritable,
                do: insert_file!(change, entry, :unwritten, entry.reason)
          end

          Repo.update_all(
            # Only what is still waiting: another Editor may have written or
            # discarded one since this was planned.
            from(f in TagChangeFile,
              where:
                f.id in ^Map.get(plan, :discard, []) and
                  f.status in [:pending, :unwritten, :conflict]
            ),
            set: [status: :discarded, updated_at: DateTime.utc_now()]
          )

          unless propose? do
            {:ok, _job} =
              %{tag_change_id: change.id}
              |> TagWriteWorker.new(
                meta: %{label: "Write tags · #{Keyword.fetch!(opts, :label)}"}
              )
              |> Oban.insert()
          end

          {:ok, change}
        end)

      Cantella.Activity.broadcast_change()
      History.broadcast(change)
      {:ok, change}
    end
  end

  defp record_allowed(%Scope{} = scope, _opts), do: Authorization.authorize(scope, :edit_library)
  defp record_allowed(nil, opts), do: if(opts[:propose?], do: :ok, else: {:error, :unauthorized})
  defp user_id(%Scope{user: %{id: id}}), do: id
  defp user_id(_), do: nil

  defp insert_file!(change, entry, status, error) do
    Repo.insert!(%TagChangeFile{
      tag_change_id: change.id,
      audio_file_id: entry.file.id,
      tag_format: entry.tag_format,
      fields:
        Map.new(entry.fields, fn {field, {old, new}} ->
          {field, %{"old" => Fields.shown(field, old), "new" => Fields.shown(field, new)}}
        end),
      instructions:
        Map.merge(
          %{"set" => entry.instructions.set, "delete" => entry.instructions.delete},
          Map.take(entry.instructions, [:pictures, :pictures_before])
          |> Map.new(fn {key, value} -> {to_string(key), value} end)
        ),
      changes: Pending.encode(entry.changes),
      # The front cover is shown, but put back by its pictures, not as a field.
      # Tags named as the file names them (a Copy update) are only shown:
      # those are put back from the Tag Snapshot.
      previous:
        if(entry[:raw_tags],
          do: %{},
          else:
            Pending.encode(
              for {field, {old, _new}} <- entry.fields,
                  field != :front_cover,
                  into: %{},
                  do: {field, previous_value(entry.file, field, old)}
            )
        ),
      restore_snapshot_id: entry[:restore] && entry.restore.id,
      status: status,
      error: error
    })
  end

  @doc """
  Queues the writing of Tag Changes a restart cut off, so each carries on
  with the files it hadn't reached. Run after `Activity.recover_interrupted/1`
  has failed the jobs that were executing. Returns how many it queued.
  """
  def resume_interrupted(started_before) do
    live = ~w(available scheduled executing retryable)

    ids =
      Repo.all(
        from c in TagChange,
          where: c.status == :running and c.updated_at < ^started_before,
          select: c.id
      )
      |> Enum.reject(&live_job?(&1, live))

    Enum.each(ids, fn id ->
      {:ok, _job} =
        %{tag_change_id: id}
        |> TagWriteWorker.new(meta: %{label: "Write tags · picked up again after a restart"})
        |> Oban.insert()
    end)

    if ids != [], do: Cantella.Activity.broadcast_change()
    length(ids)
  end

  defp live_job?(id, states) do
    Repo.exists?(
      from j in Oban.Job,
        where:
          j.worker == "Cantella.Tagging.TagWriteWorker" and j.state in ^states and
            fragment("?->>'tag_change_id' = ?", j.args, ^id)
    )
  end

  @doc "Writes a Tag Change's pending files, then catalogues its Release again."
  def perform_change(id) do
    case Repo.get(TagChange, id) do
      nil ->
        :ok

      change ->
        change = change |> Ecto.Changeset.change(status: :running) |> Repo.update!()
        History.broadcast(change)

        # An Artwork Change's folder images go first: they're kept either way.
        change = Cantella.Artwork.Folder.perform_change(change)

        Repo.all(
          from f in TagChangeFile,
            where: f.tag_change_id == ^id and f.status == :pending,
            order_by: f.inserted_at
        )
        |> Enum.each(fn change_file ->
          # Looked at again: an Undo started meanwhile may have discarded it,
          # and a discarded edit must never reach the file.
          if still_pending?(change_file), do: write_one!(change_file)
          History.broadcast(change)
        end)

        if change.kind == :artist_edit and change.artist_id,
          do: Catalogue.rename_artist!(change.artist_id, change.details["name"])

        if change.kind == :add_files,
          do: Catalogue.catalogue_added!(change.details["file_ids"])

        Enum.each(Unwritten.affected_releases(change), &Catalogue.recatalogue_release!/1)
        # Files that changed album bring their rip logs to the new one.
        if change.kind in [:move, :add_files, :undo, :revert],
          do: Cantella.RipLogs.queue_sweep()

        change = change |> Ecto.Changeset.change(status: :completed) |> Repo.update!()
        Enum.each(Unwritten.affected_releases(change), &Cantella.ReplayGain.refresh_status/1)
        History.broadcast(change)
        :ok
    end
  end

  defp still_pending?(%TagChangeFile{id: id}),
    do: Repo.exists?(from f in TagChangeFile, where: f.id == ^id and f.status == :pending)

  defp write_one!(change_file) do
    result =
      if change_file.restore_snapshot_id,
        do: Writer.restore_file(change_file),
        else: Writer.write_file(change_file)

    case result do
      :ok -> :ok
      {:error, message} -> fail!(change_file, message)
    end
  end

  # The edit still stands; the file just doesn't have it yet.
  defp fail!(change_file, message) do
    change_file |> Ecto.Changeset.change(status: :unwritten, error: message) |> Repo.update!()
  end

  # A file with no disc tag reads as disc 1 (with whatever total it carries),
  # so a change that writes one would be "undone" by writing 1 back. Record
  # that there was no number, so undo takes the tag off again and the file is
  # as it was.
  defp previous_value(file, :disc, {1, total} = old),
    do: if(Cantella.Catalogue.TagFields.disc_tag?(file.tags), do: old, else: {nil, total})

  defp previous_value(_file, _field, old), do: old
end
