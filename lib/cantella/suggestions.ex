defmodule Cantella.Suggestions do
  @moduledoc """
  Suggested values: what linked sources (Discogs, MusicBrainz) hold for a
  Release's Edition details and IDs that the Release leaves empty (a gap)
  or holds differently (a difference). Each source adds its own
  (ADR-0011), and each works without the other.

  A field is one suggestion however many sources hold it (#66, decision
  4): sources that agree are named together. When they disagree, the Main
  source decides and the other fills only what it leaves empty
  (ADR-0015); what the other holds instead is listed by `differences/1`,
  for reading.

  Nothing is written until an Editor accepts, through the usual preview,
  and the file's value always stands until then. "Keep mine" covers the
  field for every source and stops it being suggested again while the
  values stay as they were. An ID is only ever suggested where the files
  carry none.

  Suggestions are worked out from the sources' last answers each time, so
  they never go stale: one the files now agree with simply disappears.
  """

  alias Cantella.Editions
  alias Cantella.Suggestions.{Accept, Bulk, Fill, Reading}

  @fields [
    :album,
    :album_artist,
    :album_artist_sort,
    :date,
    :original_date,
    :genre,
    :compilation,
    :release_type,
    :release_status,
    :language,
    :script,
    :label,
    :catalog_number,
    :barcode,
    :media,
    :country,
    :discogs_release_id,
    :discogs_master_id,
    :release_mbid,
    :release_group_mbid,
    :album_artist_mbid
  ]

  @doc "The fields a source can suggest, in the order they're shown."
  def fields, do: @fields

  @doc "Track fields Fill and Accept can take from linked sources."
  def track_fields, do: Reading.track_fields()

  @doc "A source's name, as shown."
  defdelegate source_name(source), to: Editions

  defdelegate for_release(release), to: Reading
  defdelegate waiting(scope), to: Reading
  defdelegate waiting_all(), to: Reading
  defdelegate track_ids(release), to: Reading
  defdelegate tracks_for_release(release), to: Reading
  defdelegate differences(release), to: Reading
  defdelegate grouping(opts \\ []), to: Reading
  defdelegate attention(scope), to: Reading

  defdelegate fillable(scope), to: Fill
  defdelegate gaps(waiting), to: Fill
  defdelegate gaps(waiting, kinds), to: Fill
  defdelegate fill(scope, wanted), to: Fill
  defdelegate start_fill(scope, wanted, kinds), to: Bulk, as: :start
  defdelegate undo_fill(scope, batch), to: Bulk, as: :undo
  defdelegate fill_runs(), to: Bulk, as: :runs

  defdelegate edits(release, wanted), to: Accept
  defdelegate accepted(release, wanted), to: Accept
  defdelegate track_edits(release, wanted), to: Accept
  defdelegate parse_wanted(text), to: Accept
  defdelegate keep(scope, release_id, field), to: Accept
  defdelegate group(scope, release_id, other_id, same?), to: Accept
end
