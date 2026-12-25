defmodule Cantella.Acquisition.Result do
  @moduledoc """
  One search result from an indexer (#119). Not stored: a grabbed one
  becomes a Download.
  """

  @type t :: %__MODULE__{}

  defstruct [
    :guid,
    :title,
    :protocol,
    :indexer,
    :indexer_id,
    :indexer_priority,
    :size,
    :seeders,
    :leechers,
    :grabs,
    :published_at,
    :download_url,
    :magnet_url,
    :info_hash,
    :info_url,
    categories: [],
    quality: nil,
    # A Soulseek result (#131) is one user's folder: its username, the
    # folder, its files (`%{filename, size, bit_depth, sample_rate,
    # bit_rate, length}`, audio first) and the peer's free slot, queue
    # length and upload speed.
    soulseek: nil
  ]

  @doc "How many days old it is at `now`, or nil."
  @spec age_days(t(), DateTime.t()) :: non_neg_integer() | nil
  def age_days(%__MODULE__{published_at: nil}, _now), do: nil
  def age_days(%__MODULE__{published_at: at}, now), do: div(DateTime.diff(now, at), 86_400)
end
