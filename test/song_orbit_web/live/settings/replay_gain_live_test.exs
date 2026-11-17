defmodule SongOrbitWeb.Settings.ReplayGainLiveTest do
  # Settings are app-wide.
  use SongOrbitWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias SongOrbit.ReplayGain

  describe "as an Admin" do
    setup :log_in_admin

    test "switches measuring off and on, and saves how many at once", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/settings/replaygain")
      assert has_element?(view, "#replaygain-status", "0 sets of files measured")

      view |> element("#replaygain-enabled-toggle") |> render_click()
      refute ReplayGain.enabled?()
      view |> element("#replaygain-enabled-toggle") |> render_click()
      assert ReplayGain.enabled?()

      assert ReplayGain.soundcheck?()
      view |> element("#replaygain-soundcheck-toggle") |> render_click()
      refute ReplayGain.soundcheck?()
      view |> element("#replaygain-soundcheck-toggle") |> render_click()
      assert ReplayGain.soundcheck?()

      view |> form("#replaygain-concurrency-form", %{"n" => "2"}) |> render_submit()
      assert ReplayGain.concurrency() == 2

      view |> form("#replaygain-concurrency-form", %{"n" => "99"}) |> render_submit()
      assert render(view) =~ "Give a number from 1 to 32."

      view |> form("#replaygain-concurrency-form", %{"n" => ""}) |> render_submit()
      assert ReplayGain.concurrency() == max(System.schedulers_online() - 1, 1)
    end
  end

  test "only Admins", %{conn: conn} do
    %{conn: conn} = log_in_editor(%{conn: conn})
    assert {:error, {:redirect, _}} = live(conn, ~p"/settings/replaygain")
  end
end
