defmodule Cantella.Secrets do
  @moduledoc """
  Passwords and API keys for other services are encrypted in the database
  (#191), so a dump or a backup doesn't hand them over.

  The key comes from `CANTELLA_ENCRYPTION_KEY`, else from
  `SECRET_KEY_BASE`. Change it and the stored secrets can't be read, and
  have to be entered again.
  """
  require Logger

  @prefix "enc1:"
  @aad "cantella"

  def encrypt(nil), do: nil

  def encrypt(plain) when is_binary(plain) do
    iv = :crypto.strong_rand_bytes(12)

    {sealed, tag} =
      :crypto.crypto_one_time_aead(:aes_256_gcm, key(), iv, plain, @aad, true)

    @prefix <> Base.encode64(iv <> tag <> sealed)
  end

  @doc """
  The secret, or nil when it can't be read with this key. A value stored
  before encryption is returned as it is.
  """
  def decrypt(nil), do: nil

  def decrypt(@prefix <> encoded) do
    with {:ok, <<iv::binary-12, tag::binary-16, sealed::binary>>} <- Base.decode64(encoded),
         plain when is_binary(plain) <-
           :crypto.crypto_one_time_aead(:aes_256_gcm, key(), iv, sealed, @aad, tag, false) do
      plain
    else
      _ ->
        Logger.error("A stored password or API key can't be read with this key: enter it again.")
        nil
    end
  end

  def decrypt(plain) when is_binary(plain), do: plain

  def encrypted?(value), do: match?(@prefix <> _, value)

  defp key do
    base =
      Application.get_env(:cantella, :encryption_key) ||
        Application.fetch_env!(:cantella, CantellaWeb.Endpoint)[:secret_key_base]

    :crypto.mac(:hmac, :sha256, base, "cantella stored secrets")
  end
end
