defmodule Cantella.UnnumberedTrackSuggestionsTest do
  # Writes settings or Storage Roots other tests also write: run alone, or the
  # unique indexes deadlock.
  use Cantella.DataCase, async: false

  alias Cantella.{ExternalLink, Repo, Suggestions}
  alias Cantella.Catalogue.{Recording, Release, Track}
  alias Cantella.Library.{AudioFile, StorageRoot}

  @theirs ["We Die Young", "Man in the Box", "Sea of Sorrow", "Bleed the Freak"]

  # A Release whose files have no track numbers, so its Tracks sort by title.
  defp release!(files) do
    release = Repo.insert!(%Release{title: "Facelift", grouping_key: "facelift"})
    root = Repo.insert!(%StorageRoot{name: "Music", path: "/music"})

    for {path, title} <- files do
      track =
        Repo.insert!(%Track{
          release_id: release.id,
          recording_id: Repo.insert!(%Recording{title: title}).id,
          title: title,
          disc_number: 1,
          position_key: "1:#{title}"
        })

      Repo.insert!(%AudioFile{
        storage_root_id: root.id,
        track_id: track.id,
        relative_path: path,
        format: :mp3,
        size: 1,
        mtime: ~U[2026-01-01 00:00:00Z],
        last_seen_at: DateTime.utc_now(),
        tags: %{"TIT2" => [title]}
      })
    end

    tracks =
      for {title, n} <- Enum.with_index(@theirs, 1),
          do: %{"disc" => 1, "number" => n, "title" => title}

    Repo.insert!(%ExternalLink{
      subject_type: "release",
      subject_id: release.id,
      source: "musicbrainz",
      external_id: Ecto.UUID.generate(),
      status: :linked,
      origin: :tags,
      details: %{"facts" => %{"tracks" => tracks}}
    })

    release
  end

  defp suggested(release, field) do
    for %{track: track, changes: changes} <- Suggestions.tracks_for_release(release),
        %{field: ^field, theirs: theirs} <- changes,
        into: %{},
        do: {track.title, theirs}
  end

  test "Tracks without numbers are matched by title, whatever order they sort in" do
    release =
      release!([
        {"a/we.mp3", "we die young"},
        {"a/man.mp3", "man in the box"},
        {"a/sea.mp3", "sea of sorrow"},
        {"a/bleed.mp3", "bleed the freak"}
      ])

    assert suggested(release, :track) == %{
             "we die young" => 1,
             "man in the box" => 2,
             "sea of sorrow" => 3,
             "bleed the freak" => 4
           }

    assert suggested(release, :title)["bleed the freak"] == "Bleed the Freak"
  end

  test "failing a title, by the number the file name starts with, and never by sort order" do
    release =
      release!([
        {"a/01-untitled_c.mp3", "c"},
        {"a/04-untitled_a.mp3", "a"},
        {"a/mystery.mp3", "b"},
        {"a/other.mp3", "d"}
      ])

    assert suggested(release, :track) == %{"c" => 1, "a" => 4}
  end
end
