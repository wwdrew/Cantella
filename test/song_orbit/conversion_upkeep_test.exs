defmodule SongOrbit.ConversionUpkeepTest do
  # Converts with the real ffmpeg and mutagen, and Settings are app-wide.
  use SongOrbit.DataCase, async: false

  import SongOrbit.AccountsFixtures
  import SongOrbit.AudioFixtures

  alias SongOrbit.{Conversion, Library, Repo}
  alias SongOrbit.Catalogue.Release
  alias SongOrbit.Conversion.{CopyFile, Upkeep}
  alias SongOrbit.Library.AudioFile
  alias SongOrbit.Media.Mutagen
  alias SongOrbit.Tagging.{Revert, TagChange}

  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    SongOrbit.Conversion.Ffmpeg.forget()
    admin = scope_fixture(:admin)
    music = Path.join(dir, "music")
    phone = Path.join(dir, "phone")
    File.mkdir_p!(phone)

    for n <- [1, 2] do
      audio_file!(Path.join([music, "Blackjazz", "#{n}.flac"]),
        tags: %{
          "artist" => "Shining",
          "album_artist" => "Shining",
          "album" => "Blackjazz",
          "title" => "T#{n}",
          "track" => "#{n}"
        },
        seconds: 1 + n / 10
      )
    end

    {:ok, music_root} = Library.create_storage_root(admin, %{name: "Music", path: music})
    {:ok, phone_root} = Library.create_storage_root(admin, %{name: "Phone", path: phone})
    {:ok, _} = Library.start_scan(admin, music_root)
    drain_scan()

    editor = scope_fixture(:editor)
    blackjazz = Repo.get_by!(Release, title: "Blackjazz")
    {:ok, plan} = Conversion.plan(editor, blackjazz.id, phone_root.id, "opus")
    {:ok, _run} = Conversion.create(editor, blackjazz.id, plan)
    drain()

    %{editor: editor, phone_path: phone}
  end

  defp drain_scan do
    Oban.drain_queue(queue: :scans)
    Oban.drain_queue(queue: :inspect)
    Oban.drain_queue(queue: :catalogue)
  end

  defp drain do
    Oban.drain_queue(queue: :conversion, with_recursion: true)
    drain_scan()
  end

  defp title(path) do
    {:ok, %{tags: tags}} = Mutagen.read(path)
    Enum.find_value(tags, fn {k, v} -> if String.downcase(k) == "title", do: v end)
  end

  defp states, do: Upkeep.copies() |> Enum.map(& &1.state) |> Enum.sort()

  defp original(n) do
    Repo.one!(from f in AudioFile, where: like(f.relative_path, ^"%/#{n}.flac"))
  end

  test "made Copies are up to date, and linked to their originals" do
    assert states() == [:current, :current]
    assert Upkeep.out_of_date_count() == 0
    assert %{state: :current, original: %{id: id}} = Upkeep.copy_of(hd(Upkeep.copies()).copy.id)
    assert id in [original(1).id, original(2).id]
  end

  test "an original's tags change: Update Copies writes them, and undoing puts the Copy back",
       %{editor: editor, phone_path: phone_path} do
    one = original(1)
    tags = one.tags |> Map.delete("title") |> Map.put("TITLE", ["Fisheye"])
    one |> Ecto.Changeset.change(tags: tags) |> Repo.update!()

    assert states() == [:current, :tags]
    assert Upkeep.out_of_date_count() == 1
    [stale] = Upkeep.copies(states: [:tags])

    :ok = Upkeep.update(editor, [stale.record.id])

    assert %TagChange{kind: :copy_update} =
             change = Repo.one!(from c in TagChange, where: c.kind == :copy_update)

    Oban.drain_queue(queue: :tags, with_safety: false)

    path = Path.join(phone_path, stale.copy.relative_path)
    assert title(path) == ["Fisheye"]
    assert states() == [:current, :current]

    {:ok, undo} = Revert.plan(editor, {:change, change.id}, {:undo, change.id})
    {:ok, _} = Revert.create(editor, {:change, change.id}, undo)
    Oban.drain_queue(queue: :tags, with_safety: false)
    assert title(path) == ["T1"]
  end

  test "an original's audio changes: converted again, in place", %{
    editor: editor,
    phone_path: phone_path
  } do
    one = original(1)
    one |> Ecto.Changeset.change(audio_hash: :crypto.strong_rand_bytes(32)) |> Repo.update!()
    [stale] = Upkeep.copies(states: [:audio])
    path = Path.join(phone_path, stale.copy.relative_path)
    File.touch!(path, {{2000, 1, 1}, {0, 0, 0}})

    {:ok, batch} = Upkeep.convert_again(editor, [stale.record.id])
    drain()

    assert [%{status: :done, replaces: true}] =
             Repo.all(
               from c in CopyFile, join: r in assoc(c, :conversion), where: r.batch_id == ^batch
             )

    {:ok, %{mtime: {{year, _, _}, _}}} = File.stat(path)
    assert year > 2000
    assert states() == [:current, :current]
  end

  test "a Copy changed since isn't replaced", %{editor: editor, phone_path: phone_path} do
    one = original(1)
    one |> Ecto.Changeset.change(audio_hash: :crypto.strong_rand_bytes(32)) |> Repo.update!()
    [stale] = Upkeep.copies(states: [:audio])
    path = Path.join(phone_path, stale.copy.relative_path)
    File.write!(path, "someone else's file")

    {:ok, _batch} = Upkeep.convert_again(editor, [stale.record.id])
    Oban.drain_queue(queue: :conversion)
    assert File.read!(path) == "someone else's file"

    assert Repo.exists?(
             from c in CopyFile, where: c.status == :failed and like(c.error, "%changed since%")
           )
  end

  test "new quality settings, and a gone original, are told but not out of date" do
    :ok =
      Conversion.set_quality(scope_fixture(:admin), "opus", %{"bitrate" => "96", "vbr" => "on"})

    assert states() == [:settings, :settings]
    assert Upkeep.out_of_date_count() == 0

    original(2)
    |> Ecto.Changeset.change(missing_since: DateTime.utc_now(:second))
    |> Repo.update!()

    assert states() == [:original_gone, :settings]
  end
end
