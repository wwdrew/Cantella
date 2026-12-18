defmodule Cantella.Acquisition.ImportSafetyTest do
  @moduledoc "What an import refuses to pull in or write out (#202)."
  use CantellaWeb.ConnCase, async: true

  alias Cantella.Acquisition.Import.State
  alias Cantella.Naming

  @moduletag :tmp_dir

  describe "walking a download folder" do
    test "never follows a symlink to a file or folder outside it", %{tmp_dir: tmp} do
      secret = Path.join(tmp, "outside")
      File.mkdir_p!(secret)
      File.write!(Path.join(secret, "passwd.flac"), "secret")

      download = Path.join(tmp, "download")
      File.mkdir_p!(download)
      File.write!(Path.join(download, "01 Real.flac"), "audio")
      File.ln_s!(Path.join(secret, "passwd.flac"), Path.join(download, "02 Linked.flac"))
      File.ln_s!(secret, Path.join(download, "linked folder"))

      assert State.all_paths(download) == [Path.join(download, "01 Real.flac")]
    end

    test "a symlink pointing back up the tree can't loop forever", %{tmp_dir: tmp} do
      download = Path.join(tmp, "download")
      File.mkdir_p!(download)
      File.write!(Path.join(download, "01.flac"), "audio")
      File.ln_s!(download, Path.join(download, "again"))

      assert State.all_paths(download) == [Path.join(download, "01.flac")]
    end

    test "a symlink given as the download itself yields nothing", %{tmp_dir: tmp} do
      File.write!(Path.join(tmp, "real.flac"), "audio")
      File.ln_s!(Path.join(tmp, "real.flac"), Path.join(tmp, "link.flac"))

      assert State.all_paths(Path.join(tmp, "link.flac")) == []
    end
  end

  describe "naming from tags" do
    @pattern "%albumartist%/%album%/%title%"

    defp named(vars) do
      {:ok, {:ok, dest}} = {:ok, Naming.path(@pattern, vars, ".flac")}
      dest
    end

    test "separators and dots in tag values can't climb out of the library" do
      dest =
        named(%{
          "albumartist" => "../../etc",
          "album" => "..",
          "title" => "../../../root/.ssh/authorized_keys"
        })

      segments = Path.split(dest)
      refute ".." in segments
      refute "." in segments
      assert Path.type(dest) == :relative
      assert String.starts_with?(Path.expand(dest, "/library"), "/library/")
    end

    test "a backslash or a leading slash in a value stays inside its own name" do
      dest = named(%{"albumartist" => "/etc", "album" => "a\\b", "title" => "/passwd"})

      assert Path.type(dest) == :relative
      assert length(Path.split(dest)) == 3
    end
  end

  describe "request size" do
    test "a huge form body is turned away", %{conn: conn} do
      body = "user[email]=" <> String.duplicate("a", 2_000_000)

      assert_raise Plug.Parsers.RequestTooLargeError, fn ->
        conn
        |> Plug.Conn.put_req_header("content-type", "application/x-www-form-urlencoded")
        |> post("/login", body)
      end
    end
  end
end
