defmodule CantellaWeb.ArtworkController do
  @moduledoc "Serves stored cover art. Hashes never change, so browsers may cache forever."
  use CantellaWeb, :controller

  alias Cantella.Catalogue.Artwork

  def show(conn, %{"hash" => hash}) do
    path = Regex.match?(~r/\A[0-9a-f]{64}\z/, hash) && Artwork.path(hash)

    if path && File.regular?(path) do
      conn
      |> put_resp_content_type("image/jpeg", nil)
      |> put_resp_header("cache-control", "private, max-age=31536000, immutable")
      |> send_file(200, path)
    else
      send_resp(conn, 404, "")
    end
  end

  @doc """
  An image at full size, as it was found: kept by its SHA-256 when
  Cantella fetched or wrote it. Otherwise its stored cover-art copy.
  """
  def original(conn, %{"hash" => hash}) do
    with true <- Regex.match?(~r/\A[0-9a-f]{64}\z/, hash),
         path = Cantella.Artwork.Store.path(hash),
         {:ok, head} <- read_head(path) do
      {mime, _ext} = Cantella.Artwork.Store.kind(head)

      conn
      |> put_resp_content_type(mime, nil)
      |> put_resp_header("cache-control", "private, max-age=31536000, immutable")
      |> send_file(200, path)
    else
      false -> send_resp(conn, 404, "")
      _ -> redirect(conn, to: ~p"/artwork/#{hash}")
    end
  end

  defp read_head(path) do
    with {:ok, file} <- File.open(path, [:read, :binary]) do
      head = IO.binread(file, 8)
      File.close(file)
      if is_binary(head), do: {:ok, head}, else: {:error, :empty}
    end
  end
end
