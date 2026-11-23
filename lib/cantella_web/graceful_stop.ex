defmodule CantellaWeb.GracefulStop do
  @moduledoc """
  Under test only (`config :cantella, :graceful_live_stop, true`): a
  connected LiveView traps exits, so when its test ends and the test's
  supervisor stops it, it first finishes the message it's handling. A
  LiveView killed mid-query had its connection disconnected and the query
  cancelled just as the connection went to the next test, failing that
  test at random ("tcp send: closed", "query_canceled").

  Exits from anything else linked to it are dropped, as they'd have been
  without trapping.
  """

  import Phoenix.LiveView

  def on_mount(:default, _params, _session, socket) do
    if connected?(socket) do
      Process.flag(:trap_exit, true)
      {:cont, attach_hook(socket, :graceful_stop, :handle_info, &drop_exit/2)}
    else
      {:cont, socket}
    end
  end

  defp drop_exit({:EXIT, _pid, _reason}, socket), do: {:halt, socket}
  defp drop_exit(_message, socket), do: {:cont, socket}
end
