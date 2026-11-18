defmodule Cantella.Acquisition.Blocklist do
  @moduledoc """
  Results that failed or were turned down (#123, #134), as Lidarr's
  Blocklist: never grabbed again unless taken off. A Soulseek user whose
  download failed is also left out of automatic grabs for a while
  (`user_days/0`, 7 by default), and marked in Manual search.
  """
  use Ecto.Schema

  import Ecto.Query

  alias Cantella.{Authorization, Repo, Settings}
  alias Cantella.Accounts.Scope
  alias Cantella.Acquisition.{Download, Result}

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  schema "blocklist" do
    field :key, :string
    field :protocol, :string
    field :title, :string
    field :indexer, :string
    field :username, :string
    field :reason, :string
    belongs_to :download, Download
    belongs_to :added_by, Cantella.Accounts.User
    timestamps(type: :utc_datetime_usec)
  end

  @doc """
  The key a Download or result is known by on the Blocklist: a torrent's
  info hash, else its result's guid.
  """
  def key(%Download{protocol: "torrent", client_ref: hash}) when is_binary(hash), do: hash
  def key(%Download{guid: guid, client_ref: ref}), do: guid || ref

  def key(%Result{protocol: "torrent", info_hash: hash}) when is_binary(hash), do: hash
  def key(%Result{guid: guid}), do: guid

  @doc "Puts a Download's result on the Blocklist, with why."
  def add(%Download{} = download, reason, user_id \\ nil) do
    Repo.insert!(
      %__MODULE__{
        key: key(download),
        protocol: download.protocol,
        title: download.title,
        indexer: download.indexer,
        username: username(download),
        reason: reason,
        download_id: download.id,
        added_by_id: user_id
      },
      on_conflict: {:replace, [:reason, :download_id, :updated_at]},
      conflict_target: [:protocol, :key]
    )
  end

  defp username(%Download{protocol: "soulseek", indexer: "Soulseek: " <> user}), do: user
  defp username(_download), do: nil

  @doc "The Blocklist's entries for these results, by `{protocol, key}`."
  def for_results(results) do
    keys = results |> Enum.map(&key/1) |> Enum.reject(&is_nil/1)

    Repo.all(from b in __MODULE__, where: b.key in ^keys)
    |> Map.new(&{{&1.protocol, &1.key}, &1})
  end

  @doc "Soulseek users whose downloads failed within `user_days/0`."
  def failed_users do
    since = DateTime.add(DateTime.utc_now(), -user_days() * 86_400)

    Repo.all(
      from b in __MODULE__,
        where: b.protocol == "soulseek" and not is_nil(b.username) and b.inserted_at > ^since,
        select: b.username,
        distinct: true
    )
    |> MapSet.new()
  end

  @doc "How long a Soulseek user who failed is left out of automatic grabs."
  def user_days, do: Settings.get("soulseek_user_days", 7)

  @doc "Everything on the Blocklist, newest first."
  def list(%Scope{} = scope) do
    with :ok <- Authorization.authorize(scope, :view_library) do
      {:ok, Repo.all(from b in __MODULE__, order_by: [desc: b.inserted_at], preload: :added_by)}
    end
  end

  @doc "Takes an entry off the Blocklist."
  def remove(%Scope{} = scope, id) do
    with :ok <- Authorization.authorize(scope, :edit_library) do
      Repo.delete_all(from b in __MODULE__, where: b.id == ^id)
      Cantella.Acquisition.broadcast()
      :ok
    end
  end
end
