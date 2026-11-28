defmodule Cantella.AcquisitionFixtures do
  @moduledoc """
  Prowlarr, qBittorrent and SABnzbd answers shaped like the real APIs',
  trimmed to what Cantella reads, all from one stub told apart by host:
  `prowlarr`, `qbit` and `sab`. Prowlarr has two music indexers: a
  torrent tracker that searches by artist and album, and a Usenet
  indexer that only takes words.
  """

  import Plug.Conn

  alias Cantella.Acquisition.DownloadClient
  alias Cantella.Repo

  @doc "Answers every request with `fun`, falling back to the answers below."
  def stub_acquisition(fun \\ fn _conn -> nil end) do
    Req.Test.stub(Cantella.Acquisition, fn conn ->
      conn = fetch_query_params(conn)
      fun.(conn) || answer(conn)
    end)
  end

  @doc "Prowlarr connected, with its indexers read, as an Admin would."
  def connect_prowlarr(scope) do
    :ok = Cantella.Acquisition.set_prowlarr(scope, "http://prowlarr:9696", "prowlarr-key")
  end

  @doc "A saved qBittorrent, its downloads at /downloads mapped to `local`."
  def qbittorrent_fixture(local \\ nil, attrs \\ %{}) do
    Repo.insert!(
      struct(
        %DownloadClient{
          kind: "qbittorrent",
          name: "qBittorrent",
          url: "http://qbit:8080",
          username: "admin",
          password: "secret",
          path_mappings: mappings(local)
        },
        attrs
      )
    )
  end

  @doc "A saved Transmission, its downloads at /downloads mapped to `local`."
  def transmission_fixture(local \\ nil) do
    Repo.insert!(%DownloadClient{
      kind: "transmission",
      name: "Transmission",
      url: "http://transmission:9091",
      username: "admin",
      password: "secret",
      path_mappings: mappings(local)
    })
  end

  @doc "A saved Deluge (its Web UI), its downloads at /downloads mapped to `local`."
  def deluge_fixture(local \\ nil) do
    Repo.insert!(%DownloadClient{
      kind: "deluge",
      name: "Deluge",
      url: "http://deluge:8112",
      password: "deluge",
      path_mappings: mappings(local)
    })
  end

  @doc "A saved NZBGet, its downloads at /downloads mapped to `local`."
  def nzbget_fixture(local \\ nil) do
    Repo.insert!(%DownloadClient{
      kind: "nzbget",
      name: "NZBGet",
      url: "http://nzbget:6789",
      username: "nzbget",
      password: "tegbzn6789",
      path_mappings: mappings(local)
    })
  end

  def sabnzbd_fixture(local \\ nil) do
    Repo.insert!(%DownloadClient{
      kind: "sabnzbd",
      name: "SABnzbd",
      url: "http://sab:8085",
      api_key: "sab-key",
      path_mappings: mappings(local)
    })
  end

  @doc "A saved slskd, its downloads folder (/slskd/downloads) mapped to `local`."
  def slskd_fixture(local \\ nil) do
    Repo.insert!(%DownloadClient{
      kind: "slskd",
      name: "slskd",
      url: "http://slskd:5030",
      api_key: "slskd-key",
      path_mappings:
        if(local,
          do: [%DownloadClient.PathMapping{remote: "/slskd/downloads", local: local}],
          else: []
        )
    })
  end

  @doc """
  What slskd's users answer a search for Blackjazz with: goodrips has the
  CD in FLAC with its log; slowpoke an MP3 320 copy, queued; partial only
  one track; and a two-disc FLAC in disc folders.
  """
  def soulseek_responses do
    flac = fn name, size ->
      %{
        "filename" => "Music\\Shining\\2010 - Blackjazz [FLAC]\\#{name}",
        "size" => size,
        "extension" => "flac",
        "bitDepth" => 16,
        "sampleRate" => 44_100
      }
    end

    [
      %{
        "username" => "goodrips",
        "hasFreeUploadSlot" => true,
        "queueLength" => 0,
        "uploadSpeed" => 2_000_000,
        "files" => [
          flac.("01 Fisheye.flac", 30_000_000),
          flac.("02 The Madness and the Damage Done.flac", 40_000_000),
          %{
            "filename" => "Music\\Shining\\2010 - Blackjazz [FLAC]\\Blackjazz.log",
            "size" => 4000,
            "extension" => "log"
          }
        ]
      },
      %{
        "username" => "slowpoke",
        "hasFreeUploadSlot" => false,
        "queueLength" => 12,
        "uploadSpeed" => 100_000,
        "files" => [
          %{
            "filename" => "mp3\\Shining - Blackjazz\\01 - Fisheye.mp3",
            "size" => 9_000_000,
            "extension" => "mp3",
            "bitRate" => 320
          },
          %{
            "filename" => "mp3\\Shining - Blackjazz\\02 - The Madness and the Damage Done.mp3",
            "size" => 9_000_000,
            "extension" => "mp3",
            "bitRate" => 320
          }
        ]
      },
      %{
        "username" => "partial",
        "hasFreeUploadSlot" => true,
        "queueLength" => 0,
        "uploadSpeed" => 5_000_000,
        "files" => [
          %{
            "filename" => "x\\Blackjazz\\01 Fisheye.flac",
            "size" => 30_000_000,
            "extension" => "flac",
            "bitDepth" => 16
          }
        ]
      }
    ]
  end

  defp mappings(nil), do: []
  defp mappings(local), do: [%DownloadClient.PathMapping{remote: "/downloads", local: local}]

  @doc "A small .torrent file, and its info hash."
  def torrent do
    info =
      "d6:lengthi5e4:name14:Blackjazz.flac12:piece lengthi16384e6:pieces20:aaaaaaaaaaaaaaaaaaaae"

    bytes = "d8:announce23:http://tracker/announce4:info" <> info <> "e"
    {bytes, Base.encode16(:crypto.hash(:sha, info), case: :lower)}
  end

  def nzb, do: ~s(<?xml version="1.0"?><nzb xmlns="http://www.newzbin.com/DTD/2003/nzb"></nzb>)

  ## Prowlarr

  def answer(%{host: "prowlarr", request_path: "/api/v1/system/status"} = conn) do
    if get_req_header(conn, "x-api-key") == ["prowlarr-key"],
      do: Req.Test.json(conn, %{"version" => "1.28.2.4885"}),
      else: conn |> put_status(401) |> Req.Test.json(%{})
  end

  def answer(%{host: "prowlarr", request_path: "/api/v1/indexer"} = conn) do
    Req.Test.json(conn, [
      %{
        "id" => 1,
        "name" => "Tracker",
        "protocol" => "torrent",
        "priority" => 25,
        "enable" => true,
        "capabilities" => %{
          "musicSearchParams" => ["q", "artist", "album"],
          "categories" => [%{"id" => 3000, "subCategories" => [%{"id" => 3040}]}]
        }
      },
      %{
        "id" => 2,
        "name" => "Usenet",
        "protocol" => "usenet",
        "priority" => 10,
        "enable" => true,
        "capabilities" => %{
          "musicSearchParams" => ["q"],
          "categories" => [%{"id" => 3000}]
        }
      },
      %{
        "id" => 3,
        "name" => "Films",
        "protocol" => "torrent",
        "priority" => 25,
        "enable" => true,
        "capabilities" => %{"categories" => [%{"id" => 2000}]}
      }
    ])
  end

  def answer(%{host: "prowlarr", request_path: "/api/v1/indexerstatus"} = conn),
    do: Req.Test.json(conn, [])

  def answer(%{host: "prowlarr", request_path: "/1/api", query_params: params} = conn) do
    {_torrent, hash} = torrent()

    if params["t"] == "music" and params["artist"] == "Shining" and params["album"] == "Blackjazz" do
      rss(conn, [
        item(
          "Shining - Blackjazz (2010) [FLAC] {INDIE045CD} log cue",
          "http://prowlarr/1/download?id=a",
          seeders: 12,
          peers: 14,
          size: 312_000_000,
          infohash: hash
        ),
        item("Shining - Blackjazz (2010) [MP3 320]", "http://prowlarr/1/download?id=b",
          seeders: 40,
          size: 120_000_000
        ),
        item("Shining - Blackjazz 24bit FLAC", "magnet:?xt=urn:btih:#{String.duplicate("c", 40)}",
          seeders: 3,
          size: 900_000_000
        )
      ])
    else
      if params["t"] == "search" and is_nil(params["q"]) do
        # The tracker's feed of its latest uploads.
        rss(conn, [
          item(
            "Leprous - Melodies of Atonement (2024) [FLAC]",
            "http://prowlarr/1/download?id=f1",
            seeders: 9,
            size: 400_000_000
          ),
          item("Shining - Blackjazz (2010) [FLAC] log", "http://prowlarr/1/download?id=f2",
            seeders: 2,
            size: 310_000_000,
            infohash: hash
          )
        ])
      else
        rss(conn, [])
      end
    end
  end

  def answer(%{host: "prowlarr", request_path: "/1/download"} = conn) do
    {torrent, _hash} = torrent()
    conn |> put_resp_content_type("application/x-bittorrent") |> send_resp(200, torrent)
  end

  def answer(%{host: "prowlarr", request_path: "/2/api", query_params: params} = conn) do
    if params["q"] == "Shining Blackjazz" do
      rss(conn, [
        item("Shining-Blackjazz-FLAC-2010", "http://prowlarr/2/download?id=n",
          size: 300_000_000,
          grabs: 50
        )
      ])
    else
      rss(conn, [])
    end
  end

  def answer(%{host: "prowlarr", request_path: "/2/download"} = conn),
    do: conn |> put_resp_content_type("application/x-nzb") |> send_resp(200, nzb())

  ## A Torznab indexer added directly (#125)

  def answer(%{host: "torznab", request_path: "/api", query_params: params} = conn) do
    cond do
      params["apikey"] != "torznab-key" ->
        conn
        |> put_resp_content_type("application/xml")
        |> send_resp(
          200,
          ~s(<?xml version="1.0"?><error code="100" description="Incorrect user credentials"/>)
        )

      params["t"] == "caps" ->
        conn
        |> put_resp_content_type("application/xml")
        |> send_resp(200, """
        <?xml version="1.0" encoding="UTF-8"?>
        <caps>
          <server title="Tracker"/>
          <searching>
            <search available="yes" supportedParams="q"/>
            <music-search available="yes" supportedParams="q,artist,album"/>
          </searching>
          <categories>
            <category id="3000" name="Audio">
              <subcat id="3010" name="Audio/MP3"/>
              <subcat id="3040" name="Audio/Lossless"/>
            </category>
          </categories>
        </caps>
        """)

      params["t"] == "music" and params["artist"] == "Leprous" ->
        rss(conn, [
          item(
            "Leprous - Pitfalls (2019) [FLAC]",
            "magnet:?xt=urn:btih:#{String.duplicate("d", 40)}",
            seeders: 7,
            size: 450_000_000
          )
        ])

      true ->
        rss(conn, [])
    end
  end

  ## qBittorrent

  def answer(%{host: "qbit", request_path: "/api/v2/auth/login"} = conn) do
    {:ok, body, conn} = read_body(conn)

    if URI.decode_query(body) == %{"username" => "admin", "password" => "secret"} do
      conn
      |> put_resp_header("set-cookie", "SID=qbit-session; HttpOnly; path=/")
      |> send_resp(200, "Ok.")
    else
      send_resp(conn, 200, "Fails.")
    end
  end

  def answer(%{host: "qbit"} = conn) do
    if get_req_header(conn, "cookie") == ["SID=qbit-session"],
      do: qbit(conn),
      else: send_resp(conn, 403, "Forbidden")
  end

  ## Transmission

  def answer(%{host: "transmission"} = conn), do: transmission(conn, [])

  ## Deluge

  def answer(%{host: "deluge"} = conn), do: deluge(conn, %{})

  ## NZBGet

  def answer(%{host: "nzbget"} = conn), do: nzbget(conn, [], [])

  ## SABnzbd

  def answer(%{host: "sab", query_params: %{"apikey" => "sab-key"} = params} = conn),
    do: sab(conn, params)

  def answer(%{host: "sab"} = conn),
    do: Req.Test.json(conn, %{"status" => false, "error" => "API Key Incorrect"})

  ## slskd

  def answer(%{host: "slskd"} = conn) do
    if get_req_header(conn, "x-api-key") == ["slskd-key"],
      do: slskd(conn.method, conn.request_path, conn),
      else: send_resp(conn, 401, "")
  end

  def answer(conn), do: send_resp(conn, 404, "Not found")

  @doc """
  Transmission's RPC, listing `torrents`: its login, then its session
  id, asked for with a 409 as Transmission does. Each call is sent to
  the test process as `{:transmission, method, arguments}`.
  """
  def transmission(conn, torrents) do
    {:ok, body, conn} = read_body(conn)
    %{"method" => method, "arguments" => arguments} = Jason.decode!(body)

    cond do
      get_req_header(conn, "authorization") != ["Basic " <> Base.encode64("admin:secret")] ->
        send_resp(conn, 401, "Unauthorized")

      get_req_header(conn, "x-transmission-session-id") != ["session-1"] ->
        conn
        |> put_resp_header("x-transmission-session-id", "session-1")
        |> send_resp(409, "")

      true ->
        if test = Process.get(:transmission_test),
          do: send(test, {:transmission, method, arguments})

        Req.Test.json(conn, %{
          "result" => "success",
          "arguments" => rpc(method, arguments, torrents)
        })
    end
  end

  @doc """
  Deluge's Web UI JSON API, with `torrents` (by hash) and these options:
  `plugins`, `labels`, `connected`. Each call is sent to the test
  process as `{:deluge, method, params}`.
  """
  def deluge(conn, torrents, options \\ []) do
    {:ok, body, conn} = read_body(conn)
    %{"method" => method, "params" => params, "id" => id} = Jason.decode!(body)
    if test = Process.get(:deluge_test), do: send(test, {:deluge, method, params})

    reply = fn result ->
      Req.Test.json(conn, %{"result" => result, "error" => nil, "id" => id})
    end

    cond do
      method == "auth.login" and params == ["deluge"] ->
        conn
        |> put_resp_header("set-cookie", "_session_id=deluge-session; Path=/json")
        |> Req.Test.json(%{"result" => true, "error" => nil, "id" => id})

      method == "auth.login" ->
        reply.(false)

      get_req_header(conn, "cookie") != ["_session_id=deluge-session"] ->
        Req.Test.json(conn, %{
          "result" => nil,
          "error" => %{"message" => "Not authenticated", "code" => 1},
          "id" => id
        })

      true ->
        reply.(deluge_rpc(method, params, torrents, options))
    end
  end

  @doc """
  NZBGet's JSON-RPC, with `queue` (listgroups) and `history`. Each call
  is sent to the test process as `{:nzbget, method, params}`.
  """
  def nzbget(conn, queue, history) do
    {:ok, body, conn} = read_body(conn)
    %{"method" => method, "params" => params} = Jason.decode!(body)
    if test = Process.get(:nzbget_test), do: send(test, {:nzbget, method, params})

    if get_req_header(conn, "authorization") == ["Basic " <> Base.encode64("nzbget:tegbzn6789")],
      do:
        Req.Test.json(conn, %{"version" => "1.1", "result" => nzbget_rpc(method, queue, history)}),
      else: send_resp(conn, 401, "")
  end

  defp nzbget_rpc("version", _, _), do: "24.3"

  defp nzbget_rpc("config", _, _),
    do: [
      %{"Name" => "MainDir", "Value" => "/data"},
      %{"Name" => "DestDir", "Value" => "/downloads/completed"},
      %{"Name" => "Category1.Name", "Value" => "Movies"},
      %{"Name" => "Category1.DestDir", "Value" => ""},
      %{"Name" => "Category2.Name", "Value" => "cantella"},
      %{"Name" => "Category2.DestDir", "Value" => "/downloads/music"}
    ]

  defp nzbget_rpc("append", _, _), do: 42
  defp nzbget_rpc("listgroups", queue, _), do: queue
  defp nzbget_rpc("history", _, history), do: history
  defp nzbget_rpc("status", _, _), do: %{"DownloadRate" => 1_000_000}
  defp nzbget_rpc("editqueue", _, _), do: true

  defp deluge_rpc("web.connected", _, _, options), do: Keyword.get(options, :connected, true)
  defp deluge_rpc("web.get_hosts", _, _, _), do: [["host-1", "127.0.0.1", 58846, "localclient"]]
  defp deluge_rpc("web.connect", _, _, _), do: []
  defp deluge_rpc("daemon.info", _, _, _), do: "2.1.1"
  defp deluge_rpc("core.get_config", _, _, _), do: %{"download_location" => "/downloads"}

  defp deluge_rpc("core.get_enabled_plugins", _, _, options),
    do: Keyword.get(options, :plugins, ["Label"])

  defp deluge_rpc("label.get_labels", _, _, options), do: Keyword.get(options, :labels, [])
  defp deluge_rpc("core.get_torrents_status", _, torrents, _), do: torrents
  defp deluge_rpc(_method, _params, _torrents, _options), do: nil

  defp rpc("session-get", _arguments, _torrents),
    do: %{"version" => "4.0.6 (38c164933e)", "download-dir" => "/downloads"}

  defp rpc("torrent-get", _arguments, torrents), do: %{"torrents" => torrents}

  defp rpc("torrent-add", _arguments, _torrents),
    do: %{"torrent-added" => %{"id" => 1, "name" => "Shining - Blackjazz"}}

  defp rpc("torrent-remove", _arguments, _torrents), do: %{}

  defp slskd("GET", "/api/v0/application", conn),
    do: Req.Test.json(conn, %{"version" => %{"current" => "0.22.5", "full" => "0.22.5.0"}})

  defp slskd("GET", "/api/v0/server", conn),
    do: Req.Test.json(conn, %{"isConnected" => true, "isLoggedIn" => true})

  defp slskd("GET", "/api/v0/options", conn),
    do:
      Req.Test.json(conn, %{
        "directories" => %{"downloads" => "/slskd/downloads", "incomplete" => "/slskd/incomplete"}
      })

  defp slskd("POST", "/api/v0/searches", conn) do
    {:ok, body, conn} = Plug.Conn.read_body(conn)

    # slskd counts it in milliseconds: a few would end the search at once.
    case Jason.decode!(body) do
      %{"searchTimeout" => ms} when ms >= 1_000 ->
        Req.Test.json(conn, %{"id" => "s", "state" => "InProgress"})

      _ ->
        send_resp(conn, 400, "searchTimeout is in milliseconds")
    end
  end

  defp slskd("GET", "/api/v0/searches/" <> rest, conn) do
    if String.ends_with?(rest, "/responses"),
      do: Req.Test.json(conn, soulseek_responses()),
      else: Req.Test.json(conn, %{"isComplete" => true, "state" => "Completed, TimedOut"})
  end

  defp slskd(method, "/api/v0/searches/" <> _, conn) when method in ["DELETE", "PUT"],
    do: send_resp(conn, 204, "")

  defp slskd("POST", "/api/v0/transfers/downloads/batches", conn),
    do: Req.Test.json(Plug.Conn.put_status(conn, 201), %{})

  defp slskd("GET", "/api/v0/transfers/downloads", conn), do: Req.Test.json(conn, [])
  defp slskd("DELETE", "/api/v0/transfers/downloads/" <> _, conn), do: send_resp(conn, 204, "")
  defp slskd(_method, _path, conn), do: send_resp(conn, 404, "")

  defp qbit(%{request_path: "/api/v2/app/version"} = conn), do: send_resp(conn, 200, "v5.0.2")

  defp qbit(%{request_path: "/api/v2/app/preferences"} = conn),
    do: Req.Test.json(conn, %{"save_path" => "/downloads"})

  defp qbit(%{request_path: "/api/v2/torrents/categories"} = conn),
    do: Req.Test.json(conn, %{"cantella" => %{"name" => "cantella", "savePath" => ""}})

  defp qbit(%{request_path: "/api/v2/torrents/add"} = conn), do: send_resp(conn, 200, "Ok.")
  defp qbit(%{request_path: "/api/v2/torrents/delete"} = conn), do: send_resp(conn, 200, "")

  defp qbit(%{request_path: "/api/v2/torrents/info"} = conn), do: Req.Test.json(conn, [])

  defp sab(conn, %{"mode" => "version"}), do: Req.Test.json(conn, %{"version" => "4.4.1"})

  defp sab(conn, %{"mode" => "get_config", "section" => "misc"}),
    do:
      Req.Test.json(conn, %{"config" => %{"misc" => %{"complete_dir" => "/downloads/complete"}}})

  defp sab(conn, %{"mode" => "get_config", "section" => "categories"}),
    do: Req.Test.json(conn, %{"config" => %{"categories" => [%{"name" => "*", "dir" => ""}]}})

  defp sab(conn, %{"mode" => "addfile"}),
    do: Req.Test.json(conn, %{"status" => true, "nzo_ids" => ["SABnzbd_nzo_abc123"]})

  defp sab(conn, %{"mode" => "queue"}), do: Req.Test.json(conn, %{"queue" => %{"slots" => []}})

  defp sab(conn, %{"mode" => "history"}),
    do: Req.Test.json(conn, %{"history" => %{"slots" => []}})

  ## Torznab

  defp rss(conn, items) do
    xml = """
    <?xml version="1.0" encoding="UTF-8"?>
    <rss version="2.0" xmlns:torznab="http://torznab.com/schemas/2015/feed">
      <channel>
        <title>Prowlarr</title>
        #{Enum.join(items)}
      </channel>
    </rss>
    """

    conn |> put_resp_content_type("application/rss+xml") |> send_resp(200, xml)
  end

  defp item(title, link, attrs) do
    torznab =
      Enum.map_join(attrs, "\n", fn {name, value} ->
        ~s(<torznab:attr name="#{name}" value="#{value}" />)
      end)

    """
    <item>
      <title>#{escape(title)}</title>
      <guid>#{escape(link)}</guid>
      <link>#{escape(link)}</link>
      <comments>https://tracker.example/details/1</comments>
      <pubDate>Tue, 10 Nov 2026 10:00:00 +0000</pubDate>
      <size>#{attrs[:size]}</size>
      <enclosure url="#{escape(link)}" length="#{attrs[:size]}" type="application/x-bittorrent" />
      <torznab:attr name="category" value="3000" />
      <torznab:attr name="category" value="3040" />
      #{torznab}
    </item>
    """
  end

  defp escape(text), do: text |> Plug.HTML.html_escape() |> IO.iodata_to_binary()
end
