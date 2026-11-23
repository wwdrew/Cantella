defmodule CantellaWeb.NavCounts do
  @moduledoc """
  The counts beside the sidebar's items (#169): what's in your Discogs
  collection, what's Wanted, and how many Downloads are under way.
  Counted once as each page mounts. Artists, Albums and Discover each
  have their own sticky LiveView, so they climb live as the library grows.
  """

  import Phoenix.Component, only: [assign: 3]

  alias Cantella.{Acquisition, Authorization}

  def on_mount(:default, _params, _session, socket) do
    scope = socket.assigns[:current_scope]

    if scope && Authorization.can?(scope, :view_library),
      do: {:cont, assign(socket, :nav, counts(scope))},
      else: {:cont, assign(socket, :nav, %{})}
  end

  @doc "`%{discogs, wanted, downloads}`; a count is nil when there's nothing to show."
  def counts(scope) do
    %{
      discogs: discogs(scope),
      wanted: Acquisition.wanted_count(),
      downloads: Acquisition.active_download_count()
    }
  end

  defp discogs(scope) do
    case Cantella.Discogs.Collection.account(scope) do
      %{collection: count} -> count
      nil -> nil
    end
  end
end
