defmodule Cantella.Naming.Pattern do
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
                lower upper replace trim firstalphachar set get rreplace rsearch substr
                title initials swapprefix delprefix)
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
  def render(nodes, vars) do
    # What `$set` has stored, for this one rendering.
    outer = Process.put(__MODULE__, %{})

    try do
      text(nodes, vars)
    after
      if outer, do: Process.put(__MODULE__, outer), else: Process.delete(__MODULE__)
    end
  end

  defp text(nodes, vars), do: Enum.map_join(nodes, &eval(&1, vars))

  defp eval({:text, text}, _vars), do: text
  defp eval({:var, name}, vars), do: variable(name, vars)
  defp eval({:call, name, args}, vars), do: call(name, args, vars)

  defp variable(name, vars) do
    to_string(Map.get(Process.get(__MODULE__, %{}), name) || Map.get(vars, name) || "")
  end

  defp arg(args, i, vars), do: args |> Enum.at(i, []) |> text(vars)
  defp all(args, vars), do: Enum.map(args, &text(&1, vars))

  defp call("noop", _args, _vars), do: ""

  defp call("if", args, vars),
    do: if(arg(args, 0, vars) != "", do: arg(args, 1, vars), else: arg(args, 2, vars))

  defp call("if2", args, vars), do: Enum.find_value(args, "", &present(text(&1, vars)))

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

  defp call("set", args, vars) do
    {name, value} = {arg(args, 0, vars), arg(args, 1, vars)}
    Process.put(__MODULE__, Map.put(Process.get(__MODULE__, %{}), name, value))
    ""
  end

  defp call("get", args, vars), do: variable(arg(args, 0, vars), vars)

  defp call("rreplace", args, vars) do
    case Regex.compile(arg(args, 1, vars), "u") do
      {:ok, pattern} -> Regex.replace(pattern, arg(args, 0, vars), arg(args, 2, vars))
      {:error, _} -> arg(args, 0, vars)
    end
  end

  defp call("rsearch", args, vars) do
    with {:ok, pattern} <- Regex.compile(arg(args, 1, vars), "u"),
         found when is_list(found) <- Regex.run(pattern, arg(args, 0, vars)) do
      Enum.at(found, 1) || hd(found)
    else
      _ -> ""
    end
  end

  # As Picard's: characters from `start` up to `end`, either counted from
  # the end when negative, and empty for "to the end".
  defp call("substr", args, vars) do
    text = arg(args, 0, vars)
    length = String.length(text)

    position = fn i, default ->
      case Integer.parse(String.trim(arg(args, i, vars))) do
        {n, ""} when n < 0 -> max(length + n, 0)
        {n, ""} -> min(n, length)
        _ -> default
      end
    end

    start = position.(1, 0)
    String.slice(text, start, max(position.(2, length) - start, 0))
  end

  defp call("title", args, vars) do
    Regex.replace(~r/(^|[\s\-\(\[\/])(\p{L})/u, arg(args, 0, vars), fn _, before, letter ->
      before <> String.upcase(letter)
    end)
  end

  defp call("initials", args, vars) do
    args
    |> arg(0, vars)
    |> String.split()
    |> Enum.map(&String.first/1)
    |> Enum.filter(&(&1 =~ ~r/^\p{L}$/u))
    |> Enum.join()
  end

  defp call("swapprefix", args, vars) do
    case split_prefix(args, vars) do
      {nil, text} -> text
      {prefix, rest} -> "#{rest}, #{prefix}"
    end
  end

  defp call("delprefix", args, vars), do: args |> split_prefix(vars) |> elem(1)

  # The leading word split off, when it's one of the prefixes given ("A"
  # and "The" otherwise).
  defp split_prefix([first | named], vars) do
    text = text(first, vars)

    prefixes =
      case all(named, vars) do
        [] -> ["A", "The"]
        given -> given
      end

    with [prefix, rest] <- String.split(text, " ", parts: 2),
         true <- Enum.any?(prefixes, &(String.downcase(&1) == String.downcase(prefix))) do
      {prefix, rest}
    else
      _ -> {nil, text}
    end
  end

  defp split_prefix([], _vars), do: {nil, ""}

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
