defmodule Cantella.Catalogue.DiscsWriteTest do
  use Cantella.DataCase, async: false

  import Cantella.AccountsFixtures
  import Cantella.AudioFixtures
  import Ecto.Query

  alias Cantella.{ExternalLink, Library, Repo}
  alias Cantella.Catalogue.{Discs, Release}
  alias Cantella.Media.Mutagen

  @moduletag :tmp_dir

  defp scan!(admin, root) do
    {:ok, _} = Library.start_scan(admin, root)
    Oban.drain_queue(queue: :scans)
    Oban.drain_queue(queue: :inspect)
    Oban.drain_queue(queue: :catalogue)
  end

  test "each disc's number is written to its own files, in one folder, and it stays one album",
       %{tmp_dir: dir} do
    admin = scope_fixture(:admin)
    {:ok, root} = Library.create_storage_root(admin, %{name: "Music", path: dir})

    # As Baptism is filed: both discs in one folder, the album named with one number.
    for {disc, count} <- [{1, 2}, {2, 2}], n <- 1..count do
      audio_file!(Path.join([dir, "Def FX", "Baptism (PHCD-29X)", "0#{disc} 0#{n}.flac"]),
        tags: %{
          artist: "Def FX",
          album: "Baptism (PHCD-29X)",
          title: "Disc #{disc} track #{n}",
          track: n,
          disc: disc,
          date: "1993"
        },
        seconds: n / 10
      )
    end

    scan!(admin, root)
    assert [release] = Repo.all(Release)

    Repo.insert!(%ExternalLink{
      subject_type: "release",
      subject_id: release.id,
      source: "musicbrainz",
      external_id: Ecto.UUID.generate(),
      name: "Baptism",
      status: :linked,
      origin: :tags,
      details: %{
        "facts" => %{
          "catalog_numbers" => ["PHCD-29", "PHCD-29X"],
          "discs" => [
            %{"position" => 1, "tracks" => 2},
            %{"position" => 2, "title" => "Live at Small Planet", "tracks" => 2}
          ]
        }
      }
    })

    assert %{verify?: true} = Discs.for_release(release.id)
    :ok = Discs.confirm_shown(admin, release.id)

    assert {:ok, %{groups: groups, unwritable: 0}} = Discs.tag_preview(admin, release.id)

    assert Enum.sort_by(groups, & &1.catalog_number) == [
             %{catalog_number: "PHCD-29", title: nil, files: 2},
             %{catalog_number: "PHCD-29X", title: "Live at Small Planet", files: 2}
           ]

    assert {:ok, _change} = Discs.write_tags(admin, release.id)
    Oban.drain_queue(queue: :tags)
    Oban.drain_queue(queue: :scans)
    Oban.drain_queue(queue: :catalogue)
    scan!(admin, root)

    tag = fn file, key ->
      {:ok, %{tags: tags}} = Mutagen.read(Path.join([dir, "Def FX", "Baptism (PHCD-29X)", file]))
      tags |> Map.new(fn {k, v} -> {String.downcase(k), v} end) |> Map.get(key)
    end

    assert tag.("01 01.flac", "catalognumber") == ["PHCD-29"]
    assert tag.("02 01.flac", "catalognumber") == ["PHCD-29X"]
    assert tag.("02 02.flac", "discsubtitle") == ["Live at Small Planet"]
    assert tag.("01 01.flac", "discsubtitle") == nil

    # Different numbers on the discs didn't split the album.
    assert [%Release{catalog_number: "PHCD-29"}] = Repo.all(from(r in Release))
  end
end
