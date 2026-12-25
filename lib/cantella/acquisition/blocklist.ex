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

  @type t :: %__MODULE__{}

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
  @spec key(Download.t() | Result.t()) :: String.t() | nil
  def key(%Download{protocol: "torrent", client_ref: hash}) when is_binary(hash), do: hash
  def key(%Download{guid: guid, client_ref: ref}), do: guid || ref

  def key(%Result{protocol: "torrent", info_hash: hash}) when is_binary(hash), do: hash
  def key(%Result{guid: guid}), do: guid

  @doc "Puts a Download's result on the Blocklist, with why."
  @spec add(Download.t(), String.t(), Ecto.UUID.t() | nil) :: t()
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

  @doc """
  An Editor's choice to never grab this again, for a Download that's
  finished with (an Import that turned out wrong, say) or a search
  result not yet grabbed. Nothing is removed or searched for again, and a
  Soulseek user isn't left out of automatic grabs for it: it's the result
  that's blocked, not the person. `{:error, :no_key}` when there's nothing
  to know the result by.
  """
  @spec block(Scope.t(), Download.t() | Result.t(), String.t()) ::
          {:ok, t()} | {:error, :unauthorized | :no_key}
  def block(%Scope{} = scope, %Download{} = download, reason),
    do: block(scope, key(download), download.protocol, download.title, download.indexer, reason)

  def block(%Scope{} = scope, %Result{} = result, reason),
    do: block(scope, key(result), result.protocol, result.title, result.indexer, reason)

  defp block(scope, key, protocol, title, indexer, reason) do
    with :ok <- Authorization.authorize(scope, :edit_library),
         true <- (is_binary(key) and key != "") or {:error, :no_key} do
      entry =
        Repo.insert!(
          %__MODULE__{
            key: key,
            protocol: protocol,
            title: title,
            indexer: indexer,
            reason: reason,
            added_by_id: scope.user && scope.user.id
          },
          on_conflict: {:replace, [:reason, :added_by_id, :updated_at]},
          conflict_target: [:protocol, :key]
        )

      Cantella.Acquisition.broadcast()
      {:ok, entry}
    end
  end

  @doc "Which of these Downloads are on the Blocklist: a `MapSet` of their ids."
  @spec blocked_downloads([Download.t()]) :: MapSet.t(Ecto.UUID.t())
  def blocked_downloads(downloads) do
    keys = downloads |> Enum.map(&key/1) |> Enum.reject(&is_nil/1)

    on_list =
      Repo.all(from b in __MODULE__, where: b.key in ^keys, select: {b.protocol, b.key})
      |> MapSet.new()

    for d <- downloads,
        MapSet.member?(on_list, {d.protocol, key(d)}),
        into: MapSet.new(),
        do: d.id
  end

  defp username(%Download{protocol: "soulseek", indexer: "Soulseek: " <> user}), do: user
  defp username(_download), do: nil

  @doc "The Blocklist's entries for these results, by `{protocol, key}`."
  @spec for_results([Result.t()]) :: %{{String.t(), String.t()} => t()}
  def for_results(results) do
    keys = results |> Enum.map(&key/1) |> Enum.reject(&is_nil/1)

    Repo.all(from b in __MODULE__, where: b.key in ^keys)
    |> Map.new(&{{&1.protocol, &1.key}, &1})
  end

  @doc "Soulseek users whose downloads failed within `user_days/0`."
  @spec failed_users() :: MapSet.t(String.t())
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
  @spec user_days() :: pos_integer()
  def user_days, do: Settings.get("soulseek_user_days", 7)

  @doc "Everything on the Blocklist, newest first."
  @spec list(Scope.t()) :: {:ok, [t()]} | {:error, :unauthorized}
  def list(%Scope{} = scope) do
    with :ok <- Authorization.authorize(scope, :view_library) do
      {:ok, Repo.all(from b in __MODULE__, order_by: [desc: b.inserted_at], preload: :added_by)}
    end
  end

  @doc "Takes an entry off the Blocklist."
  @spec remove(Scope.t(), Ecto.UUID.t()) :: :ok | {:error, :unauthorized}
  def remove(%Scope{} = scope, id) do
    with :ok <- Authorization.authorize(scope, :edit_library) do
      Repo.delete_all(from b in __MODULE__, where: b.id == ^id)
      Cantella.Acquisition.broadcast()
      :ok
    end
  end
end
