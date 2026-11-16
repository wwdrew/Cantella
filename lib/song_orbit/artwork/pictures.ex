defmodule SongOrbit.Artwork.Pictures do
  @moduledoc """
  A file's embedded pictures as an Artwork Change sees them: each kept in
  the `Store` by its SHA-256, so the list can be written back exactly.
  Picture types are ID3's and FLAC's (3 is the front cover).
  """

  alias SongOrbit.Artwork.{Image, Store}
  alias SongOrbit.Media.Mutagen

  @front 3

  @types %{
    0 => "Other",
    1 => "File icon",
    2 => "Other file icon",
    3 => "Front cover",
    4 => "Back cover",
    5 => "Leaflet page",
    6 => "Media",
    7 => "Lead artist",
    8 => "Artist",
    9 => "Conductor",
    10 => "Band",
    11 => "Composer",
    12 => "Lyricist",
    13 => "Recording location",
    14 => "During recording",
    15 => "During performance",
    16 => "Screen capture",
    17 => "Bright coloured fish",
    18 => "Illustration",
    19 => "Band logo",
    20 => "Publisher logo"
  }

  def front, do: @front
  def type_name(type), do: Map.get(@types, type, to_string(type))

  @doc """
  The pictures embedded in the file at `path`, in order:
  `[%{"type", "mime", "description", "sha256"}]`.
  """
  def of(path) do
    with {:ok, pictures} <- Mutagen.pictures(path) do
      {:ok,
       for p <- pictures do
         %{
           "type" => p.type,
           "mime" => p.mime,
           "description" => p.description,
           "sha256" => Store.put(p.data)
         }
       end}
    end
  end

  @doc "The picture players show as the cover: the front cover, else the first."
  def cover([]), do: nil
  def cover(pictures), do: Enum.find(pictures, &(&1["type"] == @front)) || hd(pictures)

  @doc "A list of pictures in a few words, for previews: what its cover is."
  def describe(pictures) do
    case cover(pictures) do
      nil ->
        nil

      picture ->
        size =
          case Image.measure(elem(Store.read(picture["sha256"]), 1)) do
            %Image{width: w, height: h} when is_integer(w) -> " #{w}×#{h}"
            _ -> ""
          end

        others = length(pictures) - 1
        more = if others > 0, do: " (+#{others} other)", else: ""
        "#{type_name(picture["type"])}#{size}#{more}"
    end
  end
end
