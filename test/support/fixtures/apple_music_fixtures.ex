defmodule Cantella.AppleMusicFixtures do
  @moduledoc """
  Apple Music switched on for a test with a freshly made MusicKit key,
  and canned answers that check each developer token's ES256 signature.
  """

  import ExUnit.Callbacks, only: [on_exit: 1]

  @doc "Switches Apple Music on; returns the private key, to check tokens with."
  def connect_apple_music(opts \\ []) do
    key = :public_key.generate_key({:namedCurve, :secp256r1})
    pem = :public_key.pem_encode([:public_key.pem_entry_encode(:ECPrivateKey, key)])
    # As pasted into an environment variable on one line.
    pem = if opts[:escaped], do: String.replace(pem, "\n", "\\n"), else: pem

    Application.put_env(:cantella, :apple_music_team_id, "TEAM123456")
    Application.put_env(:cantella, :apple_music_key_id, "KEY1234567")
    Application.put_env(:cantella, :apple_music_private_key, pem)
    Cantella.AppleMusic.Token.forget()
    :persistent_term.put({__MODULE__, :key}, key)

    on_exit(fn ->
      for k <- [:apple_music_team_id, :apple_music_key_id, :apple_music_private_key],
          do: Application.delete_env(:cantella, k)

      Cantella.AppleMusic.Token.forget()
    end)

    key
  end

  @doc "Answers Apple Music requests with `fun`, or the default answers below."
  def stub_apple_music(fun \\ &answer/1), do: Req.Test.stub(Cantella.AppleMusic.Client, fun)

  def answer(conn) do
    if signed?(conn),
      do: answer_signed(conn),
      else: conn |> Plug.Conn.put_status(401) |> Req.Test.json(%{})
  end

  defp answer_signed(%Plug.Conn{request_path: "/v1/catalog/us/artists/7007"} = conn) do
    Req.Test.json(conn, %{
      "data" => [
        %{
          "id" => "7007",
          "type" => "artists",
          "views" => %{
            "similar-artists" => %{
              "data" => [
                %{"id" => "1", "type" => "artists", "attributes" => %{"name" => "Ihsahn"}},
                %{"id" => "2", "type" => "artists", "attributes" => %{"name" => "Elephant9"}}
              ]
            }
          }
        }
      ]
    })
  end

  defp answer_signed(%Plug.Conn{request_path: "/v1/catalog/us/search"} = conn) do
    conn = Plug.Conn.fetch_query_params(conn)

    found =
      if conn.query_params["term"] == "Shining",
        do: [
          %{"id" => "7008", "attributes" => %{"name" => "Shining (Norway)"}},
          %{"id" => "7007", "attributes" => %{"name" => "Shining"}}
        ],
        else: []

    Req.Test.json(conn, %{"results" => %{"artists" => %{"data" => found}}})
  end

  defp answer_signed(conn), do: conn |> Plug.Conn.put_status(404) |> Req.Test.json(%{})

  # The token is ES256-signed by the test's key, for its Team ID and key ID.
  defp signed?(conn) do
    with ["Bearer " <> token] <- Plug.Conn.get_req_header(conn, "authorization"),
         [header, claims, signature] <- String.split(token, "."),
         {:ok, header_json} <- Base.url_decode64(header, padding: false),
         {:ok, claims_json} <- Base.url_decode64(claims, padding: false),
         {:ok, <<r::unsigned-size(256), s::unsigned-size(256)>>} <-
           Base.url_decode64(signature, padding: false),
         %{"alg" => "ES256", "kid" => "KEY1234567"} <- Jason.decode!(header_json),
         %{"iss" => "TEAM123456", "exp" => _} <- Jason.decode!(claims_json) do
      key = :persistent_term.get({__MODULE__, :key})
      public = {{:ECPoint, elem(key, 4)}, elem(key, 3)}
      der = :public_key.der_encode(:"ECDSA-Sig-Value", {:"ECDSA-Sig-Value", r, s})
      :public_key.verify(header <> "." <> claims, :sha256, der, public)
    else
      _ -> false
    end
  end
end
