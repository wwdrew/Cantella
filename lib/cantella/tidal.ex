defmodule Cantella.Tidal do
  @moduledoc """
  TIDAL (#162): similar artists for Discover → Related, switched on by
  `TIDAL_CLIENT_ID` and `TIDAL_CLIENT_SECRET`, an app's credentials from
  developer.tidal.com. No one signs in to TIDAL. Only artists MusicBrainz
  links to TIDAL are asked about, in the catalogue country set on the
  Integrations page.
  """

  alias Cantella.{Authorization, SourceStatus}
  alias Cantella.Discover.Similar
  alias Cantella.Tidal.Client

  @topic "tidal"
  @status "tidal_status"

  def subscribe, do: Phoenix.PubSub.subscribe(Cantella.PubSub, @topic)

  @doc false
  def broadcast, do: Phoenix.PubSub.broadcast(Cantella.PubSub, @topic, {:tidal, :changed})

  @doc "The app's credentials, or nil when TIDAL isn't switched on."
  def credentials do
    case {Application.get_env(:cantella, :tidal_client_id),
          Application.get_env(:cantella, :tidal_client_secret)} do
      {id, secret} when is_binary(id) and id != "" and is_binary(secret) and secret != "" ->
        {id, secret}

      _ ->
        nil
    end
  end

  def configured?, do: credentials() != nil

  @doc "At startup: forgets a refusal, as the credentials may have changed."
  def connect do
    if configured?(), do: SourceStatus.forget_refusal(@status, &broadcast/0)
    :ok
  end

  @doc "The connection as last seen: `%{configured, refused, last_ok_at, failing_since}`."
  def status, do: Map.put(SourceStatus.get(@status), :configured, configured?())

  @doc "What needs attention: (for Admins) refused credentials."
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
  The artists most similar to one, by its TIDAL ID: `{:ok, [%{name,
  mbid}]}`, or why not. Not asked while the credentials are refused,
  until Cantella restarts.
  """
  def similar(id) do
    if status().refused do
      {:error, :refused}
    else
      result =
        case Client.get(credentials(), "/artists/#{id}/relationships/similarArtists",
               countryCode: Similar.country(),
               include: "similarArtists"
             ) do
          {:ok, body} -> {:ok, names(body)}
          {:error, :not_found} -> {:ok, []}
          error -> error
        end

      SourceStatus.record(@status, result, &broadcast/0)
      result
    end
  end

  # JSON:API: `data` holds the similar artists in order, by ID; `included`
  # holds each one's attributes.
  defp names(body) do
    included =
      for %{"type" => "artists", "id" => id, "attributes" => %{"name" => name}} <-
            body["included"] || [],
          into: %{},
          do: {id, name}

    found = for %{"id" => id} <- List.wrap(body["data"]), name = included[id], do: name
    found |> Enum.take(@keep) |> Enum.map(&%{name: &1, mbid: nil})
  end
end
