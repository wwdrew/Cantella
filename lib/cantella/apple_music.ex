defmodule Cantella.AppleMusic do
  @moduledoc """
  Apple Music (#162): similar artists for Discover → Related, from an
  artist's "similar artists" view. Switched on by `APPLE_MUSIC_TEAM_ID`,
  `APPLE_MUSIC_KEY_ID` and `APPLE_MUSIC_PRIVATE_KEY` (a MusicKit key's
  .p8 contents, from an Apple Developer Program membership). The artist
  is found through MusicBrainz's link to Apple Music, or else searched for
  by name, taking only an exact match, in the catalogue country set on
  the Integrations page.
  """

  alias Cantella.{Authorization, Discogs, SourceStatus}
  alias Cantella.AppleMusic.Client
  alias Cantella.Discover.Similar

  @topic "apple_music"
  @status "apple_music_status"

  def subscribe, do: Phoenix.PubSub.subscribe(Cantella.PubSub, @topic)

  @doc false
  def broadcast,
    do: Phoenix.PubSub.broadcast(Cantella.PubSub, @topic, {:apple_music, :changed})

  @doc "`{team_id, key_id, private_key}`, or nil when Apple Music isn't switched on."
  def credentials do
    values =
      for key <- [:apple_music_team_id, :apple_music_key_id, :apple_music_private_key],
          do: Application.get_env(:cantella, key)

    if Enum.all?(values, &(is_binary(&1) and &1 != "")), do: List.to_tuple(values)
  end

  def configured?, do: credentials() != nil

  @doc "At startup: forgets a refusal, as the key may have changed."
  def connect do
    if configured?(), do: SourceStatus.forget_refusal(@status, &broadcast/0)
    :ok
  end

  @doc "The connection as last seen: `%{configured, refused, last_ok_at, failing_since}`."
  def status, do: Map.put(SourceStatus.get(@status), :configured, configured?())

  @doc "What needs attention: (for Admins) a refused key."
  def attention(scope) do
    status = status()

    %{
      refused:
        Authorization.can?(scope, :manage_settings) and status.configured and status.refused
    }
  end

  # How many of an artist's similar artists are kept, most similar first.
  @keep 25

  @doc """
  The artists most similar to one, given as `%{name, id}` (its Apple
  Music ID, or nil to search by name): `{:ok, [%{name, mbid}]}`, or why
  not. Not asked while the key is refused, until Cantella restarts.
  """
  def similar(%{name: name} = artist) do
    if status().refused do
      {:error, :refused}
    else
      storefront = String.downcase(Similar.country())

      result =
        with {:ok, id} <- find(artist[:id], name, storefront),
             {:ok, body} <-
               Client.get(credentials(), "/catalog/#{storefront}/artists/#{id}",
                 views: "similar-artists"
               ) do
          {:ok, names(body)}
        else
          {:error, :not_found} -> {:ok, []}
          error -> error
        end

      SourceStatus.record(@status, result, &broadcast/0)
      result
    end
  end

  defp names(body) do
    for %{"views" => %{"similar-artists" => %{"data" => found}}} <- body["data"] || [],
        %{"attributes" => %{"name" => name}} <- Enum.take(found, @keep),
        do: %{name: name, mbid: nil}
  end

  defp find(id, _name, _storefront) when is_binary(id), do: {:ok, id}

  defp find(nil, name, storefront) do
    with {:ok, body} <-
           Client.get(credentials(), "/catalog/#{storefront}/search",
             types: "artists",
             term: name,
             limit: 10
           ) do
      key = Discogs.name_key(name)

      (get_in(body, ["results", "artists", "data"]) || [])
      |> Enum.find(&(Discogs.name_key(get_in(&1, ["attributes", "name"])) == key))
      |> case do
        nil -> {:error, :not_found}
        artist -> {:ok, artist["id"]}
      end
    end
  end
end
