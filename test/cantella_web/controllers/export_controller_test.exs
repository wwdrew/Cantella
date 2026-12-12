defmodule CantellaWeb.ExportControllerTest do
  use CantellaWeb.ConnCase, async: false

  import Cantella.AudioFixtures

  alias Cantella.{Library, Repo, Settings}

  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    admin = Cantella.AccountsFixtures.scope_fixture(:admin)
    {:ok, root} = Library.create_storage_root(admin, %{name: "Music", path: dir})

    audio_file!(Path.join([dir, "Horrorscope", "1.flac"]),
      tags: %{artist: "Overkill", album: "Horrorscope", title: "=HYPERLINK(1)", track: 1}
    )

    {:ok, _} = Library.start_scan(admin, root)
    Oban.drain_queue(queue: :scans)
    Oban.drain_queue(queue: :inspect)
    Oban.drain_queue(queue: :catalogue)

    Settings.put("secret_setting", "hunter2-api-key")
    :ok
  end

  defp unzip(body) do
    {:ok, files} = :zip.unzip(body, [:memory])
    Map.new(files, fn {name, bytes} -> {to_string(name), bytes} end)
  end

  describe "an Admin" do
    setup :log_in_admin

    test "gets every table and a line per file, without secrets", %{conn: conn} do
      conn = get(conn, ~p"/settings/export")

      assert response_content_type(conn, :zip)
      files = conn |> response(200) |> unzip()

      assert files["README.txt"] =~ "What Cantella knew"
      assert files["library.csv"] =~ "Horrorscope/1.flac"
      assert files["library.csv"] =~ "'=HYPERLINK(1)"
      assert files["json/releases.json"] =~ ~s("title":"Horrorscope")

      assert files["json/tracks.json"] =~ ~s("=HYPERLINK\(1\)") or
               files["json/tracks.json"] =~ "=HYPERLINK(1)"

      everything = files |> Map.values() |> Enum.join()
      refute everything =~ "hunter2-api-key"
      refute everything =~ "$pbkdf2"
      refute everything =~ "$argon2"
      refute everything =~ "$2b$"

      for %{hashed_password: hash} <- Repo.all(Cantella.Accounts.User) do
        refute everything =~ hash
      end

      refute Map.has_key?(files, "json/settings.json")
      refute Map.has_key?(files, "json/download_clients.json")
    end
  end

  describe "an Editor" do
    setup :log_in_editor

    test "can't export", %{conn: conn} do
      assert conn |> get(~p"/settings/export") |> response(403)
    end
  end
end
