defmodule CantellaWeb.EventHandlers.Suggestion do
  @moduledoc """
  What a page does with the Suggestion events its components send: each
  `handle/3` runs one against the context with the Scope, and answers what to
  flash, `{:info | :error, message}`.
  """

  alias Cantella.Suggestions

  @doc """
  Handles the events these components send, for any page: `{:preview,
  release_id, wanted}` to show the preview, or `{kind, message}` to flash.
  The page passes `wanted` back as `preview`, and hears `{:preview_closed,
  message}` when it's written or cancelled.
  """
  def handle("suggestions-preview", %{"release" => id} = params, _scope) do
    # A line can stand for several tracks: "a,b".
    chosen =
      for {names, source} <- params["choose"] || %{},
          source != "",
          name <- String.split(names, ","),
          do: "#{name}:#{source}"

    case (params["use"] || []) ++ chosen do
      [] -> {:error, "Tick the values to write first."}
      wanted -> {:preview, id, Enum.join(wanted, ",")}
    end
  end

  def handle("suggestions-keep", %{"release" => id, "field" => names}, scope) do
    names
    |> String.split(",")
    |> Enum.reduce_while(:ok, fn name, :ok ->
      case keep(scope, id, name) do
        :ok -> {:cont, :ok}
        error -> {:halt, error}
      end
    end)
    |> result("Kept yours. It won't be suggested again.")
  end

  def handle(
        "suggestions-group",
        %{"release" => id, "other" => other, "same" => same},
        scope
      ) do
    result(
      Suggestions.group(scope, id, other, same == "true"),
      if(same == "true", do: "Grouped.", else: "Kept apart.")
    )
  end

  defp keep(scope, id, "track:" <> _ = key), do: Suggestions.keep(scope, id, key)

  defp keep(scope, id, name) do
    case Enum.find(Suggestions.fields(), &(to_string(&1) == name)) do
      nil -> :error
      field -> Suggestions.keep(scope, id, field)
    end
  end

  defp result(:ok, message), do: {:info, message}
  defp result({:error, :unauthorized}, _), do: {:error, "You can't change this."}
  defp result(_, _), do: {:error, "That didn't work. Try again."}
end
