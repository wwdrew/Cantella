defmodule Cantella.Naming do
  @moduledoc """
  Where a Track's Audio Files belong by their Naming Pattern (ADR-0010).
  Patterns use Picard's script syntax (`Naming.Pattern`) and get their
  values from the catalogue, so a name follows edits not yet written.

  Two values aren't Picard's: `%_verified%` is "1" for a Release with a
  rip log, and `%releasetype%` falls back to the linked MusicBrainz
  release's type when the file isn't tagged with one.

  Values can't add folders: a `/` in one becomes `_`. Every folder and file
  name is made safe on any system: `\\ : * ? " < > |` and control characters
  become `_`, leading dots (hidden files) too, trailing dots and spaces go,
  and names are shortened to 255 bytes. A path can never leave its Storage
  Root. The file keeps its own extension.
  """

  import Ecto.Changeset, only: [validate_change: 3]
  import Ecto.Query

  alias Cantella.{Authorization, Catalogue, ExternalLink, Repo, Settings, Tagging}
  alias Cantella.Accounts.Scope
  alias Cantella.Catalogue.{Release, Track}
  alias Cantella.Library.{AudioFile, StorageRoot}
  alias Cantella.Naming.Pattern
  alias Cantella.RipLogs.Log

  # Picard's default file naming script.
  @default """
  $if2(%albumartist%,%artist%)/
  $if(%albumartist%,%album%/,)
  $if($gt(%totaldiscs%,1),$num(%discnumber%,2)-,)
  $if($and(%albumartist%,%tracknumber%),$num(%tracknumber%,2) ,)
  $if(%_multiartist%,%artist% - ,)%title%
  """
  def default_pattern, do: String.trim(@default)

  @setting "naming_pattern"

  @doc "The library's Naming Pattern."
  def library_pattern, do: Settings.get(@setting) || default_pattern()

  @doc "Sets the library's Naming Pattern; blank goes back to Picard's default."
  def put_library_pattern(%Scope{} = scope, pattern) do
    pattern = String.trim(pattern || "")

    with :ok <- Authorization.authorize(scope, :manage_settings),
         {:ok, _} <- Pattern.parse(if(pattern == "", do: default_pattern(), else: pattern)) do
      Settings.put(@setting, if(pattern in ["", default_pattern()], do: nil, else: pattern))
    end
  end

  @doc "Sets a Storage Root's own Naming Pattern; blank uses the library's."
  def put_root_pattern(%Scope{} = scope, %StorageRoot{} = root, pattern) do
    with :ok <- Authorization.authorize(scope, :manage_settings) do
      pattern = String.trim(pattern || "")

      root
      |> StorageRoot.naming_changeset(%{
        naming_pattern: if(pattern == "", do: nil, else: pattern)
      })
      |> Repo.update()
    end
  end

  @doc """
  Sets a Release's own Naming Pattern, for names the library's pattern can't
  give it (a "(Custom Remaster)" folder, say); blank goes back to the
  Storage Root's. Returns the updated Release, or an error changeset when the
  pattern doesn't parse.
  """
  def put_release_pattern(%Scope{} = scope, %Cantella.Catalogue.Release{} = release, pattern) do
    with :ok <- Authorization.authorize(scope, :edit_library) do
      pattern = String.trim(pattern || "")

      release
      |> Ecto.Changeset.change(naming_pattern: if(pattern == "", do: nil, else: pattern))
      |> validate_pattern(:naming_pattern)
      |> Repo.update()
    end
  end

  @doc "The Naming Pattern files in `root` use."
  def pattern_for(%StorageRoot{naming_pattern: pattern}) when pattern not in [nil, ""],
    do: pattern

  def pattern_for(%StorageRoot{}), do: library_pattern()

  @doc "Adds an error to `field` of a changeset if it isn't a valid pattern."
  def validate_pattern(changeset, field) do
    validate_change(changeset, field, fn ^field, pattern ->
      case Pattern.parse(pattern) do
        {:ok, _} -> []
        {:error, message} -> [{field, message}]
      end
    end)
  end

  @doc """
  `release` with what its names need from beyond it read once, before
  naming many of its files.
  """
  def prepare(%Release{} = release), do: %{release | naming_facts: facts(release)}

  # A Release not in the library yet has neither.
  defp facts(%{id: nil}),
    do: %{verified: false, release_type: nil, catalog_numbers: [], boxed_number: :not_boxed}

  defp facts(%{id: id} = release) do
    %{
      boxed_number: boxed_number(release),
      # Each disc's own number, as confirmed, in disc order: a folder shows all
      # of them (the tags carry only the disc's own).
      catalog_numbers:
        Repo.all(
          from d in Cantella.Catalogue.ReleaseDisc,
            where: d.release_id == ^id and not is_nil(d.catalog_number),
            order_by: d.number,
            select: d.catalog_number
        )
        |> Enum.uniq(),
      verified: Repo.exists?(from l in Log, where: l.release_id == ^id),
      release_type:
        Repo.one(
          from l in ExternalLink,
            where: l.subject_type == "release" and l.subject_id == ^id,
            where: l.source == "musicbrainz" and l.status == :linked,
            select: fragment("?->'facts'->>'release_type'", l.details)
        )
    }
  end

  # A Release whose discs have numbers of their own is named by all of them.
  # An album in a box set carries the box's number on its tags, but the box's
  # folder is the one named by it: the album's own folder takes the album's own
  # number, or none when it has none we know of.
  defp folder_catalog_number(release, facts) do
    case {Map.get(facts, :catalog_numbers, []), Map.get(facts, :boxed_number, :not_boxed)} do
      {[_, _ | _] = numbers, _} -> Enum.join(numbers, " ／ ")
      {_, {:own, number}} -> number
      _ -> release.catalog_number
    end
  end

  # `{:own, number | nil}` for an album that wears its box's number; the album's
  # own is the one from its own MusicBrainz release, never the box's.
  defp boxed_number(%{box_set_id: nil}), do: :not_boxed

  defp boxed_number(%{box_set_id: box_id, catalog_number: number} = release) do
    case Cantella.BoxSets.Numbers.confirmed(release.id) do
      {:ok, own} ->
        {:own, own}

      :unconfirmed ->
        box = Repo.get(Cantella.BoxSets.BoxSet, box_id)

        if box &&
             Cantella.BoxSets.Numbers.same_number?(
               number,
               box.catalog_number || (box.facts || %{})["catalog_number"]
             ),
           do: {:own, own_number(release, box)},
           else: :not_boxed
    end
  end

  # The number of the album's own MusicBrainz release, never the box's.
  defp own_number(release, box) do
    Repo.all(
      from l in ExternalLink,
        where: l.subject_type == "release" and l.subject_id == ^release.id,
        where: l.source == "musicbrainz" and l.status == :linked,
        where: l.external_id != ^(box.external_id || ""),
        select: fragment("?->'facts'->>'catalog_number'", l.details)
    )
    |> Enum.find(&(&1 not in [nil, ""]))
  end

  @doc """
  The variables for one Audio File of a Track on a Release, named as in
  Picard. `release` needs its Tracks (with artists) and artist preloaded.
  """
  def variables(release, track, file) do
    values = Tagging.file_values(file)
    facts = release.naming_facts || facts(release)
    album_artist = release.artist
    track_artist = track.artist || album_artist
    on_disc = Enum.filter(release.tracks, &(&1.disc_number == track.disc_number))

    %{
      "album" => release.title,
      "albumartist" => album_artist && album_artist.name,
      "albumartistsort" => album_artist && (album_artist.sort_name || album_artist.name),
      "artist" => track_artist && track_artist.name,
      "artistsort" => track_artist && (track_artist.sort_name || track_artist.name),
      "title" => track.title,
      "date" => release.date,
      "originaldate" => values.original_date,
      "originalyear" => values.original_date && String.slice(values.original_date, 0, 4),
      "genre" => List.first(values.genre || []),
      "compilation" => if(release.compilation, do: "1"),
      "tracknumber" => track.track_number,
      "totaltracks" => length(on_disc),
      "discnumber" => track.disc_number,
      "totaldiscs" => release.tracks |> Enum.map(& &1.disc_number) |> Enum.uniq() |> length(),
      "label" => release.label,
      "catalognumber" => folder_catalog_number(release, facts),
      "barcode" => release.barcode,
      "media" => release.media,
      "releasecountry" => release.country,
      "releasetype" => values.release_type || facts.release_type,
      "_verified" => if(facts.verified, do: "1"),
      "releasestatus" => values.release_status,
      "language" => values.language,
      "script" => values.script,
      "discsubtitle" => values.discsubtitle,
      "comment" => values.comment,
      "musicbrainz_albumid" => release.musicbrainz_id,
      "_multiartist" =>
        if(release.tracks |> Enum.map(& &1.artist_id) |> Enum.uniq() |> length() > 1, do: "1"),
      "_extension" => extension(file),
      "_filename" => Path.basename(file.relative_path, Path.extname(file.relative_path)),
      "_bitrate" => file.bitrate && div(file.bitrate, 1000),
      "_bits_per_sample" => file.bit_depth,
      "_sample_rate" => file.sample_rate,
      "_channels" => file.channels,
      "_length" => file.duration_ms && length_text(file.duration_ms)
    }
    |> Map.new(fn {name, value} -> {name, value && no_folders(to_string(value))} end)
  end

  @doc """
  The path (relative to its Storage Root) that `pattern` gives a file with
  `vars`, keeping `extension` (e.g. ".flac"), or why there isn't one.
  """
  def path(pattern, vars, extension) when is_binary(pattern) do
    with {:ok, nodes} <- Pattern.parse(pattern), do: path(nodes, vars, extension)
  end

  def path(nodes, vars, extension) when is_list(nodes) do
    parts =
      nodes
      |> Pattern.render(vars)
      |> String.split("/")
      |> Enum.map(&safe/1)
      |> Enum.reject(&(&1 == ""))

    case parts do
      [] ->
        {:error, "The pattern gives this file an empty name"}

      parts ->
        {folders, [name]} = Enum.split(parts, -1)
        folders = Enum.map(folders, &shorten(&1, 255))
        name = shorten(name, 255 - byte_size(extension)) <> extension
        {:ok, Path.join(folders ++ [name])}
    end
  end

  @doc """
  A few Audio Files from the library to preview a pattern on: one from a
  multi-disc Release, one from a compilation and a couple of others, each
  as `%{release, track, file}`. `:storage_root_id` keeps to one root.
  """
  def samples(%Scope{} = scope, opts \\ []) do
    root_id = opts[:storage_root_id]

    # The first present file of each Release, in title order.
    firsts =
      from f in AudioFile,
        join: t in Track,
        on: t.id == f.track_id,
        join: r in Release,
        on: r.id == t.release_id,
        where: is_nil(f.missing_since),
        distinct: [asc: r.title, asc: r.id],
        order_by: [t.disc_number, t.track_number, f.relative_path]

    firsts = if root_id, do: where(firsts, [f], f.storage_root_id == ^root_id), else: firsts

    picks =
      [
        Repo.one(firsts |> where([f, t, r], t.disc_number > 1) |> limit(1)),
        Repo.one(firsts |> where([f, t, r], r.compilation) |> limit(1)),
        Repo.all(limit(firsts, 4))
      ]
      |> List.flatten()
      |> Enum.reject(&is_nil/1)

    # One file per Release, at most four.
    picks
    |> Enum.map(&{&1, Repo.get!(Track, &1.track_id).release_id})
    |> Enum.uniq_by(&elem(&1, 1))
    |> Enum.take(4)
    |> Enum.map(fn {file, release_id} ->
      {:ok, release} = Catalogue.get_release(scope, release_id)
      track = Enum.find(release.tracks, &(&1.id == file.track_id))
      %{release: prepare(release), track: track, file: file}
    end)
  end

  @doc "What `pattern` names each sample, as `{sample, {:ok, path} | {:error, message}}`."
  def preview(pattern, samples) do
    case Pattern.parse(pattern) do
      {:ok, nodes} ->
        Enum.map(samples, fn %{release: r, track: t, file: f} = sample ->
          {sample, path(nodes, variables(r, t, f), Path.extname(f.relative_path))}
        end)

      {:error, _} = error ->
        Enum.map(samples, &{&1, error})
    end
  end

  defp extension(file), do: file.relative_path |> Path.extname() |> String.trim_leading(".")

  defp no_folders(value), do: String.replace(value, ["/", "\\"], "_")

  # One folder or file name, safe everywhere: no reserved or control
  # characters, no trailing dots or spaces (so "." and ".." vanish), and
  # not hidden.
  defp safe(name) do
    name
    |> String.replace(~r/[\\:*?"<>|\x00-\x1f]/u, "_")
    |> String.trim()
    |> String.replace(~r/[. ]+$/, "")
    |> String.replace(~r/^\.+/, &String.duplicate("_", String.length(&1)))
  end

  # The longest start of `name` within `bytes`, never splitting a character.
  defp shorten(name, bytes) when byte_size(name) <= bytes, do: name

  defp shorten(name, bytes) do
    name
    |> String.graphemes()
    |> Enum.reduce_while("", fn g, acc ->
      if byte_size(acc <> g) <= bytes, do: {:cont, acc <> g}, else: {:halt, acc}
    end)
    |> String.trim_trailing()
    |> String.replace(~r/[. ]+$/, "")
  end

  defp length_text(ms) do
    seconds = div(ms, 1000)
    "#{div(seconds, 60)}:#{seconds |> rem(60) |> to_string() |> String.pad_leading(2, "0")}"
  end
end
