defmodule CantellaWeb.ExportController do
  use CantellaWeb, :controller

  def show(conn, _params) do
    case Cantella.Export.build(conn.assigns.current_scope) do
      {:ok, path} ->
        name = "cantella-export-#{Date.to_iso8601(Date.utc_today())}.zip"

        conn
        |> put_resp_content_type("application/zip")
        |> put_resp_header("content-disposition", ~s(attachment; filename="#{name}"))
        |> send_file(200, path)
        |> tap(fn _ -> File.rm(path) end)

      {:error, :unauthorized} ->
        conn |> put_status(:forbidden) |> text("Only an Admin can export.")
    end
  end
end
