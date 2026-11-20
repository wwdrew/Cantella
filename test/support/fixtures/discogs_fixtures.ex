defmodule Cantella.DiscogsFixtures do
  @moduledoc """
  Discogs answers shaped like the real API's, trimmed to what Cantella
  reads. Two Shinings, as on Discogs: "Shining (2)" is the Norwegian band.
  """

  import ExUnit.Callbacks, only: [on_exit: 1]

  @doc "Sets a Discogs token for the test."
  def connect_discogs do
    Application.put_env(:cantella, :discogs_token, "test-token")
    on_exit(fn -> Application.delete_env(:cantella, :discogs_token) end)
  end

  @doc "Answers Discogs requests with `fun`, or the default answers below."
  def stub_discogs(fun \\ &answer/1) do
    # Deezer is asked for similar artists during Discogs refreshes.
    Cantella.DeezerFixtures.stub_deezer()
    Req.Test.stub(Cantella.Discogs.Client, fun)
  end

  @artists %{
    "272635" => %{
      "name" => "Shining (2)",
      "profile" => "[a=Jørgen Munkeby]'s Norwegian jazz/metal band from Oslo. [a123]",
      "members" => [
        %{"id" => 123, "name" => "Jørgen Munkeby", "active" => true},
        %{"id" => 124, "name" => "Torstein Lofthus", "active" => true}
      ],
      "groups" => [],
      "aliases" => []
    },
    "517" => %{
      "name" => "Shining",
      "profile" => "Swedish black metal band."
    },
    "10263" => %{
      "name" => "David Bowie",
      "profile" => "English singer-songwriter."
    },
    "1" => %{"name" => "Wrong", "profile" => nil},
    "41" => %{
      "name" => "Pantera",
      "profile" => "American heavy metal band from Arlington, Texas."
    }
  }

  @searches %{
    "shining" => [
      %{"id" => 517, "title" => "Shining", "thumb" => "https://i.discogs.com/517.jpg"},
      %{
        "id" => 272_635,
        "title" => "Shining (2)",
        "thumb" => "https://st.discogs.com/images/spacer.gif",
        "cover_image" => "https://i.discogs.com/272635.jpg"
      }
    ],
    "david bowie" => [%{"id" => 10263, "title" => "David Bowie", "thumb" => ""}],
    "pantera" => [%{"id" => 41, "title" => "Pantera", "thumb" => ""}],
    # Free-text edition search for a live recording auto-search missed.
    "shining london" => [
      %{
        "id" => 30_010,
        "type" => "release",
        "title" => "Shining (2) - Blackjazz",
        "year" => "2024",
        "country" => "Norway",
        "format" => ["File", "FLAC", "Album"],
        "label" => ["Indie Recordings"],
        "catno" => "none",
        "barcode" => []
      }
    ]
  }

  def answer(%Plug.Conn{request_path: "/oauth/identity"} = conn),
    do: Req.Test.json(conn, %{"username" => "drew", "id" => 1})

  # drew's collection, in two pages: two copies of the Blackjazz CD in two
  # folders, the Blackjazz LP, and a download; the wantlist, with a note.
  @basic %{
    "2131338" => %{
      "id" => 2_131_338,
      "master_id" => 227_594,
      "title" => "Blackjazz",
      "year" => 2010,
      "cover_image" => "https://i.discogs.com/2131338.jpg",
      "formats" => [%{"name" => "CD", "qty" => "1", "descriptions" => ["Album"]}],
      "artists" => [%{"name" => "Shining (2)", "anv" => "", "join" => ""}]
    },
    "2222222" => %{
      "id" => 2_222_222,
      "master_id" => 227_594,
      "title" => "Blackjazz",
      "year" => 2010,
      "formats" => [%{"name" => "Vinyl", "qty" => "2", "descriptions" => ["LP", "Album"]}],
      "artists" => [%{"name" => "Shining (2)", "anv" => "", "join" => ""}]
    },
    "3333333" => %{
      "id" => 3_333_333,
      "master_id" => 0,
      "title" => "One One One",
      "year" => 2013,
      "formats" => [%{"name" => "File", "qty" => "1", "descriptions" => ["FLAC", "Album"]}],
      "artists" => [
        %{"name" => "Shining (2)", "anv" => "", "join" => "&"},
        %{"name" => "Guest", "anv" => "", "join" => ""}
      ]
    },
    "4444444" => %{
      "id" => 4_444_444,
      "master_id" => 0,
      "title" => "Animal",
      "year" => 2018,
      "formats" => [%{"name" => "Vinyl", "qty" => "1", "descriptions" => ["LP"]}],
      "artists" => [%{"name" => "Shining (2)", "anv" => "", "join" => ""}]
    }
  }

  @collection_pages [
    [
      %{
        "basic_information" => @basic["2131338"],
        "folder_id" => 1,
        "date_added" => "2019-03-01T10:00:00-08:00"
      },
      %{
        "basic_information" => @basic["2131338"],
        "folder_id" => 7,
        "date_added" => "2021-05-01T10:00:00-07:00"
      }
    ],
    [
      %{
        "basic_information" => @basic["2222222"],
        "folder_id" => 7,
        "date_added" => "2020-01-01T10:00:00-08:00"
      },
      %{
        "basic_information" => @basic["3333333"],
        "folder_id" => 1,
        "date_added" => "2022-01-01T10:00:00-08:00"
      }
    ]
  ]

  def answer(%Plug.Conn{request_path: "/users/drew/collection/folders"} = conn),
    do:
      Req.Test.json(conn, %{
        "folders" => [
          %{"id" => 0, "name" => "All"},
          %{"id" => 1, "name" => "Uncategorized"},
          %{"id" => 7, "name" => "Shelf"}
        ]
      })

  def answer(%Plug.Conn{request_path: "/users/drew/collection/folders/0/releases"} = conn) do
    conn = Plug.Conn.fetch_query_params(conn)
    page = String.to_integer(conn.query_params["page"] || "1")

    Req.Test.json(conn, %{
      "pagination" => %{"page" => page, "pages" => length(@collection_pages)},
      "releases" => Enum.at(@collection_pages, page - 1, [])
    })
  end

  def answer(%Plug.Conn{request_path: "/users/drew/wants"} = conn),
    do:
      Req.Test.json(conn, %{
        "pagination" => %{"page" => 1, "pages" => 1},
        "wants" => [
          %{
            "id" => 4_444_444,
            "notes" => "Only the clear vinyl",
            "date_added" => "2023-01-01T10:00:00-08:00",
            "basic_information" => @basic["4444444"]
          }
        ]
      })

  def answer(%Plug.Conn{request_path: "/users/hidden/" <> _} = conn),
    do:
      conn
      |> Plug.Conn.put_status(403)
      |> Req.Test.json(%{"message" => "You don't have permission to access this resource."})

  def answer(%Plug.Conn{request_path: "/releases/2131338"} = conn) do
    Req.Test.json(conn, %{
      "id" => 2_131_338,
      "title" => "Blackjazz",
      "master_id" => 227_594,
      "formats" => [%{"name" => "CD", "qty" => "1", "descriptions" => ["Album"]}],
      "artists" => [%{"id" => 272_635, "name" => "Shining (2)", "anv" => ""}],
      "labels" => [%{"name" => "Indie Recordings", "catno" => "INDIE045CD"}],
      "country" => "Norway",
      "released" => "2010-01-18",
      "genres" => ["Rock", "Jazz"],
      "styles" => ["Jazz-Rock", "Avantgarde"],
      "identifiers" => [
        %{"type" => "Barcode", "value" => "7 090014 381281"},
        %{"type" => "Matrix / Runout", "value" => "INDIE045CD 01"}
      ],
      "images" => [
        %{"type" => "secondary", "uri" => "https://i.discogs.com/blackjazz-back.jpeg"},
        %{"type" => "primary", "uri" => "https://i.discogs.com/blackjazz-front.jpeg"}
      ],
      # Discogs spells titles in Title Case.
      "tracklist" => [
        %{
          "position" => "1",
          "type_" => "track",
          "title" => "The Madness And The Damage Done",
          "extraartists" => [
            %{"role" => "Composed By", "name" => "Jørgen Munkeby"}
          ]
        },
        %{
          "position" => "2",
          "type_" => "track",
          "title" => "Fisheye",
          "extraartists" => [
            %{"role" => "Written-By", "name" => "Jørgen Munkeby"}
          ]
        },
        %{"position" => "", "type_" => "heading", "title" => "Bonus"},
        %{"position" => "3", "type_" => "track", "title" => "Exit Sun"}
      ]
    })
  end

  # Main releases of Shining (2)'s Masters, for their formats.
  @formats %{
    "5001" => [%{"name" => "CD", "descriptions" => ["Album"]}],
    "5011" => [%{"name" => "File", "descriptions" => ["Single"]}],
    "5021" => [%{"name" => "CD", "descriptions" => ["Album"]}],
    "5031" => [%{"name" => "CD", "qty" => "2", "descriptions" => ["Album"]}],
    "5041" => [%{"name" => "File", "descriptions" => ["Album"]}]
  }

  def answer(%Plug.Conn{request_path: "/releases/" <> id} = conn)
      when is_map_key(@formats, id),
      do: Req.Test.json(conn, %{"id" => id, "formats" => @formats[id]})

  # Editions found by barcode or catalogue number, in full.
  @editions %{
    "30001" => %{
      "title" => "Blackjazz Live At The Heavy Water Plant",
      "year" => 2024,
      "country" => "Norway",
      "master_id" => 504,
      "artists" => [%{"id" => 272_635, "name" => "Shining (2)"}],
      "labels" => [%{"name" => "Indie Recordings", "catno" => "INDIE300"}],
      "formats" => [%{"name" => "File", "descriptions" => ["FLAC", "Album"]}],
      "identifiers" => [%{"type" => "Barcode", "value" => "3 617387 955389"}],
      "tracklist" => [
        %{"position" => "1", "type_" => "track", "title" => "T1", "duration" => "3:45"},
        %{"position" => "2", "type_" => "track", "title" => "T2", "duration" => "4:01"}
      ]
    },
    "30002" => %{
      "title" => "Dirty Bomb (KGC)",
      "year" => 2006,
      "country" => "US",
      "master_id" => nil,
      "artists" => [%{"id" => 9, "name" => "KMFDM"}],
      "labels" => [%{"name" => "KMFDM Records", "catno" => "KMFDM004"}],
      "formats" => [%{"name" => "File", "descriptions" => ["FLAC"]}],
      "identifiers" => [],
      "tracklist" => [
        %{"position" => "1", "type_" => "track", "title" => "T1"},
        %{"position" => "2", "type_" => "track", "title" => "T2"}
      ]
    },
    # A web edition of Blackjazz, under its Master.
    "30010" => %{
      "title" => "Blackjazz",
      "year" => 2024,
      "country" => "Norway",
      "master_id" => 227_594,
      "artists" => [%{"id" => 272_635, "name" => "Shining (2)"}],
      "labels" => [%{"name" => "Indie Recordings", "catno" => "none"}],
      "formats" => [%{"name" => "File", "descriptions" => ["FLAC", "Album"]}],
      "identifiers" => [],
      "genres" => ["Rock"],
      "styles" => ["Jazz-Rock", "Avantgarde"],
      "tracklist" => [
        %{"position" => "1", "type_" => "track", "title" => "T1"},
        %{"position" => "2", "type_" => "track", "title" => "T2"}
      ]
    },
    # The catalogue number agrees, but Discogs lists ten differently titled tracks.
    "30003" => %{
      "title" => "Grindstone",
      "year" => 2007,
      "country" => "Norway",
      "master_id" => 505,
      "artists" => [%{"id" => 272_635, "name" => "Shining (2)"}],
      "labels" => [%{"name" => "Rune Grammofon", "catno" => "RCD2066"}],
      "formats" => [%{"name" => "CD", "descriptions" => ["Album"]}],
      "identifiers" => [],
      "tracklist" =>
        Enum.map(1..10, fn n ->
          %{"position" => "#{n}", "type_" => "track", "title" => "Grindstone #{n}"}
        end)
    }
  }

  def answer(%Plug.Conn{request_path: "/releases/" <> id} = conn)
      when is_map_key(@editions, id),
      do: Req.Test.json(conn, Map.put(@editions[id], "id", String.to_integer(id)))

  @found %{
    {"barcode", "3617387955389"} => [
      %{
        "id" => 30_001,
        "type" => "release",
        "title" => "Shining (2) - Blackjazz Live At The Heavy Water Plant",
        "year" => "2024",
        "country" => "Norway",
        "format" => ["File", "FLAC", "Album"],
        "label" => ["Indie Recordings"],
        "catno" => "INDIE300",
        "barcode" => ["3 617387 955389"]
      }
    ],
    {"catno", "KMFDM004"} => [
      %{
        "id" => 30_002,
        "type" => "release",
        "title" => "KMFDM - Dirty Bomb (KGC)",
        "year" => "2006",
        "country" => "US",
        "format" => ["File", "FLAC"],
        "label" => ["KMFDM Records"],
        "catno" => "KMFDM004",
        "barcode" => []
      }
    ],
    {"catno", "RCD2066"} => [
      %{
        "id" => 30_003,
        "type" => "release",
        "title" => "Shining (2) - Grindstone",
        "year" => "2007",
        "country" => "Norway",
        "format" => ["CD", "Album"],
        "label" => ["Rune Grammofon"],
        "catno" => "RCD2066",
        "barcode" => []
      },
      # Someone else's record with the same number.
      %{
        "id" => 30_009,
        "type" => "release",
        "title" => "Supersilent - 6",
        "catno" => "RCD2066",
        "label" => ["Rune Grammofon"]
      }
    ]
  }

  # Shining (2)'s list as Discogs gives it, over two pages, trimmed.
  @discography [
    [
      %{
        "type" => "master",
        "id" => 227_594,
        "title" => "Blackjazz",
        "year" => 2010,
        "main_release" => 2_131_338,
        "role" => "Main",
        "thumb" => "https://i.discogs.com/bj.jpg"
      },
      %{
        "type" => "master",
        "id" => 500,
        "title" => "One One One",
        "year" => 2013,
        "main_release" => 5001,
        "role" => "Main",
        "thumb" => ""
      },
      %{
        "type" => "master",
        "id" => 501,
        "title" => "Animal",
        "year" => 2018,
        "main_release" => 5011,
        "role" => "Main",
        "thumb" => ""
      },
      %{
        "type" => "master",
        "id" => 502,
        "title" => "Animal",
        "year" => 2018,
        "main_release" => 5021,
        "role" => "Main",
        "thumb" => ""
      },
      %{
        "type" => "release",
        "id" => 21_578_791,
        "title" => "House Of Control",
        "year" => 2015,
        "format" => "CDr, Single, Promo",
        "role" => "Main",
        "thumb" => ""
      },
      %{
        "type" => "release",
        "id" => 77,
        "title" => "Metal Hammer Sampler",
        "year" => 2010,
        "format" => "CD, Compilation",
        "role" => "TrackAppearance",
        "thumb" => ""
      }
    ],
    [
      %{
        "type" => "master",
        "id" => 503,
        "title" => "Live Blackjazz",
        "year" => 2011,
        "main_release" => 5031,
        "role" => "Main",
        "thumb" => ""
      },
      %{
        "type" => "release",
        "id" => 900,
        "title" => "Live In Oslo",
        "year" => 2012,
        "format" => "CD, Unofficial Release",
        "role" => "Main",
        "thumb" => ""
      },
      %{
        "type" => "master",
        "id" => 504,
        "title" => "Blackjazz Live At The Heavy Water Plant",
        "year" => 2024,
        "main_release" => 5041,
        "role" => "Main",
        "thumb" => ""
      }
    ]
  ]

  # A Master's versions as Discogs lists them: "format" holds only the
  # descriptions, the media are in "major_formats".
  # Blackjazz's versions as Discogs lists them, with a bootleg left out.
  def answer(%Plug.Conn{request_path: "/masters/227594/versions"} = conn) do
    version = fn id, format, country, catno ->
      %{
        "id" => id,
        "title" => "Blackjazz",
        "format" => format,
        "major_formats" => ["CD"],
        "label" => "Indie Recordings",
        "catno" => catno,
        "country" => country,
        "released" => "2010"
      }
    end

    Req.Test.json(conn, %{
      "pagination" => %{"page" => 1, "pages" => 1},
      "versions" => [
        version.(2_131_338, "Album", "Norway", "INDIE045CD"),
        version.(3_308_196, "Album, Promo", "Norway", "INDIE045CD"),
        version.(2_494_167, "Album", "Russia", "INDIE045CD"),
        version.(999_001, "Album, Unofficial Release", "Russia", "none")
      ]
    })
  end

  def answer(%Plug.Conn{request_path: "/masters/500/versions"} = conn) do
    Req.Test.json(conn, %{
      "versions" => [
        %{
          "id" => 6001,
          "title" => "One One One",
          "format" => "Album",
          "major_formats" => ["CD"],
          "label" => "Indie Recordings",
          "catno" => "INDIE166CD",
          "country" => "Norway",
          "released" => "2013"
        },
        %{
          "id" => 6002,
          "title" => "One One One",
          "format" => "LP, Album",
          "major_formats" => ["Vinyl"],
          "label" => "Indie Recordings",
          "catno" => "INDIE166LP",
          "country" => "Norway",
          "released" => "2013"
        }
      ]
    })
  end

  def answer(%Plug.Conn{request_path: "/artists/272635/releases"} = conn) do
    conn = Plug.Conn.fetch_query_params(conn)
    page = String.to_integer(conn.query_params["page"] || "1")

    Req.Test.json(conn, %{
      "pagination" => %{"page" => page, "pages" => length(@discography)},
      "releases" => Enum.at(@discography, page - 1, [])
    })
  end

  # Releases and masters by title, as Discogs names them: "Artist - Title".
  @titles %{
    "blackjazz" => [
      %{"type" => "master", "title" => "Shining (2) - Blackjazz"},
      %{"type" => "release", "title" => "Shining (2) - Blackjazz"},
      %{"type" => "release", "title" => "Shining (2) - Blackjazz Live At The Heavy Water Plant"}
    ],
    "low" => [%{"type" => "master", "title" => "David Bowie - Low"}],
    # Two Animals, and nothing to tell them apart but the title.
    "animal" => [
      %{"id" => 5011, "type" => "release", "title" => "Shining (2) - Animal", "year" => "2018"},
      %{"id" => 5021, "type" => "release", "title" => "Shining (2) - Animal", "year" => "2018"}
    ]
  }

  def answer(%Plug.Conn{request_path: "/database/search"} = conn) do
    conn = Plug.Conn.fetch_query_params(conn)

    results =
      case conn.query_params do
        %{"barcode" => code} -> Map.get(@found, {"barcode", code}, [])
        %{"catno" => catno} -> Map.get(@found, {"catno", catno}, [])
        %{"release_title" => title} -> Map.get(@titles, String.downcase(title), [])
        %{"q" => q} -> Map.get(@searches, String.downcase(q), [])
      end

    Req.Test.json(conn, %{"results" => results})
  end

  def answer(%Plug.Conn{request_path: "/artists/" <> rest} = conn) do
    case {String.split(rest, "/"), conn} do
      {[id], conn} when is_map_key(@artists, id) ->
        Req.Test.json(conn, @artists[id])

      _ ->
        not_found(conn)
    end
  end

  def answer(conn), do: not_found(conn)

  defp not_found(conn),
    do: conn |> Plug.Conn.put_status(404) |> Req.Test.json(%{"message" => "Not found."})
end
