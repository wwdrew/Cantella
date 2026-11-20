defmodule Cantella.Conversion.Config do
  @moduledoc false
  # ffmpeg path, concurrency, and per-format quality settings.

  import Ecto.Query

  alias Cantella.{Authorization, Repo, Settings}
  alias Cantella.Accounts.Scope
  alias Cantella.Conversion.{CopyFile, Ffmpeg, Worker}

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

  ## Starting up

  @doc """
  At startup: scales the queue to the Admin's choice, and queues again
  any Copy whose job a restart interrupted.
  """
  def start do
    apply_concurrency()

    queued =
      from j in Oban.Job,
        where:
          j.queue == "conversion" and
            j.state in ["available", "scheduled", "executing", "retryable"],
        select: fragment("?->>'copy_file_id'", j.args)

    for copy <-
          Repo.all(
            from c in CopyFile,
              where: c.status == :pending and fragment("?::text", c.id) not in subquery(queued)
          ) do
      {:ok, _} =
        %{"task" => "copy", "copy_file_id" => copy.id}
        |> Worker.new(meta: %{label: "Convert #{Path.basename(copy.relative_path)}"})
        |> Oban.insert()
    end

    :ok
  end

  ## Encodes at once

  @doc "How many Copies are made at once: the Admin's choice, else one fewer than the cores."
  def concurrency,
    do: Settings.get("conversion_concurrency") || max(System.schedulers_online() - 1, 1)

  @doc "Sets how many Copies are made at once (1–32); nil goes back to the default."
  def set_concurrency(%Scope{} = scope, n) do
    with :ok <- Authorization.authorize(scope, :manage_settings) do
      case n do
        nil ->
          Settings.put("conversion_concurrency", nil)
          apply_concurrency()

        n when is_integer(n) and n in 1..32 ->
          Settings.put("conversion_concurrency", n)
          apply_concurrency()

        _ ->
          {:error, :invalid}
      end
    end
  end

  @doc "Scales the conversion queue to `concurrency/0`. Called at startup and on change."
  def apply_concurrency do
    # Queues don't run under Oban's manual testing mode.
    if Oban.config().testing == :disabled do
      Oban.scale_queue(queue: :conversion, limit: concurrency())
    end

    :ok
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
end
