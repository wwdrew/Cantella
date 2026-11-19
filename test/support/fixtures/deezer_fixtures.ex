defmodule Cantella.DeezerFixtures do
  @moduledoc "Canned Deezer answers, given by default wherever Discogs or MusicBrainz are stubbed."

  @doc "Answers Deezer requests with `fun`, or the default answers below."
  def stub_deezer(fun \\ &answer/1), do: Req.Test.stub(Cantella.Deezer.Client, fun)

  def answer(%Plug.Conn{request_path: "/search/artist"} = conn) do
    conn = Plug.Conn.fetch_query_params(conn)

    found =
      case conn.query_params["q"] do
        "Shining" ->
          [
            %{"id" => 2002, "name" => "Shining (NO)", "nb_fan" => 900},
            %{"id" => 1001, "name" => "Shining", "nb_fan" => 500}
          ]

        _ ->
          []
      end

    Req.Test.json(conn, %{"data" => found, "total" => length(found)})
  end

  def answer(%Plug.Conn{request_path: "/artist/1001/related"} = conn) do
    Req.Test.json(conn, %{
      "data" => [
        %{"id" => 3003, "name" => "Jaga Jazzist", "nb_fan" => 100},
        %{"id" => 3004, "name" => "Elephant9", "nb_fan" => 50}
      ],
      "total" => 2
    })
  end

  def answer(conn),
    do:
      Req.Test.json(conn, %{
        "error" => %{"type" => "DataException", "message" => "no data", "code" => 800}
      })
end
