defmodule Cantella.ListenBrainz do
  @moduledoc """
  ListenBrainz (#156): similar artists for Discover → Related, by an
  artist's MusicBrainz ID. Needs no key, so it's on unless an Admin turns
  it off on the Integrations page. Only asks which artists are similar;
  never reads anyone's listens.
  """

  alias Cantella.{Authorization, Settings, SourceStatus}
  alias Cantella.Accounts.Scope
  alias Cantella.ListenBrainz.Client

  @topic "listenbrainz"

  def subscribe, do: Phoenix.PubSub.subscribe(Cantella.PubSub, @topic)

  @doc false
  def broadcast,
    do: Phoenix.PubSub.broadcast(Cantella.PubSub, @topic, {:listenbrainz, :changed})

  @doc "Whether Cantella asks ListenBrainz for similar artists."
  def enabled?, do: Settings.get("listenbrainz_enabled", true)

  @doc "Turns ListenBrainz on or off."
  def set_enabled(%Scope{} = scope, enabled?) when is_boolean(enabled?) do
    with :ok <- Authorization.authorize(scope, :manage_settings) do
      Settings.put("listenbrainz_enabled", enabled?)
      broadcast()
      Cantella.Discover.broadcast()
    end
  end

  @doc "The connection as last seen: `%{enabled, last_ok_at, failing_since}`."
  def status, do: Map.put(SourceStatus.get("listenbrainz_status"), :enabled, enabled?())

  # How many of an artist's similar artists are kept, most similar first.
  @keep 25

  @doc """
  The artists most similar to one, by MusicBrainz ID: `{:ok, [%{name,
  mbid}]}`, or `{:error, :unavailable}`.
  """
  def similar(mbid) do
    result = Client.similar(mbid)
    SourceStatus.record("listenbrainz_status", result, &broadcast/0)

    with {:ok, found} <- result do
      {:ok,
       found
       |> Enum.filter(&(is_binary(&1["name"]) and &1["artist_mbid"] != mbid))
       |> Enum.sort_by(&(-(&1["score"] || 0)))
       |> Enum.take(@keep)
       |> Enum.map(&%{name: &1["name"], mbid: &1["artist_mbid"]})}
    end
  end
end
