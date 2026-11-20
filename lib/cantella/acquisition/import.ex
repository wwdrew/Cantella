defmodule Cantella.Acquisition.Import do
  @moduledoc """
  Importing a finished Download (#120, decision 8), as Lidarr's import
  checks do, plus Cantella's own:

    1. **Check.** Each audio file is read where it downloaded (tags,
       length) and fingerprinted; AcoustID names its MusicBrainz
       recording. The MusicBrainz releases holding those recordings are
       compared with the files: track count, which recording is each
       track, and lengths. A sure match is one where every track is one
       of the files by its sound, lengths are within a few seconds, and
       it's what was wanted.
    2. **Place.** A sure match (or an Editor's choice) is copied
       (torrents, which keep seeding) or moved (Usenet, Soulseek) into the Import
       Storage Root at the paths its Naming Pattern gives, with the
       folder's logs, cue sheets and images, and the root is scanned.
    3. **Tag.** Once Cantella has read the files (so each has its
       Baseline, as it downloaded), the edition's values are written as
       one Tag Change, which can be undone like any other.
    4. **Finish.** Its cover and ReplayGain, through their usual Artwork
       Change and Tag Change.

  Anything less than a sure match waits for an Editor, like Lidarr's
  Manual Import. The downloaded files themselves are never changed.

  Steps 1–4 live in `Import.Check` and `Import.Place`; shared helpers in
  `Import.State`.
  """

  alias Cantella.{Authorization, Repo, Settings}
  alias Cantella.Accounts.Scope
  alias Cantella.Acquisition
  alias Cantella.Acquisition.Download
  alias Cantella.Acquisition.Import.{Check, Place, State}
  alias Cantella.Library.StorageRoot

  @kinds ~w(lossless lossy)

  ## Settings

  defdelegate root(kind), to: State
  defdelegate root(kind, artist_id), to: State
  defdelegate holds?(root, kind), to: State
  defdelegate writable?(root), to: State
  defdelegate kind(files), to: State
  defdelegate remove_when_done?(), to: State
  defdelegate clear(download), to: State

  @doc "Sets the library's Lossless or Lossy library; nil for the first that fits."
  def set_root(%Scope{} = scope, kind, root_id) when kind in @kinds do
    with :ok <- Authorization.authorize(scope, :manage_settings) do
      case root_id && root_id != "" && Repo.get(StorageRoot, root_id) do
        falsy when falsy in [nil, false] ->
          Settings.put("import_#{kind}_root_id", nil)

        %StorageRoot{detached_at: nil} = root ->
          if State.holds?(root, kind) and State.writable?(root),
            do: Settings.put("import_#{kind}_root_id", root_id),
            else: {:error, :invalid}

        _ ->
          {:error, :invalid}
      end
    end
  end

  def set_remove_when_done(%Scope{} = scope, on) when is_boolean(on) do
    with :ok <- Authorization.authorize(scope, :manage_settings),
         do: Settings.put("acquisition_remove_completed", on)
  end

  defdelegate check(download), to: Check
  defdelegate check(download, opts), to: Check
  defdelegate read(download), to: Check
  defdelegate match(download, files), to: Check
  defdelegate match(download, files, forced), to: Check
  defdelegate place(download, mode), to: Place
  defdelegate continue(), to: Place
  defdelegate finish(download), to: Place

  ## Editors' choices

  @doc "Imports a waiting Download with the edition it was matched to, despite what's wrong."
  def accept(%Scope{} = scope, %Download{status: :waiting, match: %{}} = download) do
    with :ok <- Authorization.authorize(scope, :edit_library) do
      {:ok, download |> State.set(decided_by_id: scope.user.id) |> Place.place(:match)}
    end
  end

  @doc """
  Imports a waiting Download as it is: named from its own tags, not
  tagged. With an `uncatalogued` kind (#122), its Release is marked an
  Uncatalogued Release of that kind once imported.
  """
  def as_is(
        %Scope{} = scope,
        %Download{status: :waiting, files: [_ | _]} = download,
        uncatalogued \\ nil
      ) do
    with :ok <- Authorization.authorize(scope, :edit_library) do
      kind =
        if uncatalogued in Enum.map(Cantella.Catalogue.Uncatalogued.kinds(), &elem(&1, 0)),
          do: uncatalogued

      {:ok,
       download
       |> State.set(decided_by_id: scope.user.id, uncatalogued_kind: kind)
       |> Place.place(:as_is)}
    end
  end

  @doc """
  Checks a waiting Download again, against a MusicBrainz release when
  one's given, as a job. One stuck Checking can be checked again too.
  """
  def recheck(%Scope{} = scope, %Download{status: status} = download, release \\ nil)
      when status in [:waiting, :completed, :checking] do
    with :ok <- Authorization.authorize(scope, :edit_library) do
      case release && mbid(release) do
        :error ->
          {:error, "Give a MusicBrainz release's address or ID."}

        id ->
          download =
            State.set(download, decided_by_id: scope.user.id, status: :checking, problems: [])

          {:ok, _job} = Acquisition.queue_import(download, id)
          Acquisition.broadcast()
          {:ok, download}
      end
    end
  end

  defp mbid(text) do
    case Regex.run(
           ~r/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/,
           String.downcase(text)
         ) do
      [id] -> id
      nil -> :error
    end
  end

  @doc """
  Ignores a waiting Download: nothing is imported, and it's given up on
  as a failed one is (#123): on the Blocklist, out of its client, and
  searched for again when it was Wanted.
  """
  def ignore(%Scope{} = scope, %Download{status: :waiting} = download) do
    with :ok <- Authorization.authorize(scope, :edit_library) do
      {:ok,
       Cantella.Acquisition.Failures.fail(download, "Ignored by #{scope.user.username}",
         status: :ignored,
         user_id: scope.user.id
       )}
    end
  end
end
