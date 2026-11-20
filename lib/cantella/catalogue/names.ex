defmodule Cantella.Catalogue.Names do
  @moduledoc false
  # Shared name comparison for cataloguing and callers.

  @doc "How names are compared: Unicode-normalised, lower case, single spaces."
  def key(nil), do: ""

  def key(text) do
    text
    |> String.normalize(:nfc)
    |> String.downcase()
    |> String.split()
    |> Enum.join(" ")
  end
end
