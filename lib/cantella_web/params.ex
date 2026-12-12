defmodule CantellaWeb.Params do
  @moduledoc """
  Values sent by the browser, which may be stale or made up. Read them with
  these rather than `String.to_integer/1`, which crashes the page.
  """

  @doc "The whole number a parameter holds, or nil."
  def int(value) when is_integer(value), do: value

  def int(value) when is_binary(value) do
    case Integer.parse(value) do
      {n, ""} -> n
      _ -> nil
    end
  end

  def int(_), do: nil
end
