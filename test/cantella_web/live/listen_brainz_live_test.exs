defmodule CantellaWeb.ListenBrainzLiveTest do
  use CantellaWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  describe "as an Admin" do
    setup :log_in_admin

    test "ListenBrainz is on to start, and turns off and on", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/settings/integrations")
      assert has_element?(view, "#listenbrainz-enabled[checked]")
      assert has_element?(view, "#listenbrainz-last-answer", "Never")

      view |> form("#listenbrainz-form", %{enabled: "false"}) |> render_change()
      refute has_element?(view, "#listenbrainz-enabled[checked]")
      refute Cantella.ListenBrainz.enabled?()

      view |> form("#listenbrainz-form", %{enabled: "true"}) |> render_change()
      assert has_element?(view, "#listenbrainz-enabled[checked]")
    end
  end
end
