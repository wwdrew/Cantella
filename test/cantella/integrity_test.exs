defmodule Cantella.IntegrityTest do
  # Oban's queues are app-wide.
  use Cantella.DataCase, async: false
  use Oban.Testing, repo: Cantella.Repo

  import Cantella.AccountsFixtures

  alias Cantella.{Integrity, Library, Repo}
  alias Cantella.Integrity.Worker
  alias Cantella.Library.{Attention, AudioFile}

  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    admin = scope_fixture(:admin)
    {:ok, root} = Library.create_storage_root(admin, %{name: "Music", path: dir})
    %{admin: admin, root: root, dir: dir}
  end

  defp scanned(%{admin: admin, root: root, dir: dir}, name) do
    path = Path.join([dir, "Album", name])

    noise!(path)
    {:ok, _} = Library.start_scan(admin, root)
    Oban.drain_queue(queue: :scans)
    Oban.drain_queue(queue: :inspect)
    Oban.drain_queue(queue: :catalogue)
    {Repo.one!(AudioFile), path}
  end

  # Noise, so most of the file is audio and damage lands in it.
  defp noise!(path) do
    File.mkdir_p!(Path.dirname(path))
    tags = ~w(artist=Overkill album=Album title=Coma track=1) |> Enum.flat_map(&["-metadata", &1])

    {_, 0} =
      System.cmd(
        "ffmpeg",
        ~w(-v error -y -f lavfi -i anoisesrc=d=2:r=44100 -ac 2) ++
          if(Path.extname(path) == ".flac", do: ~w(-sample_fmt s16), else: []) ++ tags ++ [path],
        stderr_to_stdout: true
      )
  end

  # Flips bytes in the middle, leaving size and date as they were: rot.
  defp rot!(path) do
    %{mtime: mtime, size: size} = File.stat!(path, time: :posix)
    bytes = File.read!(path)
    at = div(size * 3, 4)
    <<head::binary-size(at), middle::binary-32, tail::binary>> = bytes
    flipped = for <<b <- middle>>, into: <<>>, do: <<255 - b>>
    File.write!(path, head <> flipped <> tail)
    File.touch!(path, mtime)
  end

  for name <- ["1.flac", "1.mp3"] do
    test "a sound #{name} passes; rot with the same size and date is caught", context do
      {file, path} = scanned(context, unquote(name))

      assert {:ok, nil} = Integrity.check(file)
      assert Repo.reload!(file).integrity_checked_at

      rot!(path)

      assert {:ok, problem} = Integrity.check(file)
      assert problem

      assert {:ok, %{entries: [%{id: id}]}} =
               Attention.list_audio_files(context.admin, filter: :damaged_audio)

      assert id == file.id
    end
  end

  test "a FLAC that was already bad when first read fails its own checksum", context do
    {file, path} = scanned(context, "1.flac")
    rot!(path)

    # As if Cantella had first read it this way.
    assert {:ok, %{audio_hash: hash}} = Cantella.TagSnapshots.capture(path, :flac)
    file = file |> Ecto.Changeset.change(audio_hash: hash) |> Repo.update!()

    assert {:ok, problem} = Integrity.check(file)
    assert problem =~ "decoded" or problem =~ "checksum"
  end

  test "a file changed since the scan is left for the scan", context do
    {file, path} = scanned(context, "1.flac")
    File.write!(path, "x", [:append])

    assert Integrity.check(file) == :skipped
    refute Repo.reload!(file).integrity_checked_at
  end

  test "the sweep queues what's due, and nothing checked lately", context do
    {file, _} = scanned(context, "1.flac")

    assert :ok = Integrity.sweep()
    assert_enqueued(worker: Worker, args: %{"ids" => [file.id]})
    assert %{success: 1} = Oban.drain_queue(queue: :integrity)

    assert :ok = Integrity.sweep()
    refute_enqueued(worker: Worker)

    assert :ok = Integrity.check_all(context.admin)
    assert_enqueued(worker: Worker)
    assert {:error, :unauthorized} = Integrity.check_all(scope_fixture(:editor))
  end
end
