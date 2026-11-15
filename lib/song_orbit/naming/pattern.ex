defmodule SongOrbit.Naming.Pattern do
  @moduledoc """
  Naming Patterns in MusicBrainz Picard's file naming script syntax
  (ADR-0010): `%variable%`, `$function(argument,…)`, `\\` escaping the next
  character, and `/` between folders. Line breaks are ignored, as Picard
  ignores them, so long patterns can be spread over lines.

  Supports the functions naming scripts commonly use (`functions/0`); any
  other is an error, never silently dropped. An unknown variable is empty,
  as in Picard.
  """

  @functions ~w(if if2 noop num eq ne gt gte lt lte and or not left right len
                lower upper replace trim firstalphachar)
  def functions, do: @functions

  @typep node_ :: {:text, String.t()} | {:var, String.t()} | {:call, String.t(), [[node_]]}

  @doc "Parses a pattern, or says what's wrong with it."
  @spec parse(String.t()) :: {:ok, [node_]} | {:error, String.t()}
  def parse(text) when is_binary(text) do
    text = String.replace(text, ["\r\n", "\n", "\r"], "")

    case nodes(text, :top) do
      {:ok, nodes, ""} -> {:ok, nodes}
      {:ok, _nodes, rest} -> {:error, "Unexpected \"#{String.first(rest)}\""}
      {:error, _} = error -> error
    end
  end

  # Reads nodes until the end, or (inside a function) an unescaped "," or ")".
  defp nodes(text, context, acc \\ [], buffer \\ "")

  defp nodes("", :top, acc, buffer), do: {:ok, finish(acc, buffer), ""}
  defp nodes("", :arg, _acc, _buffer), do: {:error, "A function is missing its \")\""}

  defp nodes(<<"\\", char::utf8, rest::binary>>, context, acc, buffer),
    do: nodes(rest, context, acc, buffer <> <<char::utf8>>)

  defp nodes(<<c, _::binary>> = rest, :arg, acc, buffer) when c in [?,, ?)],
    do: {:ok, finish(acc, buffer), rest}

  defp nodes("%" <> rest, context, acc, buffer) do
    case Regex.run(~r/^([A-Za-z0-9_:~\-]+)%/, rest) do
      [whole, name] ->
        nodes(
          binary_part(rest, byte_size(whole), byte_size(rest) - byte_size(whole)),
          context,
          [{:var, name} | flush(acc, buffer)],
          ""
        )

      nil ->
        {:error, "A variable is missing its closing \"%\""}
    end
  end

  defp nodes("$" <> rest, context, acc, buffer) do
    with [whole, name] <- Regex.run(~r/^([A-Za-z0-9_]+)\(/, rest),
         rest = binary_part(rest, byte_size(whole), byte_size(rest) - byte_size(whole)),
         {:ok, args, rest} <- args(rest, []) do
      if name in @functions,
        do: nodes(rest, context, [{:call, name, args} | flush(acc, buffer)], ""),
        else: {:error, "$#{name} isn't supported"}
    else
      nil -> {:error, "A \"$\" should start a function, like $if(…)"}
      {:error, _} = error -> error
    end
  end

  defp nodes(<<char::utf8, rest::binary>>, context, acc, buffer),
    do: nodes(rest, context, acc, buffer <> <<char::utf8>>)

  defp args(text, acc) do
    case nodes(text, :arg) do
      {:ok, arg, "," <> rest} -> args(rest, [arg | acc])
      {:ok, arg, ")" <> rest} -> {:ok, Enum.reverse([arg | acc]), rest}
      {:error, _} = error -> error
    end
  end

  defp flush(acc, ""), do: acc
  defp flush(acc, buffer), do: [{:text, buffer} | acc]
  defp finish(acc, buffer), do: acc |> flush(buffer) |> Enum.reverse()

  @doc """
  Evaluates parsed `nodes` with `vars` (name => value). The result still has
  `/` between folders; `Naming.path/3` makes it a safe path.
  """
  def render(nodes, vars), do: Enum.map_join(nodes, &eval(&1, vars))

  defp eval({:text, text}, _vars), do: text
  defp eval({:var, name}, vars), do: to_string(Map.get(vars, name) || "")
  defp eval({:call, name, args}, vars), do: call(name, args, vars)

  defp arg(args, i, vars), do: args |> Enum.at(i, []) |> render(vars)
  defp all(args, vars), do: Enum.map(args, &render(&1, vars))

  defp call("noop", _args, _vars), do: ""

  defp call("if", args, vars),
    do: if(arg(args, 0, vars) != "", do: arg(args, 1, vars), else: arg(args, 2, vars))

  defp call("if2", args, vars), do: Enum.find_value(args, "", &present(render(&1, vars)))

  defp call("num", args, vars) do
    with {n, ""} <- Integer.parse(String.trim(arg(args, 0, vars))),
         {len, ""} <- Integer.parse(String.trim(arg(args, 1, vars))) do
      n |> to_string() |> String.pad_leading(min(len, 20), "0")
    else
      _ -> ""
    end
  end

  defp call("eq", args, vars), do: bool(arg(args, 0, vars) == arg(args, 1, vars))
  defp call("ne", args, vars), do: bool(arg(args, 0, vars) != arg(args, 1, vars))
  defp call("gt", args, vars), do: compare(args, vars, &>/2)
  defp call("gte", args, vars), do: compare(args, vars, &>=/2)
  defp call("lt", args, vars), do: compare(args, vars, &</2)
  defp call("lte", args, vars), do: compare(args, vars, &<=/2)
  defp call("and", args, vars), do: bool(Enum.all?(all(args, vars), &(&1 != "")))
  defp call("or", args, vars), do: bool(Enum.any?(all(args, vars), &(&1 != "")))
  defp call("not", args, vars), do: bool(arg(args, 0, vars) == "")

  defp call("left", args, vars),
    do: with_count(args, vars, fn text, n -> String.slice(text, 0, n) end)

  defp call("right", args, vars),
    do:
      with_count(args, vars, fn text, n ->
        String.slice(text, max(String.length(text) - n, 0)..-1//1)
      end)

  defp call("len", args, vars), do: args |> arg(0, vars) |> String.length() |> to_string()
  defp call("lower", args, vars), do: args |> arg(0, vars) |> String.downcase()
  defp call("upper", args, vars), do: args |> arg(0, vars) |> String.upcase()

  defp call("replace", args, vars) do
    case arg(args, 1, vars) do
      "" -> arg(args, 0, vars)
      search -> String.replace(arg(args, 0, vars), search, arg(args, 2, vars))
    end
  end

  defp call("trim", args, vars) do
    case {arg(args, 0, vars), arg(args, 1, vars)} do
      {text, ""} -> String.trim(text)
      {text, chars} -> String.trim(text, chars)
    end
  end

  defp call("firstalphachar", args, vars) do
    nonalpha = if length(args) > 1, do: arg(args, 1, vars), else: "#"

    case args |> arg(0, vars) |> String.first() do
      nil -> nonalpha
      first -> if first =~ ~r/^\p{L}$/u, do: String.upcase(first), else: nonalpha
    end
  end

  defp compare(args, vars, op) do
    with {a, ""} <- Float.parse(String.trim(arg(args, 0, vars))),
         {b, ""} <- Float.parse(String.trim(arg(args, 1, vars))) do
      bool(op.(a, b))
    else
      _ -> ""
    end
  end

  defp with_count(args, vars, fun) do
    case Integer.parse(String.trim(arg(args, 1, vars))) do
      {n, ""} when n >= 0 -> fun.(arg(args, 0, vars), n)
      _ -> ""
    end
  end

  defp bool(true), do: "1"
  defp bool(false), do: ""

  defp present(""), do: nil
  defp present(text), do: text
end
