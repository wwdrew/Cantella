defmodule CantellaWeb.NavCounts do
  @moduledoc """
  The counts beside the sidebar's items (#169): how many Artists and
  albums, what's in your Discogs collection, what's Wanted, and how many
  Downloads are under way. Counted once as each page mounts, so moving
  around keeps them current without counting on every redraw. Discover's
  count is its own sticky LiveView, as it's slower to work out.
  """

  import Ecto.Query
  import Phoenix.Component, only: [assign: 3]

  alias Cantella.{Authorization, Repo}
  alias Cantella.Acquisition.{Download, Wanted}
  alias Cantella.Catalogue.Release

  def on_mount(:default, _params, _session, socket) do
    scope = socket.assigns[:current_scope]

    if scope && Authorization.can?(scope, :view_library),
      do: {:cont, assign(socket, :nav, counts(scope))},
      else: {:cont, assign(socket, :nav, %{})}
  end

  @doc "`%{artists, albums, discogs, wanted, downloads}`; a count is nil when there's nothing to show."
  def counts(scope) do
    %{
      artists: Repo.aggregate(Cantella.Catalogue.listed_artists(), :count),
      albums: Repo.aggregate(Release, :count),
      discogs: discogs(scope),
      wanted:
        Repo.aggregate(
          from(w in Wanted, where: is_nil(w.fulfilled_at) and is_nil(w.release_id)),
          :count
        ),
      downloads:
        Repo.aggregate(from(d in Download, where: d.status in ^Download.active()), :count)
    }
  end

  defp discogs(scope) do
    case Cantella.Discogs.Collection.account(scope) do
      %{collection: count} -> count
      nil -> nil
    end
  end
end
