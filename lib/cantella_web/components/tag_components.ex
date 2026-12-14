defmodule CantellaWeb.TagComponents do
  @moduledoc "Tag names that say what they're for."
  use Phoenix.Component

  alias Cantella.Tagging

  @doc "A tag's name, with its explanation on hover."
  attr :field, :any, required: true, doc: "a field atom, or its name as stored"

  def tag_name(assigns) do
    assigns = assign(assigns, help: Tagging.help(assigns.field))

    ~H"""
    <span
      title={@help}
      class={@help && "cursor-help underline decoration-dotted decoration-faint underline-offset-4"}
    >
      {Tagging.label(@field)}
    </span>
    """
  end

  @doc "How the two dates differ, shown where either is edited or reviewed."
  attr :class, :any, default: nil

  def dates_note(assigns) do
    ~H"""
    <p class={["text-xs text-muted", @class]}>
      <span class="font-medium">Release date</span>
      is when your copy came out. <span class="font-medium">Original date</span>
      is when the music first came out. They can
      differ: a 1994 album bought as a 2004 remaster is original 1994, release 2004.
    </p>
    """
  end
end
