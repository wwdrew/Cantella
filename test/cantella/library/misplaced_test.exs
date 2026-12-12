defmodule Cantella.Library.MisplacedTest do
  # Writes settings or Storage Roots other tests also write: run alone, or the
  # unique indexes deadlock.
  use Cantella.DataCase, async: false

  alias Cantella.{Library, Repo}
  alias Cantella.Library.{AudioFile, StorageRoot}

  setup do
    scope = Cantella.AccountsFixtures.scope_fixture(:admin)
    masters = Repo.insert!(%StorageRoot{name: "Masters", path: "/masters", holds: "lossless"})
    phone = Repo.insert!(%StorageRoot{name: "Phone", path: "/phone", holds: "lossy"})
    any = Repo.insert!(%StorageRoot{name: "Music", path: "/music"})

    file = fn root, path, format, codec ->
      Repo.insert!(%AudioFile{
        storage_root_id: root.id,
        relative_path: path,
        format: format,
        codec: codec,
        size: 1,
        mtime: ~U[2026-01-01 00:00:00Z],
        last_seen_at: DateTime.utc_now()
      })
    end

    file.(masters, "Blackjazz/01.flac", :flac, "flac")
    file.(masters, "Blackjazz/02.m4a", :m4a, "alac")
    file.(masters, "Animal/01.mp3", :mp3, "mp3")
    file.(phone, "Blackjazz/01.m4a", :m4a, "aac")
    file.(phone, "Animal/01.flac", :flac, "flac")
    file.(any, "Anything/01.mp3", :mp3, "mp3")

    %{scope: scope, masters: masters}
  end

  test "files in a library that doesn't hold their kind are flagged, not moved", %{scope: scope} do
    {:ok, overview} = Library.overview(scope)
    assert overview.misplaced == 2

    {:ok, %{entries: entries}} = Library.list_audio_files(scope, filter: :misplaced)

    assert entries |> Enum.map(& &1.relative_path) |> Enum.sort() == [
             "Animal/01.flac",
             "Animal/01.mp3"
           ]
  end

  test "what a Storage Root holds can be changed by an Admin", %{scope: scope, masters: masters} do
    assert {:ok, %{holds: "any"}} = Library.change_holds(scope, masters, %{"holds" => "any"})

    assert {:error, %Ecto.Changeset{}} =
             Library.change_holds(scope, masters, %{"holds" => "vinyl"})

    editor = Cantella.AccountsFixtures.scope_fixture(:editor)
    assert {:error, :unauthorized} = Library.change_holds(editor, masters, %{"holds" => "lossy"})
  end
end
