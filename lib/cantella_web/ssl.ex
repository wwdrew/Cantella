defmodule CantellaWeb.SSL do
  @moduledoc """
  Whether to redirect plain http to https. On by default; a homelab behind
  a reverse proxy that doesn't do TLS turns it off with `FORCE_SSL=false`.
  Read per request because `force_ssl` itself is fixed when the app is built.
  """

  @doc false
  def plain_http?(_conn), do: Application.get_env(:cantella, :force_ssl, true) == false
end
