defmodule SongOrbit.DiscogsFixtures do
  @moduledoc """
  Discogs answers shaped like the real API's, trimmed to what SongOrbit
  reads. Two Shinings, as on Discogs: "Shining (2)" is the Norwegian band.
  """

  import ExUnit.Callbacks, only: [on_exit: 1]

  @doc "Sets a Discogs token for the test."
  def connect_discogs do
    Application.put_env(:song_orbit, :discogs_token, "test-token")
    on_exit(fn -> Application.delete_env(:song_orbit, :discogs_token) end)
  end

  @doc "Answers Discogs requests with `fun`, or the default answers below."
  def stub_discogs(fun \\ &answer/1), do: Req.Test.stub(SongOrbit.Discogs.Client, fun)

  @artists %{
    "272635" => %{
      "name" => "Shining (2)",
      "profile" => "[a=Jørgen Munkeby]'s Norwegian jazz/metal band from Oslo. [a123]"
    },
    "517" => %{
      "name" => "Shining",
      "profile" => "Swedish black metal band."
    },
    "10263" => %{
      "name" => "David Bowie",
      "profile" => "English singer-songwriter."
    },
    "1" => %{"name" => "Wrong", "profile" => nil},
    "41" => %{
      "name" => "Pantera",
      "profile" => "American heavy metal band from Arlington, Texas."
    }
  }

  @searches %{
    "shining" => [
      %{"id" => 517, "title" => "Shining", "thumb" => "https://i.discogs.com/517.jpg"},
      %{
        "id" => 272_635,
        "title" => "Shining (2)",
        "thumb" => "https://st.discogs.com/images/spacer.gif",
        "cover_image" => "https://i.discogs.com/272635.jpg"
      }
    ],
    "david bowie" => [%{"id" => 10263, "title" => "David Bowie", "thumb" => ""}],
    "pantera" => [%{"id" => 41, "title" => "Pantera", "thumb" => ""}]
  }

  def answer(%Plug.Conn{request_path: "/oauth/identity"} = conn),
    do: Req.Test.json(conn, %{"username" => "drew", "id" => 1})

  def answer(%Plug.Conn{request_path: "/releases/2131338"} = conn) do
    Req.Test.json(conn, %{
      "id" => 2_131_338,
      "title" => "Blackjazz",
      "master_id" => 227_594,
      "formats" => [%{"name" => "CD", "qty" => "1", "descriptions" => ["Album"]}],
      "artists" => [%{"id" => 272_635, "name" => "Shining (2)", "anv" => ""}]
    })
  end

  # Main releases of Shining (2)'s Masters, for their formats.
  @formats %{
    "5001" => [%{"name" => "CD", "descriptions" => ["Album"]}],
    "5011" => [%{"name" => "File", "descriptions" => ["Single"]}],
    "5021" => [%{"name" => "CD", "descriptions" => ["Album"]}],
    "5031" => [%{"name" => "CD", "qty" => "2", "descriptions" => ["Album"]}],
    "5041" => [%{"name" => "File", "descriptions" => ["Album"]}]
  }

  def answer(%Plug.Conn{request_path: "/releases/" <> id} = conn)
      when is_map_key(@formats, id),
      do: Req.Test.json(conn, %{"id" => id, "formats" => @formats[id]})

  # Shining (2)'s list as Discogs gives it, over two pages, trimmed.
  @discography [
    [
      %{
        "type" => "master",
        "id" => 227_594,
        "title" => "Blackjazz",
        "year" => 2010,
        "main_release" => 2_131_338,
        "role" => "Main",
        "thumb" => "https://i.discogs.com/bj.jpg"
      },
      %{
        "type" => "master",
        "id" => 500,
        "title" => "One One One",
        "year" => 2013,
        "main_release" => 5001,
        "role" => "Main",
        "thumb" => ""
      },
      %{
        "type" => "master",
        "id" => 501,
        "title" => "Animal",
        "year" => 2018,
        "main_release" => 5011,
        "role" => "Main",
        "thumb" => ""
      },
      %{
        "type" => "master",
        "id" => 502,
        "title" => "Animal",
        "year" => 2018,
        "main_release" => 5021,
        "role" => "Main",
        "thumb" => ""
      },
      %{
        "type" => "release",
        "id" => 21_578_791,
        "title" => "House Of Control",
        "year" => 2015,
        "format" => "CDr, Single, Promo",
        "role" => "Main",
        "thumb" => ""
      },
      %{
        "type" => "release",
        "id" => 77,
        "title" => "Metal Hammer Sampler",
        "year" => 2010,
        "format" => "CD, Compilation",
        "role" => "TrackAppearance",
        "thumb" => ""
      }
    ],
    [
      %{
        "type" => "master",
        "id" => 503,
        "title" => "Live Blackjazz",
        "year" => 2011,
        "main_release" => 5031,
        "role" => "Main",
        "thumb" => ""
      },
      %{
        "type" => "release",
        "id" => 900,
        "title" => "Live In Oslo",
        "year" => 2012,
        "format" => "CD, Unofficial Release",
        "role" => "Main",
        "thumb" => ""
      },
      %{
        "type" => "master",
        "id" => 504,
        "title" => "Blackjazz Live At The Heavy Water Plant",
        "year" => 2024,
        "main_release" => 5041,
        "role" => "Main",
        "thumb" => ""
      }
    ]
  ]

  def answer(%Plug.Conn{request_path: "/artists/272635/releases"} = conn) do
    conn = Plug.Conn.fetch_query_params(conn)
    page = String.to_integer(conn.query_params["page"] || "1")

    Req.Test.json(conn, %{
      "pagination" => %{"page" => page, "pages" => length(@discography)},
      "releases" => Enum.at(@discography, page - 1, [])
    })
  end

  # Releases and masters by title, as Discogs names them: "Artist - Title".
  @titles %{
    "blackjazz" => [
      %{"type" => "master", "title" => "Shining (2) - Blackjazz"},
      %{"type" => "release", "title" => "Shining (2) - Blackjazz"},
      %{"type" => "release", "title" => "Shining (2) - Blackjazz Live At The Heavy Water Plant"}
    ],
    "low" => [%{"type" => "master", "title" => "David Bowie - Low"}]
  }

  def answer(%Plug.Conn{request_path: "/database/search"} = conn) do
    conn = Plug.Conn.fetch_query_params(conn)

    results =
      case conn.query_params do
        %{"release_title" => title} -> Map.get(@titles, String.downcase(title), [])
        %{"q" => q} -> Map.get(@searches, String.downcase(q), [])
      end

    Req.Test.json(conn, %{"results" => results})
  end

  def answer(%Plug.Conn{request_path: "/artists/" <> rest} = conn) do
    case {String.split(rest, "/"), conn} do
      {[id], conn} when is_map_key(@artists, id) ->
        Req.Test.json(conn, @artists[id])

      _ ->
        not_found(conn)
    end
  end

  def answer(conn), do: not_found(conn)

  defp not_found(conn),
    do: conn |> Plug.Conn.put_status(404) |> Req.Test.json(%{"message" => "Not found."})
end
