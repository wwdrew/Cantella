defmodule SongOrbitWeb.ArtworkController do
  @moduledoc "Serves stored cover art. Hashes never change, so browsers may cache forever."
  use SongOrbitWeb, :controller

  alias SongOrbit.Catalogue.Artwork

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
end
