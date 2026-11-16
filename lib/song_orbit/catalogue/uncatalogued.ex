defmodule SongOrbit.Catalogue.Uncatalogued do
  @moduledoc """
  Uncatalogued Releases (#48): Releases no catalogue will ever list, such as
  your own recordings, custom remasters, fan edits, needle drops and
  bootlegs. An Editor marks one, with its kind and where it came from.
  Kept in SongOrbit only, never written to files.

  Once marked, edition matching leaves it alone: its searches and edition
  links go, and none are made again until it's unmarked. It may still be a
  version of a real album, through the usual "same album" choice; the
  Discography checklist then shows it with that album, without counting it.

  SongOrbit only suggests the mark, from a folder name such as "(Custom
  Remaster)" or a `RELEASESTATUS=bootleg` tag already in the files.
  """

  import Ecto.Query

  alias SongOrbit.{Authorization, Repo}
  alias SongOrbit.Accounts.Scope
  alias SongOrbit.Catalogue.{Release, Track}
  alias SongOrbit.Editions.Search
  alias SongOrbit.ExternalLink
  alias SongOrbit.Library.AudioFile

  @kinds [
    {"own_recording", "Own recording"},
    {"custom_remaster", "Custom remaster"},
    {"fan_edit", "Fan edit"},
    {"needle_drop", "Needle drop"},
    {"bootleg", "Bootleg"},
    {"other", "Uncatalogued"}
  ]

  def kinds, do: @kinds
  def label(kind), do: @kinds |> List.keyfind(kind, 0, {kind, "Uncatalogued"}) |> elem(1)

  def uncatalogued?(%Release{uncatalogued_kind: kind}), do: kind != nil

  @doc "Marks a Release as uncatalogued, of `kind`, with an optional note."
  def mark(%Scope{} = scope, release_id, kind, note \\ nil) do
    with :ok <- Authorization.authorize(scope, :edit_library),
         true <- List.keymember?(@kinds, kind, 0) || {:error, :invalid},
         %Release{} = release <- Repo.get(Release, release_id) || {:error, :not_found} do
      {:ok, _} =
        Repo.transact(fn ->
          release =
            release
            |> Ecto.Changeset.change(
              uncatalogued_kind: kind,
              uncatalogued_note: blank(note),
              uncatalogued_by_id: scope.user.id,
              uncatalogued_at: DateTime.utc_now(:second)
            )
            |> Repo.update!()

          # No catalogue will list it: stop looking, and forget what was found.
          Repo.delete_all(from s in Search, where: s.release_id == ^release.id)

          Repo.delete_all(
            from l in ExternalLink,
              where:
                l.subject_type == "release" and l.subject_id == ^release.id and
                  l.source in ["discogs", "musicbrainz"]
          )

          {:ok, release}
        end)

      changed(release_id)
    end
  end

  @doc "Makes it an ordinary Release again: edition matching starts over."
  def unmark(%Scope{} = scope, release_id) do
    with :ok <- Authorization.authorize(scope, :edit_library),
         %Release{} = release <- Repo.get(Release, release_id) || {:error, :not_found} do
      release
      |> Ecto.Changeset.change(
        uncatalogued_kind: nil,
        uncatalogued_note: nil,
        uncatalogued_by_id: nil,
        uncatalogued_at: nil
      )
      |> Repo.update!()

      SongOrbit.Discogs.after_cataloguing()
      SongOrbit.MusicBrainz.after_cataloguing()
      changed(release_id)
    end
  end

  @doc "Dismisses the hint that a Release looks uncatalogued."
  def dismiss_hint(%Scope{} = scope, release_id) do
    with :ok <- Authorization.authorize(scope, :edit_library) do
      Repo.update_all(from(r in Release, where: r.id == ^release_id),
        set: [uncatalogued_hint_dismissed: true]
      )

      :ok
    end
  end

  defp changed(release_id) do
    SongOrbit.Discogs.broadcast()
    SongOrbit.MusicBrainz.broadcast()
    SongOrbit.Artwork.queue_check([release_id])
    :ok
  end

  @hints [
    {~r/custom[ ._-]*remaster/i, "custom_remaster"},
    {~r/fan[ ._-]*edit/i, "fan_edit"},
    {~r/needle[ ._-]*drop|vinyl[ ._-]*rip/i, "needle_drop"},
    {~r/bootleg/i, "bootleg"}
  ]

  # Where a file's tags say what MusicBrainz calls its release status.
  @status_keys [
    "releasestatus",
    "musicbrainz_albumstatus",
    "txxx:musicbrainz album status",
    "----:com.apple.iTunes:musicbrainz album status"
  ]

  @doc """
  What a Release looks like it might be, from its folder names or a
  `RELEASESTATUS=bootleg` tag: `{kind, why}`, or nil. Never for one already
  marked, or whose hint was dismissed.
  """
  def hint(%Release{uncatalogued_kind: nil, uncatalogued_hint_dismissed: false} = release) do
    files =
      Repo.all(
        from f in AudioFile,
          join: t in Track,
          on: f.track_id == t.id,
          where: t.release_id == ^release.id and is_nil(f.missing_since),
          select: {f.relative_path, f.tags}
      )

    folders = files |> Enum.map(&Path.dirname(elem(&1, 0))) |> Enum.uniq()

    from_folder =
      Enum.find_value(folders, fn folder ->
        Enum.find_value(@hints, fn {pattern, kind} ->
          if Regex.match?(pattern, folder), do: {kind, "its folder says so"}
        end)
      end)

    from_folder ||
      if Enum.any?(files, fn {_path, tags} -> bootleg_tag?(tags) end),
        do: {"bootleg", "its files' release status says bootleg"}
  end

  def hint(_release), do: nil

  defp bootleg_tag?(tags) do
    Enum.any?(tags || %{}, fn {key, values} ->
      String.downcase(key) in @status_keys and
        Enum.any?(List.wrap(values), &(String.downcase(to_string(&1)) == "bootleg"))
    end)
  end

  defp blank(nil), do: nil

  defp blank(text) do
    case String.trim(text) do
      "" -> nil
      text -> text
    end
  end
end
