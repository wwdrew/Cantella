defmodule CantellaWeb.BoundaryTest do
  # ADR-0013: queries live in the contexts, where the Scope is checked.
  use ExUnit.Case, async: true

  @forbidden [
    {~r/\bRepo\./, "calls Repo"},
    {~r/alias Cantella\.Repo\b|Cantella\.\{[^}]*\bRepo\b/s, "aliases Repo"},
    {~r/\bimport Ecto\.Query\b/, "imports Ecto.Query"}
  ]

  test "the web layer never touches Repo or builds queries" do
    offences =
      for path <- Path.wildcard("lib/cantella_web/**/*.{ex,heex}"),
          source = File.read!(path),
          {pattern, what} <- @forbidden,
          Regex.match?(pattern, source),
          do: "#{path} #{what}"

    assert offences == [], """
    Move these into the context that owns the data (ADR-0013):

    #{Enum.join(offences, "\n")}
    """
  end

  test "PubSub goes through Cantella.Events, so tests hear only their own broadcasts" do
    offences =
      for path <- Path.wildcard("lib/**/*.ex"),
          path != "lib/cantella/events.ex",
          Regex.match?(~r/Phoenix\.PubSub\.(subscribe|broadcast)/, File.read!(path)),
          do: path

    assert offences == [], """
    Use Cantella.Events.subscribe/1 and broadcast/2 instead of Phoenix.PubSub:

    #{Enum.join(offences, "\n")}
    """
  end
end
