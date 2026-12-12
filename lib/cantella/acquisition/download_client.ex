defmodule Cantella.Acquisition.DownloadClient do
  @moduledoc """
  A Download Client Cantella sends Downloads to (#119), with the Remote
  Path Mappings that turn the paths it reports into ones Cantella sees.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @type t :: %__MODULE__{}

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  # slskd (#131) is Soulseek's daemon: both a Download Client and a
  # place to search.
  @kinds ~w(qbittorrent transmission deluge sabnzbd nzbget slskd)
  def kinds, do: @kinds

  schema "download_clients" do
    field :kind, :string
    field :name, :string
    field :url, :string
    field :username, :string
    field :password, Cantella.Encrypted, redact: true
    field :api_key, Cantella.Encrypted, redact: true
    field :category, :string, default: "cantella"
    field :priority, :integer, default: 1
    field :enabled, :boolean, default: true

    embeds_many :path_mappings, PathMapping, on_replace: :delete, primary_key: false do
      # The path the client reports, and the same folder as Cantella sees it.
      field :remote, :string
      field :local, :string
    end

    field :checked_at, :utc_datetime_usec
    field :version, :string
    field :problems, {:array, :string}, default: []

    timestamps(type: :utc_datetime_usec)
  end

  @doc "Which protocol a kind of client downloads."
  def protocol("qbittorrent"), do: "torrent"
  def protocol("transmission"), do: "torrent"
  def protocol("deluge"), do: "torrent"
  def protocol("sabnzbd"), do: "usenet"
  def protocol("nzbget"), do: "usenet"
  def protocol("slskd"), do: "soulseek"

  @doc "A kind's name as people know it."
  def kind_name("qbittorrent"), do: "qBittorrent"
  def kind_name("transmission"), do: "Transmission"
  def kind_name("deluge"), do: "Deluge"
  def kind_name("sabnzbd"), do: "SABnzbd"
  def kind_name("nzbget"), do: "NZBGet"
  def kind_name("slskd"), do: "slskd"

  @doc """
  Saving a client. A blank password or API key keeps the saved one, as
  the form never shows it back.
  """
  def changeset(client, attrs) do
    attrs = keep_secrets(attrs)

    client
    |> cast(attrs, [
      :kind,
      :name,
      :url,
      :username,
      :password,
      :api_key,
      :category,
      :priority,
      :enabled
    ])
    |> cast_embed(:path_mappings,
      with: &mapping_changeset/2,
      sort_param: :mappings_sort,
      drop_param: :mappings_drop
    )
    |> validate_required([:kind, :name, :url, :category])
    # It names a folder under the client's downloads.
    |> validate_format(:category, ~r{\A(?!\.\.?\z)[^/\\]+\z},
      message: "must be a plain name, without slashes"
    )
    |> validate_inclusion(:kind, @kinds)
    |> validate_format(:url, ~r{^https?://[^/\s]+},
      message: "must start with http:// or https://"
    )
    |> update_change(:url, &String.trim_trailing(&1, "/"))
    |> validate_number(:priority, greater_than_or_equal_to: 1, less_than_or_equal_to: 50)
    |> validate_api_key()
  end

  defp keep_secrets(attrs) do
    Enum.reduce(~w(password api_key), attrs, fn key, attrs ->
      if Map.get(attrs, key) == "", do: Map.delete(attrs, key), else: attrs
    end)
  end

  defp validate_api_key(changeset) do
    if get_field(changeset, :kind) in ["sabnzbd", "slskd"],
      do: validate_required(changeset, [:api_key]),
      else: changeset
  end

  defp mapping_changeset(mapping, attrs) do
    mapping
    |> cast(attrs, [:remote, :local])
    |> validate_required([:remote, :local])
    |> validate_format(:local, ~r{^/}, message: "must be an absolute path")
  end

  @doc """
  The path Cantella sees for one the client reports: the longest Remote
  Path Mapping that covers it, or the path as it is.
  """
  def local_path(_client, nil), do: nil

  def local_path(%__MODULE__{path_mappings: mappings}, path) do
    mappings
    |> Enum.filter(&within?(path, &1.remote))
    |> Enum.max_by(&String.length(trim(&1.remote)), fn -> nil end)
    |> case do
      nil ->
        path

      mapping ->
        Path.join(trim(mapping.local), String.replace_prefix(path, trim(mapping.remote), ""))
    end
  end

  defp within?(path, remote) do
    remote = trim(remote)
    path == remote or String.starts_with?(path, remote <> "/")
  end

  defp trim("/"), do: "/"
  defp trim(path), do: String.trim_trailing(path, "/")
end
