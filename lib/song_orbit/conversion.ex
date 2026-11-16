defmodule SongOrbit.Conversion do
  @moduledoc """
  Converting music to other formats as Copies (#37): the ffmpeg to use,
  what it can encode, and each target format's quality, all set by an
  Admin over the defaults below.

  AAC goes through the best encoder the ffmpeg has: Apple's AudioToolbox
  (true VBR), then Fraunhofer's libfdk_aac (VBR), then ffmpeg's own AAC
  (a fixed bitrate; its VBR is experimental). The stock Debian ffmpeg has
  only the last, so pointing SongOrbit at another ffmpeg build is a
  setting too.
  """

  import Ecto.Query

  alias SongOrbit.{Authorization, Catalogue, Library, Repo, Settings}
  alias SongOrbit.Accounts.Scope
  alias SongOrbit.Conversion.{Converter, CopyFile, Ffmpeg, Planner, Run, Worker}
  alias SongOrbit.Library.{AudioFile, StorageRoot}

  @pubsub SongOrbit.PubSub

  @formats ["aac", "opus", "mp3", "alac", "flac"]
  @aac_encoders ["aac_at", "libfdk_aac", "aac"]

  # ffmpeg's AudioToolbox quality runs 0–14 and stands for true VBR
  # 127 - 9q, so these are the TVBR values it can reach.
  @tvbr_values Enum.map(0..14, &(127 - 9 * &1))

  @defaults %{
    "aac" => %{
      "aac_at" => %{"mode" => "tvbr", "tvbr" => 64, "bitrate" => 256},
      "libfdk_aac" => %{"mode" => "vbr", "vbr" => 4, "bitrate" => 256},
      "aac" => %{"bitrate" => 160}
    },
    "opus" => %{"bitrate" => 128, "vbr" => "on"},
    "mp3" => %{"mode" => "vbr", "vbr" => 2, "bitrate" => 320},
    "alac" => %{},
    "flac" => %{"compression" => 5, "reduce" => false}
  }

  def formats, do: @formats
  def tvbr_values, do: @tvbr_values

  @doc "How a format is named."
  def format_name("aac"), do: "AAC (.m4a)"
  def format_name("opus"), do: "Opus"
  def format_name("mp3"), do: "MP3"
  def format_name("alac"), do: "ALAC (.m4a)"
  def format_name("flac"), do: "FLAC"

  @doc "How an AAC encoder is named."
  def encoder_name("aac_at"), do: "Apple AudioToolbox"
  def encoder_name("libfdk_aac"), do: "Fraunhofer FDK AAC"
  def encoder_name("aac"), do: "ffmpeg's own AAC"

  ## ffmpeg

  @doc "The ffmpeg conversions use: the Admin's choice, or the one on the PATH."
  def ffmpeg_path, do: Settings.get("conversion_ffmpeg") || "ffmpeg"

  @doc """
  Sets the ffmpeg to use: a path to an executable, or a name on the PATH;
  empty goes back to the one on the PATH.
  """
  def set_ffmpeg_path(%Scope{} = scope, path) do
    path = String.trim(path || "")

    with :ok <- Authorization.authorize(scope, :manage_settings) do
      cond do
        path in ["", "ffmpeg"] ->
          Settings.put("conversion_ffmpeg", nil)

        match?({:ok, _}, Ffmpeg.probe(path)) ->
          Settings.put("conversion_ffmpeg", path)

        true ->
          {:error, :not_ffmpeg}
      end
    end
  end

  @doc """
  What the ffmpeg in use is and which of the encoders conversion uses it
  has, or why it can't be used.
  """
  def ffmpeg, do: Ffmpeg.probe(ffmpeg_path())

  @doc "The AAC encoder conversions use: the best one the ffmpeg has."
  def aac_encoder(%{encoders: encoders}), do: Enum.find(@aac_encoders, &(&1 in encoders))
  def aac_encoder(_), do: nil

  @doc "The formats this ffmpeg can't make, because it lacks their encoder."
  def missing_formats(%{encoders: encoders} = ffmpeg) do
    needs = %{"opus" => "libopus", "mp3" => "libmp3lame", "alac" => "alac", "flac" => "flac"}

    Enum.filter(@formats, fn
      "aac" -> aac_encoder(ffmpeg) == nil
      format -> needs[format] not in encoders
    end)
  end

  ## Quality

  @doc "Each format's quality, the Admin's over the defaults."
  def settings do
    stored = Settings.get("conversion_formats", %{})
    deep_merge(@defaults, stored)
  end

  def defaults, do: @defaults

  @doc """
  Sets one format's quality (for AAC, one encoder's). Anything out of
  range refuses the whole change.
  """
  def set_quality(%Scope{} = scope, format, params, encoder \\ nil) do
    with :ok <- Authorization.authorize(scope, :manage_settings),
         {:ok, value} <- validate(format, encoder, params) do
      stored = Settings.get("conversion_formats", %{})

      stored =
        if format == "aac",
          do: Map.put(stored, "aac", Map.put(Map.get(stored, "aac", %{}), encoder, value)),
          else: Map.put(stored, format, value)

      Settings.put("conversion_formats", stored)
    end
  end

  @doc "Goes back to the defaults for every format."
  def reset_quality(%Scope{} = scope) do
    with :ok <- Authorization.authorize(scope, :manage_settings),
         do: Settings.put("conversion_formats", nil)
  end

  defp validate("aac", "aac_at", p) do
    with {:ok, mode} <- one_of(p["mode"], ["tvbr", "cvbr", "abr", "cbr"]),
         {:ok, tvbr} <- one_of(int(p["tvbr"]), @tvbr_values),
         {:ok, bitrate} <- within(p["bitrate"], 32..320),
         do: {:ok, %{"mode" => mode, "tvbr" => tvbr, "bitrate" => bitrate}}
  end

  defp validate("aac", "libfdk_aac", p) do
    with {:ok, mode} <- one_of(p["mode"], ["vbr", "cbr"]),
         {:ok, vbr} <- within(p["vbr"], 1..5),
         {:ok, bitrate} <- within(p["bitrate"], 32..320),
         do: {:ok, %{"mode" => mode, "vbr" => vbr, "bitrate" => bitrate}}
  end

  defp validate("aac", "aac", p) do
    with {:ok, bitrate} <- within(p["bitrate"], 32..320), do: {:ok, %{"bitrate" => bitrate}}
  end

  defp validate("opus", nil, p) do
    with {:ok, bitrate} <- within(p["bitrate"], 6..510),
         {:ok, vbr} <- one_of(p["vbr"], ["on", "constrained", "off"]),
         do: {:ok, %{"bitrate" => bitrate, "vbr" => vbr}}
  end

  defp validate("mp3", nil, p) do
    with {:ok, mode} <- one_of(p["mode"], ["vbr", "cbr"]),
         {:ok, vbr} <- within(p["vbr"], 0..9),
         {:ok, bitrate} <- one_of(int(p["bitrate"]), [128, 160, 192, 224, 256, 320]),
         do: {:ok, %{"mode" => mode, "vbr" => vbr, "bitrate" => bitrate}}
  end

  defp validate("flac", nil, p) do
    with {:ok, compression} <- within(p["compression"], 0..8),
         do: {:ok, %{"compression" => compression, "reduce" => p["reduce"] in [true, "true"]}}
  end

  defp validate(_format, _encoder, _params), do: {:error, :invalid}

  defp int(n) when is_integer(n), do: n

  defp int(s) when is_binary(s) do
    case Integer.parse(String.trim(s)) do
      {n, ""} -> n
      _ -> nil
    end
  end

  defp int(_), do: nil

  defp within(value, range) do
    case int(value) do
      n when is_integer(n) -> if n in range, do: {:ok, n}, else: {:error, :invalid}
      nil -> {:error, :invalid}
    end
  end

  defp one_of(value, allowed),
    do: if(value in allowed, do: {:ok, value}, else: {:error, :invalid})

  defp deep_merge(defaults, stored) do
    Map.merge(defaults, stored, fn
      _key, %{} = d, %{} = s -> deep_merge(d, s)
      _key, _d, s -> s
    end)
  end

  @doc """
  The ffmpeg audio options for a format under these settings, with the
  AAC encoder to use. A FLAC set to reduce becomes 16-bit 44.1 kHz only
  when the source is above that; nothing is ever raised.
  """
  def encoder_args(format, settings, aac_encoder, source \\ %{})

  def encoder_args("aac", settings, "aac_at", _source) do
    s = settings["aac"]["aac_at"]

    case s["mode"] do
      "tvbr" ->
        ["-c:a", "aac_at", "-aac_at_mode", "vbr", "-q:a", "#{div(127 - s["tvbr"], 9)}"]

      mode ->
        ["-c:a", "aac_at", "-aac_at_mode", mode, "-b:a", "#{s["bitrate"]}k"]
    end
  end

  def encoder_args("aac", settings, "libfdk_aac", _source) do
    s = settings["aac"]["libfdk_aac"]

    case s["mode"] do
      "vbr" -> ["-c:a", "libfdk_aac", "-vbr", "#{s["vbr"]}"]
      "cbr" -> ["-c:a", "libfdk_aac", "-b:a", "#{s["bitrate"]}k"]
    end
  end

  def encoder_args("aac", settings, "aac", _source),
    do: ["-c:a", "aac", "-b:a", "#{settings["aac"]["aac"]["bitrate"]}k"]

  def encoder_args("opus", settings, _aac, _source) do
    s = settings["opus"]
    ["-c:a", "libopus", "-b:a", "#{s["bitrate"]}k", "-vbr", s["vbr"]]
  end

  def encoder_args("mp3", settings, _aac, _source) do
    s = settings["mp3"]

    case s["mode"] do
      "vbr" -> ["-c:a", "libmp3lame", "-q:a", "#{s["vbr"]}"]
      "cbr" -> ["-c:a", "libmp3lame", "-b:a", "#{s["bitrate"]}k"]
    end
  end

  def encoder_args("alac", _settings, _aac, _source), do: ["-c:a", "alac"]

  def encoder_args("flac", settings, _aac, source) do
    s = settings["flac"]
    base = ["-c:a", "flac", "-compression_level", "#{s["compression"]}"]

    reduce =
      if s["reduce"] do
        bits = if (source[:bits] || 16) > 16, do: ["-sample_fmt", "s16"], else: []
        rate = if (source[:sample_rate] || 44_100) > 44_100, do: ["-ar", "44100"], else: []
        bits ++ rate
      else
        []
      end

    base ++ reduce
  end

  ## Converting

  @doc """
  What converting a Release into a Storage Root in `format` would do: see
  `Planner.plan/3`.
  """
  def plan(%Scope{} = scope, release_id, root_id, format) do
    with :ok <- Authorization.authorize(scope, :edit_library),
         true <- format in @formats || {:error, :invalid},
         {:ok, release} <- Catalogue.get_release(scope, release_id),
         %StorageRoot{detached_at: nil} = root <-
           Repo.get(StorageRoot, root_id) || {:error, :not_found} do
      Planner.plan(release, root, format)
    else
      %StorageRoot{} -> {:error, :not_found}
      error -> error
    end
  end

  @doc "Records an approved plan as a Conversion and queues making its Copies."
  def create(%Scope{} = scope, release_id, %{files: [_ | _]} = plan) do
    with :ok <- Authorization.authorize(scope, :edit_library) do
      {:ok, run} =
        Repo.transaction(fn ->
          run =
            Repo.insert!(%Run{
              user_id: scope.user.id,
              release_id: release_id,
              storage_root_id: plan.root.id,
              format: plan.format,
              encoder: plan.encoder,
              settings: plan.settings,
              status: :running
            })

          for entry <- plan.files do
            copy =
              Repo.insert!(%CopyFile{
                conversion_id: run.id,
                original_file_id: entry.file.id,
                storage_root_id: plan.root.id,
                relative_path: entry.to,
                action: entry.action,
                status: :pending
              })

            {:ok, _} =
              %{"task" => "copy", "copy_file_id" => copy.id}
              |> Worker.new(meta: %{label: "Convert #{Path.basename(entry.to)}"})
              |> Oban.insert()
          end

          run
        end)

      broadcast(run.id)
      {:ok, run}
    end
  end

  def create(%Scope{}, _release_id, _plan), do: {:error, :nothing_to_do}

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
        broadcast(copy.conversion_id)
        :ok

      _ ->
        :ok
    end
  end

  # Once every Copy is made or failed, the root is scanned for them.
  defp finish_if_done(run_id) do
    pending =
      Repo.exists?(from c in CopyFile, where: c.conversion_id == ^run_id and c.status == :pending)

    with false <- pending,
         {1, [run]} <-
           Repo.update_all(
             from(r in Run, where: r.id == ^run_id and r.status == :running, select: r),
             set: [
               status:
                 if(
                   Repo.exists?(
                     from c in CopyFile, where: c.conversion_id == ^run_id and c.status == :done
                   ),
                   do: :done,
                   else: :failed
                 ),
               finished_at: DateTime.utc_now()
             ]
           ) do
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
    |> Repo.preload([
      :storage_root,
      :release,
      :user,
      files: from(c in CopyFile, order_by: c.relative_path)
    ])
  end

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

  @doc "Subscribes to `{:conversion, id}` as a Conversion's Copies are made."
  def subscribe(run_id), do: Phoenix.PubSub.subscribe(@pubsub, "conversion:#{run_id}")

  defp broadcast(run_id),
    do: Phoenix.PubSub.broadcast(@pubsub, "conversion:#{run_id}", {:conversion, run_id})
end
