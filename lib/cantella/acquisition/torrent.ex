defmodule Cantella.Acquisition.Torrent do
  @moduledoc """
  A torrent's info hash, which is how qBittorrent names it: the SHA-1 of
  the bencoded `info` dictionary exactly as it is in the .torrent file,
  or the `btih` a magnet link gives (hex, or the older base32).
  """

  @doc "The info hash of a .torrent file, lower-case hex, or :error."
  def info_hash(bytes) when is_binary(bytes) do
    case bytes do
      <<?d, rest::binary>> -> find_info(rest, bytes)
      _ -> :error
    end
  rescue
    _ -> :error
  end

  # Walks the top-level dictionary's keys until "info", then hashes the
  # bytes its value spans.
  defp find_info(<<?e, _::binary>>, _whole), do: :error

  defp find_info(rest, whole) do
    {key, rest} = string(rest)
    start = byte_size(whole) - byte_size(rest)
    after_value = skip(rest)

    if key == "info" do
      length = byte_size(rest) - byte_size(after_value)
      hash = :crypto.hash(:sha, binary_part(whole, start, length))
      {:ok, Base.encode16(hash, case: :lower)}
    else
      find_info(after_value, whole)
    end
  end

  defp skip(<<?i, rest::binary>>) do
    [_, rest] = :binary.split(rest, "e")
    rest
  end

  defp skip(<<c, rest::binary>>) when c in [?l, ?d], do: skip_items(rest)
  defp skip(rest), do: rest |> string() |> elem(1)

  defp skip_items(<<?e, rest::binary>>), do: rest
  defp skip_items(rest), do: rest |> skip() |> skip_items()

  defp string(bytes) do
    [length, rest] = :binary.split(bytes, ":")
    length = String.to_integer(length)
    <<value::binary-size(length), rest::binary>> = rest
    {value, rest}
  end

  @doc "The info hash a magnet link names, lower-case hex, or :error."
  def magnet_hash("magnet:?" <> query) do
    query
    |> URI.decode_query(%{}, :rfc3986)
    |> Map.get("xt", "")
    |> case do
      "urn:btih:" <> hash when byte_size(hash) == 40 -> {:ok, String.downcase(hash)}
      "urn:btih:" <> hash when byte_size(hash) == 32 -> base32(hash)
      _ -> :error
    end
  end

  def magnet_hash(_), do: :error

  defp base32(hash) do
    case Base.decode32(String.upcase(hash)) do
      {:ok, bytes} -> {:ok, Base.encode16(bytes, case: :lower)}
      :error -> :error
    end
  end
end
