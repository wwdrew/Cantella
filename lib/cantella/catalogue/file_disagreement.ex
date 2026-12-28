defmodule Cantella.Catalogue.FileDisagreement do
  @moduledoc """
  Albums whose own files disagree with each other about what release they are:
  some tagged from one edition, some from another. Only the fields that are
  one value for a whole album are compared (the release's ID, barcode,
  country, label, album artist, and catalogue number on a one-disc album);
  dates and titles can differ between discs, so they are left out. A file
  that doesn't carry a value says nothing.
  """

  import Ecto.Query

  alias Cantella.Catalogue.{TagFields, Track}
  alias Cantella.Library.AudioFile
  alias Cantella.Repo

  @fields [
    release_mbid: "release ID",
    barcode: "barcode",
    country: "country",
    label: "label",
    album_artist: "album artist",
    catalog_number: "catalogue number"
  ]

  @doc "Release id => the names of the fields its files disagree on."
  @spec by_release() :: %{Ecto.UUID.t() => [String.t()]}
  def by_release do
    Repo.all(
      from f in AudioFile,
        join: t in Track,
        on: t.id == f.track_id,
        where: is_nil(f.missing_since) and is_nil(f.recycled_at),
        select: {t.release_id, t.disc_number, f.tags}
    )
    |> Enum.group_by(&elem(&1, 0), &{elem(&1, 1), TagFields.extract(elem(&1, 2) || %{})})
    |> Map.new(fn {id, files} -> {id, disagreements(files)} end)
    |> Map.reject(fn {_id, fields} -> fields == [] end)
  end

  defp disagreements(files) do
    multi_disc? = files |> Enum.map(&elem(&1, 0)) |> Enum.uniq() |> length() > 1

    for {field, name} <- @fields,
        not (field == :catalog_number and multi_disc?),
        files
        |> Enum.map(fn {_disc, fields} -> plain(fields[field]) end)
        |> Enum.reject(&is_nil/1)
        |> Enum.uniq()
        |> length() > 1,
        do: name
  end

  defp plain(value) when is_binary(value) do
    case value |> String.trim() |> String.downcase() do
      "" -> nil
      text -> text
    end
  end

  defp plain(_value), do: nil
end
