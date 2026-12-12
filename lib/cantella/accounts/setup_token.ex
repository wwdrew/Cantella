defmodule Cantella.Accounts.SetupToken do
  @moduledoc """
  What first-run setup asks for, so that only someone who can read the
  server's log, or set `SETUP_TOKEN`, can make the first Admin (#188).
  """
  require Logger

  @key {__MODULE__, :token}

  @doc "The token set, else one made when first asked for and kept until the app stops."
  def get, do: configured() || generated()

  # Compose passes an empty SETUP_TOKEN when none is set.
  defp configured do
    case Application.get_env(:cantella, :setup_token) do
      "" -> nil
      token -> token
    end
  end

  def valid?(given) when is_binary(given),
    do: Plug.Crypto.secure_compare(String.trim(given), get())

  def valid?(_), do: false

  @doc "Writes it to the log, where the person setting up reads it."
  def announce do
    unless configured() do
      Logger.warning("Cantella is waiting to be set up. Setup code: #{get()}")
    end
  end

  defp generated do
    with nil <- :persistent_term.get(@key, nil) do
      :persistent_term.put(@key, 12 |> :crypto.strong_rand_bytes() |> Base.url_encode64())
      :persistent_term.get(@key)
    end
  end
end
