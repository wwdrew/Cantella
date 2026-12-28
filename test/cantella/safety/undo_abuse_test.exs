defmodule Cantella.UndoAbuseTest do
  @moduledoc """
  Undo has to hold up when things go wrong around it (F-05): the app killed
  partway through a write, a file moved or edited by another program, files that
  carry more than the common tags, and an old change with newer ones on top.
  """
  use Cantella.DataCase, async: false
  use Oban.Testing, repo: Cantella.Repo

  import Cantella.AccountsFixtures
  import Cantella.AudioFixtures

  alias Cantella.{Catalogue, Library, Tagging}
  alias Cantella.Catalogue.Release
  alias Cantella.Library.AudioFile
  alias Cantella.Media.Mutagen
  alias Cantella.Tagging.{Revert, TagChange, TagChangeFile, Writer}

  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    admin = scope_fixture(:admin)
    editor = scope_fixture(:editor)
    {:ok, root} = Library.create_storage_root(admin, %{name: "Music", path: dir})

    cover = image!(Path.join(dir, "cover.png"), "testsrc", 32)

    for n <- 1..2, {ext, folder} <- [{"flac", "Lossless"}, {"mp3", "Lossy"}] do
      path = Path.join([dir, folder, "Blackjazz", "0#{n}.#{ext}"])
      tags = %{artist: "Shining", album: "Blackjazz", date: "2010", title: "T#{n}", track: n}
      audio_file!(path, tags: Map.put(tags, :mood, "furious"), seconds: n / 10)
      # Two artists, and a front cover: the things a plain tag editor drops.
      edit_tags!(path, %{"artist" => ["Shining", "Jørgen Munkeby"]})
      embed_picture!(path, cover, 3)
    end

    scan!(admin, root)
    releases = Repo.all(Release)

    %{admin: admin, editor: editor, root: root, dir: dir, releases: releases}
  end

  defp scan!(admin, root) do
    {:ok, _} = Library.start_scan(admin, root)
    Oban.drain_queue(queue: :scans)
    Oban.drain_queue(queue: :inspect)
    Oban.drain_queue(queue: :catalogue)
  end

  defp edit(scope, release, release_edits, tracks \\ %{}) do
    {:ok, release} = Catalogue.get_release(scope, release.id)
    {:ok, plan} = Tagging.plan(scope, release, %{release: release_edits, tracks: tracks})
    {:ok, change} = Tagging.create_change(scope, release, plan)
    change
  end

  defp write_all!(change) do
    Oban.drain_queue(queue: :tags)
    Repo.reload!(change)
  end

  defp undo!(scope, release, change) do
    {:ok, plan} = Revert.plan(scope, {:release, release.id}, {:undo, change.id})
    {:ok, undo} = Revert.create(scope, {:release, release.id}, plan)
    Oban.drain_queue(queue: :tags)
    {plan, Repo.reload!(undo)}
  end

  # Everything the file says: all tags, pictures, and the audio itself.
  defp state(root, relative) do
    path = Path.join(root.path, relative)
    {:ok, %{tags: tags} = read} = Mutagen.read(path)
    {:ok, pictures} = Mutagen.pictures(path)

    %{
      tags: Map.new(tags, fn {k, v} -> {String.downcase(k), v} end),
      pictures: Enum.map(pictures, &Map.take(&1, [:type, :mime, :size, "type", "mime", "size"])),
      read: Map.drop(read, [:tags])
    }
  end

  defp files_of(release) do
    Repo.all(
      from f in AudioFile,
        join: t in assoc(f, :track),
        where: t.release_id == ^release.id,
        order_by: f.relative_path
    )
  end

  # What differs, file by file, so a failure says what changed.
  defp assert_same(actual, expected) do
    diffs =
      for {rel, was} <- expected, now = Map.get(actual, rel), now != was do
        tags =
          for key <- Enum.uniq(Map.keys(was.tags) ++ Map.keys(now.tags)),
              was.tags[key] != now.tags[key],
              do: "    #{key}: was #{inspect(was.tags[key])}, now #{inspect(now.tags[key])}"

        other =
          for key <- [:pictures, :read],
              was[key] != now[key],
              do: "    #{key}: was #{inspect(was[key])}, now #{inspect(now[key])}"

        Enum.join(["#{rel}:" | tags ++ other], "\n")
      end

    missing = Map.keys(expected) -- Map.keys(actual)

    assert diffs == [] and missing == [],
           Enum.join(diffs ++ ["missing: #{inspect(missing)}"], "\n")
  end

  # A field as Cantella reads it, whatever the format calls it.
  defp field(root, relative, field) do
    {:ok, %{tags: tags}} = Mutagen.read(Path.join(root.path, relative))
    Map.fetch!(Cantella.Catalogue.TagFields.extract(tags), field)
  end

  defp all_states(root),
    do:
      for(
        f <- Repo.all(AudioFile),
        into: %{},
        do: {f.relative_path, state(root, f.relative_path)}
      )

  test "undo leaves custom tags, several artists and embedded art as they were", ctx do
    before = all_states(ctx.root)
    assert Enum.any?(before, fn {_, s} -> s.pictures != [] end), "the files really carry art"

    for release <- ctx.releases do
      change = edit(ctx.editor, release, %{album: "Blackjazz (Remastered)", genre: ["Metal"]})
      write_all!(change)
      undo!(ctx.editor, release, change)
    end

    assert_same(all_states(ctx.root), before)
  end

  test "undo after the app was killed partway: what was written comes back, the rest is untouched",
       ctx do
    release = hd(ctx.releases)
    before = all_states(ctx.root)
    change = edit(ctx.editor, release, %{genre: ["Metal"]})

    # Killed after the first file: that one is written, the others still pending.
    [first | rest] =
      Repo.all(
        from f in TagChangeFile, where: f.tag_change_id == ^change.id, order_by: f.inserted_at
      )

    assert :ok = Writer.write_file(first)
    Repo.update_all(from(c in TagChange, where: c.id == ^change.id), set: [status: :running])
    assert [_ | _] = rest

    {plan, _undo} = undo!(ctx.editor, release, Repo.reload!(change))

    assert length(plan.files) == 1, "only the file that was written needs putting back"
    assert_same(all_states(ctx.root), before)

    # And the cut-off write, run again after a restart, doesn't undo the undo or write twice.
    assert :ok = Tagging.perform_change(change.id)
    assert Repo.aggregate(from(f in TagChangeFile, where: f.status == :pending), :count) == 0
  end

  test "a cut-off write finishes cleanly when run again, and then undoes completely", ctx do
    release = hd(ctx.releases)
    before = all_states(ctx.root)
    change = edit(ctx.editor, release, %{genre: ["Metal"]})

    [first | _] =
      Repo.all(
        from f in TagChangeFile, where: f.tag_change_id == ^change.id, order_by: f.inserted_at
      )

    assert :ok = Writer.write_file(first)

    assert :ok = Tagging.perform_change(change.id)
    change = Repo.reload!(change)
    assert change.status == :completed
    refute all_states(ctx.root) == before

    undo!(ctx.editor, release, change)
    assert_same(all_states(ctx.root), before)
  end

  test "undo after another program renamed the files still finds them", ctx do
    release = hd(ctx.releases)
    before = all_states(ctx.root)
    change = edit(ctx.editor, release, %{genre: ["Metal"]})
    write_all!(change)

    for f <- Repo.all(AudioFile) do
      from = Path.join(ctx.root.path, f.relative_path)
      File.rename!(from, Path.join(Path.dirname(from), "renamed-" <> Path.basename(from)))
    end

    scan!(ctx.admin, ctx.root)
    undo!(ctx.editor, release, change)

    renamed = for {rel, s} <- all_states(ctx.root), into: %{}, do: {Path.basename(rel), s}
    original = for {rel, s} <- before, into: %{}, do: {"renamed-" <> Path.basename(rel), s}
    assert renamed == original
  end

  test "undo when another program deleted a file puts back the others and says so", ctx do
    release = hd(ctx.releases)
    change = edit(ctx.editor, release, %{genre: ["Metal"]})
    write_all!(change)

    [gone | _] = files_of(release)
    File.rm!(Path.join(ctx.root.path, gone.relative_path))

    {plan, undo} = undo!(ctx.editor, release, change)
    assert plan.files != []
    assert undo.status == :completed

    for f <- files_of(release), f.id != gone.id do
      assert field(ctx.root, f.relative_path, :genre) in [nil, []],
             "#{f.relative_path} kept the genre"
    end
  end

  test "an edit made in another program after the change is kept when the change is undone",
       ctx do
    release = hd(ctx.releases)
    change = edit(ctx.editor, release, %{album: "Blackjazz (Remastered)"})
    write_all!(change)

    # As another tool would, with a later mtime so the Scan reads it again.
    for f <- Repo.all(AudioFile) do
      path = Path.join(ctx.root.path, f.relative_path)
      edit_tags!(path, %{"genre" => ["Outside"]})
      File.touch!(path, System.os_time(:second) + 60)
    end

    scan!(ctx.admin, ctx.root)

    undo!(ctx.editor, release, change)

    for f <- Repo.all(AudioFile) do
      album = field(ctx.root, f.relative_path, :album)

      assert album == "Blackjazz",
             "#{f.relative_path}: the album is back (it is #{inspect(album)})"

      assert field(ctx.root, f.relative_path, :genre) == ["Outside"],
             "#{f.relative_path}: the outside edit stays"
    end
  end
end
