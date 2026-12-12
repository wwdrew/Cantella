defmodule Cantella.Artwork.Image do
  @moduledoc """
  An image as Cantella measured it, once per distinct image (by its
  SHA-256): its size, and a 64-bit difference hash of how it looks. Two
  images whose hashes differ in only a few bits are the same picture,
  whatever their size or compression (#64, decision 3).
  """

  use Ecto.Schema

  alias Cantella.Repo

  @primary_key {:sha256, :string, autogenerate: false}

  # Bits two hashes may differ by and still be the same picture.
  @same_within 10

  schema "artwork_images" do
    field :width, :integer
    field :height, :integer
    field :phash, :integer

    timestamps(type: :utc_datetime, updated_at: false)
  end

  @doc "The SHA-256 of an image, as images are stored and compared."
  def sha256(image), do: :crypto.hash(:sha256, image) |> Base.encode16(case: :lower)

  @doc "Measures an image, once: a size and hash, or nils when it can't be read."
  def measure(image) do
    sha = sha256(image)

    Repo.get(__MODULE__, sha) ||
      Repo.insert!(struct(__MODULE__, Map.put(read(image), :sha256, sha)),
        on_conflict: :nothing,
        conflict_target: :sha256
      )
      |> then(fn _ -> Repo.get!(__MODULE__, sha) end)
  end

  @doc "Whether two images show the same picture."
  def same_picture?(%__MODULE__{sha256: sha}, %__MODULE__{sha256: sha}), do: true

  def same_picture?(%__MODULE__{phash: a}, %__MODULE__{phash: b})
      when is_integer(a) and is_integer(b),
      do: distance(a, b) <= @same_within

  def same_picture?(_a, _b), do: false

  defp distance(a, b) do
    <<bits::unsigned-64>> = <<Bitwise.bxor(a, b)::signed-64>>
    for(<<(bit::1 <- <<bits::64>>)>>, bit == 1, do: bit) |> length()
  end

  @doc "Groups images into pictures: each group shows the same one."
  def pictures(images) do
    images
    |> Enum.uniq_by(& &1.sha256)
    |> Enum.reduce([], fn image, groups ->
      case Enum.split_with(groups, fn [first | _] -> same_picture?(first, image) end) do
        {[group], rest} -> rest ++ [group ++ [image]]
        {[], _} -> groups ++ [[image]]
      end
    end)
  end

  defp read(image) do
    source = Path.join(System.tmp_dir!(), "cantella-art-#{System.unique_integer([:positive])}")
    File.write!(source, image)

    try do
      Map.merge(dimensions(source), %{phash: dhash(source)})
    after
      File.rm(source)
    end
  end

  defp dimensions(path) do
    args =
      ~w(-v error -protocol_whitelist file,pipe -select_streams v:0 -show_entries stream=width,height -of csv=p=0)

    with {out, 0} <- System.cmd("ffprobe", args ++ [path], stderr_to_stdout: true),
         [w, h | _] <- out |> String.trim() |> String.split(","),
         {width, ""} <- Integer.parse(w),
         {height, ""} <- Integer.parse(h) do
      %{width: width, height: height}
    else
      _ -> %{width: nil, height: nil}
    end
  end

  # A difference hash: the picture shrunk to 9×8 greys, one bit per pair
  # of neighbours saying whether brightness rises left to right.
  defp dhash(path) do
    args =
      ~w(-nostdin -v error -protocol_whitelist file,pipe -i) ++
        [path, "-vf", "scale=9:8:flags=area,format=gray", "-frames:v", "1", "-f", "rawvideo", "-"]

    case System.cmd("ffmpeg", args) do
      {pixels, 0} when byte_size(pixels) == 72 ->
        bits =
          for row <- 0..7, col <- 0..7, into: <<>> do
            if :binary.at(pixels, row * 9 + col) < :binary.at(pixels, row * 9 + col + 1),
              do: <<1::1>>,
              else: <<0::1>>
          end

        <<hash::signed-64>> = bits
        hash

      _ ->
        nil
    end
  end
end
