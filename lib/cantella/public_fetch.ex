defmodule Cantella.PublicFetch do
  @moduledoc """
  Fetching an address some outside service gave us (#193): only over http
  or https, only from a public host, redirects included, and only up to a
  size. So a bad answer can't point Cantella at the home network, or fill
  its memory.

  The host is looked up here and again by the connection, so a name that
  changes its answer in between isn't caught.
  """

  @max_bytes 50 * 1024 * 1024

  @doc """
  `Req.request/1` with those limits. A refused or oversized answer is
  `{:error, :refused}` or `{:error, :too_big}`.
  """
  def request(options, max \\ @max_bytes) do
    options
    |> Req.new()
    |> Req.Request.append_request_steps(public_host: &check/1)
    |> Req.request(into: &collect(&1, &2, max))
    |> case do
      {:ok, %Req.Response{private: %{too_big: true}}} ->
        {:error, :too_big}

      {:ok, %Req.Response{private: %{chunks: chunks}} = response} ->
        {:ok, %{response | body: IO.iodata_to_binary(chunks)}}

      {:error, %RuntimeError{message: "refused address"}} ->
        {:error, :refused}

      other ->
        other
    end
  end

  # Runs again for each redirect.
  defp check(%Req.Request{url: url} = request) do
    if url.scheme in ["http", "https"] and public?(url.host),
      do: request,
      else: {request, RuntimeError.exception("refused address")}
  end

  defp collect({:data, data}, {request, response}, max) do
    size = Map.get(response.private, :size, 0) + byte_size(data)
    chunks = [Map.get(response.private, :chunks, []), data]

    if size > max do
      {:halt, {request, Req.Response.put_private(response, :too_big, true)}}
    else
      response =
        response
        |> Req.Response.put_private(:size, size)
        |> Req.Response.put_private(:chunks, chunks)

      {:cont, {request, response}}
    end
  end

  @doc "Whether every address a host name or IP has is on the public internet."
  def public?(host) when is_binary(host) and host != "" do
    case addresses(String.to_charlist(host)) do
      [] -> false
      addresses -> Enum.all?(addresses, &public_address?/1)
    end
  end

  def public?(_), do: false

  defp addresses(host) do
    case :inet.parse_address(host) do
      {:ok, address} ->
        [address]

      _ ->
        resolve = Application.get_env(:cantella, :resolver, &:inet.getaddrs/2)

        Enum.flat_map([:inet, :inet6], fn family ->
          case resolve.(host, family) do
            {:ok, found} -> found
            _ -> []
          end
        end)
    end
  end

  defp public_address?({a, b, _, _}) do
    not (a in [0, 10, 127] or a >= 224 or
           (a == 100 and b in 64..127) or
           (a == 169 and b == 254) or
           (a == 172 and b in 16..31) or
           (a == 192 and b == 168) or
           (a == 198 and b in 18..19))
  end

  # IPv4 written as IPv6 is judged as IPv4.
  defp public_address?({0, 0, 0, 0, 0, 0xFFFF, high, low}),
    do: public_address?({div(high, 256), rem(high, 256), div(low, 256), rem(low, 256)})

  # Global unicast is 2000::/3; everything local is outside it.
  defp public_address?({first, _, _, _, _, _, _, _}), do: first in 0x2000..0x3FFF
end
