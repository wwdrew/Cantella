defmodule Cantella.Artwork.Store do
  @moduledoc """
  Images exactly as they were, kept under the app data directory by their
  SHA-256: every picture an Artwork Change writes, and every one it
  replaces, so undoing it can always put them back (#64, decision 7).
  Also makes the smaller copies embedded in files (decision 4).
  """

  alias Cantella.Artwork.Image

  @doc "Keeps an image, returning its SHA-256."
  def put(image) do
    sha = Image.sha256(image)
    path = path(sha)

    unless File.exists?(path) do
      File.mkdir_p!(Path.dirname(path))
      tmp = "#{path}.#{System.unique_integer([:positive])}.tmp"
      File.write!(tmp, image)
      File.rename!(tmp, path)
    end

    sha
  end

  @doc "Where a kept image lives."
  def path(sha) when is_binary(sha) do
    <<prefix::binary-2, _::binary>> = sha

    Cantella.DataDir.path(["artwork", "originals", prefix, sha])
  end

  @doc "A kept image's bytes."
  def read(sha), do: File.read(path(sha))

  @doc "An image's type from its first bytes: `{mime, extension}`."
  def kind(<<0x89, "PNG", _::binary>>), do: {"image/png", "png"}
  def kind(<<0xFF, 0xD8, _::binary>>), do: {"image/jpeg", "jpg"}
  def kind(_image), do: {"image/jpeg", "jpg"}

  @doc """
  The copy of a kept image to embed, at most `size` pixels on its long
  side: the image itself when it's already that small, else a shrunk,
  baseline JPEG, kept too. Returns its SHA-256, or nil if it can't be read.
  """
  def embeddable(sha, size) do
    with {:ok, image} <- read(sha) do
      case Image.measure(image) do
        %Image{width: w, height: h} when is_integer(w) and is_integer(h) and max(w, h) <= size ->
          sha

        %Image{width: w} when is_integer(w) ->
          shrunk(sha, size)

        _ ->
          nil
      end
    else
      _ -> nil
    end
  end

  # Shrinking takes ffmpeg a moment and gives the same copy every time, so
  # it's done once per image and size: a plan over hundreds of files asks
  # for it hundreds of times. The copy made is noted beside the original.
  defp shrunk(sha, size) do
    note = path(sha) <> ".#{size}"

    with {:ok, made} <- File.read(note),
         true <- File.exists?(path(made)) do
      made
    else
      _ ->
        with made when is_binary(made) <- shrink(sha, size) do
          File.write(note, made)
          made
        end
    end
  end

  defp shrink(sha, size) do
    tmp =
      Path.join(System.tmp_dir!(), "cantella-embed-#{System.unique_integer([:positive])}.jpg")

    # ffmpeg's JPEG encoder writes baseline JPEGs, which every player reads.
    args =
      ~w(-nostdin -v error -y -protocol_whitelist file,pipe -i) ++
        [
          path(sha),
          "-vf",
          "scale='if(gt(iw,ih),#{size},-2)':'if(gt(iw,ih),-2,#{size})':flags=lanczos",
          "-frames:v",
          "1",
          "-q:v",
          "2",
          "-pix_fmt",
          "yuvj420p",
          tmp
        ]

    try do
      case System.cmd("ffmpeg", args, stderr_to_stdout: true) do
        {_, 0} -> tmp |> File.read!() |> put()
        _ -> nil
      end
    after
      File.rm(tmp)
    end
  end
end
