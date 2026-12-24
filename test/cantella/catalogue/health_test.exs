defmodule Cantella.Catalogue.HealthTest do
  use CantellaWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Cantella.AccountsFixtures
  import Cantella.AudioFixtures

  alias Cantella.{Library, ReplayGain, Repo}
  alias Cantella.Catalogue.{Health, Release, Uncatalogued}

  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    admin = scope_fixture(:admin)

    {:ok, root} =
      Library.create_storage_root(admin, %{
        name: "Music #{System.unique_integer([:positive])}",
        path: dir
      })

    audio_file!(Path.join([dir, "Vulgar Display of Power", "1.flac"]),
      tags: %{
        "album" => "Vulgar Display of Power",
        "album_artist" => "Pantera",
        "artist" => "Pantera",
        "genre" => "Metal",
        "date" => "1992",
        "title" => "Mouth for War",
        "track" => "1"
      },
      seconds: 0.1
    )

    audio_file!(Path.join([dir, "Spawn", "1.flac"]),
      tags: %{"album" => "Spawn", "album_artist" => "Pantera", "artist" => "Pantera"},
      seconds: 0.3
    )

    {:ok, _} = Library.start_scan(admin, root)
    Oban.drain_queue(queue: :scans)
    Oban.drain_queue(queue: :inspect)
    Oban.drain_queue(queue: :catalogue)

    vulgar = Repo.get_by!(Release, title: "Vulgar Display of Power")
    spawn = Repo.get_by!(Release, title: "Spawn")
    %{admin: admin, root: root, vulgar: vulgar, spawn: spawn}
  end

  defp check(report, name), do: Enum.find(report.checks, &(&1.check == name))

  test "scores each check over the Releases it applies to", %{
    admin: admin,
    vulgar: vulgar,
    spawn: spawn
  } do
    {:ok, report} = Health.report(admin)

    assert report.releases == 2
    assert check(report, "tags").failing == MapSet.new([spawn.id])
    assert check(report, "links").failing == MapSet.new([vulgar.id, spawn.id])
    assert check(report, "artwork").failing == MapSet.new()

    # Nothing is measured or ripped yet, so those checks have nothing to fail.
    assert check(report, "rips").applies == MapSet.new()

    # The checks weigh unequally: tags and artwork 1.5, links and ReplayGain 0.5.
    # Vulgar fails links (0.5 of 4), so 88; Spawn fails tags and links (2 of 4), so 50.
    assert Health.release_score(vulgar.id, report.checks) == 88
    assert Health.release_score(spawn.id, report.checks) == 50
    assert report.score == 69
  end

  test "one source is enough to count as linked", %{admin: admin, vulgar: vulgar, spawn: spawn} do
    for {release, source} <- [{vulgar, "discogs"}, {spawn, "musicbrainz_album"}] do
      Repo.insert!(%Cantella.ExternalLink{
        subject_type: "release",
        subject_id: release.id,
        source: source,
        external_id: Ecto.UUID.generate(),
        status: :linked,
        origin: :confirmed
      })
    end

    {:ok, report} = Health.report(admin)

    assert check(report, "links").failing == MapSet.new()
  end

  test "uncatalogued Releases aren't asked to link", %{admin: admin, spawn: spawn} do
    assert :ok = Uncatalogued.mark(admin, spawn.id, "own_recording")

    {:ok, report} = Health.report(admin)

    refute MapSet.member?(check(report, "links").applies, spawn.id)
    refute MapSet.member?(check(report, "links").failing, spawn.id)
  end

  test "ReplayGain that's out of date fails, and the check goes when it's switched off", %{
    admin: admin,
    root: root,
    vulgar: vulgar
  } do
    Repo.insert!(%ReplayGain.Set{
      release_id: vulgar.id,
      storage_root_id: root.id,
      kind: "flac",
      audio_key: "key",
      status: :outdated,
      measured_at: DateTime.utc_now(:second)
    })

    {:ok, report} = Health.report(admin)
    assert check(report, "replaygain").failing == MapSet.new([vulgar.id])

    :ok = ReplayGain.set_enabled(admin, false)
    {:ok, report} = Health.report(admin)
    assert check(report, "replaygain") == nil
  end

  test "lists the Releases failing a check, or any", %{
    admin: admin,
    vulgar: vulgar,
    spawn: spawn
  } do
    assert {:ok, [id]} = Health.release_ids(admin, "tags")
    assert id == spawn.id

    {:ok, ids} = Health.release_ids(admin, "any")
    assert Enum.sort(ids) == Enum.sort([vulgar.id, spawn.id])
  end

  test "the Metadata page shows the score and links to what needs fixing", %{conn: conn} do
    %{conn: conn} = log_in_viewer(%{conn: conn})
    {:ok, page, _html} = live(conn, ~p"/metadata")
    render_async(page)

    assert has_element?(page, "#health-score", "69")
    assert has_element?(page, "#health-tags-failing", "1 to fix")
    refute has_element?(page, "#health-rips-failing")

    {:ok, list, html} =
      page |> element("#health-tags-failing") |> render_click() |> follow_redirect(conn)

    assert html =~ "Releases with incomplete tags"
    assert has_element?(list, "#filtered-releases", "Spawn")
    refute has_element?(list, "#filtered-releases", "Vulgar Display of Power")
  end
end
