defmodule SongOrbit.ConversionTest do
  # The ffmpeg probe is cached app-wide, so these run apart from async tests.
  use SongOrbit.DataCase, async: false

  import SongOrbit.AccountsFixtures

  alias SongOrbit.Conversion
  alias SongOrbit.Conversion.Ffmpeg

  @moduletag :tmp_dir

  setup do
    Ffmpeg.forget()
    on_exit(&Ffmpeg.forget/0)
    %{admin: scope_fixture(:admin)}
  end

  # An ffmpeg that only says what it has.
  defp fake_ffmpeg!(dir, encoders) do
    path = Path.join(dir, "ffmpeg-#{System.unique_integer([:positive])}")

    lines =
      Enum.map_join(encoders, "\n", &" A....D #{&1}#{String.duplicate(" ", 20)}Some encoder")

    File.write!(path, """
    #!/bin/sh
    case "$2" in
      -version) echo "ffmpeg version 7.1-fake Copyright (c) the FFmpeg developers" ;;
      -encoders) printf '%s\\n' "Encoders:" " ------" "#{lines}" ;;
    esac
    """)

    File.chmod!(path, 0o755)
    path
  end

  test "the stock ffmpeg: its own AAC, and whatever else it has" do
    assert {:ok, %{version: version, encoders: encoders} = ffmpeg} = Conversion.ffmpeg()
    assert version =~ ~r/\d/
    assert "aac" in encoders
    assert Conversion.aac_encoder(ffmpeg) in ["aac_at", "libfdk_aac", "aac"]
  end

  test "AAC uses the best encoder there is", %{tmp_dir: dir, admin: admin} do
    :ok = Conversion.set_ffmpeg_path(admin, fake_ffmpeg!(dir, ~w(aac libfdk_aac libopus flac)))
    assert {:ok, ffmpeg} = Conversion.ffmpeg()
    assert ffmpeg.version == "7.1-fake"
    assert Conversion.aac_encoder(ffmpeg) == "libfdk_aac"
    assert Conversion.missing_formats(ffmpeg) == ["mp3", "alac"]

    :ok = Conversion.set_ffmpeg_path(admin, fake_ffmpeg!(dir, ~w(aac aac_at libfdk_aac)))
    assert {:ok, ffmpeg} = Conversion.ffmpeg()
    assert Conversion.aac_encoder(ffmpeg) == "aac_at"

    :ok = Conversion.set_ffmpeg_path(admin, "")
    assert Conversion.ffmpeg_path() == "ffmpeg"
  end

  test "only an ffmpeg is taken, and only from an Admin", %{tmp_dir: dir, admin: admin} do
    assert {:error, :not_ffmpeg} = Conversion.set_ffmpeg_path(admin, "/nowhere/ffmpeg")

    not_ffmpeg = Path.join(dir, "echo")
    File.write!(not_ffmpeg, "#!/bin/sh\necho hello\n")
    File.chmod!(not_ffmpeg, 0o755)
    assert {:error, :not_ffmpeg} = Conversion.set_ffmpeg_path(admin, not_ffmpeg)

    assert {:error, :unauthorized} =
             Conversion.set_ffmpeg_path(scope_fixture(:editor), fake_ffmpeg!(dir, ["aac"]))
  end

  test "quality: defaults, the Admin's changes, out of range refused", %{admin: admin} do
    assert %{"aac" => %{"aac_at" => %{"mode" => "tvbr", "tvbr" => 64}}} = Conversion.settings()

    :ok =
      Conversion.set_quality(
        admin,
        "aac",
        %{"mode" => "tvbr", "tvbr" => "91", "bitrate" => "256"},
        "aac_at"
      )

    :ok = Conversion.set_quality(admin, "opus", %{"bitrate" => "96", "vbr" => "on"})

    assert %{
             "aac" => %{"aac_at" => %{"tvbr" => 91}, "aac" => %{"bitrate" => 160}},
             "opus" => %{"bitrate" => 96}
           } = Conversion.settings()

    # TVBR only comes in ffmpeg's steps of 9.
    assert {:error, :invalid} =
             Conversion.set_quality(
               admin,
               "aac",
               %{"mode" => "tvbr", "tvbr" => "63", "bitrate" => "256"},
               "aac_at"
             )

    assert {:error, :invalid} =
             Conversion.set_quality(admin, "mp3", %{
               "mode" => "vbr",
               "vbr" => "12",
               "bitrate" => "320"
             })

    assert {:error, :unauthorized} =
             Conversion.set_quality(scope_fixture(:editor), "opus", %{
               "bitrate" => "96",
               "vbr" => "on"
             })

    :ok = Conversion.reset_quality(admin)
    assert Conversion.settings() == Conversion.defaults()
  end

  test "encodes at once: one fewer than the cores, or the Admin's choice", %{admin: admin} do
    assert Conversion.concurrency() == max(System.schedulers_online() - 1, 1)
    :ok = Conversion.set_concurrency(admin, 3)
    assert Conversion.concurrency() == 3
    assert {:error, :invalid} = Conversion.set_concurrency(admin, 0)
    assert {:error, :unauthorized} = Conversion.set_concurrency(scope_fixture(:editor), 2)
    :ok = Conversion.set_concurrency(admin, nil)
    assert Conversion.concurrency() == max(System.schedulers_online() - 1, 1)
  end

  test "the ffmpeg options for each format" do
    s = Conversion.defaults()

    assert ["-c:a", "aac_at", "-aac_at_mode", "vbr", "-q:a", "7"] =
             Conversion.encoder_args("aac", s, "aac_at")

    assert ["-c:a", "libfdk_aac", "-vbr", "4"] = Conversion.encoder_args("aac", s, "libfdk_aac")
    assert ["-c:a", "aac", "-b:a", "160k"] = Conversion.encoder_args("aac", s, "aac")

    assert ["-c:a", "libopus", "-b:a", "128k", "-vbr", "on"] =
             Conversion.encoder_args("opus", s, nil)

    assert ["-c:a", "libmp3lame", "-q:a", "2"] = Conversion.encoder_args("mp3", s, nil)
    assert ["-c:a", "alac"] = Conversion.encoder_args("alac", s, nil)

    reduce = put_in(s, ["flac", "reduce"], true)
    hi_res = %{bits: 24, sample_rate: 96_000}

    assert ["-c:a", "flac", "-compression_level", "5"] =
             Conversion.encoder_args("flac", s, nil, hi_res)

    assert ["-c:a", "flac", "-compression_level", "5", "-sample_fmt", "s16", "-ar", "44100"] =
             Conversion.encoder_args("flac", reduce, nil, hi_res)

    # Never raised: a CD-quality source keeps what it has.
    assert ["-c:a", "flac", "-compression_level", "5"] =
             Conversion.encoder_args("flac", reduce, nil, %{bits: 16, sample_rate: 44_100})
  end
end
