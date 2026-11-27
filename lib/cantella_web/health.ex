defmodule CantellaWeb.Health do
  @moduledoc """
  `GET /health` for Docker and reverse proxies: 200 when the app is up and
  can reach its database, 503 when it can't. Answers before anything else,
  so it needs no session, login or https.
  """
  @behaviour Plug
  import Plug.Conn

  @impl true
  def init(opts), do: opts

  @impl true
  def call(%Plug.Conn{request_path: "/health", method: method} = conn, _opts)
      when method in ["GET", "HEAD"] do
    {status, body} = if database_up?(), do: {200, "ok"}, else: {503, "database unreachable"}

    conn
    |> put_resp_content_type("text/plain")
    |> send_resp(status, body)
    |> halt()
  end

  def call(conn, _opts), do: conn

  defp database_up? do
    match?({:ok, _}, Ecto.Adapters.SQL.query(Cantella.Repo, "SELECT 1", []))
  rescue
    _ -> false
  catch
    :exit, _ -> false
  end
end
