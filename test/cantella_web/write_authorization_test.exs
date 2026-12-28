defmodule CantellaWeb.WriteAuthorizationTest do
  @moduledoc """
  Nothing the web layer can call changes data without a permission check (#201).

  Pages check a role when they open (see `RoutePermissionsTest`). But LiveView
  events can be sent by hand, so a hidden button guards nothing (ADR-0013); the
  guard is the context asking `Cantella.Authorization`. These tests read the
  source and fail when the web layer reaches a function that writes without
  one, so a new event can't ship unprotected.

  It is a ratchet, not a proof: a failure means "look at this", and the fix is
  either a check in the context or an entry below with the reason it's safe.
  """
  use ExUnit.Case, async: true

  alias Cantella.WriteAudit

  # Pages that need more than this are already closed to Viewers when they
  # open, and a LiveView only accepts events once it has mounted.
  @open_page :view_library

  # Reviewed: the web layer may call these without a permission check, and why.
  @web_allowed %{
    {Cantella.Accounts, :create_first_admin, 1} =>
      "first-run setup, behind the setup code, and refused once an Admin exists",
    {Cantella.Accounts, :generate_user_session_token, 1} =>
      "logging in; the password was just checked",
    {Cantella.Accounts, :delete_user_session_token, 1} => "logging out ends your own session",
    {Cantella.Accounts, :get_user_by_session_token, 1} =>
      "how a session finds its User; it only records when it was last used",
    {Cantella.Accounts, :change_own_password, 3} =>
      "changes only the signed-in User's own password, given the current one",
    {Cantella.Activity, :see_failures, 1} => "marks the signed-in User's own failed jobs as seen",
    {Cantella.Severity, :set_borders, 2} => "the signed-in User's own display preference",
    {Cantella.Acquisition.Wanting, :settle, 0} =>
      "ticks off Wanted items the library already holds; derived from files, takes no input",
    {Cantella.Acquisition, :refresh, 0} =>
      "polls the download clients for progress; takes no input and changes nothing a User chose",
    {Cantella.StageCounts, :refresh, 0} => "recounts a cache of the stage totals",
    {Cantella.Catalogue.Tracklists, :for_item, 2} => "caches what a source says, to show it",
    {Cantella.Catalogue.ReleaseDetails, :discogs, 1} => "caches what Discogs says, to show it",
    {Cantella.Catalogue.ReleaseDetails, :musicbrainz, 1} =>
      "caches what MusicBrainz says, to show it",
    {Cantella.Acquisition.Tracklists, :for_target, 1} => "caches what a source says, to show it",
    {Cantella.Artwork.Fix, :choices, 1} =>
      "CoverComponent is only rendered for Editors (its parents check can_edit)",
    {Cantella.Artwork.Fix, :keep, 2} =>
      "CoverComponent is only rendered for Editors; keeps a copy of art already on disk",
    {Cantella.Artwork.Search, :run, 1} =>
      "CoverComponent is only rendered for Editors, and starts this only when its parent says to"
  }

  # Reviewed: public, takes a Scope, writes, and doesn't check it itself.
  # `:own` entries touch only the signed-in User's own data. `:internal` entries
  # are steps whose every caller must be guarded; a test below checks that.
  @context_allowed %{
    {Cantella.Accounts, :change_own_password, 3} => :own,
    {Cantella.Activity, :see_failures, 1} => :own,
    {Cantella.Severity, :set_borders, 2} => :own,
    {Cantella.Discogs, :link_release_by_user, 5} => :internal,
    {Cantella.Discogs.Editing, :link_release_by_user, 5} => :internal,
    {Cantella.MusicBrainz, :link_release_by_user, 5} => :internal,
    {Cantella.MusicBrainz.Editing, :link_release_by_user, 5} => :internal
  }

  # Reviewed: writes guarded by :view_library alone, because it is the signed-in
  # User's own data, keyed by their id, and never the library.
  @viewer_writes %{
    {Cantella.SmartViews, :create_smart_view, 2} => "the User's own saved views",
    {Cantella.SmartViews, :delete_smart_view, 2} => "the User's own saved views",
    {Cantella.Discogs.Collection, :set_username, 2} => "the User's own Discogs account",
    {Cantella.Discogs.Completionist, :set, 4} => "the User's own Completionist settings",
    {Cantella.Discogs.Checklist, :not_interested, 3} => "the User's own Not-interested list"
  }

  setup_all do
    {:ok, audit: WriteAudit.analyse()}
  end

  test "the audit sees guards and writers where it should", %{audit: audit} do
    assert %{guarded?: true} = audit[{Cantella.Acquisition.Wanting, :search, 2}]
    assert %{guarded?: true} = audit[{Cantella.Library.RecycleBin, :empty, 2}]
    assert %{guarded?: true} = audit[{Cantella.Artwork, :check, 2}]
    # Unguarded writers: for jobs and scheduled work, which have no one asking.
    assert %{writer?: true, guarded?: false} = audit[{Cantella.Artwork, :check, 1}]
    assert %{writer?: true, guarded?: false} = audit[{Cantella.Acquisition.Wanting, :settle, 1}]
    assert map_size(audit) > 1000
  end

  test "the web layer calls no function that writes without a permission check", %{audit: audit} do
    offences =
      for {path, line, call} <- WriteAudit.web_calls(),
          not closed_to_viewers?(path),
          %{kind: :def, writer?: true, guarded?: false} <- [audit[call]],
          not Map.has_key?(@web_allowed, call),
          uniq: true,
          do: "#{path}:#{line} calls #{format(call)}"

    assert offences == [], """
    These web calls reach a function that changes data and never asks
    Cantella.Authorization (ADR-0013), from somewhere a Viewer can reach. Make
    the function take the Scope and authorize, or, if it's safe, add it to
    @web_allowed with the reason:

    #{Enum.join(offences, "\n")}
    """
  end

  test "a function that takes a Scope and writes checks it", %{audit: audit} do
    offences =
      for {{module, name, arity} = key,
           %{kind: :def, scoped?: true, writer?: true, guarded?: false} = f} <- audit,
          not Map.has_key?(@context_allowed, key),
          do: "#{f.path}:#{f.line} #{inspect(module)}.#{name}/#{arity}"

    assert Enum.sort(offences) == [], """
    These take a Scope and change data, but never ask Cantella.Authorization.
    Authorize inside, or add them to @context_allowed with the reason:

    #{offences |> Enum.sort() |> Enum.join("\n")}
    """
  end

  test "an internal step can only be reached through a check", %{audit: audit} do
    internal = for {key, :internal} <- @context_allowed, do: key

    offences =
      for {entry, %{kind: :def, guarded?: false} = f} <- audit,
          entry not in internal,
          target <- internal,
          reaches?(audit, entry, target, MapSet.new([entry])),
          do: "#{f.path}:#{f.line} #{format(entry)} reaches #{format(target)} without a check"

    assert offences == [], Enum.join(offences, "\n")
  end

  test "a function that changes data is never guarded by :view_library alone", %{audit: audit} do
    offences =
      for {key, %{kind: :def, writes?: true, actions: actions} = f} <- audit,
          actions != [],
          Enum.all?(actions, &(&1 == :view_library)),
          not Map.has_key?(@viewer_writes, key),
          do: "#{f.path}:#{f.line} #{format(key)}"

    assert offences == [], """
    :view_library is for reading. Anything that changes the library needs
    :edit_library or higher. If this is only the User's own data, add it to
    @viewer_writes with the reason:

    #{Enum.join(offences, "\n")}
    """
  end

  # Follows calls from `from`, stopping at anything that checks a permission.
  defp reaches?(audit, from, target, seen) do
    %{calls: calls} = audit[from]

    Enum.any?(calls, fn call ->
      cond do
        call == target -> true
        call in seen -> false
        match?(%{guarded?: true}, audit[call]) -> false
        is_nil(audit[call]) -> false
        true -> reaches?(audit, call, target, MapSet.put(seen, call))
      end
    end)
  end

  # A LiveView that asks for more than :view_library is closed to Viewers.
  defp closed_to_viewers?(path) do
    case Regex.run(~r/on_mount \{CantellaWeb\.UserAuth, \{:require, :(\w+)\}\}/, File.read!(path)) do
      [_, action] -> action != Atom.to_string(@open_page)
      nil -> false
    end
  end

  defp format({module, name, arity}), do: "#{inspect(module)}.#{name}/#{arity}"
end
