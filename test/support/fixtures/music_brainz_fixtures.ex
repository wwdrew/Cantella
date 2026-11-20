defmodule Cantella.MusicBrainzFixtures do
  @moduledoc """
  MusicBrainz answers shaped like the real API's (`/ws/2`, JSON), trimmed
  to what Cantella reads. The Blackjazz CD is as MusicBrainz has it.
  """

  import ExUnit.Callbacks, only: [on_exit: 1]

  @blackjazz_cd "09607242-9d17-3800-99f9-dd1933b49121"
  @blackjazz_web "cccccccc-0000-4000-8000-000000002024"
  @hwp "5d4c2a8e-0000-4000-8000-000000000001"
  @shining "b16e3960-4e08-4dac-9606-32090f3ad5d4"
  # Shared with AcoustID fixtures so place-on-release can match by recording.
  @fisheye "4f6d1f6a-0000-4000-8000-000000000001"
  @madness "4f6d1f6a-0000-4000-8000-000000000002"

  def blackjazz_cd, do: @blackjazz_cd
  def blackjazz_web, do: @blackjazz_web
  def hwp, do: @hwp
  def shining, do: @shining
  def fisheye, do: @fisheye
  def madness, do: @madness

  @doc "Switches MusicBrainz on for the test."
  def connect_musicbrainz do
    Application.put_env(:cantella, :musicbrainz_contact, "drew@example.com")
    on_exit(fn -> Application.delete_env(:cantella, :musicbrainz_contact) end)
  end

  @doc """
  Answers MusicBrainz requests with `fun`, or the default answers below.
  ListenBrainz, asked during MusicBrainz refreshes, gets its default answers.
  """
  def stub_musicbrainz(fun \\ &answer/1) do
    Req.Test.stub(Cantella.ListenBrainz.Client, &listenbrainz/1)
    Cantella.DeezerFixtures.stub_deezer()
    Req.Test.stub(Cantella.MusicBrainz.Client, fun)
  end

  @doc "Answers ListenBrainz's similar artists with `fun`."
  def stub_listenbrainz(fun), do: Req.Test.stub(Cantella.ListenBrainz.Client, fun)

  @doc false
  def listenbrainz(conn) do
    conn = Plug.Conn.fetch_query_params(conn)

    case conn.query_params["artist_mbids"] do
      @shining ->
        Req.Test.json(conn, [
          %{"artist_mbid" => @shining, "name" => "Shining", "score" => 9000},
          %{
            "artist_mbid" => "6c1d2ea7-0000-4000-8000-000000000456",
            "name" => "Ihsahn",
            "score" => 800
          },
          %{
            "artist_mbid" => "6c1d2ea7-0000-4000-8000-000000000789",
            "name" => "Jaga Jazzist",
            "score" => 500
          }
        ])

      _ ->
        conn |> Plug.Conn.put_status(400) |> Req.Test.json(%{"error" => "unknown"})
    end
  end

  defp credit,
    do: [
      %{
        "name" => "Shining",
        "artist" => %{"id" => @shining, "name" => "Shining", "sort-name" => "Shining"}
      }
    ]

  defp release(id, attrs) do
    Map.merge(
      %{
        "id" => id,
        "status" => "Official",
        "text-representation" => %{"language" => "eng", "script" => "Latn"},
        "artist-credit" => credit(),
        "release-group" => %{
          "id" => "cd5183e5-d9b2-44f2-8a66-63a20c08614c",
          "title" => "Blackjazz",
          "primary-type" => "Album",
          "secondary-types" => [],
          "first-release-date" => "2010-01-18"
        },
        "label-info" => [],
        "media" => []
      },
      attrs
    )
  end

  defp blackjazz_cd_release do
    release(@blackjazz_cd, %{
      "title" => "Blackjazz",
      "date" => "2010-01-18",
      "country" => "NO",
      "barcode" => "7090014381281",
      "label-info" => [
        %{"catalog-number" => "INDIE045CD", "label" => %{"name" => "Indie Recordings"}}
      ],
      "media" => [
        %{
          "format" => "CD",
          "position" => 1,
          "title" => "Blackjazz",
          "track-count" => 9,
          "tracks" => [
            %{
              "id" => "aaaaaaaa-0000-4000-8000-000000000001",
              "position" => 1,
              "title" => "The Madness and the Damage Done",
              "recording" => %{
                "id" => @madness,
                "title" => "The Madness and the Damage Done",
                "isrcs" => ["NO2EU1001010"],
                "relations" => [
                  %{
                    "type" => "performance",
                    "work" => %{
                      "id" => "cccccccc-0000-4000-8000-00000000work",
                      "title" => "The Madness and the Damage Done",
                      "relations" => [
                        %{
                          "type" => "composer",
                          "artist" => %{
                            "id" => @shining,
                            "name" => "Jørgen Munkeby"
                          }
                        }
                      ]
                    }
                  }
                ]
              }
            },
            %{
              "id" => "aaaaaaaa-0000-4000-8000-000000000002",
              "position" => 2,
              "title" => "Fisheye",
              "recording" => %{
                "id" => @fisheye,
                "title" => "Fisheye",
                "relations" => [
                  %{
                    "type" => "composer",
                    "artist" => %{"id" => @shining, "name" => "Jørgen Munkeby"}
                  }
                ]
              }
            },
            %{
              "id" => "aaaaaaaa-0000-4000-8000-000000000003",
              "position" => 3,
              "title" => "Exit Sun",
              "recording" => %{
                "id" => "4f6d1f6a-0000-4000-8000-000000000099",
                "title" => "Exit Sun"
              }
            }
          ]
        }
      ],
      "track-count" => 9,
      "relations" => [
        %{
          "type" => "discogs",
          "url" => %{"resource" => "https://www.discogs.com/release/2131338"}
        }
      ]
    })
  end

  # The 2024 web download: the same release group as the CD.
  defp blackjazz_web_release do
    release(@blackjazz_web, %{
      "title" => "Blackjazz",
      "date" => "2024",
      "country" => "XW",
      "label-info" => [
        %{"catalog-number" => "[none]", "label" => %{"name" => "Indie Recordings"}}
      ],
      "media" => [%{"format" => "Digital Media", "track-count" => 9}],
      "track-count" => 9
    })
  end

  defp hwp_release do
    release(@hwp, %{
      "title" => "Blackjazz Live at the Heavy Water Plant",
      "date" => "2024-03-01",
      "country" => "NO",
      "barcode" => "3617387955389",
      "release-group" => %{
        "id" => "8f0c1e7a-0000-4000-8000-000000000002",
        "title" => "Blackjazz Live at the Heavy Water Plant",
        "primary-type" => "Album",
        "secondary-types" => ["Live"],
        "first-release-date" => "2024-06-13"
      },
      "label-info" => [
        %{"catalog-number" => "[none]", "label" => %{"name" => "Indie Recordings"}}
      ],
      "media" => [%{"format" => "Digital Media", "track-count" => 2}],
      "track-count" => 2,
      "relations" => [
        %{"type" => "discogs", "url" => %{"resource" => "https://www.discogs.com/release/30001"}}
      ]
    })
  end

  @searches %{
    ~s(barcode:"3617387955389") => [:hwp],
    # Two pressings that share a catalogue number.
    ~s(catno:"RCD2066" AND artist:"Shining") => [:grindstone_cd, :grindstone_reissue],
    ~s(release:"Animal" AND artist:"Shining") => [:animal]
  }

  defp found(:hwp), do: Map.delete(hwp_release(), "relations")

  defp found(:grindstone_cd),
    do:
      release("aaaaaaaa-0000-4000-8000-000000002007", %{
        "title" => "Grindstone",
        "date" => "2007",
        "country" => "NO",
        "label-info" => [
          %{"catalog-number" => "RCD2066", "label" => %{"name" => "Rune Grammofon"}}
        ],
        "media" => [%{"format" => "CD"}],
        "track-count" => 2
      })

  defp found(:grindstone_reissue),
    do:
      release("aaaaaaaa-0000-4000-8000-000000002020", %{
        "title" => "Grindstone",
        "disambiguation" => "2020 reissue",
        "date" => "2020",
        "label-info" => [
          %{"catalog-number" => "RCD2066", "label" => %{"name" => "Rune Grammofon"}}
        ],
        "media" => [%{"format" => "12\" Vinyl"}],
        "track-count" => 2
      })

  defp found(:animal),
    do:
      release("bbbbbbbb-0000-4000-8000-000000002018", %{
        "title" => "Animal",
        "date" => "2018",
        "country" => "NO",
        "media" => [%{"format" => "CD"}],
        "track-count" => 2
      })

  def answer(%Plug.Conn{request_path: "/ws/2/release/" <> id} = conn) do
    case id do
      @blackjazz_cd ->
        Req.Test.json(conn, blackjazz_cd_release())

      @hwp ->
        Req.Test.json(conn, hwp_release())

      @blackjazz_web ->
        Req.Test.json(conn, blackjazz_web_release())

      _ ->
        case Enum.find([:grindstone_cd, :grindstone_reissue, :animal], &(found(&1)["id"] == id)) do
          nil -> conn |> Plug.Conn.put_status(404) |> Req.Test.json(%{"error" => "Not Found"})
          key -> Req.Test.json(conn, found(key))
        end
    end
  end

  # Shining's official release groups, as browsing gives them, with the
  # Discogs Masters MusicBrainz links them to.
  @release_groups [
    {"cd5183e5-d9b2-44f2-8a66-63a20c08614c", "Blackjazz", "2010-01-18", "Album", [], "227594"},
    {"6c0c2f6a-0000-4000-8000-000000002013", "One One One", "2013-04-08", "Album", [], "500"},
    {"6c0c2f6a-0000-4000-8000-000000002011", "Live Blackjazz", "2011-11-11", "Album", ["Live"],
     nil},
    {"8f0c1e7a-0000-4000-8000-000000000002", "Blackjazz Live at the Heavy Water Plant",
     "2024-06-13", "Album", ["Live"], nil},
    {"6c0c2f6a-0000-4000-8000-000000002001", "Where the Ragged People Go", "2001-11-05", "Album",
     [], nil}
  ]

  def answer(%Plug.Conn{request_path: "/ws/2/release-group"} = conn) do
    conn = Plug.Conn.fetch_query_params(conn)

    groups =
      if conn.query_params["artist"] == @shining,
        do:
          for(
            {id, title, date, primary, secondary, master} <- @release_groups,
            do: %{
              "id" => id,
              "title" => title,
              "first-release-date" => date,
              "primary-type" => primary,
              "secondary-types" => secondary,
              "relations" =>
                if(master,
                  do: [
                    %{
                      "type" => "discogs",
                      "url" => %{"resource" => "https://www.discogs.com/master/#{master}"}
                    }
                  ],
                  else: []
                )
            }
          ),
        else: []

    Req.Test.json(conn, %{"release-group-count" => length(groups), "release-groups" => groups})
  end

  def answer(%Plug.Conn{request_path: "/ws/2/artist/" <> @shining} = conn) do
    Req.Test.json(conn, %{
      "id" => @shining,
      "name" => "Shining",
      "relations" => [
        %{"type" => "discogs", "url" => %{"resource" => "https://www.discogs.com/artist/272635"}},
        %{
          "type" => "free streaming",
          "url" => %{"resource" => "https://www.deezer.com/artist/1001"}
        },
        %{
          "type" => "streaming",
          "url" => %{"resource" => "https://tidal.com/browse/artist/5005"}
        },
        %{
          "type" => "streaming",
          "url" => %{"resource" => "https://music.apple.com/us/artist/shining/7007"}
        },
        %{
          "type" => "member of band",
          "direction" => "backward",
          "artist" => %{
            "id" => "6c1d2ea7-0000-4000-8000-000000000123",
            "name" => "Jørgen Munkeby"
          }
        },
        %{
          "type" => "collaboration",
          "direction" => "forward",
          "artist" => %{"id" => "6c1d2ea7-0000-4000-8000-000000000456", "name" => "Ihsahn"}
        },
        %{
          "type" => "tribute",
          "direction" => "backward",
          "artist" => %{"id" => "x", "name" => "Nobody"}
        }
      ]
    })
  end

  def answer(%Plug.Conn{request_path: "/ws/2/url"} = conn) do
    conn = Plug.Conn.fetch_query_params(conn)

    case conn.query_params["resource"] do
      "https://www.discogs.com/artist/272635" ->
        Req.Test.json(conn, %{
          "resource" => "https://www.discogs.com/artist/272635",
          "relations" => [
            %{"type" => "discogs", "artist" => %{"id" => @shining, "name" => "Shining"}}
          ]
        })

      _ ->
        conn |> Plug.Conn.put_status(404) |> Req.Test.json(%{"error" => "Not Found"})
    end
  end

  def answer(%Plug.Conn{request_path: "/ws/2/release"} = conn) do
    conn = Plug.Conn.fetch_query_params(conn)
    browse(conn, conn.query_params["release-group"])
  end

  def answer(conn), do: conn |> Plug.Conn.put_status(404) |> Req.Test.json(%{})

  defp browse(conn, "cd5183e5-d9b2-44f2-8a66-63a20c08614c"),
    do: Req.Test.json(conn, %{"release-count" => 4, "releases" => blackjazz_releases()})

  defp browse(conn, release_group) when is_binary(release_group),
    do: Req.Test.json(conn, %{"release-count" => 0, "releases" => []})

  defp browse(conn, nil) do
    releases = Enum.map(Map.get(@searches, conn.query_params["query"], []), &found/1)
    Req.Test.json(conn, %{"count" => length(releases), "releases" => releases})
  end

  # Blackjazz's official releases, as browsing its release group gives them.
  defp blackjazz_releases do
    edition = fn id, date, country, catno, format, discogs ->
      %{
        "id" => id,
        "title" => "Blackjazz",
        "date" => date,
        "country" => country,
        "label-info" => [%{"catalog-number" => catno, "label" => %{"name" => "Indie Recordings"}}],
        "media" => [%{"format" => format}],
        "relations" =>
          if(discogs,
            do: [
              %{
                "type" => "discogs",
                "url" => %{"resource" => "https://www.discogs.com/release/#{discogs}"}
              }
            ],
            else: []
          )
      }
    end

    [
      edition.(@blackjazz_cd, "2010-01-18", "NO", "INDIE045CD", "CD", "2131338"),
      edition.(
        "1cfdc58a-6ca9-4d41-953e-6aef88ff314a",
        "2010-01-25",
        "NO",
        "INDIE045LP",
        "12\" Vinyl",
        nil
      ),
      # Links to no Discogs release, but its catalogue number and country say which.
      edition.("dddddddd-0000-4000-8000-000000002010", "2010", "RU", "INDIE 045 CD", "CD", nil),
      edition.(@blackjazz_web, "2024", "XW", "[none]", "Digital Media", nil)
    ]
  end
end
