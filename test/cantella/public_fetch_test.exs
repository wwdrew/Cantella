defmodule Cantella.PublicFetchTest do
  use ExUnit.Case, async: true

  alias Cantella.PublicFetch

  defp get(url, max \\ 100) do
    PublicFetch.request(
      [url: url, decode_body: false, retry: false, plug: {Req.Test, __MODULE__}],
      max
    )
  end

  test "only public addresses count" do
    for host <- ~w(127.0.0.1 10.1.2.3 172.16.0.1 172.31.255.255 192.168.1.1 169.254.169.254
                   100.64.0.1 0.0.0.0 224.0.0.1 ::1 fe80::1 fd00::1 ::ffff:192.168.0.1) do
      refute PublicFetch.public?(host), host
    end

    for host <- ~w(8.8.8.8 172.32.0.1 93.184.216.34 2606:4700::1111 ::ffff:8.8.8.8) do
      assert PublicFetch.public?(host), host
    end

    refute PublicFetch.public?(nil)
  end

  test "an image from a public host is fetched whole" do
    Req.Test.stub(__MODULE__, &Plug.Conn.send_resp(&1, 200, "bytes"))
    assert {:ok, %{status: 200, body: "bytes"}} = get("https://93.184.216.34/a.jpg")
  end

  test "the home network is never asked, directly or by redirect" do
    Req.Test.stub(__MODULE__, fn
      %{host: "93.184.216.34"} = conn ->
        conn
        |> Plug.Conn.put_resp_header("location", "http://192.168.1.1/admin")
        |> Plug.Conn.send_resp(302, "")

      _ ->
        raise "asked a private host"
    end)

    assert get("http://192.168.1.1/admin") == {:error, :refused}
    assert get("file:///etc/passwd") == {:error, :refused}
    assert get("https://93.184.216.34/a.jpg") == {:error, :refused}
  end

  test "an answer over the limit is dropped" do
    Req.Test.stub(__MODULE__, &Plug.Conn.send_resp(&1, 200, String.duplicate("x", 101)))
    assert get("https://93.184.216.34/a.jpg") == {:error, :too_big}
  end
end
