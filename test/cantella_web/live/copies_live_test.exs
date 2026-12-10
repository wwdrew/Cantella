defmodule CantellaWeb.CopiesLiveTest do
  # Converts with the real ffmpeg and mutagen.
  use CantellaWeb.ConnCase, async: false

  import Ecto.Query
  import Phoenix.LiveViewTest
  import Cantella.AudioFixtures

  alias Cantella.{Conversion, Library, Repo}
  alias Cantella.Catalogue.Release
  alias Cantella.Conversion.Upkeep
  alias Cantella.Library.AudioFile

  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    Cantella.Conversion.Ffmpeg.forget()
    admin = Cantella.AccountsFixtures.scope_fixture(:admin)
    music = Path.join(dir, "music")
    File.mkdir_p!(Path.join(dir, "phone"))

    audio_file!(Path.join([music, "Blackjazz", "1.flac"]),
      tags: %{
        artist: "Shining",
        album_artist: "Shining",
        album: "Blackjazz",
        title: "The Madness",
        track: 1
      },
      seconds: 1.2
    )

    {:ok, root} = Library.create_storage_root(admin, %{name: "Music", path: music})

    {:ok, phone} =
      Library.create_storage_root(admin, %{name: "Phone", path: Path.join(dir, "phone")})

    {:ok, _} = Library.start_scan(admin, root)
    drain()

    editor = Cantella.AccountsFixtures.scope_fixture(:editor)
    blackjazz = Repo.get_by!(Release, title: "Blackjazz")
    {:ok, plan} = Conversion.plan(editor, blackjazz.id, phone.id, "opus")
    {:ok, _} = Conversion.create(editor, blackjazz.id, plan)
    Oban.drain_queue(queue: :conversion, with_recursion: true)
    drain()

    original = Repo.one!(from f in AudioFile, where: f.storage_root_id == ^root.id)

    tags =
      original.tags
      |> Map.delete("title")
      |> Map.put("TITLE", ["The Madness and the Damage Done"])

    original |> Ecto.Changeset.change(tags: tags) |> Repo.update!()
    %{copy: hd(Upkeep.copies()).copy}
  end

  defp drain do
    Oban.drain_queue(queue: :scans)
    Oban.drain_queue(queue: :inspect)
    Oban.drain_queue(queue: :catalogue)
  end

  describe "as an Editor" do
    setup :log_in_editor

    test "Needs attention leads to the Copies, which are updated", %{conn: conn, copy: copy} do
      {:ok, overview, _html} = live(conn, ~p"/")
      render_async(overview, 5_000)
      assert has_element?(overview, "#attention-copies", "Copies out of date")

      {:ok, file, _html} = live(conn, ~p"/library/files/#{copy.id}")
      assert has_element?(file, "#file-copy-state[data-state=tags]")

      {:ok, page, _html} = live(conn, ~p"/conversions/copies")
      assert has_element?(page, "#copies-tags #copy-#{copy.id}")
      page |> element("#copies-update-all") |> render_click()
      assert render(page) =~ "Bringing 1 Copy up to date"

      Oban.drain_queue(queue: :tags, with_safety: false)
      {:ok, page, _html} = live(conn, ~p"/conversions/copies")
      assert has_element?(page, "#copies-fine")
    end
  end
end
