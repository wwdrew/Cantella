defmodule Cantella.Acquisition.Worker do
  @moduledoc """
  Acquisition's background work (#119): `"refresh"` asks the Download
  Clients how Cantella's downloads are going, every minute while any are
  under way; `"check"` reads Prowlarr's indexers again and checks every
  Download Client's health, hourly.
  """
  use Oban.Worker,
    queue: :acquisition,
    max_attempts: 1,
    unique: [period: 30, states: [:available, :scheduled]]

  alias Cantella.Acquisition

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"task" => "refresh"}}) do
    if Acquisition.watching?(), do: Acquisition.refresh(), else: :ok
  end

  def perform(%Oban.Job{args: %{"task" => "check"}}) do
    Acquisition.sync_indexers()
    Acquisition.check_clients()
    :ok
  end
end
