defmodule Cantella.Catalogue.SortName do
  @moduledoc """
  Where an Artist sorts in lists: "The Cult" under C (the default, as
  MusicBrainz and most players do it) or under T. One setting for the
  whole library.

  The query macros and `key/2` must agree: they give the same text, so a
  letter heading matches where the Artist lands in the list.
  """
  alias Cantella.{Authorization, Settings}
  alias Cantella.Accounts.Scope

  @setting "artists_the_first"

  @doc "True when \"The Cult\" sorts under T rather than C."
  def the_first?, do: Settings.get(@setting) == true

  def set_the_first(%Scope{} = scope, on?) when is_boolean(on?) do
    with :ok <- Authorization.authorize(scope, :manage_settings) do
      Settings.put(@setting, if(on?, do: true))
    end
  end

  @doc "The text an Artist sorts by, lower-cased."
  def key(sort_name, name, the_first? \\ the_first?()) do
    text =
      if the_first? do
        if sort_name,
          do: Regex.replace(~r/^(.+), the$/i, sort_name, "The \\1"),
          else: name
      else
        Regex.replace(~r/^the\s+/i, sort_name || name || "", "")
      end

    String.downcase(text || "")
  end

  @doc "SQL for `key/2`, in a query."
  defmacro sort_key(sort_name, name) do
    quote do
      fragment(
        """
        lower(coalesce(CASE WHEN ? THEN coalesce(regexp_replace(?, '^(.+), the$', 'The \\1', 'i'), ?)
        ELSE regexp_replace(coalesce(?, ?), '^the\\s+', '', 'i') END, ''))
        """,
        ^Cantella.Catalogue.SortName.the_first?(),
        unquote(sort_name),
        unquote(name),
        unquote(sort_name),
        unquote(name)
      )
    end
  end

  @doc "SQL for the first letter of `key/2`, upper-cased."
  defmacro first_letter(sort_name, name) do
    quote do
      fragment(
        "upper(left(?, 1))",
        Cantella.Catalogue.SortName.sort_key(unquote(sort_name), unquote(name))
      )
    end
  end
end
