defmodule Cantella.Acquisition.Rules do
  @moduledoc """
  Download Rules (#121, decision 6): whether a result may be grabbed, and
  which is best, as Lidarr decides. A result must be a quality its
  Quality Profile accepts, have one of its Release Profile's required
  words (when it has any) and none of its ignored ones. Results that
  pass are ranked by the Quality Profile's order, then preferred words,
  then seeders, then the indexer's priority; for one edition, a result
  naming its catalogue number ranks first among equals.

  Profiles are set for the library and can be overridden per Artist; the
  most specific wins.
  """

  import Ecto.Query

  alias Cantella.{Authorization, Repo, Settings}
  alias Cantella.Accounts.Scope

  alias Cantella.Acquisition.{
    ArtistSetting,
    MetadataProfile,
    Quality,
    QualityProfile,
    ReleaseProfile
  }

  # Every quality, best first.
  @qualities ~w(flac_24 flac alac wav mp3_320 mp3_v0 mp3_256 mp3_v2 mp3_192 mp3 aac opus ogg unknown)
  def qualities, do: @qualities

  @names %{
    "flac_24" => "FLAC 24-bit",
    "flac" => "FLAC",
    "alac" => "ALAC",
    "wav" => "WAV",
    "mp3_320" => "MP3 320",
    "mp3_v0" => "MP3 V0",
    "mp3_256" => "MP3 256",
    "mp3_v2" => "MP3 V2",
    "mp3_192" => "MP3 192",
    "mp3" => "MP3, other bitrates",
    "aac" => "AAC",
    "opus" => "Opus",
    "ogg" => "Ogg Vorbis",
    "unknown" => "Not said"
  }
  def quality_name(key), do: Map.get(@names, key, key)

  @doc "The quality key a parsed title has."
  def quality_key(%{format: nil}), do: "unknown"
  def quality_key(%{format: :flac, bits: 24}), do: "flac_24"
  def quality_key(%{format: :mp3, bitrate: nil}), do: "mp3"
  def quality_key(%{format: :mp3, bitrate: rate}), do: "mp3_" <> String.downcase(rate)
  def quality_key(%{format: format}), do: to_string(format)

  ## Which profiles apply

  @doc "The profiles for an Artist (or the library, for nil): `%{quality, release, metadata}`."
  def profiles(artist_id) do
    setting = artist_id && Repo.get(ArtistSetting, artist_id)

    %{
      quality: pick(QualityProfile, setting && setting.quality_profile_id, "quality_profile_id"),
      release: pick(ReleaseProfile, setting && setting.release_profile_id, "release_profile_id"),
      metadata:
        pick(MetadataProfile, setting && setting.metadata_profile_id, "metadata_profile_id")
    }
  end

  defp pick(schema, own, setting) do
    (own && Repo.get(schema, own)) || library(schema, setting)
  end

  @doc "The library's profile of a kind: the one set, else the first made."
  def library(schema, setting) do
    (Settings.get(setting) && Repo.get(schema, Settings.get(setting))) ||
      Repo.one(from p in schema, order_by: p.inserted_at, limit: 1)
  end

  ## Managing profiles

  @kinds %{
    quality: {QualityProfile, "quality_profile_id"},
    release: {ReleaseProfile, "release_profile_id"},
    metadata: {MetadataProfile, "metadata_profile_id"}
  }

  @doc "Every profile of a kind (`:quality`, `:release`, `:metadata`), by name."
  def list(kind) do
    {schema, _} = Map.fetch!(@kinds, kind)
    Repo.all(from p in schema, order_by: p.name)
  end

  def get!(kind, id), do: Repo.get!(elem(Map.fetch!(@kinds, kind), 0), id)

  def new(kind), do: struct(elem(Map.fetch!(@kinds, kind), 0))

  def change(%schema{} = profile, attrs \\ %{}), do: schema.changeset(profile, attrs)

  def save(%Scope{} = scope, %schema{} = profile, attrs) do
    with :ok <- Authorization.authorize(scope, :manage_settings) do
      profile |> schema.changeset(attrs) |> Repo.insert_or_update()
    end
  end

  @doc "Deletes a profile, unless it's the library's only one of its kind."
  def delete(%Scope{} = scope, %schema{} = profile) do
    with :ok <- Authorization.authorize(scope, :manage_settings) do
      if Repo.aggregate(schema, :count) > 1 do
        Repo.delete!(profile)
        :ok
      else
        {:error, "The library needs at least one."}
      end
    end
  end

  @doc "Sets the library's profile of a kind."
  def set_library(%Scope{} = scope, kind, id) do
    with :ok <- Authorization.authorize(scope, :manage_settings) do
      {_schema, setting} = Map.fetch!(@kinds, kind)
      Settings.put(setting, id)
    end
  end

  @doc "The library's profile of a kind."
  def library(kind) when is_atom(kind) do
    {schema, setting} = Map.fetch!(@kinds, kind)
    library(schema, setting)
  end

  ## Judging results

  @doc """
  Each result judged against the profiles: `%{result, ok, reasons,
  rank}` best first, those that pass before those that don't. `edition`
  is the wanted edition's title, or nil.
  """
  def judge(results, profiles, edition \\ nil) do
    results
    |> Enum.map(&judge_one(&1, profiles, edition))
    |> Enum.sort_by(&{not &1.ok, &1.rank})
  end

  defp judge_one(result, %{quality: quality, release: release}, edition) do
    title = normal(result.title)
    key = quality_key(result.quality || Quality.parse(result.title))
    accepted = (quality && quality.qualities) || @qualities
    ignored = release && Enum.find(release.ignored, &has?(title, &1))

    reasons =
      [
        key not in accepted && "#{quality_name(key)} isn't in the #{quality.name} profile",
        release && release.required != [] && not Enum.any?(release.required, &has?(title, &1)) &&
          "has none of #{Enum.map_join(release.required, ", ", &"“#{&1}”")}",
        ignored && "has “#{ignored}”"
      ]
      |> Enum.filter(& &1)

    preferred =
      if release,
        do:
          release.preferred
          |> Enum.filter(&has?(title, &1["term"]))
          |> Enum.map(&(&1["score"] || 0))
          |> Enum.sum(),
        else: 0

    position = Enum.find_index(accepted, &(&1 == key)) || length(@qualities)

    %{
      result: result,
      quality: key,
      ok: reasons == [],
      reasons: reasons,
      score: preferred,
      rank:
        {position, -edition_bonus(title, edition), -preferred, -(result.seeders || 0),
         result.indexer_priority || 25}
    }
  end

  # Ranked up for naming the wanted edition's catalogue number.
  defp edition_bonus(_title, nil), do: 0

  defp edition_bonus(title, edition) do
    catalogue_numbers =
      Regex.scan(~r/\b[a-z]{2,}[\s-]?\d{2,}[a-z]*\b/, normal(edition)) |> List.flatten()

    if Enum.any?(catalogue_numbers, &has?(title, &1)), do: 1, else: 0
  end

  defp has?(title, term) when is_binary(term) and term != "" do
    String.contains?(" " <> squash(title) <> " ", " " <> squash(normal(term)) <> " ")
  end

  defp has?(_title, _term), do: false

  defp normal(text),
    do: text |> String.downcase() |> String.replace(~r/[^\p{L}\p{N}]+/u, " ") |> String.trim()

  defp squash(text), do: String.replace(text, ~r/\s+/, " ")

  @doc "Whether a quality key is at or past a profile's cutoff."
  def cutoff_met?(%QualityProfile{qualities: qualities, cutoff: cutoff}, key) do
    case {Enum.find_index(qualities, &(&1 == key)), Enum.find_index(qualities, &(&1 == cutoff))} do
      {nil, _} -> false
      {i, c} -> i <= c
    end
  end
end
