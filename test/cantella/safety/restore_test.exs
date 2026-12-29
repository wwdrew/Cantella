defmodule Cantella.RecycleRestoreTest do
  @moduledoc "What goes into the Recycle Bin can come back, without overwriting."
  # The Recycle Bin setting and Oban's queues are app-wide.
  use CantellaWeb.ConnCase, async: false

  import Cantella.AccountsFixtures
  import Cantella.AudioFixtures
  import Phoenix.LiveViewTest

  alias Cantella.{Library, Repo}
  alias Cantella.Library.{AudioFile, RecycleBin}

  @moduletag :tmp_dir

  setup %{tmp_dir: dir, conn: conn} do
    admin = scope_fixture(:admin)
    music = Path.join(dir, "music")

    for n <- [1, 2] do
      audio_file!(Path.join(music, "Blackjazz/0#{n}.flac"),
        tags: %{artist: "Shining", album: "Blackjazz", title: "T#{n}", track: "#{n}"},
        seconds: n / 10
      )
    end

    {:ok, root} = Library.create_storage_root(admin, %{name: "Music", path: music})
    {:ok, _} = Library.start_scan(admin, root)
    drain()
    :ok = RecycleBin.set_path(admin, Path.join(dir, "bin"))

    files = AudioFile |> Repo.all() |> Repo.preload(:storage_root)
    {:ok, batch} = RecycleBin.recycle(admin, files, title: "Blackjazz")
    drain()

    %{
      admin: admin,
      batch: batch,
      music: music,
      conn: log_in_user(conn, admin.user)
    }
  end

  defp drain, do: for(q <- [:scans, :inspect, :catalogue], do: Oban.drain_queue(queue: q))
  defp album(music), do: File.ls!(Path.join(music, "Blackjazz")) |> Enum.sort()

  test "Restore puts the files back in the library", %{conn: conn, batch: batch, music: music} do
    assert album(music) == []
    {:ok, view, _} = live(conn, ~p"/recycle-bin")

    assert view |> element("#restore-#{batch.id}") |> render_click() =~ "2 files put back"
    drain()

    assert album(music) == ["01.flac", "02.flac"]
    assert Repo.all(AudioFile) |> Enum.all?(&(is_nil(&1.recycled_at) and &1.track_id))
    assert Repo.aggregate(AudioFile, :count) == 2
    refute Repo.get(RecycleBin, batch.id)
  end

  test "a file whose place is taken stays in the bin", %{
    admin: admin,
    batch: batch,
    music: music
  } do
    File.write!(Path.join(music, "Blackjazz/01.flac"), "newer")

    assert {:ok, %{restored: 1, failed: [{_, "something else" <> _}]}} =
             RecycleBin.restore(admin, batch)

    assert File.read!(Path.join(music, "Blackjazz/01.flac")) == "newer"
    assert [%{"to" => to}] = Repo.get!(RecycleBin, batch.id).entries
    assert File.exists?(to)
  end

  test "an unreachable Storage Root is not remade", %{admin: admin, batch: batch, music: music} do
    File.rm_rf!(music)

    assert {:ok, %{restored: 0, failed: [_, _]}} = RecycleBin.restore(admin, batch)
    refute File.exists?(music)
  end

  test "Viewers can't restore, and an emptied batch can't come back", %{
    admin: admin,
    batch: batch
  } do
    assert {:error, :unauthorized} = RecycleBin.restore(scope_fixture(:viewer), batch)

    {:ok, emptied} = RecycleBin.empty(admin, batch)
    assert {:error, :already_emptied} = RecycleBin.restore(admin, emptied)
  end

  test "emptying from a stale screen deletes nothing a later recycle put at the same place", %{
    admin: admin,
    batch: batch
  } do
    {:ok, _} = RecycleBin.empty(admin, batch)

    # The bin path is free again, and something new was recycled to it.
    [%{"to" => to} | _] = batch.entries
    File.mkdir_p!(Path.dirname(to))
    File.write!(to, "recycled later")

    # `batch` is still the old, un-emptied copy from before.
    assert {:error, :already_emptied} = RecycleBin.empty(admin, batch)
    assert File.read!(to) == "recycled later"
  end

  test "a second copy of a path is kept beside the first", %{admin: admin, batch: batch} do
    {:ok, _} = RecycleBin.restore(admin, batch)
    drain()
    files = AudioFile |> Repo.all() |> Repo.preload(:storage_root)
    {:ok, first} = RecycleBin.recycle(admin, files, title: "First")
    for %{"from" => from} <- first.entries, do: File.write!(from, "newer")
    {:ok, second} = RecycleBin.recycle(admin, files, title: "Second")

    assert Enum.all?(second.entries, &String.ends_with?(&1["to"], " (2).flac"))
    assert Enum.all?(first.entries ++ second.entries, &File.exists?(&1["to"]))
  end

  test "a move cut short lists what did move", %{admin: admin, batch: batch, music: music} do
    {:ok, _} = RecycleBin.restore(admin, batch)
    drain()

    files =
      AudioFile |> Repo.all() |> Repo.preload(:storage_root) |> Enum.sort_by(& &1.relative_path)

    File.rm!(Path.join(music, "Blackjazz/02.flac"))

    assert {:error, message} = RecycleBin.recycle(admin, files, title: "Cut short")
    assert message =~ "1 of 2 files are in it"
    assert [%{entries: [%{"from" => from}]} = partial] = Repo.all(RecycleBin)

    assert {:ok, %{restored: 1, failed: []}} = RecycleBin.restore(admin, partial)
    assert File.exists?(from)
  end

  test "dismissing keeps the files, and Viewers can't empty", %{admin: admin, batch: batch} do
    assert {:error, :unauthorized} = RecycleBin.empty(scope_fixture(:viewer), batch)
    {:ok, dismissed} = RecycleBin.dismiss(admin, batch)

    refute dismissed.emptied_at
    assert Enum.all?(dismissed.entries, &File.exists?(&1["to"]))
  end
end
