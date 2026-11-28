defmodule CantellaWeb.DiscImageLiveTest do
  # The Recycle Bin and Oban's queues are app-wide.
  use CantellaWeb.ConnCase, async: false
  use Oban.Testing, repo: Cantella.Repo

  import Phoenix.LiveViewTest

  alias Cantella.{Library, Repo}
  alias Cantella.Catalogue.Release

  @moduletag :tmp_dir

  @cue """
  PERFORMER "Overkill"
  TITLE "Horrorscope"
  FILE "image.flac" WAVE
    TRACK 01 AUDIO
      TITLE "Coma"
      INDEX 01 00:00:00
    TRACK 02 AUDIO
      TITLE "Infectious"
      INDEX 01 00:02:00
  """

  setup %{tmp_dir: dir} do
    folder = Path.join([dir, "music", "Overkill", "Horrorscope"])
    File.mkdir_p!(folder)
    ffmpeg = System.find_executable("ffmpeg") || "ffmpeg"

    {_, 0} =
      System.cmd(
        ffmpeg,
        ~w(-v error -y -f lavfi -i sine=f=440:d=2:r=44100 -f lavfi -i sine=f=660:d=3:r=44100) ++
          [
            "-filter_complex",
            "[0:a][1:a]concat=n=2:v=0:a=1,aformat=sample_fmts=s16:channel_layouts=stereo[a]",
            "-map",
            "[a]",
            "-metadata",
            "artist=Overkill",
            "-metadata",
            "album=Horrorscope",
            "-metadata",
            "title=Horrorscope",
            Path.join(folder, "image.flac")
          ]
      )

    File.write!(Path.join(folder, "image.cue"), @cue)

    admin = Cantella.AccountsFixtures.scope_fixture(:admin)

    {:ok, root} =
      Library.create_storage_root(admin, %{name: "Music", path: Path.join(dir, "music")})

    {:ok, _} = Library.start_scan(admin, root)
    Oban.drain_queue(queue: :scans)
    Oban.drain_queue(queue: :inspect)
    Oban.drain_queue(queue: :catalogue)

    %{release: Repo.one!(Release), admin: admin, bin: Path.join(dir, "bin")}
  end

  defp open_line(conn, release) do
    {:ok, view, _html} = live(conn, ~p"/releases/#{release.id}?tab=issues")
    render_async(view)
    line = "#release-issues-#{release.id}-disc_image"
    view |> element("#{line}-toggle") |> render_click()
    {view, line, "#release-issues-#{release.id}"}
  end

  describe "as an Editor" do
    setup :log_in_editor

    test "the line shows the tracks the cue sheet gives, and needs a Recycle Bin", %{
      conn: conn,
      release: release
    } do
      {view, line, card} = open_line(conn, release)

      assert has_element?(view, "#{line}-body", "2 tracks")
      assert has_element?(view, "#{line}-body li", "Coma")
      assert has_element?(view, "#{line}-body li", "Infectious")
      assert has_element?(view, "#{card}-split-bin", "Set a Recycle Bin")
      refute has_element?(view, "#{card}-split-go")
    end

    test "Split writes the tracks and the line goes", %{
      conn: conn,
      release: release,
      admin: admin,
      bin: bin
    } do
      :ok = Cantella.Library.RecycleBin.set_path(admin, bin)
      {view, line, card} = open_line(conn, release)

      view |> element("#{card}-split-go") |> render_click()
      assert has_element?(view, "#{line}-busy", "Splitting")
      assert_enqueued(worker: Cantella.Splitting.Worker)

      Oban.drain_queue(queue: :tags)

      assert File.exists?(
               Path.join([
                 Path.dirname(Path.join(bin, "x")),
                 "Music",
                 "Overkill",
                 "Horrorscope",
                 "image.flac"
               ])
             )
    end
  end

  describe "as a Viewer" do
    setup :log_in_viewer

    test "doesn't see it", %{conn: conn, release: release} do
      {:ok, view, _html} = live(conn, ~p"/releases/#{release.id}?tab=issues")
      render_async(view)
      refute has_element?(view, "#release-issues-#{release.id}-disc_image")
    end
  end
end
