defmodule Cantella.Conversion.Converter do
  @moduledoc """
  Makes one Copy (#37). It's written to a hidden name beside where it goes
  (Scans skip hidden files), and only linked into place when complete,
  which fails rather than overwrite anything that appeared meanwhile.

  A converted Copy is encoded without the original's tags, then gets its
  tags from `Tags` and its front cover shrunk to the format's embedded
  size; a copied one is the original exactly. The folder's images (the
  cover, extras) come along, never over a file already there.
  """

  require Logger

  alias Cantella.{Artwork, Conversion, Repo}
  alias Cantella.Artwork.Store
  alias Cantella.Conversion.{CopyFile, Planner, Tags}
  alias Cantella.Media.Mutagen

  @images ~w(.jpg .jpeg .png .gif .webp)
  @cover_names ~w(cover folder front album artwork)

  @doc "Makes the Copy, returning `:ok` or `{:error, message}`."
  def make(%CopyFile{} = copy) do
    copy = Repo.preload(copy, [:conversion, :storage_root, original_file: :storage_root])
    original = copy.original_file

    if is_nil(original) or original.missing_since do
      {:error, "The original is gone"}
    else
      source = Path.join(original.storage_root.path, original.relative_path)
      dest = Path.join(copy.storage_root.path, copy.relative_path)
      tmp = Path.join(Path.dirname(dest), ".cantella-#{copy.id}#{Path.extname(dest)}")

      try do
        with :ok <- File.mkdir_p(Path.dirname(dest)) |> explain("Couldn't make the folder"),
             :ok <- produce(copy, original, source, tmp),
             :ok <- place(copy, tmp, dest) do
          bring_images(Path.dirname(source), Path.dirname(dest))
          :ok
        end
      after
        File.rm(tmp)
      end
    end
  end

  defp produce(%CopyFile{action: :copy}, _original, source, tmp),
    do: File.cp(source, tmp) |> explain("Couldn't copy the file")

  defp produce(%CopyFile{action: :convert, conversion: run}, original, source, tmp) do
    format = run.format
    tag_format = Planner.target_tag_format(format)

    args =
      ~w(-nostdin -v error -y -protocol_whitelist file,pipe -i) ++
        [source, "-map", "0:a:0", "-map_metadata", "-1"] ++
        Conversion.encoder_args(format, run.settings, run.encoder, %{
          bits: original.bit_depth,
          sample_rate: original.sample_rate
        }) ++ ["-f", muxer(format), tmp]

    with :ok <- ffmpeg(args) do
      %{set: set, delete: delete} =
        Tags.for_copy(original, tag_format, Planner.lossless?(original, format))

      Mutagen.write(Mutagen, tmp, tag_format, set, delete, cover(source, format))
      |> explain("Couldn't write the tags")
    end
  end

  defp muxer(format) when format in ["aac", "alac"], do: "ipod"
  defp muxer(format), do: format

  defp ffmpeg(args) do
    case System.cmd(Conversion.ffmpeg_path(), args, stderr_to_stdout: true) do
      {_, 0} ->
        :ok

      {out, _} ->
        message = out |> String.split("\n", trim: true) |> List.last() || "it failed"
        {:error, "ffmpeg couldn't convert it: #{message}"}
    end
  rescue
    _ -> {:error, "ffmpeg couldn't be run"}
  end

  # The original's front cover at the format's embedded size, to embed.
  defp cover(source, format) do
    case cover_sha(source, format) do
      nil ->
        []

      sha ->
        {:ok, bytes} = Store.read(sha)
        {mime, _ext} = Store.kind(bytes)
        [%{"type" => 3, "mime" => mime, "description" => "", "file" => Store.path(sha)}]
    end
  end

  @doc """
  The cover a Copy in `format` of the file at `source` embeds, kept in the
  `Store`: the original's front cover (else its first picture, else the
  folder's cover image), at the format's embedded size. Nil when there's
  none.
  """
  def cover_sha(source, format) do
    image =
      case Mutagen.pictures(source) do
        {:ok, [_ | _] = pictures} ->
          (Enum.find(pictures, &(&1.type == 3)) || hd(pictures)).data

        _ ->
          folder_cover(Path.dirname(source))
      end

    with data when is_binary(data) <- image,
         sha when is_binary(sha) <- Store.embeddable(Store.put(data), Artwork.embed_size(format)) do
      sha
    else
      _ -> nil
    end
  end

  defp folder_cover(dir) do
    with {:ok, names} <- File.ls(dir),
         name when is_binary(name) <-
           Enum.find(Enum.sort(names), fn name ->
             String.downcase(Path.extname(name)) in @images and
               String.downcase(Path.rootname(name)) in @cover_names
           end),
         {:ok, data} <- File.read(Path.join(dir, name)) do
      data
    else
      _ -> nil
    end
  end

  # A hard link fails when the name is taken, so nothing is overwritten.
  # A Copy made again replaces its earlier self only while that's still
  # the file Cantella last saw there.
  defp place(%CopyFile{replaces: true} = copy, tmp, dest) do
    file = copy.audio_file_id && Repo.get(Cantella.Library.AudioFile, copy.audio_file_id)

    with %{relative_path: path, size: size} when path == copy.relative_path <- file,
         {:ok, %{size: ^size}} <- File.stat(dest),
         :ok <- File.rename(tmp, dest) do
      :ok
    else
      {:error, reason} when is_atom(reason) ->
        {:error, "Couldn't put it in place: #{:file.format_error(reason)}"}

      _ ->
        {:error, "The Copy at #{copy.relative_path} changed since, so it's left as it is"}
    end
  end

  defp place(copy, tmp, dest) do
    case :file.make_link(tmp, dest) do
      :ok -> :ok
      {:error, :eexist} -> {:error, "Something appeared at #{copy.relative_path} meanwhile"}
      {:error, reason} -> {:error, "Couldn't put it in place: #{:file.format_error(reason)}"}
    end
  end

  defp bring_images(from_dir, to_dir) do
    with {:ok, names} <- File.ls(from_dir) do
      for name <- names,
          not String.starts_with?(name, "."),
          String.downcase(Path.extname(name)) in @images,
          File.regular?(Path.join(from_dir, name)),
          not File.exists?(Path.join(to_dir, name)) do
        case File.cp(Path.join(from_dir, name), Path.join(to_dir, name)) do
          :ok -> :ok
          {:error, reason} -> Logger.warning("Couldn't copy #{name}: #{inspect(reason)}")
        end
      end
    end

    :ok
  end

  defp explain(:ok, _message), do: :ok

  defp explain({:error, reason}, message) when is_atom(reason),
    do: {:error, "#{message}: #{:file.format_error(reason)}"}

  defp explain({:error, reason}, message), do: {:error, "#{message}: #{reason}"}
end
