defmodule Cantella.TidalFixtures do
  @moduledoc "TIDAL switched on for a test, with canned answers."

  import ExUnit.Callbacks, only: [on_exit: 1]

  def connect_tidal do
    Application.put_env(:cantella, :tidal_client_id, "test-id")
    Application.put_env(:cantella, :tidal_client_secret, "test-secret")
    :persistent_term.erase({Cantella.Tidal.Client, :token})

    on_exit(fn ->
      Application.delete_env(:cantella, :tidal_client_id)
      Application.delete_env(:cantella, :tidal_client_secret)
      :persistent_term.erase({Cantella.Tidal.Client, :token})
    end)
  end

  @doc "Answers TIDAL requests with `fun`, or the default answers below."
  def stub_tidal(fun \\ &answer/1), do: Req.Test.stub(Cantella.Tidal.Client, fun)

  def answer(%Plug.Conn{request_path: "/v1/oauth2/token"} = conn) do
    case Plug.Conn.get_req_header(conn, "authorization") do
      ["Basic " <> credentials] when credentials == "dGVzdC1pZDp0ZXN0LXNlY3JldA==" ->
        Req.Test.json(conn, %{"access_token" => "token-1", "expires_in" => 86_400})

      _ ->
        conn |> Plug.Conn.put_status(401) |> Req.Test.json(%{"error" => "invalid_client"})
    end
  end

  def answer(%Plug.Conn{request_path: "/v2/artists/5005/relationships/similarArtists"} = conn) do
    Req.Test.json(conn, %{
      "data" => [%{"id" => "11", "type" => "artists"}, %{"id" => "12", "type" => "artists"}],
      "included" => [
        %{"id" => "12", "type" => "artists", "attributes" => %{"name" => "Motorpsycho"}},
        %{"id" => "11", "type" => "artists", "attributes" => %{"name" => "Jaga Jazzist"}}
      ]
    })
  end

  def answer(conn), do: conn |> Plug.Conn.put_status(404) |> Req.Test.json(%{"errors" => []})
end
