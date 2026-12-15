defmodule Cantella.Tagging.BulkFieldsTest do
  use Cantella.DataCase, async: false

  import Cantella.AccountsFixtures
  import Cantella.AudioFixtures

  alias Cantella.Library
  alias Cantella.Catalogue.{Artist, Release}
  alias Cantella.Media.Mutagen
  alias Cantella.Tagging.BulkFields

  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    admin = scope_fixture(:admin)
    {:ok, root} = Library.create_storage_root(admin, %{name: "Music", path: dir})

    # Blackjazz has its album artist sort, Grindstone hasn't; Blackjazz's
    # second track is a guest's, Ihsahn.
    for {album, sort, folder} <- [
          {"Blackjazz", "Shining", "bj"},
          {"Grindstone", nil, "gs"}
        ],
        n <- [1, 2] do
      artist = if album == "Blackjazz" and n == 2, do: "Ihsahn", else: "Shining"

      tags =
        %{artist: artist, album_artist: "Shining", album: album, title: "T#{n}", track: n}
        |> then(&if(sort, do: Map.put(&1, "ALBUMARTISTSORT", sort), else: &1))

      audio_file!(Path.join([dir, folder, "#{n}.flac"]), tags: tags, seconds: 0.1 * n)
    end

    {:ok, _} = Library.start_scan(admin, root)
    Oban.drain_queue(queue: :scans)
    Oban.drain_queue(queue: :inspect)
    Oban.drain_queue(queue: :catalogue)

    %{dir: dir, shining: Repo.get_by!(Artist, name: "Shining"), editor: scope_fixture(:editor)}
  end

  test "an Artist's fields, read across every Release they're album artist of", %{
    shining: shining,
    editor: editor
  } do
    {:ok, rows} = BulkFields.read(editor, {:artist, shining.id})
    sort = Enum.find(rows, &(&1.field == :album_artist_sort))

    assert sort.needs_fix?

    assert [%{value: "Shining", files: 2, releases: 1}, %{value: nil, files: 2, releases: 1}] =
             sort.values

    # The guest's track isn't counted against Shining's own credit.
    artist = Enum.find(rows, &(&1.field == :artist))
    assert [%{value: "Shining", files: 3}] = artist.values
    refute artist.needs_fix?

    # Fields needing a fix come first.
    assert hd(rows).needs_fix?
  end

  test "one fix sets the field on every file that lacks it, then writes it", %{
    shining: shining,
    editor: editor,
    dir: dir
  } do
    {:ok, plan} = BulkFields.plan(editor, {:artist, shining.id}, :album_artist_sort, " Shining ")
    assert plan.value == "Shining"

    assert plan.files |> Enum.map(& &1.file.relative_path) |> Enum.sort() == [
             "gs/1.flac",
             "gs/2.flac"
           ]

    {:ok, _change} = BulkFields.create(editor, {:artist, shining.id}, plan)

    # Until it's written, the field says so, however often it's read.
    {:ok, rows} = BulkFields.read(editor, {:artist, shining.id})
    assert %{writing: %{done: 0, total: 2}} = Enum.find(rows, &(&1.field == :album_artist_sort))
    assert %{writing: nil} = Enum.find(rows, &(&1.field == :genre))

    Oban.drain_queue(queue: :tags)

    for rel <- ["gs/1.flac", "gs/2.flac"] do
      {:ok, %{tags: tags}} = Mutagen.read(Path.join(dir, rel))

      assert Map.new(tags, fn {k, v} -> {String.downcase(k), v} end)["albumartistsort"] == [
               "Shining"
             ]
    end

    {:ok, rows} = BulkFields.read(editor, {:artist, shining.id})
    sort = Enum.find(rows, &(&1.field == :album_artist_sort))
    assert [%{value: "Shining", files: 4}] = sort.values
    refute sort.needs_fix?
    assert sort.writing == nil
  end

  test "several fixes write each file once, for all of its fields", %{
    shining: shining,
    editor: editor,
    dir: dir
  } do
    subject = {:artist, shining.id}

    {:ok, plan} =
      BulkFields.plan_many(editor, subject, [
        {:album_artist_sort, "Shining"},
        {:genre, "Jazz"}
      ])

    assert plan.fields == [:album_artist_sort, :genre]

    # Grindstone lacks the sort; Blackjazz's genre differs on one file. The
    # file that needs both is a single entry.
    both = Enum.filter(plan.files, &(map_size(&1.changes) == 2))
    assert both != []
    assert length(plan.files) == length(Enum.uniq_by(plan.files, & &1.file.id))

    {:ok, change} = BulkFields.create_many(editor, subject, plan)
    assert change.summary =~ "Album artist sort, genre"

    # One Tag Change, one row per file, and the progress shows on each field.
    assert Repo.aggregate(
             from(f in Cantella.Tagging.TagChangeFile, where: f.tag_change_id == ^change.id),
             :count
           ) == length(plan.files)

    {:ok, rows} = BulkFields.read(editor, subject)
    assert %{writing: %{total: _}} = Enum.find(rows, &(&1.field == :album_artist_sort))

    Oban.drain_queue(queue: :tags)

    {:ok, %{tags: tags}} = Mutagen.read(Path.join(dir, "gs/1.flac"))
    tags = Map.new(tags, fn {k, v} -> {String.downcase(k), v} end)
    assert tags["albumartistsort"] == ["Shining"]
  end

  test "a field being written keeps its place in the list", %{shining: shining, editor: editor} do
    subject = {:artist, shining.id}
    order = fn rows -> Enum.map(rows, & &1.field) end
    {:ok, before} = BulkFields.read(editor, subject)

    {:ok, plan} = BulkFields.plan(editor, subject, :album_artist_sort, "Shining")
    {:ok, _change} = BulkFields.create(editor, subject, plan)

    {:ok, writing} = BulkFields.read(editor, subject)
    assert order.(writing) == order.(before)
  end

  test "files written while the fields are being read never show their old value", %{
    shining: shining,
    editor: editor
  } do
    subject = {:artist, shining.id}
    {:ok, plan} = BulkFields.plan(editor, subject, :album_artist_sort, "Shining")
    {:ok, change} = BulkFields.create(editor, subject, plan)

    # The whole write lands just after the read has fetched the files' tags.
    test = self()
    handler = "write-mid-read-#{inspect(test)}"

    :telemetry.attach(
      handler,
      [:cantella, :repo, :query],
      fn _event, _measurements, %{source: source}, _config ->
        if self() == test and source == "audio_files" do
          :telemetry.detach(handler)
          :ok = Cantella.Tagging.perform_change(change.id)
        end
      end,
      nil
    )

    {:ok, rows} = BulkFields.read(editor, subject)
    sort = Enum.find(rows, &(&1.field == :album_artist_sort))

    assert [%{value: "Shining", files: 4}] = sort.values
  end

  test "an Artist's credit fields are never set on a guest's track", %{
    shining: shining,
    editor: editor
  } do
    {:ok, plan} = BulkFields.plan(editor, {:artist, shining.id}, :artist_sort, "Shining")
    refute Enum.any?(plan.files, &(&1.file.relative_path == "bj/2.flac"))
    assert length(plan.files) == 3
  end

  test "drilling down to a Release reads and fixes only its files", %{editor: editor} do
    grindstone = Repo.get_by!(Release, title: "Grindstone")
    {:ok, rows} = BulkFields.read(editor, {:release, grindstone.id})
    assert [%{value: nil, files: 2}] = Enum.find(rows, &(&1.field == :album_artist_sort)).values

    {:ok, plan} = BulkFields.plan(editor, {:release, grindstone.id}, :genre, "Jazz, Metal")
    assert plan.value == ["Jazz", "Metal"]
    assert length(plan.files) == 2
  end

  test "nothing to change, an empty value, or a Viewer, is refused", %{
    shining: shining,
    editor: editor
  } do
    assert {:error, :unchanged} =
             BulkFields.plan(editor, {:artist, shining.id}, :album_artist, "Shining")

    assert {:error, :empty} =
             BulkFields.plan(editor, {:artist, shining.id}, :album_artist_sort, " ")

    assert {:error, :unauthorized} =
             BulkFields.plan(scope_fixture(:viewer), {:artist, shining.id}, :genre, "Jazz")

    assert {:error, :not_a_field} = BulkFields.plan(editor, {:artist, shining.id}, :title, "x")
  end
end
