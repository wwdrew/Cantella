defmodule Cantella.Suggestions.DateStyle do
  @moduledoc """
  How precise a date should be, set once for the whole library.

    * `"fullest"` (the default): a date never loses its month or day to a
      source that holds less. "1990-08-28" stays.
    * `"source"`: the deciding source's date wins as it is written, so its
      "1990" can replace a fuller "1990-08-28" in the files.
    * `"year"`: dates are kept as the year alone. A fuller date in the
      files is proposed as its year.

  Either way nothing is written by itself: a difference is a Suggested
  value to accept.
  """

  alias Cantella.{Authorization, Settings}
  alias Cantella.Accounts.Scope

  @setting "date_style"
  @choices ["fullest", "source", "year"]

  @doc "The style: \"fullest\" (the default), \"source\" or \"year\"."
  def get do
    case Settings.get(@setting) do
      choice when choice in @choices -> choice
      _ -> "fullest"
    end
  end

  @doc "Sets the style. Admins only."
  def set(%Scope{} = scope, choice) when choice in @choices do
    with :ok <- Authorization.authorize(scope, :manage_settings) do
      Settings.put(@setting, if(choice == "fullest", do: nil, else: choice))
    end
  end

  @doc "A date written the way the style keeps it (only `\"year\"` shortens one)."
  def apply_to("year", date) when is_binary(date) do
    case Regex.run(~r/\A\s*(\d{4})(?:\D|\z)/, date) do
      [_, year] -> year
      nil -> date
    end
  end

  def apply_to(_style, date), do: date
end
