defmodule SongOrbit.Countries do
  @moduledoc """
  Release countries as tags and services write them: Picard writes ISO
  codes ("NO"), Discogs writes names ("Norway"), and some regions ("XE"
  for Europe). Only the countries met in practice; others pass through.
  """

  # Picard's code first, then Discogs's name.
  @countries [
    {"NO", "Norway"},
    {"SE", "Sweden"},
    {"DK", "Denmark"},
    {"FI", "Finland"},
    {"IS", "Iceland"},
    {"DE", "Germany"},
    {"FR", "France"},
    {"NL", "Netherlands"},
    {"BE", "Belgium"},
    {"IT", "Italy"},
    {"ES", "Spain"},
    {"PT", "Portugal"},
    {"AT", "Austria"},
    {"CH", "Switzerland"},
    {"PL", "Poland"},
    {"CZ", "Czech Republic"},
    {"IE", "Ireland"},
    {"GB", "UK"},
    {"US", "US"},
    {"CA", "Canada"},
    {"MX", "Mexico"},
    {"BR", "Brazil"},
    {"AR", "Argentina"},
    {"AU", "Australia"},
    {"NZ", "New Zealand"},
    {"JP", "Japan"},
    {"KR", "South Korea"},
    {"CN", "China"},
    {"RU", "Russia"},
    {"XE", "Europe"},
    {"XW", "Worldwide"}
  ]

  @aliases %{"uk" => "GB", "united kingdom" => "GB", "united states" => "US", "usa" => "US"}

  @by_code Map.new(@countries, fn {code, name} -> {String.downcase(code), name} end)
  @by_name Map.new(@countries, fn {code, name} -> {String.downcase(name), code} end)

  @doc "A country's code (\"NO\") from a code or a name, or nil when unknown."
  def code(nil), do: nil

  def code(text) do
    key = text |> String.trim() |> String.downcase()

    cond do
      Map.has_key?(@aliases, key) -> @aliases[key]
      Map.has_key?(@by_code, key) -> String.upcase(key)
      Map.has_key?(@by_name, key) -> @by_name[key]
      true -> nil
    end
  end

  @doc "How two countries compare: by code when known, else by lower-case text."
  def comparable(nil), do: nil

  def comparable(text) do
    case String.trim(text) do
      "" -> nil
      trimmed -> code(trimmed) || String.downcase(trimmed)
    end
  end
end
