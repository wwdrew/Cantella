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
end
