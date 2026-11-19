defmodule Cantella.AppleMusic.Token do
  @moduledoc """
  An Apple Music developer token: a JWT signed with ES256 by a MusicKit
  private key, naming its key ID (`kid`) and the Team ID (`iss`). Made
  here with Erlang's own crypto, and kept until near its expiry.
  """

  @key {__MODULE__, :token}
  # Apple allows up to six months; a day keeps a rotated key's reach short.
  @lifetime 24 * 60 * 60

  @doc "A token for `{team_id, key_id, private_key_pem}`, or `{:error, :refused}` for a key that can't be read."
  def get({team_id, key_id, pem} = credentials) do
    now = System.system_time(:second)

    case :persistent_term.get(@key, nil) do
      {^credentials, token, expires} when expires > now + 60 ->
        {:ok, token}

      _ ->
        with {:ok, key} <- private_key(pem) do
          token =
            sign(
              %{"alg" => "ES256", "kid" => key_id},
              %{"iss" => team_id, "iat" => now, "exp" => now + @lifetime},
              key
            )

          :persistent_term.put(@key, {credentials, token, now + @lifetime})
          {:ok, token}
        end
    end
  end

  @doc "Forgets the kept token, as when Apple turns it down."
  def forget, do: :persistent_term.erase(@key)

  # A .p8 file's contents; pasted into an environment variable, its line
  # breaks may arrive as "\\n".
  defp private_key(pem) do
    pem = String.replace(pem, "\\n", "\n")

    case :public_key.pem_decode(pem) do
      [entry | _] -> {:ok, :public_key.pem_entry_decode(entry)}
      [] -> {:error, :refused}
    end
  rescue
    _ -> {:error, :refused}
  end

  defp sign(header, claims, key) do
    input = encode(header) <> "." <> encode(claims)
    der = :public_key.sign(input, :sha256, key)
    {:"ECDSA-Sig-Value", r, s} = :public_key.der_decode(:"ECDSA-Sig-Value", der)

    input <>
      "." <> Base.url_encode64(<<r::unsigned-size(256), s::unsigned-size(256)>>, padding: false)
  end

  defp encode(map), do: map |> Jason.encode!() |> Base.url_encode64(padding: false)
end
