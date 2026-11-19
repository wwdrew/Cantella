defmodule Cantella.LastFmFixtures do
  @moduledoc "Last.fm switched on for a test, with canned answers."

  import ExUnit.Callbacks, only: [on_exit: 1]

  @shining "b16e3960-4e08-4dac-9606-32090f3ad5d4"

  def connect_lastfm do
    Application.put_env(:cantella, :lastfm_key, "test-key")
    on_exit(fn -> Application.delete_env(:cantella, :lastfm_key) end)
  end

  @doc "Answers Last.fm requests with `fun`, or the default answers below."
  def stub_lastfm(fun \\ &answer/1), do: Req.Test.stub(Cantella.LastFm.Client, fun)

  @similar [
    %{"name" => "Jaga Jazzist", "mbid" => "6c1d2ea7-0000-4000-8000-000000000789", "match" => "1"},
    %{"name" => "Motorpsycho", "mbid" => "", "match" => "0.8"}
  ]

  def answer(conn) do
    conn = Plug.Conn.fetch_query_params(conn)

    case conn.query_params do
      %{"api_key" => "test-key", "mbid" => mbid} when mbid == @shining ->
        Req.Test.json(conn, %{"similarartists" => %{"artist" => @similar}})

      %{"api_key" => "test-key", "artist" => "Shining"} ->
        Req.Test.json(conn, %{"similarartists" => %{"artist" => @similar}})

      _ ->
        Req.Test.json(conn, %{
          "error" => 6,
          "message" => "The artist you supplied could not be found"
        })
    end
  end
end
