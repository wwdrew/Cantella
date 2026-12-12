defmodule Cantella.Acquisition.Setup do
  @moduledoc false
  # Prowlarr connection, indexers, and download clients.

  import Ecto.Query

  alias Cantella.{Authorization, Repo, Settings}
  alias Cantella.Accounts.Scope
  alias Cantella.Acquisition.{Client, DownloadClient, Indexer, Prowlarr, Soulseek, Torznab}

  @doc "Prowlarr's URL and API key, or nil when it isn't set up."
  def prowlarr do
    case {Settings.get("prowlarr_url"), prowlarr_key()} do
      {url, key} when is_binary(url) and is_binary(key) -> %{url: url, api_key: key}
      _ -> nil
    end
  end

  @doc "How the last check of Prowlarr went: `%{version, checked_at, error}`, or nil."
  def prowlarr_status do
    case Settings.get("prowlarr_status") do
      %{} = status ->
        %{
          version: status["version"],
          error: status["error"],
          checked_at: status["checked_at"] && parse_time(status["checked_at"])
        }

      nil ->
        nil
    end
  end

  defp parse_time(text) do
    {:ok, at, _} = DateTime.from_iso8601(text)
    at
  end

  @doc """
  Connects Prowlarr: checks the URL and key work, then saves them and
  reads its indexers. A blank key keeps the saved one.
  """
  def set_prowlarr(%Scope{} = scope, url, api_key) do
    with :ok <- Authorization.authorize(scope, :manage_settings) do
      url = url |> to_string() |> String.trim() |> String.trim_trailing("/")

      key =
        if api_key in [nil, ""], do: prowlarr_key(), else: String.trim(api_key)

      cond do
        not Regex.match?(~r{^https?://[^/\s]+}, url) ->
          {:error, "Give Prowlarr's address, starting with http:// or https://."}

        key in [nil, ""] ->
          {:error, "Give Prowlarr's API key, from its Settings → General."}

        true ->
          case Prowlarr.version(%{url: url, api_key: key}) do
            {:ok, _version} ->
              newly = not indexers?()
              Settings.put("prowlarr_url", url)
              Settings.put("prowlarr_api_key", Cantella.Secrets.encrypt(key))

              with :ok <- sync_indexers() do
                # What was Wanted before there was anywhere to search.
                if newly, do: Cantella.Acquisition.Wanting.search_everything()
                :ok
              end

            {:error, message} ->
              {:error, "Prowlarr #{message}."}
          end
      end
    end
  end

  @doc "Disconnects Prowlarr, forgetting its indexers."
  def remove_prowlarr(%Scope{} = scope) do
    with :ok <- Authorization.authorize(scope, :manage_settings) do
      Enum.each(~w(prowlarr_url prowlarr_api_key prowlarr_status), &Settings.put(&1, nil))
      Repo.delete_all(from i in Indexer, where: i.kind == "prowlarr")
      Cantella.Acquisition.broadcast()
      :ok
    end
  end

  @doc """
  Reads Prowlarr's indexers again, keeping Cantella's backing off of each.
  Indexers Prowlarr no longer has are forgotten.
  """
  def sync_indexers do
    case prowlarr() do
      nil ->
        :ok

      config ->
        now = DateTime.utc_now()

        result =
          with {:ok, version} <- Prowlarr.version(config),
               {:ok, indexers} <- Prowlarr.indexers(config) do
            for indexer <- indexers do
              attrs = Map.drop(indexer, [:disabled_till])

              Repo.insert!(
                struct(Indexer, Map.put(attrs, :seen_at, now)),
                on_conflict:
                  {:replace,
                   [
                     :name,
                     :protocol,
                     :priority,
                     :enabled,
                     :music_search,
                     :categories,
                     :seen_at,
                     :updated_at
                   ]},
                conflict_target: :prowlarr_id
              )
            end

            Repo.delete_all(from i in Indexer, where: i.kind == "prowlarr" and i.seen_at < ^now)
            {:ok, version}
          end

        status =
          case result do
            {:ok, version} -> %{"version" => version, "error" => nil}
            {:error, message} -> %{"version" => nil, "error" => "Prowlarr #{message}."}
          end

        Settings.put("prowlarr_status", Map.put(status, "checked_at", DateTime.to_iso8601(now)))
        Cantella.Acquisition.broadcast()

        case result do
          {:ok, _} -> :ok
          {:error, message} -> {:error, "Prowlarr #{message}."}
        end
    end
  end

  @doc "Every indexer, Prowlarr's and those added directly, by priority."
  def indexers, do: Repo.all(from i in Indexer, order_by: [i.priority, i.name])

  @doc "Whether there's an indexer to search: Prowlarr's, or one added directly."
  def indexers? do
    prowlarr() != nil or Repo.exists?(from i in Indexer, where: i.kind in ~w(torznab newznab))
  end

  ## Indexers added directly (#125)

  def get_indexer!(id), do: Repo.get!(Indexer, id)

  @doc "An indexer, or nil when it's gone or `id` isn't one."
  def get_indexer(id), do: get_by_id(Indexer, id)

  def change_indexer(%Indexer{} = indexer, attrs \\ %{}), do: Indexer.changeset(indexer, attrs)

  @doc """
  Saves a Torznab or Newznab indexer added directly, as Lidarr adds one:
  only once it answers, with what it can do read from its caps. The
  first place to search makes Cantella search for what was Wanted.
  """
  def save_indexer(%Scope{} = scope, %Indexer{} = indexer, attrs) do
    with :ok <- Authorization.authorize(scope, :manage_settings) do
      changeset = Indexer.changeset(indexer, attrs)

      with {:ok, candidate} <- Ecto.Changeset.apply_action(changeset, :save),
           {:ok, caps} <- caps(changeset, candidate) do
        newly = not indexers?()

        saved =
          changeset
          |> Ecto.Changeset.change(
            music_search: caps.music_search,
            categories: caps.categories,
            seen_at: DateTime.utc_now(),
            failures: 0,
            failing_since: nil,
            backoff_until: nil,
            last_error: nil
          )
          |> Repo.insert_or_update!()

        if newly, do: Cantella.Acquisition.Wanting.search_everything()
        Cantella.Acquisition.broadcast()
        {:ok, saved}
      end
    end
  end

  defp caps(changeset, candidate) do
    case Torznab.caps(Indexer.endpoint(candidate), candidate.api_key) do
      {:ok, caps} ->
        {:ok, caps}

      {:error, message} ->
        {:error,
         changeset
         |> Ecto.Changeset.add_error(:url, "#{candidate.name} #{message}")
         |> Map.put(:action, :save)}
    end
  end

  def delete_indexer(%Scope{} = scope, %Indexer{} = indexer) do
    with :ok <- Authorization.authorize(scope, :manage_settings) do
      if Indexer.direct?(indexer), do: Repo.delete!(indexer)
      Cantella.Acquisition.broadcast()
      :ok
    end
  end

  ## Download Clients

  def list_clients, do: Repo.all(from c in DownloadClient, order_by: [c.priority, c.name])

  def get_client!(id), do: Repo.get!(DownloadClient, id)

  @doc "A Download Client, or nil when it's gone or `id` isn't one."
  def get_client(id), do: get_by_id(DownloadClient, id)

  def change_client(client \\ %DownloadClient{}, attrs \\ %{}),
    do: DownloadClient.changeset(client, attrs)

  @doc "Saves a Download Client, then checks it."
  def save_client(%Scope{} = scope, %DownloadClient{} = client, attrs) do
    with :ok <- Authorization.authorize(scope, :manage_settings),
         {:ok, saved} <- client |> DownloadClient.changeset(attrs) |> Repo.insert_or_update() do
      # A new client: what was Wanted can be downloaded now.
      if is_nil(client.id), do: Cantella.Acquisition.Wanting.search_everything()
      {:ok, check_client(saved)}
    end
  end

  def delete_client(%Scope{} = scope, %DownloadClient{} = client) do
    with :ok <- Authorization.authorize(scope, :manage_settings) do
      Repo.delete!(client)
      Cantella.Acquisition.broadcast()
      :ok
    end
  end

  @doc """
  Checks a Download Client, as Lidarr's health check does: that it
  answers, and that Cantella can see the folder it downloads into,
  through its Remote Path Mappings. Saves and returns what was found.
  """
  def check_client(%DownloadClient{} = client) do
    {version, problems} =
      case Client.module(client.kind).check(client) do
        {:ok, %{version: version, download_dir: dir, problems: problems}} ->
          {version, problems ++ folder_problems(client, dir)}

        {:error, message} ->
          {nil, [message <> "."]}
      end

    client
    |> Ecto.Changeset.change(
      version: version || client.version,
      problems: problems,
      checked_at: DateTime.utc_now()
    )
    |> Repo.update!()
    |> tap(fn _ -> Cantella.Acquisition.broadcast() end)
  end

  defp folder_problems(_client, nil), do: []

  defp folder_problems(client, dir) do
    local = DownloadClient.local_path(client, dir)

    cond do
      File.dir?(local) ->
        []

      local == dir ->
        [
          "#{DownloadClient.kind_name(client.kind)} downloads into #{dir}, which Cantella can't see. If it's mounted somewhere else here, add a Remote Path Mapping from #{dir} to that folder."
        ]

      true ->
        [
          "#{DownloadClient.kind_name(client.kind)} downloads into #{dir}, which maps to #{local}, but Cantella can't see that folder."
        ]
    end
  end

  @doc "Checks every Download Client."
  def check_clients, do: Enum.each(list_clients(), &check_client/1)

  @doc "Whether there's somewhere to search and something to download with."
  def configured? do
    (indexers?() and Repo.exists?(from c in DownloadClient, where: c.enabled)) or
      Soulseek.client() != nil
  end

  defp prowlarr_key, do: Cantella.Secrets.decrypt(Settings.get("prowlarr_api_key"))

  defp get_by_id(schema, id) do
    case Ecto.UUID.cast(id) do
      {:ok, id} -> Repo.get(schema, id)
      :error -> nil
    end
  end
end
