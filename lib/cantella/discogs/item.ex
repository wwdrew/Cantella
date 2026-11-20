defmodule Cantella.Discogs.Item do
  @moduledoc """
  One Discogs Discography entry in memory: a Master (an album, EP or single
  across its editions) or a release without one. Built during refresh;
  the catalogue holds listed Release Groups, not these rows.
  `kind` and `official` come from its formats, a Master's from its main
  release; both are nil until learned.
  """

  @kinds [:album, :ep, :single, :live, :compilation, :other]
  def kinds, do: @kinds

  @type t :: %__MODULE__{
          item_type: String.t() | nil,
          discogs_id: String.t() | nil,
          title: String.t() | nil,
          year: integer() | nil,
          thumb: String.t() | nil,
          main_release_id: String.t() | nil,
          kind: atom() | nil,
          official: boolean() | nil,
          classified_at: DateTime.t() | nil,
          inserted_at: DateTime.t() | nil
        }

  defstruct [
    :item_type,
    :discogs_id,
    :title,
    :year,
    :thumb,
    :main_release_id,
    :kind,
    :official,
    :classified_at,
    :inserted_at
  ]
end
