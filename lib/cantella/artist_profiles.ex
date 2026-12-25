defmodule Cantella.ArtistProfiles do
  @moduledoc """
  An Artist's photo, summary and facts, from sources that need no key:
  MusicBrainz (kind, country, dates, genres, and the link to Wikidata),
  Wikipedia (the summary), Wikimedia Commons (a photo, with its credit and
  licence) and Deezer (a picture when Commons has none).

  Only an Artist MusicBrainz links gets answers, and Deezer only through
  the Deezer page MusicBrainz itself lists for them, so a namesake is
  never mistaken for them. An Artist with nothing to go on gets no photo
  rather than a guess. Nothing
  here touches a file. Looked at again each month, and when the Artist's
  MusicBrainz link changes.
  """

  import Ecto.Query

  alias Cantella.{Authorization, MusicBrainz, Repo, Settings, SourceStatus}
  alias Cantella.Accounts.Scope
  alias Cantella.ArtistProfiles.{Profile, Wikimedia}
  alias Cantella.Discover.Similar
  alias Cantella.Catalogue.{Artist, Release}

  @setting "artist_profiles_enabled"
  @status "artist_profiles_status"
  @topic "artist_profiles"
  @months 30
  @batch 25

  @none %{
    photo_hash: nil,
    photo_source: nil,
    photo_credit: nil,
    photo_license: nil,
    photo_page_url: nil
  }

  @spec subscribe() :: :ok | {:error, term()}
  def subscribe, do: Cantella.Events.subscribe(@topic)

  @doc false
  def broadcast, do: Cantella.Events.broadcast(@topic, {:artist_profiles, :changed})

  @doc "Whether Cantella asks for artist photos and summaries."
  @spec enabled?() :: boolean()
  def enabled?, do: Settings.get(@setting, true)

  @doc "Turns it on or off."
  @spec set_enabled(Scope.t(), boolean()) :: :ok | {:error, :unauthorized}
  def set_enabled(%Scope{} = scope, enabled?) when is_boolean(enabled?) do
    with :ok <- Authorization.authorize(scope, :manage_settings) do
      Settings.put(@setting, enabled?)
      broadcast()
    end
  end

  @doc "The connection as last seen: `%{enabled, last_ok_at, failing_since}`."
  @spec status() :: map()
  def status, do: Map.put(SourceStatus.get(@status), :enabled, enabled?())

  ## Reading

  @doc "An Artist's profile, or nil."
  @spec get(Ecto.UUID.t()) :: Profile.t() | nil
  def get(artist_id), do: Repo.get_by(Profile, artist_id: artist_id)

  @doc """
  The Artist whose profile lists this one's name as another name for them
  (Pacifier, for Shihad), when this Artist has no albums of its own; else nil.
  Names are compared as the catalogue does, ignoring case and punctuation.
  """
  @spec main_artist_of(Artist.t()) :: Ecto.UUID.t() | nil
  def main_artist_of(%Artist{id: id, name: name}) do
    key = Cantella.Catalogue.key(name)

    Repo.all(
      from p in Profile,
        where: p.artist_id != ^id and fragment("jsonb_typeof(?->'aliases') = 'array'", p.facts),
        select: {p.artist_id, p.facts}
    )
    |> Enum.find_value(fn {artist_id, facts} ->
      if Enum.any?(facts["aliases"], &(Cantella.Catalogue.key(&1) == key)), do: artist_id
    end)
  end

  @doc """
  For each of these Artists that `main_artist_of/1` would send elsewhere
  by name, the name of the Artist they're another name for:
  `%{artist_id => %{id, name, aliases}}`. One look at the profiles,
  however many are asked.
  """
  @spec main_names([Artist.t()]) :: %{
          Ecto.UUID.t() => %{id: Ecto.UUID.t(), name: String.t(), aliases: [String.t()]}
        }
  def main_names(artists) do
    profiles =
      Repo.all(
        from p in Profile,
          join: a in Artist,
          on: a.id == p.artist_id,
          where: fragment("jsonb_typeof(?->'aliases') = 'array'", p.facts),
          select: {p.artist_id, a.name, p.facts["aliases"]}
      )

    for artist <- artists,
        key = Cantella.Catalogue.key(artist.name),
        {id, name, aliases} <- profiles,
        id != artist.id,
        Enum.any?(aliases, &(Cantella.Catalogue.key(&1) == key)),
        into: %{},
        do: {artist.id, %{id: id, name: name, aliases: aliases}}
  end

  @doc "The stored photos of these Artists, `%{artist_id => hash}`."
  @spec photos([Ecto.UUID.t()]) :: %{Ecto.UUID.t() => String.t()}
  def photos(artist_ids) do
    Repo.all(
      from p in Profile,
        where: p.artist_id in ^artist_ids and not is_nil(p.photo_hash),
        select: {p.artist_id, p.photo_hash}
    )
    |> Map.new()
  end

  ## Fetching

  @doc """
  Looks an Artist up again and keeps the answer: `{:ok, profile}`, or
  `{:error, :unavailable}` when a source isn't answering (nothing is kept,
  so it's tried again).
  """
  @spec refresh(Ecto.UUID.t()) :: {:ok, Profile.t()} | {:error, :not_found | :unavailable}
  def refresh(artist_id) do
    case Repo.get(Artist, artist_id) do
      nil -> {:error, :not_found}
      artist -> artist |> fetch() |> record()
    end
  end

  defp record({:ok, _} = result) do
    status_ok()
    broadcast()
    result
  end

  defp record(error) do
    SourceStatus.record(@status, error, &broadcast/0)
    error
  end

  defp status_ok, do: SourceStatus.record(@status, :ok, &broadcast/0)

  defp fetch(artist) do
    link = MusicBrainz.linked("artist", artist.id)

    by_hand? = match?(%Profile{photo_by_hand: true}, get(artist.id))

    with {:ok, mb} <- musicbrainz(link, artist.name),
         {:ok, wiki} <- wikipedia(mb.wikidata_id),
         {:ok, photo} <- if(by_hand?, do: {:ok, %{}}, else: photo(wiki.photo_file, mb.deezer_id)) do
      attrs =
        %{
          artist_id: artist.id,
          musicbrainz_id: link && link.external_id,
          wikidata_id: mb.wikidata_id,
          summary: wiki.summary && wiki.summary.text,
          summary_url: wiki.summary && wiki.summary.url,
          facts: mb.facts,
          checked_at: DateTime.utc_now(:second)
        }
        |> Map.merge(photo)

      {:ok,
       Repo.insert!(struct(Profile, attrs),
         on_conflict:
           {:replace_all_except,
            [:id, :artist_id, :inserted_at, :photo_by_hand] ++
              if(by_hand?, do: Map.keys(@none), else: [])},
         conflict_target: :artist_id,
         returning: true
       )}
    end
  end

  defp musicbrainz(nil, _name), do: {:ok, %{wikidata_id: nil, deezer_id: nil, facts: %{}}}

  defp musicbrainz(%{external_id: mbid}, name) do
    case MusicBrainz.get("/artist/#{mbid}", inc: "url-rels+genres+aliases") do
      {:ok, found} ->
        {:ok,
         %{
           wikidata_id: Wikimedia.wikidata_id(found["relations"]),
           deezer_id: found["relations"] |> Kernel.||([]) |> Similar.links() |> Map.get(:deezer),
           facts: facts(found, name)
         }}

      {:error, :not_found} ->
        {:ok, %{wikidata_id: nil, deezer_id: nil, facts: %{}}}

      error ->
        error
    end
  end

  # `name` is what the Artist is called here (from the tags). When MusicBrainz
  # calls them something else now, that's kept as `"now"`, and `"aliases"`
  # starts with the name used here; otherwise it's their other names.
  defp facts(found, name) do
    span = found["life-span"] || %{}

    genres =
      for %{"name" => name} <- Enum.sort_by(found["genres"] || [], &(-(&1["count"] || 0))),
          do: name

    now = found["name"]
    now = if now && Cantella.Discogs.name_key(now) != Cantella.Discogs.name_key(name), do: now

    keys = [Cantella.Discogs.name_key(name), now && Cantella.Discogs.name_key(now)]

    others =
      for(%{"name" => alias_name} <- found["aliases"] || [], do: alias_name)
      |> Enum.uniq_by(&Cantella.Discogs.name_key/1)
      |> Enum.reject(&(Cantella.Discogs.name_key(&1) in keys))

    # Called something else now, the name used here is one of their names too.
    others = if now, do: [name | others], else: others

    %{
      "now" => now,
      "aliases" => Enum.take(others, 8),
      "type" => found["type"],
      "country" => get_in(found, ["area", "name"]),
      "begin" => span["begin"],
      "end" => span["end"],
      "ended" => span["ended"] == true,
      "note" => blank(found["disambiguation"]),
      "genres" => Enum.take(genres, 6)
    }
    |> Map.reject(fn {_k, v} -> v in [nil, "", [], false] end)
  end

  defp blank(""), do: nil
  defp blank(value), do: value

  defp wikipedia(nil), do: {:ok, %{photo_file: nil, summary: nil}}

  defp wikipedia(id) do
    case Wikimedia.entity(id) do
      {:ok, %{photo: file, wikipedia: title}} ->
        case title && Wikimedia.summary(title) do
          {:ok, summary} -> {:ok, %{photo_file: file, summary: summary}}
          {:error, :unavailable} -> {:error, :unavailable}
          _ -> {:ok, %{photo_file: file, summary: nil}}
        end

      {:error, :not_found} ->
        {:ok, %{photo_file: nil, summary: nil}}

      error ->
        error
    end
  end

  defp photo(file, deezer_id) do
    with {:commons, file} when is_binary(file) <- {:commons, file},
         {:ok, found} <- Wikimedia.photo(file),
         hash when is_binary(hash) <- Cantella.Catalogue.Artwork.store(found.bytes) do
      {:ok,
       %{
         @none
         | photo_hash: hash,
           photo_source: "Wikimedia Commons",
           photo_credit: found.credit,
           photo_license: found.license,
           photo_page_url: found.page
       }}
    else
      {:error, :unavailable} -> {:error, :unavailable}
      _ -> deezer(deezer_id)
    end
  end

  defp deezer(nil), do: {:ok, @none}

  defp deezer(id) do
    with true <- Cantella.Deezer.enabled?(),
         {:ok, %{"picture_xl" => url}} when is_binary(url) <-
           Cantella.Deezer.Client.get("/artist/#{id}"),
         {:ok, bytes} <- Cantella.Artwork.Client.download(url),
         hash when is_binary(hash) <- Cantella.Catalogue.Artwork.store(bytes) do
      {:ok, %{@none | photo_hash: hash, photo_source: "Deezer"}}
    else
      {:error, :unavailable} -> {:error, :unavailable}
      _ -> {:ok, @none}
    end
  end

  ## Choosing the photo

  @doc """
  Takes the photo off an Artist and keeps it off: looking them up again
  leaves it empty. Only Cantella's own record changes; no file is touched.
  """
  @spec remove_photo(Scope.t(), Ecto.UUID.t()) :: :ok | {:error, :unauthorized | :not_found}
  def remove_photo(%Scope{} = scope, artist_id), do: put_photo(scope, artist_id, @none)

  @doc """
  Uses this picture (the bytes of an image) as the Artist's photo, and keeps
  it through later look-ups. `credit` says where it came from, if known.
  """
  @spec set_photo(Scope.t(), Ecto.UUID.t(), binary(), keyword()) ::
          :ok | {:error, :unauthorized | :not_found | :unreadable}
  def set_photo(%Scope{} = scope, artist_id, bytes, opts \\ []) when is_binary(bytes) do
    with :ok <- Authorization.authorize(scope, :edit_library),
         hash when is_binary(hash) <- Cantella.Catalogue.Artwork.store(bytes) do
      put_photo(scope, artist_id, %{
        @none
        | photo_hash: hash,
          photo_source: opts[:source] || "Added by you",
          photo_credit: opts[:credit],
          photo_license: opts[:license],
          photo_page_url: opts[:page]
      })
    else
      nil -> {:error, :unreadable}
      error -> error
    end
  end

  @doc "Uses the picture at a web address as the Artist's photo."
  @spec set_photo_from_url(Scope.t(), Ecto.UUID.t(), String.t()) ::
          :ok | {:error, :unauthorized | :not_found | :unreadable | :unavailable}
  def set_photo_from_url(%Scope{} = scope, artist_id, url) when is_binary(url) do
    with :ok <- Authorization.authorize(scope, :edit_library),
         {:ok, %URI{scheme: scheme, host: host}} when scheme in ["http", "https"] and host != nil <-
           {:ok, URI.parse(String.trim(url))},
         {:ok, bytes} <- Cantella.Artwork.Client.download(String.trim(url)) do
      set_photo(scope, artist_id, bytes, page: String.trim(url))
    else
      {:ok, _bad_url} -> {:error, :unreadable}
      {:error, :not_found} -> {:error, :unreadable}
      error -> error
    end
  end

  @doc """
  Pictures to choose from for an Artist, by name: Deezer artists and Commons
  files, `[%{source, label, thumb, ...}]`. A source that isn't answering is
  left out.
  """
  @spec candidates(Scope.t(), Ecto.UUID.t()) ::
          {:ok, [map()]} | {:error, :unauthorized | :not_found}
  def candidates(%Scope{} = scope, artist_id) do
    with :ok <- Authorization.authorize(scope, :edit_library),
         %Artist{name: name} <- Repo.get(Artist, artist_id) do
      {:ok, deezer_candidates(name) ++ commons_candidates(name)}
    else
      nil -> {:error, :not_found}
      error -> error
    end
  end

  defp deezer_candidates(name) do
    with true <- Cantella.Deezer.enabled?(),
         {:ok, %{"data" => found}} when is_list(found) <-
           Cantella.Deezer.Client.get("/search/artist", q: name, limit: 6) do
      for %{"picture_xl" => url, "picture_medium" => thumb, "name" => label} = artist <- found,
          is_binary(url),
          not String.contains?(url, "/images/artist//"),
          do: %{
            source: "Deezer",
            label: label,
            thumb: thumb || url,
            url: url,
            page: artist["link"]
          }
    else
      _ -> []
    end
  end

  defp commons_candidates(name) do
    case Wikimedia.search(name) do
      {:ok, found} ->
        Enum.map(found, &Map.merge(&1, %{source: "Wikimedia Commons", label: &1.file}))

      _ ->
        []
    end
  end

  @doc """
  Uses one of the pictures `candidates/2` offered. The source is looked at
  again for the full picture (and, for Commons, its credit and licence).
  """
  @spec choose_candidate(Scope.t(), Ecto.UUID.t(), map()) ::
          :ok | {:error, :unauthorized | :not_found | :unreadable | :unavailable}
  def choose_candidate(%Scope{} = scope, artist_id, %{source: "Deezer", url: url} = candidate) do
    with :ok <- Authorization.authorize(scope, :edit_library),
         {:ok, bytes} <- Cantella.Artwork.Client.download(url) do
      set_photo(scope, artist_id, bytes, source: "Deezer", page: candidate[:page])
    else
      {:error, :not_found} -> {:error, :unreadable}
      error -> error
    end
  end

  def choose_candidate(
        %Scope{} = scope,
        artist_id,
        %{source: "Wikimedia Commons", file: file}
      ) do
    with :ok <- Authorization.authorize(scope, :edit_library),
         {:ok, found} <- Wikimedia.photo(file) do
      set_photo(scope, artist_id, found.bytes,
        source: "Wikimedia Commons",
        credit: found.credit,
        license: found.license,
        page: found.page
      )
    else
      {:error, :not_found} -> {:error, :unreadable}
      error -> error
    end
  end

  @doc """
  Goes back to the photo Cantella finds itself: the hand-chosen one is
  dropped and the Artist is looked up again.
  """
  @spec use_found_photo(Scope.t(), Ecto.UUID.t()) :: :ok | {:error, :unauthorized | :not_found}
  def use_found_photo(%Scope{} = scope, artist_id) do
    with :ok <- Authorization.authorize(scope, :edit_library),
         %Profile{} = profile <- get(artist_id) do
      profile
      |> Ecto.Changeset.change(Map.put(@none, :photo_by_hand, false))
      |> Repo.update!()

      Oban.insert(Cantella.ArtistProfiles.Worker.new(%{"artist_id" => artist_id}))
      broadcast()
    else
      nil -> {:error, :not_found}
      error -> error
    end
  end

  # A profile with only the photo set is made when there is none yet, dated
  # long ago so the next look-up fills in the rest.
  defp put_photo(scope, artist_id, photo) do
    with :ok <- Authorization.authorize(scope, :edit_library),
         %Artist{} <- Repo.get(Artist, artist_id) do
      attrs = Map.put(photo, :photo_by_hand, true)

      case get(artist_id) do
        nil ->
          Repo.insert!(
            struct(
              Profile,
              Map.merge(attrs, %{artist_id: artist_id, checked_at: ~U[1970-01-01 00:00:00Z]})
            )
          )

          Oban.insert(Cantella.ArtistProfiles.Worker.new(%{"artist_id" => artist_id}))

        profile ->
          profile |> Ecto.Changeset.change(attrs) |> Repo.update!()
      end

      broadcast()
    else
      nil -> {:error, :not_found}
      error -> error
    end
  end

  ## Keeping up

  @doc "Queues the Artists in the library with no profile, an old one, or a new MusicBrainz link."
  @spec queue_due() :: non_neg_integer()
  def queue_due do
    if enabled?() do
      cutoff = DateTime.add(DateTime.utc_now(), -@months * 86_400)

      ids =
        Repo.all(
          from a in Artist,
            as: :a,
            left_join: p in Profile,
            on: p.artist_id == a.id,
            left_join: l in Cantella.ExternalLink,
            on:
              l.subject_id == a.id and l.subject_type == "artist" and l.source == "musicbrainz" and
                l.status == :linked,
            where: exists(from r in Release, where: r.artist_id == parent_as(:a).id),
            where:
              is_nil(p.id) or p.checked_at < ^cutoff or
                fragment("? IS DISTINCT FROM ?", p.musicbrainz_id, l.external_id),
            order_by: [asc_nulls_first: p.checked_at],
            limit: @batch,
            select: a.id
        )

      Oban.insert_all(Enum.map(ids, &Cantella.ArtistProfiles.Worker.new(%{"artist_id" => &1})))
      length(ids)
    else
      0
    end
  end
end
