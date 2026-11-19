defmodule Cantella.LastFm do
  @moduledoc """
  Last.fm (#156): similar artists for Discover → Related, switched on by
  `LASTFM_KEY`, a key from last.fm/api. From 1 December 2026 a key works
  only while its Last.fm account has Pro. Asked by MusicBrainz ID when the
  artist has one, else by name. Only asks which artists are similar;
  never reads anyone's scrobbles.
  """

  alias Cantella.{Authorization, SourceStatus}
  alias Cantella.LastFm.Client

  @topic "lastfm"
  @status "lastfm_status"

  def subscribe, do: Phoenix.PubSub.subscribe(Cantella.PubSub, @topic)

  @doc false
  def broadcast, do: Phoenix.PubSub.broadcast(Cantella.PubSub, @topic, {:lastfm, :changed})

  @doc "The API key, or nil when Last.fm isn't switched on."
  def key do
    case Application.get_env(:cantella, :lastfm_key) do
      key when is_binary(key) and key != "" -> key
      _ -> nil
    end
  end

  def configured?, do: key() != nil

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
  The artists most similar to one, given as `[mbid: ..., name: ...]`:
  `{:ok, [%{name, mbid}]}`, or why not. Not asked while the key is
  refused, until Cantella restarts.
  """
  def similar(artist) do
    if status().refused do
      {:error, :refused}
    else
      result = Client.similar(key(), artist)
      SourceStatus.record(@status, result, &broadcast/0)

      with {:ok, found} <- result do
        {:ok,
         found
         |> Enum.filter(&is_binary(&1["name"]))
         |> Enum.take(@keep)
         |> Enum.map(&%{name: &1["name"], mbid: blank(&1["mbid"])})}
      end
    end
  end

  defp blank(""), do: nil
  defp blank(value), do: value
end
