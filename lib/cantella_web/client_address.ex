defmodule CantellaWeb.ClientAddress do
  @moduledoc """
  The address a request really came from (#265).

  Behind a reverse proxy every request arrives from the proxy, so
  `conn.remote_ip` is the same for everyone. The proxy says who it's passing
  on in `X-Forwarded-For`. That header is believed only when the request
  came from a private or local address, where a proxy would be: a request
  straight from the internet can't pick its own address by sending one.

  Reading the list from the right, the first address that isn't private is
  the client; the proxies are on the right. When every address is private
  (someone on your own network, through the proxy), the leftmost one is.
  """

  import Bitwise

  @spec of(Plug.Conn.t()) :: :inet.ip_address()
  def of(%Plug.Conn{remote_ip: remote} = conn) do
    with true <- private?(remote),
         [_ | _] = forwarded <- forwarded(conn) do
      forwarded |> Enum.reverse() |> Enum.find(&(not private?(&1))) || hd(forwarded)
    else
      _ -> remote
    end
  end

  # Every address in every X-Forwarded-For header, in order; [] if any isn't one.
  defp forwarded(conn) do
    parsed =
      conn
      |> Plug.Conn.get_req_header("x-forwarded-for")
      |> Enum.flat_map(&String.split(&1, ","))
      |> Enum.map(&(&1 |> String.trim() |> String.to_charlist() |> :inet.parse_strict_address()))

    if Enum.all?(parsed, &match?({:ok, _}, &1)), do: Enum.map(parsed, &elem(&1, 1)), else: []
  end

  @doc "Loopback, private, link-local or unique-local: an address on your own network."
  @spec private?(:inet.ip_address()) :: boolean()
  def private?({127, _, _, _}), do: true
  def private?({10, _, _, _}), do: true
  def private?({172, b, _, _}) when b in 16..31, do: true
  def private?({192, 168, _, _}), do: true
  def private?({169, 254, _, _}), do: true
  def private?({100, b, _, _}) when b in 64..127, do: true
  def private?({0, 0, 0, 0, 0, 0, 0, 1}), do: true

  def private?({0, 0, 0, 0, 0, 0xFFFF, a, b}),
    do: private?({a >>> 8, a &&& 0xFF, b >>> 8, b &&& 0xFF})

  def private?({a, _, _, _, _, _, _, _}) when (a &&& 0xFE00) == 0xFC00, do: true
  def private?({a, _, _, _, _, _, _, _}) when (a &&& 0xFFC0) == 0xFE80, do: true
  def private?(_), do: false
end
