defmodule Cantella.Suggestions.MainSource do
  @moduledoc """
  The Main source (ADR-0015): the outside source whose values win, set
  once for the whole library. MusicBrainz unless an Admin picks Discogs.

  Sources rank: the Main source's edition, then its album (a MusicBrainz
  release group or Discogs Master, which only stands in while no edition
  is linked), then the other source's edition, then its album. For each
  field the first that holds a value decides it; the rest fill the fields
  it leaves empty. So when the Main source isn't linked at all, the other
  source stands in for that Release.
  """

  alias Cantella.{Authorization, Settings}
  alias Cantella.Accounts.Scope

  @setting "main_source"
  @choices ["musicbrainz", "discogs"]

  @doc "The Main source: \"musicbrainz\" (the default) or \"discogs\"."
  def get do
    case Settings.get(@setting) do
      choice when choice in @choices -> choice
      _ -> "musicbrainz"
    end
  end

  @doc "Sets the Main source. Admins only."
  def set(%Scope{} = scope, choice) when choice in @choices do
    with :ok <- Authorization.authorize(scope, :manage_settings) do
      Settings.put(@setting, if(choice == "musicbrainz", do: nil, else: choice))
    end
  end

  @doc "Which outside source a link's source belongs to."
  def family("musicbrainz"), do: "musicbrainz"
  def family("musicbrainz_album"), do: "musicbrainz"
  def family("discogs"), do: "discogs"
  def family("discogs_master"), do: "discogs"
  def family(other), do: other

  @doc "Where a link's source ranks, first deciding: 0 to 3."
  def rank(source, main \\ get()) do
    album = if source in ["musicbrainz_album", "discogs_master"], do: 1, else: 0
    if(family(source) == main, do: 0, else: 2) + album
  end
end
