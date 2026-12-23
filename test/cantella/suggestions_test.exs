defmodule Cantella.SuggestionsTest do
  # The token is app-wide config, so these run apart from async tests.
  use Cantella.DataCase, async: false

  import Cantella.AccountsFixtures
  import Cantella.AudioFixtures
  import Cantella.DiscogsFixtures

  alias Cantella.{Catalogue, Library, Suggestions, Tagging}
  alias Cantella.Catalogue.Release
  alias Cantella.Media.Mutagen

  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    connect_discogs()
    stub_discogs()
    admin = scope_fixture(:admin)

    {:ok, root} =
      Library.create_storage_root(admin, %{
        name: "Music #{System.unique_integer([:positive])}",
        path: dir
      })

    shining = %{"artist" => "Shining", "album_artist" => "Shining"}

    for {folder, tags} <- [
          # As the Blackjazz CD is tagged, with a wrong country added.
          {"blackjazz-cd",
           Map.merge(shining, %{
             "album" => "Blackjazz",
             "date" => "2010",
             "DISCOGS" => "2131338",
             "CATALOG #" => "INDIE 045 CD",
             "RELEASECOUNTRY" => "SE"
           })},
          {"blackjazz-web",
           Map.merge(shining, %{
             "album" => "Blackjazz",
             "date" => "2024",
             "DISCOGS_RELEASE_ID" => "30010"
           })},
          {"hwp",
           Map.merge(shining, %{
             "album" => "Blackjazz Live at the Heavy Water Plant",
             "date" => "2024",
             "BARCODE" => "3617387955389"
           })}
        ],
        n <- [1, 2] do
      audio_file!(Path.join([dir, folder, "#{n}.flac"]),
        tags: Map.merge(tags, %{"title" => "T#{n}", "track" => "#{n}"}),
        seconds: n / 10
      )
    end

    {:ok, _} = Library.start_scan(admin, root)
    Oban.drain_queue(queue: :scans)
    Oban.drain_queue(queue: :inspect)
    Oban.drain_queue(queue: :catalogue)
    Oban.drain_queue(queue: :discogs, with_safety: false, with_recursion: true)

    %{editor: scope_fixture(:editor), root: root}
  end

  defp release(title, year), do: Repo.get_by!(Release, title: title, year: year)

  defp by_field(release), do: Map.new(Suggestions.for_release(release), &{&1.field, &1})

  defp accept!(scope, release, fields) do
    {:ok, full} = Catalogue.get_release(scope, release.id)
    edits = Suggestions.edits(full, fields)
    {:ok, plan} = Tagging.plan(scope, full, %{release: edits, tracks: %{}})
    {:ok, _} = Tagging.create_change(scope, full, plan)
    Oban.drain_queue(queue: :tags)
  end

  defp count_queries(count) do
    receive do
      :query -> count_queries(count + 1)
    after
      0 -> count
    end
  end

  defp tags_on_disk(root, rel) do
    {:ok, %{tags: tags}} = Mutagen.read(Path.join(root.path, rel))
    Map.new(tags, fn {k, v} -> {String.downcase(k), v} end)
  end

  test "Discogs fills gaps and flags differences; agreeing values and IDs already there aren't suggested" do
    cd = by_field(release("Blackjazz", 2010))

    assert %{kind: :gap, theirs: "Indie Recordings"} = cd.label
    assert %{kind: :gap, theirs: "7090014381281"} = cd.barcode
    assert %{kind: :gap, theirs: "CD"} = cd.media
    assert %{kind: :gap, theirs: "227594"} = cd.discogs_master_id
    assert %{kind: :differs, ours: "SE", theirs: "NO"} = cd.country

    # INDIE 045 CD is INDIE045CD, and the files carry the release ID as DISCOGS.
    refute Map.has_key?(cd, :catalog_number)
    refute Map.has_key?(cd, :discogs_release_id)

    # Matched by barcode, so its files have no Discogs ID yet.
    hwp = by_field(release("Blackjazz Live at the Heavy Water Plant", 2024))
    assert %{kind: :gap, theirs: "30001"} = hwp.discogs_release_id
    assert %{kind: :gap, theirs: "Digital Media"} = hwp.media
  end

  test "a source can't replace a catalogue number the files' folder also gives" do
    cd = release("Blackjazz", 2010)

    for link <- Repo.all(Cantella.ExternalLink),
        link.subject_id == cd.id and link.details["facts"] do
      details = put_in(link.details, ["facts", "catalog_number"], "OTHER 999")
      link |> Ecto.Changeset.change(details: details) |> Repo.update!()
    end

    assert %{kind: :differs, theirs: "OTHER 999"} = by_field(cd).catalog_number

    for file <- Repo.all(Cantella.Library.AudioFile) do
      path = "Shining - Blackjazz (#{cd.catalog_number})/#{file.id}.flac"
      file |> Ecto.Changeset.change(relative_path: path) |> Repo.update!()
    end

    refute Map.has_key?(by_field(cd), :catalog_number)
  end

  test "the library-wide list reads everything at once, not Release by Release", %{
    editor: editor
  } do
    test = self()
    handler = "count-queries-#{inspect(test)}"

    :telemetry.attach(
      handler,
      [:cantella, :repo, :query],
      fn _event, _measurements, _metadata, _config ->
        if self() == test, do: send(test, :query)
      end,
      nil
    )

    on_exit(fn -> :telemetry.detach(handler) end)

    assert %{values: [_, _, _]} = Suggestions.attention(editor)
    # 12, one for the Main source (ADR-0015), one for the date style.
    assert count_queries(0) <= 15
  end

  test "accepting writes the standard tags through a Tag Change, and the suggestion goes", %{
    editor: editor,
    root: root
  } do
    hwp = release("Blackjazz Live at the Heavy Water Plant", 2024)
    accept!(editor, hwp, [:discogs_release_id, :discogs_master_id, :label])

    assert %{
             "discogs_release_id" => ["30001"],
             "discogs_master_release_id" => ["504"],
             "label" => ["Indie Recordings"]
           } = tags_on_disk(root, "hwp/1.flac")

    left = by_field(Repo.reload!(hwp))
    refute Map.has_key?(left, :discogs_release_id)
    refute Map.has_key?(left, :label)
    assert Map.has_key?(left, :media)
  end

  test "Keep mine stops a difference being suggested again", %{editor: editor} do
    cd = release("Blackjazz", 2010)
    :ok = Suggestions.keep(editor, cd.id, :country)
    refute Map.has_key?(by_field(cd), :country)
    assert Map.has_key?(by_field(cd), :label)

    assert {:error, :unauthorized} = Suggestions.keep(scope_fixture(:viewer), cd.id, :label)
  end

  test "Releases under one Master are suggested as one album, until chosen", %{editor: editor} do
    cd = release("Blackjazz", 2010)
    web = release("Blackjazz", 2024)
    assert [%{releases: {a, b}, master: "227594"}] = Suggestions.grouping()
    assert Enum.sort([a.id, b.id]) == Enum.sort([cd.id, web.id])

    # One Release's pairs, read from its own albums only.
    assert [%{releases: {^a, ^b}}] = Suggestions.grouping(release_id: cd.id)
    assert [%{releases: {^a, ^b}}] = Suggestions.grouping(release_id: web.id)
    hwp = release("Blackjazz Live at the Heavy Water Plant", 2024)
    assert Suggestions.grouping(release_id: hwp.id) == []

    :ok = Suggestions.group(editor, cd.id, web.id, true)
    assert Suggestions.grouping(release_id: cd.id) == []
    assert Repo.reload!(cd).release_group_id == Repo.reload!(web).release_group_id
    assert Suggestions.grouping() == []

    assert %{values: [_ | _], grouping: []} = Suggestions.attention(editor)
    assert %{values: [], grouping: []} = Suggestions.attention(scope_fixture(:viewer))
  end
end
