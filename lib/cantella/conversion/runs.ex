defmodule Cantella.Conversion.Runs do
  @moduledoc false
  # Plan, create, cancel, and look up Conversions.

  import Ecto.Query

  alias Cantella.{Authorization, Catalogue, Library, Repo}
  alias Cantella.Accounts.Scope
  alias Cantella.Conversion.{Config, Converter, CopyFile, Planner, Run, Worker}
  alias Cantella.Library.{AudioFile, StorageRoot}

  @doc """
  What converting a Release into a Storage Root in `format` would do: see
  `Planner.plan/3`.
  """
  def plan(%Scope{} = scope, release_id, root_id, format) do
    with :ok <- Authorization.authorize(scope, :edit_library),
         true <- format in Config.formats() || {:error, :invalid},
         {:ok, release} <- Catalogue.get_release(scope, release_id),
         %StorageRoot{detached_at: nil} = root <-
           Repo.get(StorageRoot, root_id) || {:error, :not_found} do
      Planner.plan(release, root, format)
    else
      %StorageRoot{} -> {:error, :not_found}
      error -> error
    end
  end

  @doc """
  What converting several Releases would do: each Release with its plan,
  leaving out any that can't be planned.
  """
  def plan_many(%Scope{} = scope, release_ids, root_id, format) do
    with :ok <- Authorization.authorize(scope, :edit_library) do
      Enum.reduce_while(release_ids, {:ok, []}, fn id, {:ok, acc} ->
        case {Catalogue.get_release(scope, id), plan(scope, id, root_id, format)} do
          {{:ok, release}, {:ok, plan}} ->
            {:cont, {:ok, acc ++ [%{release: release, plan: plan}]}}

          {_, {:error, reason}} when reason in [:no_ffmpeg, :invalid] ->
            {:halt, {:error, reason}}

          {_, {:error, message}} when is_binary(message) ->
            {:halt, {:error, message}}

          _ ->
            {:cont, {:ok, acc}}
        end
      end)
    end
  end

  @doc "Records an approved plan as a Conversion and queues making its Copies."
  def create(%Scope{} = scope, release_id, plan) do
    case create_many(scope, [%{release: %{id: release_id}, plan: plan}]) do
      {:ok, batch_id} -> {:ok, Repo.one!(from r in Run, where: r.batch_id == ^batch_id, limit: 1)}
      error -> error
    end
  end

  @doc """
  Records approved plans as Conversions made together, one per Release
  with something to convert, and queues making their Copies. Returns the
  batch's ID.
  """
  def create_many(%Scope{} = scope, plans) do
    plans = Enum.filter(plans, &(&1.plan.files != []))

    with :ok <- Authorization.authorize(scope, :edit_library),
         true <- plans != [] || {:error, :nothing_to_do} do
      batch_id = Ecto.UUID.generate()

      {:ok, _} =
        Repo.transaction(fn ->
          for %{release: release, plan: plan} <- plans do
            run =
              Repo.insert!(%Run{
                batch_id: batch_id,
                user_id: scope.user.id,
                release_id: release.id,
                storage_root_id: plan.root.id,
                format: plan.format,
                encoder: plan.encoder,
                settings: plan.settings,
                status: :running
              })

            title = Map.get(release, :title)

            for entry <- plan.files do
              copy =
                Repo.insert!(%CopyFile{
                  conversion_id: run.id,
                  original_file_id: entry.file.id,
                  storage_root_id: plan.root.id,
                  relative_path: entry.to,
                  action: entry.action,
                  status: :pending,
                  replaces: Map.get(entry, :replaces, false),
                  audio_file_id: Map.get(entry, :replaces_file_id),
                  source_signature: signature(entry.file),
                  source_audio_hash: entry.file.audio_hash
                })

              label =
                if title,
                  do: "Convert #{title}: #{Path.basename(entry.to)}",
                  else: "Convert #{Path.basename(entry.to)}"

              {:ok, _} =
                %{"task" => "copy", "copy_file_id" => copy.id}
                |> Worker.new(meta: %{label: label, link: "/conversions/#{batch_id}"})
                |> Oban.insert()
            end
          end
        end)

      broadcast(batch_id)
      {:ok, batch_id}
    end
  end

  @doc """
  Stops a batch: Copies not yet started aren't made. One being encoded
  finishes, and what was made is scanned in as usual.
  """
  def cancel(%Scope{} = scope, batch_id) do
    with :ok <- Authorization.authorize(scope, :edit_library) do
      runs =
        Repo.all(from r in Run, where: r.batch_id == ^batch_id or r.id == ^batch_id, select: r.id)

      {_, ids} =
        Repo.update_all(
          from(c in CopyFile,
            where: c.conversion_id in ^runs and c.status == :pending,
            select: c.id
          ),
          set: [status: :cancelled, done_at: DateTime.utc_now()]
        )

      Oban.cancel_all_jobs(
        from j in Oban.Job,
          where: j.queue == "conversion" and j.state in ["available", "scheduled", "retryable"],
          where: fragment("?->>'copy_file_id'", j.args) in type(^ids, {:array, :string})
      )

      Enum.each(runs, &finish_if_done/1)
      broadcast(batch_id)
      :ok
    end
  end

  @doc """
  What a Copy's original holds that a Copy carries: its tags and
  pictures, as a short fingerprint.
  """
  def signature(%AudioFile{tags: tags, pictures: pictures}) do
    pictures = Enum.map(pictures || [], &Enum.sort(Map.to_list(&1)))

    :crypto.hash(:sha256, :erlang.term_to_binary({Enum.sort(Map.to_list(tags || %{})), pictures}))
    |> Base.encode16(case: :lower)
  end

  @doc false
  def perform_copy(id) do
    case Repo.get(CopyFile, id) do
      %CopyFile{status: :pending} = copy ->
        {status, error} =
          case Converter.make(copy) do
            :ok -> {:done, nil}
            {:error, message} -> {:failed, message}
          end

        copy
        |> Ecto.Changeset.change(status: status, error: error, done_at: DateTime.utc_now())
        |> Repo.update!()

        finish_if_done(copy.conversion_id)
        run = Repo.get!(Run, copy.conversion_id)
        broadcast(run.batch_id || run.id)
        :ok

      _ ->
        :ok
    end
  end

  # Once nothing waits, the Conversion is done (something was made),
  # cancelled or failed, and the root is scanned for what was made.
  defp finish_if_done(run_id) do
    statuses =
      Repo.all(from c in CopyFile, where: c.conversion_id == ^run_id, select: c.status)
      |> MapSet.new()

    status =
      cond do
        MapSet.member?(statuses, :done) -> :done
        MapSet.member?(statuses, :cancelled) -> :cancelled
        true -> :failed
      end

    with false <- MapSet.member?(statuses, :pending),
         {1, [run]} <-
           Repo.update_all(
             from(r in Run, where: r.id == ^run_id and r.status == :running, select: r),
             set: [status: status, finished_at: DateTime.utc_now()]
           ),
         true <- status == :done do
      {:ok, _} =
        %{"task" => "scan", "storage_root_id" => run.storage_root_id}
        |> Worker.new(meta: %{label: "Scan for new Copies"})
        |> Oban.insert()
    end

    :ok
  end

  @doc false
  def scan_root(root_id) do
    case Repo.get(StorageRoot, root_id) do
      %StorageRoot{detached_at: nil} = root -> Library.queue_scan(root)
      _ -> :ok
    end
  end

  @doc """
  Links each made Copy to the Audio File a Scan found at its path, so it
  stays linked when it's renamed later.
  """
  def link_scanned do
    Repo.all(
      from c in CopyFile,
        join: f in AudioFile,
        on: f.storage_root_id == c.storage_root_id and f.relative_path == c.relative_path,
        where: is_nil(c.audio_file_id) and c.status == :done,
        select: {c.id, f.id}
    )
    |> Enum.each(fn {copy_id, file_id} ->
      Repo.update_all(from(c in CopyFile, where: c.id == ^copy_id), set: [audio_file_id: file_id])
    end)

    :ok
  end

  @doc "A Conversion with its Copies, root and Release."
  def get_run!(id) do
    Run
    |> Repo.get!(id)
    |> Repo.preload(run_preloads())
  end

  @doc """
  The Conversions approved together, by their batch's ID (or, for one
  made alone before batches, its own).
  """
  def get_batch(id) do
    case Ecto.UUID.cast(id) do
      {:ok, id} ->
        Repo.all(
          from r in Run,
            where: r.batch_id == ^id or (is_nil(r.batch_id) and r.id == ^id),
            order_by: r.inserted_at,
            preload: ^run_preloads()
        )

      :error ->
        []
    end
  end

  defp run_preloads,
    do: [:storage_root, :release, :user, files: from(c in CopyFile, order_by: c.relative_path)]

  @doc "The Release's most recent Conversions, newest first."
  def runs_for_release(release_id, limit \\ 3) do
    Repo.all(
      from r in Run,
        where: r.release_id == ^release_id,
        order_by: [desc: r.inserted_at],
        limit: ^limit,
        preload: :storage_root
    )
  end

  @doc "Subscribes to `{:conversion, batch_id}` as a batch's Copies are made."
  def subscribe(batch_id), do: Phoenix.PubSub.subscribe(Cantella.PubSub, "conversion:#{batch_id}")

  defp broadcast(batch_id),
    do:
      Phoenix.PubSub.broadcast(Cantella.PubSub, "conversion:#{batch_id}", {:conversion, batch_id})
end
