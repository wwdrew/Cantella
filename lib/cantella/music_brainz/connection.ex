defmodule Cantella.MusicBrainz.Connection do
  @moduledoc false
  # Contact, status, and PubSub for the MusicBrainz connection.

  import Ecto.Query

  alias Cantella.{Repo, Settings}

  @topic "musicbrainz"

  @doc "The contact MusicBrainz is told, or nil when MusicBrainz isn't switched on."
  def contact do
    case Application.get_env(:cantella, :musicbrainz_contact) do
      contact when is_binary(contact) and contact != "" -> contact
      _ -> nil
    end
  end

  def configured?, do: contact() != nil

  @doc "The connection as last seen: the last answer, and since when MusicBrainz hasn't answered."
  def status do
    stored = Settings.get("musicbrainz_status", %{})

    %{
      configured: configured?(),
      contact: contact(),
      last_ok_at: datetime(stored["last_ok_at"]),
      failing_since: datetime(stored["failing_since"])
    }
  end

  @doc "MusicBrainz requests waiting to go."
  def queued do
    Repo.aggregate(
      from(j in Oban.Job,
        where:
          j.queue in ^Cantella.RateLimit.Lanes.queue_names(:musicbrainz) and
            j.state in ["available", "scheduled", "retryable"]
      ),
      :count
    )
  end

  @doc "Whether Admins should hear about the connection: failing for over an hour."
  def failing?(status \\ status()) do
    status.configured and status.failing_since != nil and
      DateTime.diff(DateTime.utc_now(), status.failing_since) > 3600
  end

  @doc false
  def connected,
    do: if(configured?(), do: :ok, else: {:error, "MusicBrainz isn't switched on."})

  def subscribe, do: Cantella.Events.subscribe(@topic)

  @doc false
  def broadcast do
    Cantella.Events.broadcast(@topic, {:musicbrainz, :changed})
    # Links may have changed, so may the edition covers to fetch.
    Cantella.Artwork.queue_sources_due()
    :ok
  end

  @doc false
  def datetime(nil), do: nil

  def datetime(iso) do
    {:ok, dt, _} = DateTime.from_iso8601(iso)
    dt
  end
end
