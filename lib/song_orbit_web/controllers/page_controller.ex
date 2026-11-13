defmodule SongOrbitWeb.PageController do
  use SongOrbitWeb, :controller

  def home(conn, _params) do
    render(conn, :home)
  end
end
