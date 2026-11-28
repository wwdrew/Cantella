defmodule Cantella.Acquisition.Searching do
  @moduledoc false
  # Album and query search across indexers and Soulseek.

  alias Cantella.{Authorization, Repo, Settings}
  alias Cantella.Accounts.Scope
  alias Cantella.Acquisition.{DownloadClient, Indexer, Prowlarr, Quality, Soulseek, Torznab}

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
  def search(%Scope{} = scope, terms, opts \\ []) do
    with :ok <- Authorization.authorize(scope, :edit_library) do
      if not Cantella.Acquisition.indexers?() and Soulseek.client() == nil,
        do:
          {:error,
           "Connect Prowlarr or slskd, or add an indexer, in Settings → Acquisition first."},
        else: {:ok, search_indexers(terms, opts)}
    end
  end

  @doc """
  `search/2` without a User, for Wanted's automatic searches. `:feed`
  reads each indexer's feed of new uploads instead (Soulseek has none).
  Options: `automatic: true` asks Soulseek only when it's switched on for
  automatic searches; `only: :soulseek` asks nothing else. `progress` is
  a function told as it goes: `{:sources, [name]}` first, then for each
  source as it answers `{:source, name, answer, milliseconds, results}`,
  where `answer` is `{:ok, count}` or `{:error, message}` and `results`
  are ready to rank.
  """
  def search_indexers(terms, opts \\ []) do
    config = Cantella.Acquisition.prowlarr()
    now = DateTime.utc_now()

    indexers =
      if opts[:only] != :soulseek,
        do:
          Enum.filter(
            Cantella.Acquisition.indexers(),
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

    progress = opts[:progress] || fn _ -> :ok end
    progress.({:sources, Enum.map(sources, &source_name(&1).name)})

    answers =
      sources
      |> Task.async_stream(&ask_and_tell(&1, config, terms, progress),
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
    Cantella.Acquisition.broadcast()

    results =
      for({source, {:ok, results}} <- answers, result <- results, do: prepare(source, result))
      |> arrange()

    %{
      results: results,
      failed: for({source, {:error, message}} <- answers, do: {source_name(source), message})
    }
  end

  defp ask_and_tell(source, config, terms, progress) do
    started = System.monotonic_time(:millisecond)
    answer = ask(source, config, terms)
    took = System.monotonic_time(:millisecond) - started

    {summary, results} =
      case answer do
        {:ok, results} -> {{:ok, length(results)}, Enum.map(results, &prepare(source, &1))}
        {:error, _} = error -> {error, []}
      end

    progress.({:source, source_name(source).name, summary, took, results})
    {source, answer}
  end

  defp prepare(%Indexer{} = indexer, result) do
    %{
      result
      | indexer: indexer.name,
        indexer_id: indexer.id,
        indexer_priority: indexer.priority,
        quality: Quality.parse(result.title)
    }
  end

  defp prepare({:soulseek, _client}, result), do: result

  @doc "Results with duplicates left out, best quality first."
  def arrange(results) do
    results
    |> Enum.uniq_by(&{&1.protocol, &1.info_hash || &1.guid})
    |> Enum.sort_by(&{-Quality.rank(&1.quality), -(&1.seeders || 0), &1.indexer_priority || 25})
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
end
