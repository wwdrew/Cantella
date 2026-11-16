defmodule SongOrbit.Catalogue.Artwork do
  @moduledoc """
  Cover art for Releases, kept as 600px JPEGs under the app data directory.

  A Release's art comes from an image beside its files (`cover`, `folder`,
  `front`, `album` or `artwork`, as .jpg or .png), else from a file's embedded front
  cover. Images are stored once, at the SHA-256 of the source image, so a
  cover shared by many files or Releases costs one file. Never writes to a
  Storage Root.
  """

  import Ecto.Query

  alias SongOrbit.Repo
  alias SongOrbit.Catalogue.{Release, Track}
  alias SongOrbit.Library.AudioFile
  alias SongOrbit.Media.Mutagen

  @folder_names ~w(cover folder front album artwork)
  @extensions ~w(.jpg .jpeg .png)
  @size 600

  @doc "Finds art for every Release that hasn't been checked since its files changed."
  def refresh_pending do
    releases = Repo.all(from r in Release, where: is_nil(r.artwork_checked_at))

    Enum.each(releases, fn release ->
      release
      |> Ecto.Changeset.change(
        artwork_hash: find(release),
        artwork_checked_at: DateTime.utc_now(:second)
      )
      |> Repo.update!()
    end)

    # Their files changed, so the Artwork finder looks again too.
    SongOrbit.Artwork.queue_check(Enum.map(releases, & &1.id))
  end

  @doc "Where the stored image for `hash` lives."
  def path(hash) when is_binary(hash) do
    <<prefix::binary-2, _::binary>> = hash
    Path.join([Application.fetch_env!(:song_orbit, :data_dir), "artwork", prefix, hash <> ".jpg"])
  end

  @doc "Stores an image, returning its hash, or nil if it can't be read as an image."
  def store(image) do
    hash = :crypto.hash(:sha256, image) |> Base.encode16(case: :lower)
    path = path(hash)

    cond do
      File.exists?(path) -> hash
      resize(image, path) == :ok -> hash
      true -> nil
    end
  end

  defp find(release) do
    files =
      Repo.all(
        from f in AudioFile,
          join: t in Track,
          on: f.track_id == t.id,
          join: r in assoc(f, :storage_root),
          where: t.release_id == ^release.id and is_nil(f.missing_since),
          order_by: [t.disc_number, t.track_number, f.relative_path],
          select: {r.path, f.relative_path, fragment("cardinality(?) > 0", f.pictures)}
      )

    from_folder(files) || embedded(files)
  end

  defp from_folder(files) do
    files
    |> Enum.map(fn {root, rel, _} -> Path.dirname(Path.join(root, rel)) end)
    |> Enum.uniq()
    |> Enum.find_value(fn dir ->
      with {:ok, names} <- File.ls(dir),
           [name | _] <- sorted_candidates(names),
           {:ok, image} <- File.read(Path.join(dir, name)) do
        store(image)
      else
        _ -> nil
      end
    end)
  end

  # Candidate images in priority order: cover before folder before front…
  defp sorted_candidates(names) do
    by_stem =
      Map.new(names, fn name ->
        {name |> Path.rootname() |> String.downcase(), name}
      end)

    @folder_names
    |> Enum.map(&by_stem[&1])
    |> Enum.filter(&(&1 && String.downcase(Path.extname(&1)) in @extensions))
  end

  defp embedded(files) do
    Enum.find_value(files, fn
      {root, rel, true} ->
        case Mutagen.front_cover(Path.join(root, rel)) do
          {:ok, %{data: image}} -> store(image)
          _ -> nil
        end

      _ ->
        nil
    end)
  end

  defp resize(image, path) do
    File.mkdir_p!(Path.dirname(path))
    source = "#{path}.#{System.unique_integer([:positive])}.src"
    tmp = "#{path}.#{System.unique_integer([:positive])}.jpg"
    File.write!(source, image)

    args =
      ~w(-nostdin -v error -y -i) ++
        [source, "-vf", "scale='min(#{@size},iw)':-2", "-frames:v", "1", "-q:v", "3", tmp]

    try do
      case System.cmd("ffmpeg", args, stderr_to_stdout: true) do
        {_, 0} -> File.rename(tmp, path)
        _ -> :error
      end
    after
      File.rm(source)
      File.rm(tmp)
    end
  end
end
