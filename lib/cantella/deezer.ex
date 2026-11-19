defmodule Cantella.Deezer do
  @moduledoc """
  Deezer (#162): similar artists for Discover → Related, from Deezer's
  related artists. No key is needed, so it's on unless an Admin turns it
  off on the Integrations page. The artist is found through MusicBrainz's
  link to Deezer, or else searched for by name, taking only an exact match.
  """

  alias Cantella.{Authorization, Discogs, Settings, SourceStatus}
  alias Cantella.Accounts.Scope
  alias Cantella.Deezer.Client

  @topic "deezer"
  @status "deezer_status"

  def subscribe, do: Phoenix.PubSub.subscribe(Cantella.PubSub, @topic)

  @doc false
  def broadcast, do: Phoenix.PubSub.broadcast(Cantella.PubSub, @topic, {:deezer, :changed})

  @doc "Whether Cantella asks Deezer for similar artists."
  def enabled?, do: Settings.get("deezer_enabled", true)

  @doc "Turns Deezer on or off."
  def set_enabled(%Scope{} = scope, enabled?) when is_boolean(enabled?) do
    with :ok <- Authorization.authorize(scope, :manage_settings) do
      Settings.put("deezer_enabled", enabled?)
      broadcast()
      Cantella.Discover.broadcast()
    end
  end

  @doc "The connection as last seen: `%{enabled, last_ok_at, failing_since}`."
  def status, do: Map.put(SourceStatus.get(@status), :enabled, enabled?())

  # How many of an artist's similar artists are kept, most similar first.
  @keep 25

  @doc """
  The artists most similar to one, given as `%{name, id}` (its Deezer ID,
  or nil to search by name): `{:ok, [%{name, mbid}]}`, or
  `{:error, :unavailable}`.
  """
  def similar(%{name: name} = artist) do
    result =
      with {:ok, id} <- find(artist[:id], name),
           {:ok, %{"data" => found}} <- Client.get("/artist/#{id}/related", limit: @keep) do
        {:ok, for(%{"name" => name} <- Enum.take(found, @keep), do: %{name: name, mbid: nil})}
      else
        {:error, :not_found} -> {:ok, []}
        {:ok, _other} -> {:ok, []}
        error -> error
      end

    SourceStatus.record(@status, result, &broadcast/0)
    result
  end

  defp find(id, _name) when is_binary(id), do: {:ok, id}

  defp find(nil, name) do
    with {:ok, %{"data" => found}} <- Client.get("/search/artist", q: name) do
      key = Discogs.name_key(name)

      found
      |> Enum.filter(&(Discogs.name_key(&1["name"]) == key))
      |> Enum.max_by(&(&1["nb_fan"] || 0), fn -> nil end)
      |> case do
        nil -> {:error, :not_found}
        artist -> {:ok, "#{artist["id"]}"}
      end
    end
  end
end
