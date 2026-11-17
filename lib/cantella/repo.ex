defmodule Cantella.Repo do
  use Ecto.Repo,
    otp_app: :cantella,
    adapter: Ecto.Adapters.Postgres
end
