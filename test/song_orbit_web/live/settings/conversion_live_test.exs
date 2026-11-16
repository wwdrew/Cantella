defmodule SongOrbitWeb.Settings.ConversionLiveTest do
  # The ffmpeg probe is cached app-wide, so these run apart from async tests.
  use SongOrbitWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias SongOrbit.Conversion

  setup do
    SongOrbit.Conversion.Ffmpeg.forget()
    :ok
  end

  describe "as an Admin" do
    setup :log_in_admin

    test "sees the ffmpeg and the AAC encoder in use, and sets quality", %{conn: conn} do
      {:ok, page, _html} = live(conn, ~p"/settings/conversion")
      assert has_element?(page, "#nav-conversion")
      assert has_element?(page, "#conversion-ffmpeg-found")
      assert has_element?(page, "#conversion-aac-encoder")

      page
      |> form("#conversion-opus", %{"bitrate" => "96", "vbr" => "constrained"})
      |> render_submit()

      assert %{"opus" => %{"bitrate" => 96, "vbr" => "constrained"}} = Conversion.settings()

      page |> form("#conversion-aac-aac", %{"bitrate" => "999"}) |> render_submit()
      assert render(page) =~ "out of range"
      assert Conversion.settings()["aac"]["aac"]["bitrate"] == 160

      page |> element("#conversion-reset") |> render_click()
      assert Conversion.settings() == Conversion.defaults()
    end

    test "is told when the ffmpeg can't be used", %{conn: conn} do
      {:ok, page, _html} = live(conn, ~p"/settings/conversion")
      page |> form("#conversion-ffmpeg-form", %{"path" => "/nowhere/ffmpeg"}) |> render_submit()
      assert render(page) =~ "isn&#39;t an ffmpeg"
      assert Conversion.ffmpeg_path() == "ffmpeg"
    end
  end

  describe "as an Editor" do
    setup :log_in_editor

    test "can't open it", %{conn: conn} do
      assert {:error, {:redirect, _}} = live(conn, ~p"/settings/conversion")
    end
  end
end
