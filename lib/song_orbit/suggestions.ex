defmodule SongOrbit.Suggestions do
  @moduledoc """
  Suggested values: what a linked source holds for a Release's Edition
  details and IDs that the Release leaves empty (a gap) or holds
  differently (a difference). Discogs is the first source; each source
  adds its own (ADR-0011).

  Nothing is written until an Editor accepts, through the usual preview,
  and the file's value always stands until then. "Keep mine" stops a
  difference being suggested again while both values stay as they were.
  An ID is only ever suggested where the files carry none.

  Suggestions are worked out from the source's last answer each time, so
  they never go stale: one the files now agree with simply disappears.
  """

  import Ecto.Query

  alias SongOrbit.{Authorization, Discogs, ExternalLink, Repo}
  alias SongOrbit.Accounts.Scope
  alias SongOrbit.Catalogue.{Release, ReleaseGroupChoice}
  alias SongOrbit.Discogs.Editions
  alias SongOrbit.Suggestions.KeptValue

  @fields [
    :label,
    :catalog_number,
    :barcode,
    :media,
    :country,
    :discogs_release_id,
    :discogs_master_id
  ]
  @ids [:discogs_release_id, :discogs_master_id]

  @doc "The fields a source can suggest, in the order they're shown."
  def fields, do: @fields

  ## Reading

  @doc """
  A Release's Suggested values: `%{field, ours, theirs, kind, source}`,
  `kind` being `:gap` or `:differs`.
  """
  def for_release(%Release{} = release) do
    links = discogs_links([release.id])
    kept = kept([release.id])
    suggest(release, links[release.id], kept)
  end

  @doc """
  Every Release with Suggested values waiting, by title: `%{release,
  suggestions}`. Editors only.
  """
  def waiting(%Scope{} = scope) do
    with :ok <- Authorization.authorize(scope, :edit_library) do
      links = discogs_links(:all)
      kept = kept(Map.keys(links))

      {:ok,
       Repo.all(
         from r in Release,
           where: r.id in ^Map.keys(links),
           order_by: r.title,
           preload: :artist
       )
       |> Enum.map(&%{release: &1, suggestions: suggest(&1, links[&1.id], kept)})
       |> Enum.reject(&(&1.suggestions == []))}
    end
  end

  # Release id => its linked Discogs link holding what Discogs says.
  defp discogs_links(ids) do
    query =
      from l in ExternalLink,
        where: l.subject_type == "release" and l.source == "discogs" and l.status == :linked,
        where: fragment("? \\? 'facts'", l.details)

    query = if ids == :all, do: query, else: where(query, [l], l.subject_id in ^ids)
    query |> Repo.all() |> Map.new(&{&1.subject_id, &1})
  end

  defp kept(release_ids) do
    Repo.all(from k in KeptValue, where: k.release_id in ^release_ids)
    |> Map.new(&{{&1.release_id, &1.source, &1.field}, &1})
  end

  defp suggest(_release, nil, _kept), do: []

  defp suggest(release, link, kept) do
    theirs = theirs(link)

    Enum.flat_map(@fields, fn field ->
      ours = Map.get(release, field)
      their_value = theirs[field]

      with false <- is_nil(their_value),
           %{} = suggestion <- compare(field, ours, their_value),
           false <- kept?(kept[{release.id, "discogs", to_string(field)}], ours, their_value) do
        [
          Map.merge(suggestion, %{
            field: field,
            ours: ours,
            theirs: their_value,
            source: "discogs"
          })
        ]
      else
        _ -> []
      end
    end)
  end

  defp theirs(link) do
    facts = link.details["facts"] || %{}

    %{
      label: facts["label"],
      catalog_number: facts["catalog_number"],
      barcode: facts["barcode"],
      media: facts["media"],
      country: facts["country"],
      discogs_release_id: link.external_id,
      discogs_master_id: facts["master_id"]
    }
  end

  defp compare(_field, nil, _theirs), do: %{kind: :gap}
  defp compare(field, _ours, _theirs) when field in @ids, do: nil

  defp compare(field, ours, theirs),
    do: if(Editions.same?(field, ours, theirs), do: nil, else: %{kind: :differs})

  defp kept?(nil, _ours, _theirs), do: false
  defp kept?(kept, ours, theirs), do: kept.ours == ours and kept.theirs == theirs

  @doc """
  Releases linked under one Discogs Master but in different Release
  Groups, with no Editor's choice between them: `%{releases: {a, b},
  master}`. Accepting groups them; declining keeps them apart.
  """
  def grouping do
    linked =
      Repo.all(
        from l in ExternalLink,
          join: r in Release,
          on: r.id == l.subject_id,
          where: l.subject_type == "release" and l.source == "discogs" and l.status == :linked,
          where: fragment("?->>'master_id' IS NOT NULL", l.details),
          select: {fragment("?->>'master_id'", l.details), r}
      )

    chosen =
      Repo.all(from c in ReleaseGroupChoice, select: {c.release_id, c.other_release_id})
      |> MapSet.new()

    for {master, members} <- Enum.group_by(linked, &elem(&1, 0), &elem(&1, 1)),
        {a, i} <- Enum.with_index(members),
        b <- Enum.drop(members, i + 1),
        a.release_group_id != b.release_group_id,
        {a, b} = if(a.id < b.id, do: {a, b}, else: {b, a}),
        not MapSet.member?(chosen, {a.id, b.id}),
        do: %{releases: {a, b}, master: master}
  end

  @doc "How many Releases and pairs wait, for Needs attention."
  def attention(%Scope{} = scope) do
    if Authorization.can?(scope, :edit_library) do
      {:ok, waiting} = waiting(scope)
      %{values: waiting, grouping: grouping()}
    else
      %{values: [], grouping: []}
    end
  end

  ## Accepting and keeping

  @doc """
  The edits accepting `fields` would make: `%{field => their value}`, for
  those still suggested. For the Release editor's preview.
  """
  def edits(%Release{} = release, fields) do
    for %{field: field, theirs: theirs} <- for_release(release),
        field in fields,
        into: %{},
        do: {field, theirs}
  end

  @doc "Keep mine: the Release's value stays, and isn't flagged again while both stay."
  def keep(%Scope{} = scope, release_id, field) when field in @fields do
    with :ok <- Authorization.authorize(scope, :edit_library),
         %Release{} = release <- Repo.get(Release, release_id),
         %{} = suggestion <- Enum.find(for_release(release), &(&1.field == field)) do
      Repo.insert!(
        %KeptValue{
          release_id: release.id,
          source: suggestion.source,
          field: to_string(field),
          ours: suggestion.ours,
          theirs: suggestion.theirs,
          user_id: scope.user.id
        },
        on_conflict: {:replace, [:ours, :theirs, :user_id, :updated_at]},
        conflict_target: [:release_id, :source, :field]
      )

      Discogs.broadcast()
    else
      nil -> {:error, :not_found}
      error -> error
    end
  end

  @doc "Accepts or declines a grouping suggestion."
  def group(%Scope{} = scope, release_id, other_id, same?) do
    SongOrbit.Catalogue.Grouping.settle(
      scope,
      release_id,
      other_id,
      if(same?, do: :same, else: :apart)
    )
  end
end
