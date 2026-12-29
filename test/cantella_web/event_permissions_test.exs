defmodule CantellaWeb.EventPermissionsTest do
  @moduledoc """
  Roles are held to their permissions when events actually run (#201).

  `route_permissions_test` shows who is let into each page, and
  `write_authorization_test` reads the source for writes with no check. This
  one runs it: it seeds a small library, opens every page as a role, and
  fires every event the page handles, with real ids, then looks at what
  changed. A page that can't be opened with made-up ids is skipped, and the
  test says how many were really exercised, so it can't quietly test nothing.

  A Viewer firing everything may change nothing: no row, setting, job or file
  (bar their own preferences on "Your settings"). Editors and Admins really do
  change things, so what they may and may not do is held by
  `write_authorization_test`, which reads every write's permission check.
  """
  use CantellaWeb.ConnCase, async: false

  import Cantella.AccountsFixtures
  import Cantella.AudioFixtures
  import Phoenix.LiveViewTest

  alias Cantella.{Library, Repo}

  @moduletag :tmp_dir
  @moduletag timeout: 600_000
  # Events that crash a page are expected; the log would be full of them.
  @moduletag capture_log: true

  # Written when someone merely signs in or looks, so not changes to the library.
  @ignored ~w(schema_migrations users_tokens oban_peers)

  # What a Viewer may change, reviewed: their own preferences on "Your
  # settings" (display options, the Discogs name to read their collection
  # from, and fetching it), keyed to them.
  @viewer_may_change %{
    "/settings/you" => ~w(settings discogs_accounts completionist_settings oban_jobs)
  }

  setup %{tmp_dir: dir} do
    admin = scope_fixture(:admin)
    root_path = Path.join(dir, "music")
    File.mkdir_p!(root_path)
    {:ok, root} = Library.create_storage_root(admin, %{name: "Music", path: root_path})

    for {album, n} <- [{"Blackjazz", 1}, {"Blackjazz", 2}, {"Vulgar", 1}] do
      audio_file!(Path.join([root_path, album, "0#{n}.flac"]),
        tags: %{
          "artist" => if(album == "Vulgar", do: "Pantera", else: "Shining"),
          "album_artist" => if(album == "Vulgar", do: "Pantera", else: "Shining"),
          "album" => album,
          "title" => "Track #{n}",
          "track" => "#{n}"
        },
        seconds: 0.1
      )
    end

    {:ok, _} = Library.start_scan(admin, root)
    Oban.drain_queue(queue: :scans)
    Oban.drain_queue(queue: :inspect)
    Oban.drain_queue(queue: :catalogue)

    ids = seeded_ids()
    {:ok, wanted} = Cantella.Acquisition.Wanting.want(admin, wanted_attrs(ids))

    %{root_path: root_path, ids: Map.put(ids, :wanted, wanted.id)}
  end

  defp wanted_attrs(ids) do
    %{
      artist_id: ids.artist,
      source: "musicbrainz",
      item_type: "album",
      item_id: "seeded-item",
      title: "Seeded",
      edition_id: "",
      edition_type: "album"
    }
  end

  defp seeded_ids do
    one = fn table ->
      Repo.query!("SELECT id::text FROM #{table} LIMIT 1").rows |> hd() |> hd()
    end

    %{
      release: one.("releases"),
      artist: one.("artists"),
      file: one.("audio_files"),
      track: one.("tracks")
    }
  end

  ## What the pages are, and what they handle

  defp pages do
    for %{path: path, metadata: %{phoenix_live_view: {view, _action, _opts, _extra}}} <-
          CantellaWeb.Router.__routes__(),
        uniq: true do
      needs =
        for %{id: {CantellaWeb.UserAuth, {:require, action}}} <- view.__live__().lifecycle.mount,
            do: action

      {path, view, needs}
    end
  end

  # `{event, param_keys}` for each handle_event in the page's source.
  defp events(view) do
    path = view.module_info(:compile)[:source] |> to_string()
    {:ok, ast} = Code.string_to_quoted(File.read!(path))

    {_, found} =
      Macro.prewalk(ast, [], fn
        {kind, _, [{:handle_event, _, [name, params, _socket]} | _]} = node, acc
        when kind in [:def, :defp] and is_binary(name) ->
          {node, [{name, keys(params)} | acc]}

        node, acc ->
          {node, acc}
      end)

    Enum.uniq(found)
  end

  defp keys(params) do
    {_, keys} =
      Macro.prewalk(params, [], fn
        {:%{}, _, pairs} = node, acc -> {node, for({k, _} <- pairs, is_binary(k), do: k) ++ acc}
        node, acc -> {node, acc}
      end)

    Enum.uniq(keys)
  end

  # The same event with its keys as each kind of real id in turn, then as plain text.
  defp param_sets(keys, ids) do
    named = fn key, fallback ->
      cond do
        key =~ "release" -> ids.release
        key =~ "artist" -> ids.artist
        key =~ "track" -> ids.track
        key =~ "file" -> ids.file
        key =~ "wanted" -> ids.wanted
        true -> fallback
      end
    end

    by_kind = for id <- Map.values(ids), do: Map.new(keys, &{&1, named.(&1, id)})

    Enum.uniq(by_kind ++ [Map.new(keys, &{&1, "1"}), %{}])
  end

  defp open(conn, path, ids) do
    candidates = for id <- [ids.release, ids.artist, ids.file, ids.track], do: fill(path, id)

    Enum.find_value(candidates, fn candidate ->
      try do
        case live(conn, candidate) do
          {:ok, view, _html} -> {view, candidate}
          _ -> nil
        end
      rescue
        _ -> nil
      catch
        :exit, _ -> nil
      end
    end)
  end

  defp fill(path, id) do
    path
    |> String.replace(":type", "master")
    |> String.replace(":source", "discogs")
    |> String.replace(~r/:hash/, String.duplicate("a", 64))
    |> String.replace(~r/:[a-z_]+/, id)
  end

  ## What changed

  defp tables do
    Repo.query!("SELECT table_name FROM information_schema.tables WHERE table_schema = 'public'").rows
    |> List.flatten()
    |> Enum.reject(&(&1 in @ignored))
    |> Enum.sort()
  end

  # A fingerprint of each table's rows.
  defp snapshot(tables, root_path) do
    rows =
      Map.new(tables, fn table ->
        sql =
          ~s|SELECT md5(coalesce(string_agg(t::text, ',' ORDER BY t::text), '')) FROM "#{table}" t|

        {table, Repo.query!(sql).rows |> hd() |> hd()}
      end)

    files =
      for path <- Path.wildcard(Path.join(root_path, "**/*"), match_dot: true),
          File.regular?(path) do
        {path, File.read!(path) |> :erlang.md5()}
      end

    %{rows: rows, files: Enum.sort(files)}
  end

  defp changed(before, later) do
    rows =
      for {table, hash} <- later.rows,
          before.rows[table] != hash,
          do: table

    files = if before.files != later.files, do: ["files on disk"], else: []
    rows ++ files
  end

  ## Firing

  # Every event of every page the role may open; the first thing each changes.
  defp fire_all(conn, role, ids, root_path) do
    tables = tables()

    user_can = fn action ->
      Cantella.Authorization.can?(%Cantella.Accounts.User{role: role}, action)
    end

    for {path, view, needs} <- pages(),
        Enum.all?(needs, user_can),
        reduce: %{opened: 0, fired: 0, changes: []} do
      acc ->
        case open(conn, path, ids) do
          nil ->
            acc

          {lv, opened_path} ->
            events = events(view)
            before = snapshot(tables, root_path)
            fired = fire_events(conn, lv, opened_path, events, ids)
            later = snapshot(tables, root_path)
            diff = changed(before, later)

            %{
              acc
              | opened: acc.opened + 1,
                fired: acc.fired + fired,
                changes: acc.changes ++ for(what <- diff, do: {role, path, what})
            }
        end
    end
  end

  defp fire_events(conn, lv, path, events, ids) do
    # An event that crashes its page takes the linked test with it, unless trapped.
    Process.flag(:trap_exit, true)

    {_lv, count} =
      for {name, keys} <- events, params <- param_sets(keys, ids), reduce: {lv, 0} do
        {lv, count} ->
          lv = if Process.alive?(lv.pid), do: lv, else: reopen(conn, path)

          try do
            render_hook(lv, name, params)
          rescue
            # A crash is not a change; what matters is what the data looks like after.
            _ -> :ok
          catch
            :exit, _ -> :ok
          end

          {lv, count + 1}
      end

    flush_exits()
    count
  end

  defp flush_exits do
    receive do
      {:EXIT, _, _} -> flush_exits()
    after
      0 -> :ok
    end
  end

  defp reopen(conn, path) do
    {:ok, lv, _} = live(conn, path)
    lv
  end

  ## The tests

  test "a Viewer firing every event on every page they can open changes nothing", %{
    conn: conn,
    ids: ids,
    root_path: root_path
  } do
    conn = log_in_user(conn, user_fixture(:viewer))
    %{opened: opened, fired: fired, changes: changes} = fire_all(conn, :viewer, ids, root_path)

    # A floor, so a change that stops pages opening can't turn this into a test of nothing.
    assert opened >= 15, "only #{opened} pages could be opened"
    assert fired >= 100, "only #{fired} events were fired"

    unexpected =
      Enum.reject(changes, fn {_, path, what} -> what in Map.get(@viewer_may_change, path, []) end)

    assert unexpected == [], "a Viewer changed things: #{inspect(unexpected)}"
  end
end
