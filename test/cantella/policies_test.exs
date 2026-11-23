defmodule Cantella.PoliciesTest do
  use Cantella.DataCase, async: false

  import Cantella.AccountsFixtures
  import Cantella.AudioFixtures
  import Cantella.DiscogsFixtures
  import Cantella.MusicBrainzFixtures

  alias Cantella.{Library, Policies, Suggestions, Tagging}
  alias Cantella.Catalogue.Release
  alias Cantella.Tagging.TagChange

  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    connect_discogs()
    stub_discogs()
    connect_musicbrainz()
    stub_musicbrainz()
    admin = scope_fixture(:admin)

    {:ok, root} =
      Library.create_storage_root(admin, %{
        name: "Music #{System.unique_integer([:positive])}",
        path: dir
      })

    for n <- [1, 2] do
      audio_file!(Path.join(dir, "blackjazz/#{n}.flac"),
        tags: %{
          "artist" => "Shining",
          "album_artist" => "Shining",
          "album" => "Blackjazz",
          "date" => "2010",
          "title" => "T#{n}",
          "track" => "#{n}",
          "DISCOGS" => "2131338",
          "MUSICBRAINZ_ALBUMID" => blackjazz_cd(),
          "RELEASECOUNTRY" => "SE"
        },
        seconds: n / 10
      )
    end

    {:ok, _} = Library.start_scan(admin, root)
    Oban.drain_queue(queue: :scans)
    Oban.drain_queue(queue: :inspect)
    Oban.drain_queue(queue: :catalogue)
    Oban.drain_queue(queue: :discogs, with_safety: false, with_recursion: true)
    Oban.drain_queue(queue: :musicbrainz, with_safety: false, with_recursion: true)

    %{
      admin: admin,
      editor: scope_fixture(:editor),
      release: Repo.get_by!(Release, title: "Blackjazz")
    }
  end

  test "Policies start off; an Admin switches one on", %{admin: admin, editor: editor} do
    [policy] = Policies.list()
    assert policy.id == "fill_agreed"
    refute policy.enabled
    assert policy.waiting > 0

    assert {:error, :unauthorized} = Policies.set_enabled(editor, "fill_agreed", true)
    assert :ok = Policies.set_enabled(admin, "fill_agreed", true)
    assert Policies.enabled?("fill_agreed")
  end

  test "an enabled Policy proposes Tag Changes and never writes them", %{
    admin: admin,
    editor: editor,
    release: release
  } do
    assert {:error, :disabled} = Policies.run(editor, "fill_agreed")
    :ok = Policies.set_enabled(admin, "fill_agreed", true)

    assert {:ok, n} = Policies.run(editor, "fill_agreed")
    assert n >= 1

    change =
      Repo.one!(
        from c in TagChange,
          where: c.release_id == ^release.id,
          where: fragment("?->>'policy' = ?", c.details, "fill_agreed")
      )

    files = Repo.preload(change, :files).files
    assert files != []
    assert Enum.all?(files, &(&1.status == :unwritten))
    refute Enum.any?(files, &(&1.status == :written))

    # Running again doesn't stack another proposal while one waits.
    assert {:ok, 0} = Policies.run(editor, "fill_agreed")

    attention = Tagging.attention()
    assert attention.ready.count + attention.unwritten.count >= length(files)
  end

  test "scheduled run proposes for enabled Policies only", %{admin: admin} do
    assert :ok = Policies.run_due()

    refute Repo.exists?(
             from c in TagChange, where: fragment("?->>'policy' = ?", c.details, "fill_agreed")
           )

    :ok = Policies.set_enabled(admin, "fill_agreed", true)
    assert :ok = Policies.run_due()

    assert Repo.exists?(
             from c in TagChange, where: fragment("?->>'policy' = ?", c.details, "fill_agreed")
           )
  end

  test "Policy only proposes empty gaps, not differs", %{
    admin: admin,
    editor: editor,
    release: release
  } do
    s = Map.new(Suggestions.for_release(release), &{&1.field, &1})
    assert s.country.kind == :differs

    :ok = Policies.set_enabled(admin, "fill_agreed", true)
    {:ok, _} = Policies.run(editor, "fill_agreed")

    change =
      Repo.one!(
        from c in TagChange,
          where: c.release_id == ^release.id,
          where: fragment("?->>'policy' = ?", c.details, "fill_agreed")
      )

    # Country differs (SE vs NO) stays off the Policy proposal.
    fields =
      change
      |> Repo.preload(:files)
      |> Map.fetch!(:files)
      |> Enum.flat_map(&Map.keys(&1.fields))

    refute "country" in fields
    assert "label" in fields or "barcode" in fields or "original_date" in fields
  end
end
