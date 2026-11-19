defmodule Cantella.LastFm do
  @moduledoc """
  Last.fm (#156): similar artists for Discover → Related, switched on by
  `LASTFM_KEY`, a free API key from last.fm/api. Asked by MusicBrainz ID
  when the artist has one, else by name. Only asks which artists are
  similar; never reads anyone's scrobbles.
  """

  alias Cantella.{Authorization, Settings}
  alias Cantella.LastFm.Client

  @topic "lastfm"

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
    if configured?(), do: update_status(%{"refused" => false})
    :ok
  end

  @doc "The connection as last seen: `%{configured, refused, last_ok_at, failing_since}`."
  def status do
    stored = Settings.get("lastfm_status", %{})

    %{
      configured: configured?(),
      refused: stored["refused"] == true,
      last_ok_at: datetime(stored["last_ok_at"]),
      failing_since: datetime(stored["failing_since"])
    }
  end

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
      record(result)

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

  defp record(result) do
    now = DateTime.to_iso8601(DateTime.utc_now())
    before = Settings.get("lastfm_status", %{})

    changes =
      case result do
        {:error, :refused} -> %{"refused" => true}
        {:error, :unavailable} -> %{"failing_since" => before["failing_since"] || now}
        _answered -> %{"refused" => false, "failing_since" => nil, "last_ok_at" => now}
      end

    update_status(changes)
  end

  defp update_status(changes) do
    before = Settings.get("lastfm_status", %{})
    after_ = Map.merge(before, changes)
    Settings.put("lastfm_status", after_)

    if Map.take(before, ["refused", "failing_since"]) !=
         Map.take(after_, ["refused", "failing_since"]),
       do: broadcast()

    :ok
  end

  defp datetime(nil), do: nil

  defp datetime(iso) do
    {:ok, dt, _} = DateTime.from_iso8601(iso)
    dt
  end
end
