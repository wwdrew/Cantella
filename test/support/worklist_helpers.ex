defmodule CantellaWeb.WorklistHelpers do
  @moduledoc "Opening the folded Artists on a Metadata worklist page, as a person would."

  import Phoenix.LiveViewTest

  @doc "Clicks every closed Artist's header on the page."
  def open_artists(view) do
    view
    |> render()
    |> then(&Regex.scan(~r/id="([^"]+-artist-[^"]+-toggle)"[^>]*aria-expanded="false"/, &1))
    |> Enum.each(fn [_, id] -> view |> element("##{id}") |> render_click() end)

    view
  end
end
