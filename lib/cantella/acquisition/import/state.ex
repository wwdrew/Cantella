defmodule Cantella.Acquisition.Import.State do
  @moduledoc false
  # Shared Import helpers: roots, kinds, set/wait/clear. No Check/Place deps.

  import Ecto.Query

  alias Cantella.{Repo, Settings}
  alias Cantella.Acquisition
  alias Cantella.Acquisition.{Download, DownloadClient}
  alias Cantella.Library.StorageRoot

  @kinds ~w(lossless lossy)

  @doc false
  def root(kind, artist_id \\ nil) when kind in @kinds do
    roots = Repo.all(from r in StorageRoot, where: is_nil(r.detached_at), order_by: r.name)
    own = artist_id && Repo.get(Cantella.Acquisition.ArtistSetting, artist_id)
    fits = &(holds?(&1, kind) and writable?(&1))

    chosen = [own && Map.get(own, root_field(kind)), Settings.get("import_#{kind}_root_id")]

    Enum.find_value(chosen, fn id -> id && Enum.find(roots, &(&1.id == id and fits.(&1))) end) ||
      Enum.find(roots, fits)
  end

  defp root_field("lossless"), do: :lossless_root_id
  defp root_field("lossy"), do: :lossy_root_id

  @doc false
  def holds?(%StorageRoot{holds: "any"}, _kind), do: true
  def holds?(%StorageRoot{holds: holds}, kind), do: holds == kind

  @doc false
  def writable?(%StorageRoot{path: path}) do
    match?({:ok, %File.Stat{type: :directory, access: :read_write}}, File.stat(path))
  end

  @doc false
  def kind(files) do
    case files |> Enum.map(&lossless?/1) |> Enum.uniq() do
      [true] -> "lossless"
      [false] -> "lossy"
      _ -> :mixed
    end
  end

  defp lossless?(%{"format" => format}) when format in ~w(flac wav aiff wv), do: true
  defp lossless?(%{"format" => "m4a", "bit_depth" => depth}) when is_integer(depth), do: true
  defp lossless?(_file), do: false

  @doc false
  def remove_when_done?, do: Settings.get("acquisition_remove_completed", true) != false

  @doc false
  def clear(%Download{cleared_at: nil} = download) do
    download = Repo.preload(download, :download_client)

    with true <- remove_when_done?(),
         %DownloadClient{} = client <- download.download_client,
         :ok <-
           Cantella.Acquisition.Client.module(client.kind).remove(client, download.client_ref) do
      set(download, cleared_at: DateTime.utc_now())
    else
      _ -> download
    end
  end

  def clear(download), do: download

  @doc false
  def set(download, changes), do: download |> Ecto.Changeset.change(changes) |> Repo.update!()

  @doc false
  def wait(download, problems, files, match) do
    files = Enum.map(files, &Map.delete(&1, "releases"))

    download
    |> set(status: :waiting, problems: problems, files: files, match: match)
    |> tap(fn _ -> Acquisition.broadcast() end)
  end

  # Every file under `path` (or `path` itself), sorted. Walked rather than
  # globbed: download folders are full of brackets, which globs read.
  # Symbolic links are never followed: one could point at a file or folder
  # outside the download (or back up into it), and copying it would pull
  # that into the library.
  @doc false
  def all_paths(path) do
    case File.lstat(path) do
      {:ok, %File.Stat{type: :directory}} ->
        path
        |> File.ls!()
        |> Enum.reject(&String.starts_with?(&1, "."))
        |> Enum.flat_map(&all_paths(Path.join(path, &1)))
        |> Enum.sort()

      {:ok, %File.Stat{type: :regular}} ->
        [path]

      _ ->
        []
    end
  end
end
