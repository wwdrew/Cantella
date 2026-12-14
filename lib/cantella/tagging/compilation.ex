defmodule Cantella.Tagging.Compilation do
  @moduledoc """
  A compilation catalogued as many Releases because each file names its own
  track's artist as Album Artist: one album folder, one album title, several
  artists, and track numbers that fit together. The fix writes the Album
  Artist "Various Artists" and the compilation flag, as one Tag Change an
  Editor previews first and can undo. Nothing is written until then.
  """

  import Ecto.Query

  alias Cantella.{Authorization, Catalogue, Repo, Tagging}
  alias Cantella.Accounts.Scope
  alias Cantella.Catalogue.Release

  @various "Various Artists"
  # Two artists sharing a title and a folder are too often two albums.
  @artists 3

  @doc """
  The Releases that look like one compilation with this one, each with its
  `artist` and `tracks: :audio_files` loaded, in track order; or nil.
  """
  def detect(release_id) do
    case Repo.get(Release, release_id) do
      %Release{box_set_id: nil, musicbrainz_id: nil} = release -> detect_around(release)
      _ -> nil
    end
  end

  defp detect_around(release) do
    title = Catalogue.key(release.title)

    same_title =
      Repo.all(
        from r in Release,
          where:
            fragment("lower(?) = lower(?)", r.title, ^release.title) and
              is_nil(r.box_set_id) and is_nil(r.musicbrainz_id)
      )

    if length(same_title) >= @artists do
      same_title
      |> Repo.preload([:artist, tracks: :audio_files])
      |> Enum.filter(&(Catalogue.key(&1.title) == title))
      |> sharing_folder(release.id)
    end
  end

  defp sharing_folder(releases, release_id) do
    folders = Map.new(releases, &{&1.id, folders(&1)})
    own = Map.get(folders, release_id, MapSet.new())
    found = Enum.filter(releases, &(not MapSet.disjoint?(folders[&1.id], own)))
    tracks = Enum.flat_map(found, & &1.tracks)
    places = Enum.map(tracks, &{&1.disc_number, &1.track_number})

    if found |> Enum.map(& &1.artist_id) |> Enum.uniq() |> length() >= @artists and
         Enum.all?(tracks, & &1.track_number) and places == Enum.uniq(places) do
      Enum.sort_by(found, &first_place/1)
    end
  end

  # A file at the top of a Storage Root is in no album folder.
  defp folders(release) do
    for track <- release.tracks,
        file <- present(track),
        folder = Catalogue.album_folder(file.relative_path),
        folder != ".",
        into: MapSet.new(),
        do: {file.storage_root_id, folder}
  end

  defp present(track),
    do: Enum.filter(track.audio_files, &(is_nil(&1.missing_since) and is_nil(&1.recycled_at)))

  defp first_place(release),
    do: release.tracks |> Enum.map(&{&1.disc_number, &1.track_number}) |> Enum.min()

  @doc """
  What making them one compilation would write:
  `{:ok, %{title, tracks, plan}}`, `tracks` the lines to show.
  `{:error, :not_found}` when they don't look like one any more.
  """
  def plan(%Scope{} = scope, release_id) do
    with :ok <- Authorization.authorize(scope, :edit_library),
         releases when releases != nil <- detect(release_id) do
      tracks =
        for(release <- releases, track <- release.tracks, do: {track, release.artist})
        |> Enum.sort_by(fn {t, _} -> {t.disc_number, t.track_number} end)

      entries =
        for {track, _artist} <- tracks,
            file <- present(track),
            current = Tagging.file_values(file),
            changes = changes(current),
            changes != %{},
            do: Tagging.build_entry(file, current, changes)

      title = hd(releases).title

      {:ok,
       %{
         title: title,
         tracks:
           Enum.map(tracks, fn {t, artist} ->
             %{number: t.track_number, title: t.title, artist: artist && artist.name}
           end),
         plan:
           entries
           |> Tagging.split_writable()
           |> Map.merge(%{edited: [:album_artist, :compilation], unchanged: 0})
       }}
    else
      nil -> {:error, :not_found}
      error -> error
    end
  end

  @doc "Records the fix (a `plan/2` result) as one Tag Change and queues writing it."
  def create(%Scope{} = scope, release_id, %{title: title, plan: plan}) do
    # A move: the page follows the files to the Release they land in.
    Tagging.record_change(scope, plan,
      kind: :move,
      summary: "Made #{title} one compilation",
      release_id: release_id,
      details: %{"to" => nil, "to_title" => title},
      label: title
    )
  end

  defp changes(current) do
    wanted = %{album_artist: @various, compilation: true}

    # One artist's ID would contradict the new Album Artist.
    wanted =
      if current[:album_artist_mbid],
        do: Map.put(wanted, :album_artist_mbid, nil),
        else: wanted

    Map.reject(wanted, fn {field, value} -> Tagging.same_value?(value, current[field]) end)
  end
end
