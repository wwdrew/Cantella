defmodule CantellaWeb.ClientAddressTest do
  use ExUnit.Case, async: true

  alias CantellaWeb.ClientAddress

  defp conn(remote, forwarded \\ nil) do
    conn = %{Plug.Test.conn(:get, "/") | remote_ip: remote}
    if forwarded, do: Plug.Conn.put_req_header(conn, "x-forwarded-for", forwarded), else: conn
  end

  test "with no proxy header, the address it came from" do
    assert ClientAddress.of(conn({203, 0, 113, 9})) == {203, 0, 113, 9}
    assert ClientAddress.of(conn({192, 168, 1, 20})) == {192, 168, 1, 20}
  end

  test "from a proxy on the local network, the client it names" do
    assert ClientAddress.of(conn({172, 18, 0, 2}, "203.0.113.9")) == {203, 0, 113, 9}
  end

  test "the proxies are on the right: the first public address from the right is the client" do
    assert ClientAddress.of(conn({127, 0, 0, 1}, "198.51.100.1, 203.0.113.9, 10.0.0.5")) ==
             {203, 0, 113, 9}
  end

  test "someone on your own network through the proxy is the leftmost address" do
    assert ClientAddress.of(conn({172, 18, 0, 2}, "192.168.1.20, 172.18.0.1")) ==
             {192, 168, 1, 20}
  end

  test "a request straight from the internet can't choose its address" do
    assert ClientAddress.of(conn({203, 0, 113, 9}, "198.51.100.7")) == {203, 0, 113, 9}
  end

  test "a header that isn't a list of addresses is ignored" do
    assert ClientAddress.of(conn({127, 0, 0, 1}, "203.0.113.9, not-an-address")) == {127, 0, 0, 1}
    assert ClientAddress.of(conn({127, 0, 0, 1}, "")) == {127, 0, 0, 1}
  end

  test "IPv6 local addresses count as private, public ones don't" do
    assert ClientAddress.of(conn({0, 0, 0, 0, 0, 0, 0, 1}, "2001:db8::7")) ==
             {0x2001, 0xDB8, 0, 0, 0, 0, 0, 7}

    assert ClientAddress.private?({0xFD00, 0, 0, 0, 0, 0, 0, 1})
    assert ClientAddress.private?({0xFE80, 0, 0, 0, 0, 0, 0, 1})
    assert ClientAddress.private?({0, 0, 0, 0, 0, 0xFFFF, 0xC0A8, 0x0114})
    refute ClientAddress.private?({0x2001, 0xDB8, 0, 0, 0, 0, 0, 7})
    refute ClientAddress.private?({172, 32, 0, 1})
  end
end
