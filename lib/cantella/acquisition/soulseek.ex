defmodule Cantella.Acquisition.Soulseek do
  @moduledoc """
  Searching Soulseek through slskd (#131, decision 1). A search waits its
  turn (`Lock`), runs for a while, then each user's answer is split into
  one `Result` per folder: its audio files, with the folder's other files
  (a log, a cue sheet) saying what else comes with it. Discs in their
  own folders ("CD1", "Disc 2") stay one result. Quality comes from the
  files: their format, bit depth, sample rate and bit rate.
  """

  alias Cantella.Acquisition.{DownloadClient, Result}
  alias Cantella.Acquisition.Clients.Slskd
  alias Cantella.Acquisition.Soulseek.Lock
  alias Cantella.Library.AudioFile
  alias Cantella.Repo

  import Ecto.Query

  # What Cantella can manage once imported.
  @audio ~w(flac mp3 m4a ogg oga opus)

  @doc "The slskd client searches go through, or nil when there isn't one switched on."
  def client do
    Repo.one(
      from c in DownloadClient,
        where: c.kind == "slskd" and c.enabled,
        order_by: [c.priority, c.name],
        limit: 1
    )
  end

  @doc """
  Searches Soulseek for an album (`%{artist, album}`) or words
  (`%{query}`): `{:ok, [Result]}` or `{:error, message}`.
  """
  def search(%DownloadClient{} = client, terms) do
    text =
      case terms do
        %{artist: artist, album: album} -> "#{artist} #{album}"
        %{query: query} -> query
      end
      |> String.replace(~r/[^\p{L}\p{N}]+/u, " ")
      |> String.trim()

    Lock.run(fn -> run(client, text) end)
  end

  defp run(client, text) do
    id = Ecto.UUID.generate()

    with {:ok, %Req.Response{status: status}} when status in [200, 201] <-
           Slskd.request(client,
             method: :post,
             url: "/searches",
             json: %{
               id: id,
               searchText: text,
               # Milliseconds from the last answer (15 would end it at once, with
               # nothing); Cantella also stops it itself.
               searchTimeout: 15_000,
               responseLimit: 100,
               fileLimit: 10_000,
               filterResponses: true
             }
           ),
         :ok <- wait(client, id, deadline()),
         {:ok, responses} when is_list(responses) <-
           Slskd.get(client, "/searches/#{id}/responses") do
      Slskd.request(client, method: :delete, url: "/searches/#{id}")
      {:ok, Enum.flat_map(responses, &results/1)}
    else
      {:ok, %Req.Response{status: 429}} ->
        {:error, "is busy with another search"}

      {:ok, %Req.Response{} = response} ->
        {:error, Cantella.Acquisition.HTTP.reason(response)}

      {:ok, _} ->
        {:error, "didn't answer as expected"}

      {:error, message} when is_binary(message) ->
        {:error, String.replace_prefix(message, "slskd ", "")}

      {:error, exception} ->
        {:error, Cantella.Acquisition.HTTP.reason(exception)}
    end
  end

  defp deadline do
    seconds = Application.get_env(:cantella, :acquisition, [])[:soulseek_search_seconds] || 30
    System.monotonic_time(:millisecond) + seconds * 1000
  end

  # Until slskd says it's done, or the deadline, when it's stopped.
  defp wait(client, id, deadline) do
    case Slskd.get(client, "/searches/#{id}") do
      {:ok, %{"isComplete" => true}} ->
        :ok

      {:ok, %{"state" => state}} when is_binary(state) ->
        if state =~ "Completed", do: :ok, else: again(client, id, deadline)

      {:ok, _} ->
        again(client, id, deadline)

      error ->
        error
    end
  end

  defp again(client, id, deadline) do
    if System.monotonic_time(:millisecond) >= deadline do
      Slskd.request(client, method: :put, url: "/searches/#{id}")
      :ok
    else
      Process.sleep(Application.get_env(:cantella, :acquisition, [])[:soulseek_poll_ms] || 1_000)
      wait(client, id, deadline)
    end
  end

  @doc false
  # One user's answer, as a result per album folder with audio in it.
  def results(%{"username" => username, "files" => files} = response) do
    files
    |> Enum.map(&file/1)
    |> Enum.group_by(&album_folder(&1.folder))
    |> Enum.flat_map(fn {folder, files} ->
      {audio, other} = Enum.split_with(files, &(&1.extension in @audio))

      if audio == [] do
        []
      else
        audio = Enum.sort_by(audio, & &1.filename)
        names = Enum.map(other, &String.downcase(&1.name))

        [
          %Result{
            guid: "slsk://#{username}/#{folder}",
            title: folder |> String.split("\\") |> Enum.take(-2) |> Enum.join(" / "),
            protocol: "soulseek",
            indexer: "Soulseek",
            indexer_priority: 25,
            size: audio |> Enum.map(& &1.size) |> Enum.sum(),
            quality: quality(audio, names),
            soulseek: %{
              username: username,
              folder: folder,
              files: audio,
              others: Enum.map(other, & &1.name),
              free_slot: response["hasFreeUploadSlot"] == true,
              queue: response["queueLength"] || 0,
              speed: response["uploadSpeed"] || 0
            }
          }
        ]
      end
    end)
  end

  def results(_), do: []

  defp file(file) do
    filename = file["filename"] || ""
    {folder, name} = split(filename)

    %{
      filename: filename,
      folder: folder,
      name: name,
      extension:
        String.downcase(file["extension"] || "")
        |> String.trim_leading(".")
        |> case do
          "" -> name |> Path.extname() |> String.trim_leading(".") |> String.downcase()
          ext -> ext
        end,
      size: file["size"] || 0,
      bit_depth: file["bitDepth"],
      sample_rate: file["sampleRate"],
      bit_rate: file["bitRate"],
      length: file["length"]
    }
  end

  # Soulseek paths use backslashes.
  defp split(filename) do
    case String.split(filename, "\\") do
      [name] -> {"", name}
      parts -> {parts |> Enum.drop(-1) |> Enum.join("\\"), List.last(parts)}
    end
  end

  # A disc's own folder belongs to its album's.
  defp album_folder(folder) do
    parts = String.split(folder, "\\")

    if length(parts) > 1 and List.last(parts) =~ ~r/^(cd|disc|disk)\s*\d+\b/i,
      do: parts |> Enum.drop(-1) |> Enum.join("\\"),
      else: folder
  end

  # The audio's quality as `Quality.parse/1` gives a title's, but known.
  defp quality(audio, other_names) do
    format =
      audio
      |> Enum.frequencies_by(& &1.extension)
      |> Enum.max_by(&elem(&1, 1))
      |> elem(0)
      |> then(&format_key(&1, audio))

    lossless = format in [:flac, :alac]
    bits = audio |> Enum.map(& &1.bit_depth) |> Enum.filter(& &1) |> Enum.max(fn -> nil end)
    rate = audio |> Enum.map(& &1.bit_rate) |> Enum.filter(& &1) |> Enum.min(fn -> nil end)
    vbr = rate != nil and Enum.any?(audio, &(&1.bit_rate && &1.bit_rate != rate))

    %{
      format: format,
      bits: if(lossless, do: if(bits && bits > 16, do: 24, else: 16)),
      bitrate:
        cond do
          format != :mp3 -> nil
          vbr and rate >= 220 -> "V0"
          vbr -> nil
          rate && rate >= 320 -> "320"
          rate && rate >= 256 -> "256"
          rate && rate >= 192 -> "192"
          true -> nil
        end,
      log: Enum.any?(other_names, &String.ends_with?(&1, ".log")),
      cue: Enum.any?(other_names, &String.ends_with?(&1, ".cue")),
      known: true
    }
  end

  # An .m4a is ALAC when its files have a bit depth, else AAC.
  defp format_key("m4a", audio), do: if(Enum.any?(audio, & &1.bit_depth), do: :alac, else: :aac)
  defp format_key(ext, _audio), do: AudioFile.format_for("x." <> ext)
end
