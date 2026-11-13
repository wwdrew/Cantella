defmodule SongOrbit.Repo do
  use Ecto.Repo,
    otp_app: :song_orbit,
    adapter: Ecto.Adapters.Postgres
end
