defmodule Cantella.BoxSets.Numbers do
  @moduledoc """
  The catalogue number of each album in a box set. A box has a number of its
  own, named in its folder; each album in it has one of its own, named in
  that album's subfolder and written to its files' tags (the box's number
  never goes into an album's tags).

  What Cantella knows, best first: what an Editor has confirmed (stored; it
  may be "none"), a number already on the album's tags that isn't the box's,
  the number of the album's own MusicBrainz release, then its own Discogs
  release. Everything but a confirmation is only a suggestion, shown to be
  checked, and nothing is written to a file until the Editor approves it.
  """

  import Ecto.Query

  alias Cantella.{Authorization, ExternalLink, Repo}
  alias Cantella.Accounts.Scope
  alias Cantella.BoxSets.{AlbumNumber, BoxSet}
  alias Cantella.Catalogue.Release

  @type album :: %{
          release: struct(),
          number: String.t() | nil,
          source: :confirmed | :tags | :musicbrainz | :discogs | nil,
          confirmed?: boolean()
        }

  @doc "Each album of `box`, with the number it would have and where that came from."
  @spec for_box(struct()) :: [album()]
  def for_box(%BoxSet{id: id} = box) do
    releases = Repo.all(from r in Release, where: r.box_set_id == ^id, order_by: r.title)
    ids = Enum.map(releases, & &1.id)

    confirmed =
      Repo.all(from n in AlbumNumber, where: n.release_id in ^ids)
      |> Map.new(&{&1.release_id, &1.catalog_number})

    own = own_links(box, ids)

    for release <- releases do
      cond do
        Map.has_key?(confirmed, release.id) ->
          %{release: release, number: confirmed[release.id], source: :confirmed, confirmed?: true}

        own_tag?(release, box) ->
          suggested(release, release.catalog_number, :tags)

        found = own[release.id] ->
          {source, number} = found
          suggested(release, number, source)

        true ->
          suggested(release, nil, nil)
      end
    end
  end

  defp suggested(release, number, source),
    do: %{release: release, number: number, source: source, confirmed?: false}

  # A number on the album's tags that isn't the box's is the album's own.
  defp own_tag?(%{catalog_number: number}, box) when is_binary(number) and number != "",
    do: not box_number?(number, box_number(box))

  defp own_tag?(_release, _box), do: false

  defp box_number(box), do: box.catalog_number || (box.facts || %{})["catalog_number"]

  # The first number of an album's own MusicBrainz or Discogs release: a link
  # that isn't to the box's release.
  defp own_links(box, ids) do
    Repo.all(
      from l in ExternalLink,
        where: l.subject_type == "release" and l.subject_id in ^ids,
        where: l.source in ["musicbrainz", "discogs"] and l.status == :linked,
        where:
          not (l.source == ^(box.source || "") and l.external_id == ^(box.external_id || "")),
        select: {l.subject_id, l.source, l.details}
    )
    |> Enum.sort_by(fn {_, source, _} -> if source == "musicbrainz", do: 0, else: 1 end)
    |> Enum.reduce(%{}, fn {id, source, details}, found ->
      number = first_number(details)

      if number && not Map.has_key?(found, id) &&
           not box_number?(number, box_number(box)),
         do: Map.put(found, id, {String.to_existing_atom(source), number}),
         else: found
    end)
  end

  defp first_number(details) do
    facts = (details || %{})["facts"] || %{}

    [facts["catalog_number"] | List.wrap(facts["catalog_numbers"])]
    |> Enum.find(&(is_binary(&1) and &1 != ""))
  end

  @doc "The number an Editor confirmed for a release: `{:ok, number | nil}`, or `:unconfirmed`."
  @spec confirmed(Ecto.UUID.t()) :: {:ok, String.t() | nil} | :unconfirmed
  def confirmed(release_id) do
    case Repo.one(
           from n in AlbumNumber, where: n.release_id == ^release_id, select: {n.catalog_number}
         ) do
      {number} -> {:ok, number}
      nil -> :unconfirmed
    end
  end

  @doc "Release id => its confirmed number, for the albums of `box` that have one."
  def confirmed_numbers(%BoxSet{id: id}) do
    Repo.all(
      from n in AlbumNumber,
        where: n.box_set_id == ^id and not is_nil(n.catalog_number),
        select: {n.release_id, n.catalog_number}
    )
    |> Map.new()
  end

  @doc "Ids of the albums in a box set whose number no Editor has confirmed."
  def unconfirmed_release_ids do
    Repo.all(
      from r in Release,
        left_join: n in AlbumNumber,
        on: n.release_id == r.id,
        where: not is_nil(r.box_set_id) and is_nil(n.id),
        select: r.id
    )
  end

  @doc """
  Confirms the numbers of a box's albums: `%{release_id => number}`, where a
  blank number says the album has none of its own. Nothing is written to a file.
  """
  @spec confirm(Scope.t(), struct(), %{optional(Ecto.UUID.t()) => String.t() | nil}) ::
          :ok | {:error, term()}
  def confirm(%Scope{} = scope, %BoxSet{id: box_id}, numbers) do
    with :ok <- Authorization.authorize(scope, :edit_library) do
      mine =
        Repo.all(from r in Release, where: r.box_set_id == ^box_id, select: r.id) |> MapSet.new()

      now = DateTime.utc_now(:second)

      rows =
        for {release_id, number} <- numbers,
            MapSet.member?(mine, release_id),
            do: %{
              id: Ecto.UUID.generate(),
              box_set_id: box_id,
              release_id: release_id,
              catalog_number: blank(number),
              user_id: scope.user.id,
              inserted_at: now,
              updated_at: now
            }

      Repo.insert_all(AlbumNumber, rows,
        on_conflict: {:replace, [:catalog_number, :user_id, :updated_at]},
        conflict_target: [:release_id]
      )

      changed()
    end
  end

  @doc "Takes back every confirmation of a box's albums."
  @spec forget(Scope.t(), struct()) :: :ok | {:error, term()}
  def forget(%Scope{} = scope, %BoxSet{id: box_id}) do
    with :ok <- Authorization.authorize(scope, :edit_library) do
      Repo.delete_all(from n in AlbumNumber, where: n.box_set_id == ^box_id)
      changed()
    end
  end

  defp changed do
    Cantella.Severity.Releases.invalidate()
    :ok
  end

  defp blank(nil), do: nil

  defp blank(text) do
    case String.trim(text) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  @doc """
  Whether `number` is the box's: the same, or one holding the other, as when a
  tag kept "511 2672" of the box's "50999 511267 2 8".
  """
  def box_number?(number, box_number) when is_binary(number) and is_binary(box_number) do
    {a, b} = {plain(number), plain(box_number)}
    a != "" and b != "" and (a == b or String.contains?(a, b) or String.contains?(b, a))
  end

  def box_number?(_number, _box_number), do: false

  defp plain(text), do: text |> String.downcase() |> String.replace(~r/[^a-z0-9]+/, "")
end
