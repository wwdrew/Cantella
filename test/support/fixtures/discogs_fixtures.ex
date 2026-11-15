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
      "artists" => [%{"id" => 272_635, "name" => "Shining (2)", "anv" => ""}]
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
