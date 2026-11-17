defmodule SongOrbit.DiscogsCollectionTest do
  # The token is app-wide config, so these run apart from async tests.
  use SongOrbit.DataCase, async: false

  import Ecto.Query
  import SongOrbit.AccountsFixtures
  import SongOrbit.DiscogsFixtures

  alias SongOrbit.Discogs
  alias SongOrbit.Discogs.{Account, Collection, CollectionItem}

  setup do
    connect_discogs()
    stub_discogs()
    %{viewer: scope_fixture(:viewer)}
  end

  defp drain, do: Oban.drain_queue(queue: :discogs, with_safety: false, with_recursion: true)

  defp items(scope, list) do
    Repo.all(
      from i in CollectionItem,
        join: a in Account,
        on: a.id == i.account_id,
        where: a.user_id == ^scope.user.id and i.list == ^list,
        order_by: i.discogs_release_id
    )
  end

  test "a Viewer's collection and wantlist, every page, copies as one item", %{viewer: viewer} do
    refute Collection.account(viewer)
    :ok = Collection.set_username(viewer, " drew ")

    assert %{account: %{username: "drew", refreshed_at: nil}, fetching: true} =
             Collection.account(viewer)

    drain()

    assert %{collection: 3, wantlist: 1, fetching: false, account: %{problem: nil} = account} =
             Collection.account(viewer)

    assert account.refreshed_at

    assert [cd, lp, download] = items(viewer, "collection")

    assert %{
             discogs_release_id: "2131338",
             master_id: "227594",
             title: "Blackjazz",
             artist: "Shining",
             year: 2010,
             formats: "CD, Album",
             digital: false,
             copies: 2,
             folders: ["Shelf", "Uncategorized"],
             added_at: ~U[2019-03-01 18:00:00Z],
             thumb: "https://i.discogs.com/2131338.jpg"
           } = cd

    assert %{formats: "2×Vinyl, LP, Album", copies: 1, folders: ["Shelf"]} = lp

    assert %{
             digital: true,
             master_id: nil,
             artist: "Shining & Guest",
             formats: "File, FLAC, Album"
           } =
             download

    assert [%{title: "Animal", notes: "Only the clear vinyl", copies: 1}] =
             items(viewer, "wantlist")
  end

  test "a box set's long title, credit and formats fit", %{viewer: viewer} do
    title = String.duplicate("The Complete Recordings, ", 12)
    artists = for n <- 1..30, do: %{"name" => "Artist #{n}", "anv" => "", "join" => ","}
    formats = for n <- 1..40, do: %{"name" => "CD", "qty" => "1", "descriptions" => ["Disc #{n}"]}

    stub_discogs(fn
      %Plug.Conn{request_path: "/users/drew/collection/folders/0/releases"} = conn ->
        Req.Test.json(conn, %{
          "pagination" => %{"page" => 1, "pages" => 1},
          "releases" => [
            %{
              "folder_id" => 1,
              "date_added" => "2019-03-01T10:00:00-08:00",
              "basic_information" => %{
                "id" => 9_999_999,
                "master_id" => 0,
                "title" => title,
                "year" => 2020,
                "formats" => formats,
                "artists" => artists
              }
            }
          ]
        })

      conn ->
        answer(conn)
    end)

    :ok = Collection.set_username(viewer, "drew")
    drain()

    assert [item] = items(viewer, "collection")
    assert item.title == title
    assert String.length(item.artist) > 255
    assert String.length(item.formats) > 255
  end

  test "what leaves Discogs leaves here on the next fetch", %{viewer: viewer} do
    :ok = Collection.set_username(viewer, "drew")
    drain()
    assert [_] = items(viewer, "wantlist")

    stub_discogs(fn
      %Plug.Conn{request_path: "/users/drew/wants"} = conn ->
        Req.Test.json(conn, %{"pagination" => %{"pages" => 1}, "wants" => []})

      conn ->
        answer(conn)
    end)

    :ok = Collection.refresh_now(viewer)
    drain()
    assert [] = items(viewer, "wantlist")
    assert [_, _, _] = items(viewer, "collection")
  end

  test "Discogs not answering changes nothing, and the job waits", %{viewer: viewer} do
    :ok = Collection.set_username(viewer, "drew")
    drain()

    stub_discogs(&Plug.Conn.send_resp(&1, 500, "down"))
    :ok = Collection.refresh_now(viewer)
    assert %{snoozed: 1} = drain()
    assert [_, _, _] = items(viewer, "collection")
  end

  test "a private collection or an unknown username reads as nothing, and says why", %{
    viewer: viewer
  } do
    :ok = Collection.set_username(viewer, "hidden")
    drain()

    assert %{collection: 0, wantlist: 0, account: %{problem: "private"}} =
             Collection.account(viewer)

    # Not a refused token.
    refute Discogs.status().refused

    :ok = Collection.set_username(viewer, "nobody")
    drain()
    assert %{account: %{username: "nobody", problem: "not_found"}} = Collection.account(viewer)
  end

  test "a username is checked, and an empty one forgets the account", %{viewer: viewer} do
    assert {:error, :invalid} = Collection.set_username(viewer, "drew wwdrew")
    :ok = Collection.set_username(viewer, "drew")
    drain()
    :ok = Collection.set_username(viewer, "")
    refute Collection.account(viewer)
    assert Repo.aggregate(CollectionItem, :count) == 0
  end

  test "each User has their own", %{viewer: viewer} do
    other = scope_fixture(:editor)
    :ok = Collection.set_username(viewer, "drew")
    :ok = Collection.set_username(other, "hidden")
    drain()
    assert %{collection: 3} = Collection.account(viewer)
    assert %{collection: 0} = Collection.account(other)
  end

  test "fetched again once a day", %{viewer: viewer} do
    :ok = Collection.set_username(viewer, "drew")
    drain()

    Collection.queue_due()
    assert %{success: 0} = drain()

    Repo.update_all(Account, set: [refreshed_at: DateTime.add(DateTime.utc_now(), -25, :hour)])
    Collection.queue_due()
    assert %{success: 1} = drain()
  end
end
