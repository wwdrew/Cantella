defmodule Cantella.TagWriteSafetyTest do
  @moduledoc "A tag write that goes wrong leaves the file as it was."
  # Swaps the app-wide tag writer.
  use Cantella.DataCase, async: false

  import Cantella.AccountsFixtures
  import Cantella.AudioFixtures

  alias Cantella.{Catalogue, Library, Repo, Tagging}
  alias Cantella.Catalogue.Release
  alias Cantella.Media.Mutagen
  alias Cantella.Tagging.{TagChange, TagChangeFile}

  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    admin = scope_fixture(:admin)
    music = Path.join(dir, "music")

    path =
      audio_file!(Path.join(music, "Blackjazz/01.flac"),
        tags: %{artist: "Shining", album: "Blackjazz", title: "Fisheye", track: "1"},
        seconds: 1
      )

    {:ok, root} = Library.create_storage_root(admin, %{name: "Music", path: music})
    scan(admin, root)

    %{
      admin: admin,
      root: root,
      path: path,
      bytes: File.read!(path),
      dir: dir,
      editor: scope_fixture(:editor)
    }
  end

  defp scan(admin, root) do
    {:ok, _} = Library.start_scan(admin, root)
    for queue <- [:scans, :inspect, :catalogue], do: Oban.drain_queue(queue: queue)
  end

  # The real tag writer with its write replaced by `body` (Python).
  defp broken_writer!(dir, body) do
    real = Application.fetch_env!(:cantella, :python)
    script = Path.join(dir, "broken.py")
    wrapper = Path.join(dir, "python")

    File.write!(script, """
    import importlib.util, sys
    spec = importlib.util.spec_from_file_location("tags", sys.argv[1])
    tags = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(tags)
    real_write = tags.write

    def broken(path, tag_format, set_, delete, pictures=None):
    #{body |> String.split("\n") |> Enum.map_join("\n", &("    " <> &1))}

    tags.write = broken
    tags.main()
    """)

    # Called as `python -I <script>`.
    File.write!(wrapper, "#!/bin/sh\nexec \"#{real}\" -I \"#{script}\" \"$2\"\n")
    File.chmod!(wrapper, 0o755)

    Application.put_env(:cantella, :python, wrapper)
    restart_mutagen()

    on_exit(fn ->
      Application.put_env(:cantella, :python, real)
      restart_mutagen()
    end)
  end

  # Through the supervisor, so it doesn't count as a crash.
  defp restart_mutagen do
    :ok = Supervisor.terminate_child(Cantella.Supervisor, Mutagen)
    {:ok, _} = Supervisor.restart_child(Cantella.Supervisor, Mutagen)
  end

  defp retitle(editor, title) do
    {:ok, release} = Catalogue.get_release(editor, Repo.one!(Release).id)
    [track] = release.tracks

    {:ok, plan} =
      Tagging.plan(editor, release, %{release: %{}, tracks: %{track.id => %{title: title}}})

    {:ok, change} = Tagging.create_change(editor, release, plan)
    change
  end

  defp write(change) do
    Oban.drain_queue(queue: :tags)
    {Repo.get!(TagChange, change.id), Repo.get_by!(TagChangeFile, tag_change_id: change.id)}
  end

  defp assert_untouched(%{path: path, bytes: bytes}) do
    assert File.read!(path) == bytes
    assert File.ls!(Path.dirname(path)) == [Path.basename(path)]
  end

  for {name, body, message} <- [
        {"the disk filling halfway",
         "open(path, 'r+b').truncate(100)\nraise OSError(28, 'No space left on device')",
         "No space left"},
        {"a writer that changes nothing", "return None", "Didn't read back"},
        {"a writer that damages the audio",
         """
         real_write(path, tag_format, set_, delete, pictures)
         with open(path, 'r+b') as f:
             f.seek(-200, 2)
             f.write(bytes(200))
         """, "audio"}
      ] do
    test "#{name} leaves the file as it was", context do
      broken_writer!(context.dir, unquote(body))

      {_change, file} = context.editor |> retitle("New") |> write()

      assert file.status == :unwritten
      assert file.error =~ unquote(message)
      assert_untouched(context)
    end
  end

  test "a folder that can't be written to leaves the file as it was", context do
    change = retitle(context.editor, "New")
    folder = Path.dirname(context.path)
    File.chmod!(folder, 0o555)
    on_exit(fn -> File.chmod(folder, 0o755) end)

    {_change, file} = write(change)

    assert file.status == :unwritten
    assert File.read!(context.path) == context.bytes
  end

  test "a file changed by someone else since it was read is left alone", context do
    change = retitle(context.editor, "New")
    File.write!(context.path, context.bytes <> "extra")

    {_change, file} = write(change)

    assert file.error =~ "Changed on disk"
    assert File.read!(context.path) == context.bytes <> "extra"
  end

  test "what a killed write leaves behind isn't taken for music", context do
    File.write!(Path.join(Path.dirname(context.path), ".01.flac.7.writing"), context.bytes)
    scan(context.admin, context.root)

    assert Repo.aggregate(Cantella.Library.AudioFile, :count) == 1
  end

  test "two edits to one Release both land, the later one winning a shared field", context do
    {:ok, release} = Catalogue.get_release(context.editor, Repo.one!(Release).id)
    [track] = release.tracks

    first =
      Tagging.plan(context.editor, release, %{
        release: %{genre: ["Jazz Metal"]},
        tracks: %{track.id => %{title: "First"}}
      })

    # Planned from the same page, before the first is written.
    second =
      Tagging.plan(context.editor, release, %{
        release: %{},
        tracks: %{track.id => %{title: "Second"}}
      })

    for {:ok, plan} <- [first, second],
        do: {:ok, _} = Tagging.create_change(context.editor, release, plan)

    Oban.drain_queue(queue: :tags)

    {:ok, %{tags: tags}} = Mutagen.read(context.path)
    tags = Map.new(tags, fn {k, v} -> {String.downcase(k), v} end)
    assert tags["title"] == ["Second"]
    assert tags["genre"] == ["Jazz Metal"]
  end
end
