defmodule Cantella.Casing do
  @moduledoc """
  How titles are capitalised (#169): as a source has them, or in Title
  Case (`Cantella.TitleCase`). The Editor's preference applies to the
  values sources suggest for album titles, track titles and disc
  subtitles, so what's offered is already in their style. Nothing in a
  file changes by itself; a title that differs from it is only ever a
  Suggested value to accept.
  """

  alias Cantella.{Authorization, Settings, TitleCase}
  alias Cantella.Accounts.Scope

  @style "title_case_style"
  @exceptions "title_case_exceptions"
  # The fields that are titles: a Release's album, a track's title and
  # its disc's subtitle.
  @title_fields [:album, :title, :discsubtitle]

  @doc "`:title` (Title Case) or `:as_is` (the default)."
  def style, do: if(Settings.get(@style) == "title", do: :title, else: :as_is)

  @doc "Spellings Title Case keeps exactly, such as `deadmau5`."
  def exceptions, do: Settings.get(@exceptions, [])

  def set_style(%Scope{} = scope, style) when style in [:title, :as_is] do
    with :ok <- Authorization.authorize(scope, :manage_settings) do
      Settings.put(@style, if(style == :title, do: "title"))
    end
  end

  @doc "Sets the exceptions from text, one per line (or comma-separated); duplicates are dropped."
  def set_exceptions(%Scope{} = scope, text) when is_binary(text) do
    with :ok <- Authorization.authorize(scope, :manage_settings) do
      list =
        text
        |> String.split(~r/[\n,]/u, trim: true)
        |> Enum.map(&String.trim/1)
        |> Enum.reject(&(&1 == ""))
        |> Enum.uniq()

      Settings.put(@exceptions, if(list != [], do: list))
    end
  end

  @doc "Whether `field` is a title the style covers."
  def title_field?(field), do: field in @title_fields

  @doc "A source's `value` for `field` in the Editor's style; other fields and values pass through."
  def apply(field, value) when field in @title_fields and is_binary(value),
    do: styler().(field, value)

  def apply(_field, value), do: value

  @doc "`apply/2` with the preference read once, for going through many values."
  def styler do
    case style() do
      :title ->
        exceptions = exceptions()

        fn
          field, value when field in @title_fields and is_binary(value) ->
            TitleCase.convert(value, exceptions)

          _field, value ->
            value
        end

      :as_is ->
        fn _field, value -> value end
    end
  end
end
