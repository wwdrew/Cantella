defmodule Cantella.Discogs.Connection do
  @moduledoc false
  # Token, status, and PubSub for the Discogs connection.

  import Ecto.Query

  alias Cantella.{Repo, Settings}
  alias Cantella.Discogs.API

  @topic "discogs"

  @doc "The token, or nil when Discogs isn't set up."
  def token do
    case Application.get_env(:cantella, :discogs_token) do
      token when is_binary(token) and token != "" -> token
      _ -> nil
    end
  end

  def configured?, do: token() != nil

  @doc """
  The connection as last seen: who the token belongs to, the last answer,
  whether it was refused, and since when Discogs hasn't answered.
  """
  def status do
    stored = Settings.get("discogs_status", %{})

    %{
      configured: configured?(),
      username: stored["username"],
      last_ok_at: API.datetime(stored["last_ok_at"]),
      failing_since: API.datetime(stored["failing_since"]),
      refused: stored["refused"] == true
    }
  end

  @doc "Discogs requests waiting to go."
  def queued do
    Repo.aggregate(
      from(j in Oban.Job,
        where:
          j.queue in ^Cantella.RateLimit.Lanes.queue_names(:discogs) and
            j.state in ["available", "scheduled", "retryable"]
      ),
      :count
    )
  end

  @doc "Whether Admins should hear about the connection: refused, or failing for over an hour."
  def failing?(status \\ status()) do
    status.configured and
      (status.refused or
         (status.failing_since != nil and
            DateTime.diff(DateTime.utc_now(), status.failing_since) > 3600))
  end

  @doc false
  def connected, do: if(configured?(), do: :ok, else: {:error, "Discogs isn't connected."})

  def subscribe, do: Cantella.Events.subscribe(@topic)

  @doc false
  def broadcast do
    Cantella.Events.broadcast(@topic, {:discogs, :changed})
    # Links may have changed, so may the edition covers to fetch.
    Cantella.Artwork.queue_sources_due()
    :ok
  end
end
