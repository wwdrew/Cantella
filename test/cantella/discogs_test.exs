defmodule Cantella.DiscogsTest do
  # The token is app-wide config, so these run apart from async tests.
  use Cantella.DataCase, async: false

  import Cantella.AccountsFixtures
  import Cantella.AudioFixtures
  import Cantella.DiscogsFixtures

  alias Cantella.{Discogs, ExternalLink, Library}
  alias Cantella.Catalogue.{Artist, Release, TagFields}

  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    connect_discogs()
    admin = scope_fixture(:admin)

    {:ok, root} =
      Library.create_storage_root(admin, %{
        name: "Music #{System.unique_integer([:positive])}",
        path: dir
      })

    %{admin: admin, root: root, editor: scope_fixture(:editor)}
  end

  defp album!(root, folder, tags, titles \\ ["One", "Two"]) do
    for {title, n} <- Enum.with_index(titles, 1) do
      audio_file!(Path.join([root.path, folder, "#{n}.flac"]),
        tags: Map.merge(%{title: title, track: n}, Map.get(tags, n, tags[:all] || %{})),
        seconds: n / 10
      )
    end
  end

  defp blackjazz!(root, extra \\ %{discogs: "2131338"}) do
    album!(root, "blackjazz", %{
      all: Map.merge(%{artist: "Shining", album_artist: "Shining", album: "Blackjazz"}, extra)
    })
  end

  defp catalogue!(admin, root) do
    {:ok, _} = Library.start_scan(admin, root)
    Oban.drain_queue(queue: :scans)
    Oban.drain_queue(queue: :inspect)
    Oban.drain_queue(queue: :catalogue)
  end

  defp drain, do: Oban.drain_queue(queue: :discogs, with_safety: false, with_recursion: true)

  defp artist(name), do: Repo.get_by!(Artist, name: name)
  defp release(title), do: Repo.get_by!(Release, title: title)

  describe "reading Discogs release IDs from tags" do
    test "plain numbers in DISCOGS_RELEASE_ID or DISCOGS, or a release link in a URL tag" do
      assert TagFields.discogs_release_id(%{"DISCOGS" => ["2131338"]}) == "2131338"
      assert TagFields.discogs_release_id(%{"DISCOGS_RELEASE_ID" => [" 2131338 "]}) == "2131338"
      assert TagFields.discogs_release_id(%{"TXXX:DISCOGS_RELEASE_ID" => ["42"]}) == "42"

      assert TagFields.discogs_release_id(%{
               "URL_DISCOGS_RELEASE_SITE" => ["https://www.discogs.com/release/2131338-Blackjazz"]
             }) == "2131338"

      assert TagFields.discogs_release_id(%{
               "WXXX:" => ["http://www.discogs.com/Shining-Blackjazz/release/2131338"]
             }) == "2131338"

      assert TagFields.discogs_release_id(%{
               "Notes_Discogs" => ["Was only available through the KMFDM store."]
             }) == nil

      assert TagFields.discogs_release_id(%{"DISCOGS" => ["see notes"]}) == nil
      assert TagFields.discogs_release_id(%{"DISCOGS" => ["0"]}) == nil
      assert TagFields.discogs_release_id(%{"COMMENT" => ["discogs.com/release/1"]}) == nil
    end
  end

  describe "linking from tags" do
    test "links the Release and its credited Artist, without searching for it", %{
      admin: admin,
      root: root
    } do
      blackjazz!(root)

      album!(root, "low", %{
        all: %{artist: "David Bowie", album_artist: "David Bowie", album: "Low"}
      })

      stub_discogs()
      catalogue!(admin, root)
      drain()

      assert %ExternalLink{external_id: "2131338", origin: :tags, name: "Blackjazz"} =
               Discogs.linked("release", release("Blackjazz").id)

      assert %ExternalLink{external_id: "272635", origin: :tags, name: "Shining (2)"} =
               Discogs.linked("artist", artist("Shining").id)

      # Bowie has no tag ID, so he gets Candidates; Shining needs none.
      assert Discogs.search_for(artist("Shining").id).candidates == []
      assert [first | _] = Discogs.search_for(artist("David Bowie").id).candidates
      assert first.name == "David Bowie"
      assert first.overlap == 1

      # Nothing new: the next sweep asks Discogs nothing.
      stub_discogs(fn _conn -> flunk("asked Discogs again") end)
      Discogs.after_cataloguing()
      drain()
    end

    test "files that disagree link nothing, and the Artist gets Candidates", %{
      admin: admin,
      root: root
    } do
      album!(root, "blackjazz", %{
        :all => %{artist: "Shining", album_artist: "Shining", album: "Blackjazz"},
        1 => %{artist: "Shining", album_artist: "Shining", album: "Blackjazz", discogs: "2131338"},
        2 => %{artist: "Shining", album_artist: "Shining", album: "Blackjazz", discogs: "999"}
      })

      stub_discogs()
      catalogue!(admin, root)
      drain()

      assert Discogs.tagged_release_id(release("Blackjazz").id) == :disagree
      assert Discogs.linked("release", release("Blackjazz").id) == nil

      assert [%{name: "Shining (2)", overlap: 1} | _] =
               Discogs.search_for(artist("Shining").id).candidates
    end

    test "offers the artist whose credits match, however far down Discogs lists it", %{
      admin: admin,
      root: root
    } do
      album!(root, "blackjazz", %{
        :all => %{artist: "Shining", album_artist: "Shining", album: "Blackjazz"},
        1 => %{artist: "Shining", album_artist: "Shining", album: "Blackjazz", discogs: "2131338"},
        2 => %{artist: "Shining", album_artist: "Shining", album: "Blackjazz", discogs: "999"}
      })

      # Eight other artists called something like Shining come first.
      others = for n <- 1..8, do: %{"id" => 900 + n, "title" => "Shining #{n}", "thumb" => ""}

      stub_discogs(fn
        %{request_path: "/database/search", query_params: %{"type" => "artist"}} = conn ->
          Req.Test.json(conn, %{
            "results" => others ++ [%{"id" => 272_635, "title" => "Shining (2)", "thumb" => ""}]
          })

        %{request_path: "/artists/" <> id} = conn when id in ~w(272635) ->
          Req.Test.json(conn, %{"name" => "Shining (2)", "profile" => "Norwegian jazz/metal."})

        %{request_path: "/artists/" <> _} = conn ->
          Plug.Conn.send_resp(conn, 404, "")

        conn ->
          answer(conn)
      end)

      catalogue!(admin, root)
      drain()

      assert [%{name: "Shining (2)", overlap: 1} | _] =
               Discogs.search_for(artist("Shining").id).candidates
    end

    test "a different link already in place is kept, and the clash needs attention", %{
      admin: admin,
      editor: editor,
      root: root
    } do
      blackjazz!(root, %{})
      stub_discogs()
      catalogue!(admin, root)
      drain()
      shining = artist("Shining")

      {:ok, _} =
        Discogs.add_artist_link(editor, shining.id, "https://www.discogs.com/artist/1-Wrong")

      drain()

      # The tags now name the release, whose credit is another Shining.
      File.rm_rf!(Path.join(root.path, "blackjazz"))
      blackjazz!(root)
      catalogue!(admin, root)
      drain()

      assert %{external_id: "1"} = Discogs.linked("artist", shining.id)
      assert %{external_id: "272635"} = conflict = Discogs.conflict("artist", shining.id)
      assert %{conflicts: %{count: 1}} = Discogs.attention(editor)

      :ok = Discogs.resolve(editor, conflict.id, :use)
      assert %{external_id: "272635"} = Discogs.linked("artist", shining.id)
      assert %{conflicts: %{count: 0}} = Discogs.attention(editor)
    end
  end

  describe "Candidates" do
    setup %{admin: admin, root: root} do
      blackjazz!(root, %{})
      stub_discogs()
      catalogue!(admin, root)
      drain()
      %{shining: artist("Shining")}
    end

    test "are never linked by themselves, and wait in Needs attention", %{
      editor: editor,
      shining: shining
    } do
      assert Discogs.linked("artist", shining.id) == nil
      search = Discogs.search_for(shining.id)

      # Ours shares Blackjazz, so it comes first despite Discogs' order.
      assert Enum.map(search.candidates, & &1.name) == ["Shining (2)", "Shining"]
      assert hd(search.candidates).profile =~ "Norwegian jazz/metal band from Oslo"
      refute hd(search.candidates).profile =~ "[a="
      assert %{candidates: %{count: 1}} = Discogs.attention(editor)
      assert %{candidates: %{count: 0}} = Discogs.attention(scope_fixture(:viewer))

      {:ok, link} = Discogs.confirm(editor, hd(search.candidates).id)
      assert %{origin: :confirmed, external_id: "272635", name: "Shining (2)"} = link
      assert link.user_id == editor.user.id
      assert %{candidates: %{count: 0}} = Discogs.attention(editor)
    end

    test "None of these is remembered: Cantella won't suggest them, but Search again shows them",
         %{editor: editor, shining: shining} do
      :ok = Discogs.dismiss(editor, shining.id)
      assert %{candidates: %{count: 0}} = Discogs.attention(editor)

      # Cantella's own search leaves them out.
      Discogs.perform(%{"task" => "search", "search_id" => Discogs.search_for(shining.id).id})
      assert Discogs.search_for(shining.id).candidates == []

      # An Editor's Search again shows them, marked.
      :ok = Discogs.search_again(editor, shining.id, "Shining")
      drain()

      assert [%{rejection: :none_of_these}, %{rejection: :none_of_these}] =
               Discogs.search_for(shining.id).candidates
    end

    test "a pasted link is named from Discogs; unlinked, it can be chosen again", %{
      editor: editor,
      shining: shining
    } do
      assert {:error, "That isn't a Discogs artist link."} =
               Discogs.add_artist_link(editor, shining.id, "https://example.com/artist/1")

      {:ok, link} =
        Discogs.add_artist_link(
          editor,
          shining.id,
          "https://www.discogs.com/artist/272635-Shining-2"
        )

      assert link.origin == :added
      drain()
      assert %{name: "Shining (2)"} = Discogs.linked("artist", shining.id)

      :ok = Discogs.unlink(editor, link.id)
      assert Discogs.linked("artist", shining.id) == nil

      # Searching again shows it, marked and last, and it can be chosen again.
      :ok = Discogs.dismiss(editor, shining.id)
      :ok = Discogs.search_again(editor, shining.id, nil)
      drain()

      # Both were rejected, so they keep the overlap order.
      assert [again, %{name: "Shining", rejection: :none_of_these}] =
               Discogs.search_for(shining.id).candidates

      assert %{discogs_id: "272635", rejection: :unlinked} = again
      {:ok, _} = Discogs.confirm(editor, again.id)
      assert %{external_id: "272635", origin: :confirmed} = Discogs.linked("artist", shining.id)
    end

    test "Viewers can't change links", %{shining: shining} do
      viewer = scope_fixture(:viewer)
      candidate = hd(Discogs.search_for(shining.id).candidates)
      assert {:error, :unauthorized} = Discogs.confirm(viewer, candidate.id)
      assert {:error, :unauthorized} = Discogs.dismiss(viewer, shining.id)
    end
  end

  describe "the connection" do
    test "an unlinked tag ID leaves a note, and isn't linked again", %{
      admin: admin,
      editor: editor,
      root: root
    } do
      blackjazz!(root)
      stub_discogs()
      catalogue!(admin, root)
      drain()
      blackjazz = release("Blackjazz")

      :ok = Discogs.unlink(editor, Discogs.linked("release", blackjazz.id).id)
      assert %{external_id: "2131338"} = Discogs.unlinked_tag_id(blackjazz.id)

      Discogs.after_cataloguing()
      drain()
      assert Discogs.linked("release", blackjazz.id) == nil
    end

    test "a refused token pauses jobs and tells Admins", %{admin: admin, editor: editor} do
      stub_discogs(fn conn -> Plug.Conn.send_resp(conn, 401, ~s({"message": "nope"})) end)
      Discogs.connect()

      assert %{snoozed: 1} =
               Oban.drain_queue(queue: :discogs, with_safety: false, with_limit: 1)

      assert Discogs.status().refused
      assert %{failing: true} = Discogs.attention(admin)
      assert %{failing: false} = Discogs.attention(editor)
    end

    test "Discogs not answering is only reported after an hour", %{admin: admin} do
      stub_discogs(fn conn -> Plug.Conn.send_resp(conn, 503, "") end)
      Discogs.connect()
      Oban.drain_queue(queue: :discogs, with_safety: false, with_limit: 1)

      assert %{failing_since: %DateTime{}} = Discogs.status()
      assert %{failing: false} = Discogs.attention(admin)

      Cantella.Settings.put(
        "discogs_status",
        Map.put(
          Cantella.Settings.get("discogs_status"),
          "failing_since",
          DateTime.to_iso8601(DateTime.add(DateTime.utc_now(), -2, :hour))
        )
      )

      assert %{failing: true} = Discogs.attention(admin)

      stub_discogs()
      Oban.drain_queue(queue: :discogs, with_safety: false, with_scheduled: true)
      assert %{username: "drew", failing_since: nil} = Discogs.status()
    end

    test "without a token nothing is queued", %{admin: admin, root: root} do
      Application.delete_env(:cantella, :discogs_token)
      blackjazz!(root)
      catalogue!(admin, root)
      Discogs.connect()
      assert Discogs.queued() == 0
    end

    test "requests use DISCOGS_TOKEN from the environment, not Settings" do
      # A thinning once read Settings["discogs_token"], which is never written —
      # every call then went out with a blank token and Discogs refused it.
      Application.put_env(:cantella, :discogs_token, "env-token")
      Cantella.Settings.put("discogs_token", "settings-token")

      stub_discogs(fn conn ->
        assert Plug.Conn.get_req_header(conn, "authorization") ==
                 ["Discogs token=env-token"]

        Req.Test.json(conn, %{"username" => "drew", "id" => 1})
      end)

      assert {:ok, %{"username" => "drew"}} = Discogs.get("/oauth/identity")
      refute Discogs.status().refused
    end
  end

  test "a Compilation format or Various artist sets the compilation fact" do
    assert Cantella.Discogs.Facts.facts(%{
             "title" => "Sampler",
             "artists" => [%{"name" => "Shining"}],
             "formats" => [%{"name" => "CD", "descriptions" => ["Compilation"]}],
             "tracklist" => []
           })["compilation"] == true

    assert Cantella.Discogs.Facts.facts(%{
             "title" => "Hits",
             "artists" => [%{"name" => "Various Artists"}],
             "formats" => [%{"name" => "CD", "descriptions" => ["Album"]}],
             "tracklist" => []
           })["compilation"] == true

    refute Map.has_key?(
             Cantella.Discogs.Facts.facts(%{
               "title" => "Blackjazz",
               "artists" => [%{"name" => "Shining"}],
               "formats" => [%{"name" => "CD", "descriptions" => ["Album"]}],
               "tracklist" => []
             }),
             "compilation"
           )
  end

  test "Composed By and Written-By extra artists become track composers" do
    tracks =
      Cantella.Discogs.Facts.tracklist(
        [
          %{
            "position" => "1",
            "type_" => "track",
            "title" => "One",
            "extraartists" => [
              %{"role" => "Composed By", "name" => "Ada (3)"},
              %{"role" => "Written-By", "name" => "Bea"}
            ]
          },
          %{"position" => "2", "type_" => "track", "title" => "Two"}
        ],
        "Shining"
      )

    assert [%{"composer" => "Ada; Bea"}, %{"title" => "Two"} = two] = tracks
    refute Map.has_key?(two, "composer")
  end

  test "name_key treats ellipsis as a word break, not glue" do
    dots = "This Is The Day...This Is The Hour...This Is This!"
    ellipsis = "This Is the Day… This Is the Hour… This Is This!"

    assert Discogs.name_key(dots) == Discogs.name_key(ellipsis)
    assert Discogs.name_key(dots) =~ "day this"
    refute Discogs.name_key(dots) =~ "daythis"
    # Artist punctuation stays glued so AC/DC keeps matching.
    assert Discogs.name_key("AC/DC") == "acdc"
    assert Discogs.name_key("Shining (2)") == "shining"
  end
end
