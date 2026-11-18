defmodule Cantella.Acquisition.Client do
  @moduledoc """
  What Cantella asks of every kind of Download Client (#119, decision 2),
  as Lidarr does: check it, add a download under Cantella's category, and
  list that category's downloads.
  """

  alias Cantella.Acquisition.DownloadClient

  @typedoc """
  One download as the client reports it. `seeding_done`, from torrent
  clients only: stopped by the client because its seeding goal is reached.
  """
  @type item :: %{
          ref: String.t(),
          status: :queued | :downloading | :paused | :completed | :failed,
          progress: float,
          size: integer | nil,
          size_left: integer | nil,
          eta_seconds: integer | nil,
          client_status: String.t(),
          path: String.t() | nil,
          error: String.t() | nil,
          seeding_done: boolean
        }

  @doc """
  Its version and the folder it downloads Cantella's category into, as
  it reports it; `problems` are things to fix that don't stop it working.
  """
  @callback check(DownloadClient.t()) ::
              {:ok,
               %{version: String.t(), download_dir: String.t() | nil, problems: [String.t()]}}
              | {:error, String.t()}

  @callback add(
              DownloadClient.t(),
              {:file, binary} | {:magnet, String.t()} | {:soulseek, map},
              String.t()
            ) ::
              {:ok, String.t()} | {:error, String.t()}

  @callback items(DownloadClient.t()) :: {:ok, [item]} | {:error, String.t()}

  @doc "Takes a download out of the client, with its files: Cantella has its own copy."
  @callback remove(DownloadClient.t(), String.t()) :: :ok | {:error, String.t()}

  @doc "The module for a kind of client."
  def module("qbittorrent"), do: Cantella.Acquisition.Clients.QBittorrent
  def module("transmission"), do: Cantella.Acquisition.Clients.Transmission
  def module("deluge"), do: Cantella.Acquisition.Clients.Deluge
  def module("sabnzbd"), do: Cantella.Acquisition.Clients.Sabnzbd
  def module("nzbget"), do: Cantella.Acquisition.Clients.NZBGet
  def module("slskd"), do: Cantella.Acquisition.Clients.Slskd
end
