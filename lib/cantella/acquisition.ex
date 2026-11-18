defmodule Cantella.Acquisition do
  @moduledoc """
  Finding and downloading music (#118), the way Lidarr does it. Prowlarr
  is only for searching: its indexers are searched one by one through its
  Torznab and Newznab endpoints. Cantella talks to each Download Client
  itself, adding downloads under its own category and watching them, so
  it knows when one finishes and where its files are (#119).

  Changes are broadcast on the `"acquisition"` topic.
  """

  import Ecto.Query

  alias Cantella.{Authorization, Repo, Settings}
  alias Cantella.Accounts.Scope

  alias Cantella.Acquisition.{Failures, Soulseek}

  alias Cantella.Acquisition.{
    Client,
    Download,
    DownloadClient,
    Indexer,
    Prowlarr,
    Quality,
    Torznab,
    Worker
  }

  @topic "acquisition"

  def subscribe, do: Phoenix.PubSub.subscribe(Cantella.PubSub, @topic)
  def broadcast, do: Phoenix.PubSub.broadcast(Cantella.PubSub, @topic, {:acquisition, :changed})

  ## Prowlarr

  @doc "Prowlarr's URL and API key, or nil when it isn't set up."
  def prowlarr do
    case {Settings.get("prowlarr_url"), Settings.get("prowlarr_api_key")} do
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
        if api_key in [nil, ""], do: Settings.get("prowlarr_api_key"), else: String.trim(api_key)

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
              Settings.put("prowlarr_api_key", key)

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
      broadcast()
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
        broadcast()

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
        broadcast()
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
      broadcast()
      :ok
    end
  end

  ## Download Clients

  def list_clients, do: Repo.all(from c in DownloadClient, order_by: [c.priority, c.name])

  def get_client!(id), do: Repo.get!(DownloadClient, id)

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
      broadcast()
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
    |> tap(fn _ -> broadcast() end)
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

  ## Searching

  # Lidarr's escalating back-off for an indexer that keeps failing.
  @backoff_minutes [5, 15, 30, 60, 180, 360, 720, 1440]

  @doc """
  Searches every music indexer that isn't backed off, and Soulseek when
  slskd is connected (#131), all at once, for an album (`%{artist,
  album}`) or words (`%{query}`). Returns `%{results, failed}`: results
  best first by the quality they give, and `[{source, message}]` for
  each indexer (or Soulseek) that failed. Download Rules rank them for
  grabbing (`Rules.judge/4`).
  """
  def search(%Scope{} = scope, terms) do
    with :ok <- Authorization.authorize(scope, :edit_library) do
      if not indexers?() and Soulseek.client() == nil,
        do:
          {:error,
           "Connect Prowlarr or slskd, or add an indexer, in Settings → Acquisition first."},
        else: {:ok, search_indexers(terms)}
    end
  end

  @doc """
  `search/2` without a User, for Wanted's automatic searches. `:feed`
  reads each indexer's feed of new uploads instead (Soulseek has none).
  Options: `automatic: true` asks Soulseek only when it's switched on for
  automatic searches; `only: :soulseek` asks nothing else.
  """
  def search_indexers(terms, opts \\ []) do
    config = prowlarr()
    now = DateTime.utc_now()

    indexers =
      if opts[:only] != :soulseek,
        do:
          Enum.filter(
            indexers(),
            &((config != nil or Indexer.direct?(&1)) and &1.enabled and Indexer.music?(&1) and
                not Indexer.backed_off?(&1, now))
          ),
        else: []

    soulseek =
      with true <- terms != :feed,
           true <- !opts[:automatic] or soulseek_automatic?(),
           %DownloadClient{} = client <- Soulseek.client() do
        [{:soulseek, client}]
      else
        _ -> []
      end

    sources = indexers ++ soulseek

    answers =
      sources
      |> Task.async_stream(&{&1, ask(&1, config, terms)},
        max_concurrency: 9,
        timeout: :timer.minutes(10),
        on_timeout: :kill_task,
        ordered: true
      )
      |> Enum.zip(sources)
      |> Enum.map(fn
        {{:ok, answer}, _source} -> answer
        {{:exit, _}, source} -> {source, {:error, "didn't answer in time"}}
      end)

    for {%Indexer{} = indexer, answer} <- answers, do: record_search(indexer, answer)
    broadcast()

    results =
      for {source, {:ok, results}} <- answers, result <- results do
        case source do
          %Indexer{} = indexer ->
            %{
              result
              | indexer: indexer.name,
                indexer_id: indexer.id,
                indexer_priority: indexer.priority,
                quality: Quality.parse(result.title)
            }

          {:soulseek, _client} ->
            result
        end
      end
      |> Enum.uniq_by(&{&1.protocol, &1.info_hash || &1.guid})
      |> Enum.sort_by(&{-Quality.rank(&1.quality), -(&1.seeders || 0), &1.indexer_priority || 25})

    %{
      results: results,
      failed: for({source, {:error, message}} <- answers, do: {source_name(source), message})
    }
  end

  defp ask(%Indexer{kind: "prowlarr"} = indexer, config, terms),
    do: Prowlarr.search(config, indexer, terms)

  defp ask(%Indexer{} = indexer, _config, terms),
    do: Torznab.search(Indexer.endpoint(indexer), indexer.api_key, indexer, terms)

  defp ask({:soulseek, client}, _config, terms), do: Soulseek.search(client, terms)

  defp source_name(%Indexer{} = indexer), do: indexer
  defp source_name({:soulseek, _}), do: %{name: "Soulseek"}

  @doc "Whether Wanted's automatic searches ask Soulseek too (#131, decision 1). On unless switched off."
  def soulseek_automatic?, do: Settings.get("soulseek_automatic", true) != false

  def set_soulseek_automatic(%Scope{} = scope, on) when is_boolean(on) do
    with :ok <- Authorization.authorize(scope, :manage_settings),
         do: Settings.put("soulseek_automatic", on)
  end

  defp record_search(indexer, {:ok, _}) do
    if indexer.failures > 0 do
      indexer
      |> Ecto.Changeset.change(
        failures: 0,
        failing_since: nil,
        backoff_until: nil,
        last_error: nil
      )
      |> Repo.update!()
    end
  end

  defp record_search(indexer, {:error, message}) do
    now = DateTime.utc_now()
    minutes = Enum.at(@backoff_minutes, indexer.failures, List.last(@backoff_minutes))

    indexer
    |> Ecto.Changeset.change(
      failures: indexer.failures + 1,
      failing_since: indexer.failing_since || now,
      backoff_until: DateTime.add(now, minutes * 60),
      last_error: message
    )
    |> Repo.update!()
  end

  ## Grabbing

  @doc """
  Sends a result to the first enabled Download Client for its protocol,
  under Cantella's category, and starts watching it. `target` is what it
  was grabbed for (see `Download`), or `%{}`.
  """
  def grab(%Scope{} = scope, %Cantella.Acquisition.Result{} = result, target \\ %{}) do
    with :ok <- Authorization.authorize(scope, :edit_library),
         {:ok, client} <- client_for(result.protocol),
         {:ok, payload} <- payload(result),
         {:ok, ref} <- Client.module(client.kind).add(client, payload, result.title) do
      download =
        %Download{
          download_client_id: client.id,
          client_ref: ref,
          title: result.title,
          protocol: result.protocol,
          indexer:
            if(result.soulseek, do: "Soulseek: #{result.soulseek.username}", else: result.indexer),
          indexer_id: result.indexer_id,
          guid: result.guid,
          info_url: result.info_url,
          size: result.size,
          status: :queued,
          grabbed_by_id: scope.user.id
        }
        |> struct(Map.take(target, target_fields()))
        |> Repo.insert!(
          on_conflict: {:replace, [:status, :error, :progress, :updated_at]},
          conflict_target: [:download_client_id, :client_ref]
        )

      broadcast()
      queue_refresh()
      {:ok, download}
    end
  end

  defp target_fields,
    do:
      ~w(artist_id target_source target_type target_id target_title edition_type edition_id edition_title wanted_id automatic)a

  defp client_for(protocol) do
    from(c in DownloadClient, where: c.enabled, order_by: [c.priority, c.name])
    |> Repo.all()
    |> Enum.find(&(DownloadClient.protocol(&1.kind) == protocol))
    |> case do
      nil ->
        {:error,
         "There's no Download Client for #{protocol_name(protocol)}. Add one in Settings → Acquisition."}

      client ->
        {:ok, client}
    end
  end

  defp protocol_name("torrent"), do: "torrents"
  defp protocol_name("usenet"), do: "Usenet"
  defp protocol_name("soulseek"), do: "Soulseek"

  # A torrent's magnet link is enough when the indexer gives one with its
  # hash; otherwise the .torrent or .nzb comes through Prowlarr.
  defp payload(%{protocol: "torrent", magnet_url: "magnet:" <> _ = magnet}),
    do: {:ok, {:magnet, magnet}}

  # A Soulseek folder is its user's files, asked for from them.
  defp payload(%{soulseek: %{username: username, files: files}}),
    do: {:ok, {:soulseek, %{username: username, files: files}}}

  defp payload(result) do
    case Prowlarr.fetch(result.download_url) do
      {:ok, payload} -> {:ok, payload}
      {:error, message} -> {:error, "The download from #{result.indexer} #{message}."}
    end
  end

  ## Watching

  def queue_refresh, do: Oban.insert(Worker.new(%{"task" => "refresh"}))

  @doc """
  Asks each Download Client about Cantella's downloads in it, and updates
  them: progress, time left, finished (with where its files are) or
  failed. A download the client no longer has is marked removed.
  """
  def refresh do
    active = Download.active()

    # Downloads still in their client: those under way, and imported
    # torrents still seeding until it's time to take them out.
    downloads =
      Repo.all(
        from d in Download,
          where:
            not is_nil(d.download_client_id) and
              (d.status in ^active or
                 (d.status == :imported and d.protocol == "torrent" and is_nil(d.cleared_at))),
          preload: :download_client
      )

    downloads
    |> Enum.group_by(& &1.download_client)
    |> Enum.each(fn {client, downloads} ->
      case Client.module(client.kind).items(client) do
        {:ok, items} ->
          by_ref = Map.new(items, &{&1.ref, &1})
          Enum.each(downloads, &update_download(&1, client, item_for(client, &1, by_ref)))

        {:error, _message} ->
          # The client's health check says why; try again next time.
          :ok
      end
    end)

    if downloads != [], do: broadcast()
    :ok
  end

  # A Soulseek download can span batches: the first, and each retry.
  defp item_for(%DownloadClient{kind: "slskd"} = client, download, by_ref),
    do: Cantella.Acquisition.Clients.Slskd.combine(client, download.client_ref, by_ref)

  defp item_for(_client, download, by_ref), do: by_ref[download.client_ref]

  # A client can take a moment to list a download it was just given, so
  # one it has never listed is only given up on after a few minutes.
  @listing_grace 5 * 60

  defp update_download(%Download{status: :imported} = download, _client, item) do
    # Stopped by the client once its seeding goal is reached, or gone.
    if is_nil(item) or Map.get(item, :seeding_done, false),
      do: Cantella.Acquisition.Import.clear(download),
      else: download
  end

  defp update_download(download, client, nil) do
    if download.client_status != nil or
         DateTime.diff(DateTime.utc_now(), download.inserted_at) > @listing_grace,
       do: removed(download, client),
       else: download
  end

  defp update_download(download, client, item) do
    case Failures.verdict(download, client, item) do
      :ok -> follow(download, client, item)
      {:retry, files} -> Failures.retry(download, client, files)
      {:fail, reason} -> download |> follow(client, item) |> Failures.fail(reason)
    end
  end

  defp follow(download, client, item) do
    completed = item.status == :completed
    now = DateTime.utc_now()

    download
    |> Ecto.Changeset.change(
      status: item.status,
      progress: item.progress,
      size: item.size || download.size,
      size_left: item.size_left,
      eta_seconds: item.eta_seconds,
      client_status: item.client_status,
      error: item.error,
      remote_path: item.path || download.remote_path,
      local_path: DownloadClient.local_path(client, item.path) || download.local_path,
      completed_at: if(completed, do: download.completed_at || now),
      # When it last got further, for telling it's stalled.
      progress_at:
        if(item.progress > download.progress or is_nil(download.progress_at),
          do: now,
          else: download.progress_at
        )
    )
    |> Repo.update!()
    |> tap(fn updated -> if completed and item.status != :failed, do: queue_import(updated) end)
  end

  @doc "Queues checking and importing a finished Download (#120)."
  def queue_import(%Download{id: id}, release \\ nil) do
    %{"task" => "import", "download_id" => id}
    |> then(&if release, do: Map.put(&1, "release", release), else: &1)
    |> Worker.new()
    |> Oban.insert()
  end

  @doc "After a Scan's cataloguing: moves on Imports whose files are now in the library."
  def after_cataloguing do
    if Repo.exists?(from d in Download, where: d.status == :importing),
      do: Oban.insert(Worker.new(%{"task" => "continue_imports"}))

    :ok
  end

  defp removed(download, client) do
    download
    |> Ecto.Changeset.change(
      status: :removed,
      error: "#{DownloadClient.kind_name(client.kind)} doesn't have it any more."
    )
    |> Repo.update!()
  end

  @doc "Whether anything is being downloaded, so the queue is worth asking about."
  def watching?, do: Repo.exists?(from d in Download, where: d.status in ^Download.active())

  @doc "The Queue: everything not finished with, newest first."
  def queue(%Scope{} = scope) do
    with :ok <- Authorization.authorize(scope, :view_library) do
      {:ok,
       Repo.all(
         from d in Download,
           where: d.status not in ^Download.finished(),
           order_by: [desc: d.inserted_at],
           preload: [:download_client, :artist, :grabbed_by, :release, :storage_root]
       )}
    end
  end

  @doc "History: what was imported, ignored, failed or removed, latest first."
  def history(%Scope{} = scope, limit \\ 200) do
    with :ok <- Authorization.authorize(scope, :view_library) do
      {:ok,
       Repo.all(
         from d in Download,
           where: d.status in ^Download.finished(),
           order_by: [desc: d.updated_at],
           limit: ^limit,
           preload: [:download_client, :artist, :grabbed_by, :decided_by, :release, :storage_root]
       )}
    end
  end

  def get_download!(id),
    do:
      Download
      |> Repo.get!(id)
      |> Repo.preload([
        :download_client,
        :artist,
        :grabbed_by,
        :decided_by,
        :release,
        :storage_root
      ])

  @doc "Downloads waiting for an Editor, for Needs attention."
  def waiting do
    Repo.all(
      from d in Download, where: d.status == :waiting, order_by: d.updated_at, select: d.title
    )
  end

  @doc "Counts for the Overview's Downloads panel."
  def counts do
    Repo.all(from d in Download, group_by: d.status, select: {d.status, count()})
    |> Map.new()
  end
end
