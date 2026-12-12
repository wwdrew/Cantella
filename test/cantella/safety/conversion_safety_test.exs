defmodule Cantella.ConversionSafetyTest do
  @moduledoc "A conversion cut short or beaten to its name never damages anything."
  # The ffmpeg setting and Oban's queues are app-wide.
  use Cantella.DataCase, async: false

  import Cantella.AccountsFixtures
  import Cantella.AudioFixtures

  alias Cantella.{Conversion, Library, Repo, Settings}
  alias Cantella.Catalogue.Release
  alias Cantella.Conversion.{CopyFile, Ffmpeg}

  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    Ffmpeg.forget()
    on_exit(&Ffmpeg.forget/0)
    admin = scope_fixture(:admin)
    music = Path.join(dir, "music")
    phone = Path.join(dir, "phone")
    File.mkdir_p!(phone)

    source =
      audio_file!(Path.join(music, "Shining/Blackjazz/1.flac"),
        tags: %{artist: "Shining", album: "Blackjazz", title: "Fisheye", track: "1"},
        seconds: 1
      )

    {:ok, root} = Library.create_storage_root(admin, %{name: "Music", path: music})
    {:ok, phone_root} = Library.create_storage_root(admin, %{name: "Phone", path: phone})
    {:ok, _} = Library.start_scan(admin, root)
    for queue <- [:scans, :inspect, :catalogue], do: Oban.drain_queue(queue: queue)

    editor = scope_fixture(:editor)
    release = Repo.one!(Release)
    {:ok, plan} = Conversion.plan(editor, release.id, phone_root.id, "aac")
    {:ok, _run} = Conversion.create(editor, release.id, plan)
    copy = Repo.one!(CopyFile)

    %{
      source: source,
      bytes: File.read!(source),
      copy: copy,
      dest: Path.join(phone, copy.relative_path),
      dir: dir
    }
  end

  defp files(path), do: path |> File.ls!() |> Enum.sort()

  test "ffmpeg failing halfway leaves no half-made file", context do
    ffmpeg = Path.join(context.dir, "ffmpeg-failing")

    File.write!(ffmpeg, """
    #!/bin/sh
    for last in "$@"; do :; done
    printf 'half' > "$last"
    echo 'No space left on device' >&2
    exit 1
    """)

    File.chmod!(ffmpeg, 0o755)
    :ok = Settings.put("conversion_ffmpeg", ffmpeg)

    Oban.drain_queue(queue: :conversion)

    assert %{status: :failed, error: error} = Repo.reload!(context.copy)
    assert error =~ "No space left"
    assert files(Path.dirname(context.dest)) == []
    assert File.read!(context.source) == context.bytes
  end

  test "a file that appeared at the Copy's name is never overwritten", context do
    File.mkdir_p!(Path.dirname(context.dest))
    File.write!(context.dest, "someone else's")

    Oban.drain_queue(queue: :conversion)

    assert %{status: :failed, error: "Something appeared" <> _} = Repo.reload!(context.copy)
    assert File.read!(context.dest) == "someone else's"
    assert files(Path.dirname(context.dest)) == [Path.basename(context.dest)]
  end

  test "a restart mid-conversion queues it again and clears the half-made file", context do
    # As a killed encode leaves it: its job still marked running.
    tmp = Path.join(Path.dirname(context.dest), ".cantella-#{context.copy.id}.m4a")
    File.mkdir_p!(Path.dirname(tmp))
    File.write!(tmp, "half")
    Repo.update_all(Oban.Job, set: [state: "executing", attempted_at: DateTime.utc_now()])

    Cantella.Activity.recover_interrupted(DateTime.add(DateTime.utc_now(), 60))
    :ok = Conversion.start()
    Oban.drain_queue(queue: :conversion)

    assert %{status: :done} = Repo.reload!(context.copy)
    assert files(Path.dirname(context.dest)) == [Path.basename(context.dest)]
    assert Cantella.Media.FFprobe.samples(context.dest) > 0
  end
end
