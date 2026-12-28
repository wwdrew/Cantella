defmodule Cantella.WriteAudit do
  @moduledoc """
  Reads the source (not the running app) to find which public context
  functions change data or start work, and which of them check a permission.

  A function is a *writer* when it calls Repo, Oban, File or Settings to
  change something, directly or through helpers. It is *guarded* when it
  asks `Cantella.Authorization`, or calls something that does. The audit
  is a ratchet, not a proof: it fails when new code reaches a writer
  without a guard in the way, so the author has to look at it.
  """

  @repo_writes ~w(insert insert! insert_all update update! update_all delete delete!
                  delete_all insert_or_update insert_or_update! transaction transact)a
  @oban_writes ~w(insert insert! insert_all)a
  @file_writes ~w(write write! rm rm! rm_rf rename rename! cp cp! cp_r)a
  @guards ~w(authorize authorize! can?)a

  @doc "Every `def`/`defp`/`defdelegate` under `lib/cantella`, keyed `{module, name, arity}`."
  def context_functions do
    "lib/cantella/**/*.ex" |> Path.wildcard() |> Enum.flat_map(&modules/1) |> merge()
  end

  @doc "Remote calls into app code from `lib/cantella_web`, as `{path, line, {module, name, arity}}`."
  def web_calls do
    for path <- Path.wildcard("lib/cantella_web/**/*.ex"),
        {:ok, ast} = Code.string_to_quoted(File.read!(path), columns: false),
        {line, call} <- calls_in_file(ast),
        do: {path, line, call}
  end

  @doc "Adds `writer?` and `guarded?` to every function by following calls through helpers."
  def analyse(functions \\ context_functions()) do
    guarded = fixpoint(functions, :guarded?, &(&1.authorizes? or &1.calls_guarded?))

    functions
    |> Map.new(fn {key, f} -> {key, Map.put(f, :guarded?, MapSet.member?(guarded, key))} end)
    |> propagate_writers()
  end

  # --- reading source ---------------------------------------------------

  defp modules(path) do
    {:ok, ast} = Code.string_to_quoted(File.read!(path), columns: false)
    file_aliases = aliases_in(ast, %{}, false)
    walk_modules(ast, [], file_aliases, path)
  end

  defp walk_modules({:defmodule, _, [{:__aliases__, _, mods}, [do: body]]}, parents, outer, path) do
    name = parents ++ mods
    aliases = aliases_in(body, outer, true)
    statements = statements(body)
    nested = Enum.flat_map(statements, &walk_modules(&1, name, aliases, path))

    own =
      for {kind, line, fname, args, fbody} <- Enum.flat_map(statements, &definitions/1) do
        {{Module.concat(name), fname, length(args)},
         describe(Module.concat(name), kind, line, args, fbody, aliases, statements, path)}
      end

    own ++ nested
  end

  defp walk_modules({:__block__, _, list}, parents, outer, path),
    do: Enum.flat_map(list, &walk_modules(&1, parents, outer, path))

  defp walk_modules(_other, _parents, _outer, _path), do: []

  defp statements({:__block__, _, list}), do: list
  defp statements(single), do: [single]

  defp definitions({kind, meta, [{:when, _, [head, _guard]}, [do: body]]})
       when kind in [:def, :defp],
       do: definitions({kind, meta, [head, [do: body]]})

  defp definitions({kind, meta, [{name, _, args}, body]})
       when kind in [:def, :defp] and is_atom(name) and is_list(args),
       do: [{kind, meta[:line], name, args, body_of(body)}]

  defp definitions({kind, meta, [{name, _, nil}, body]})
       when kind in [:def, :defp] and is_atom(name),
       do: [{kind, meta[:line], name, [], body_of(body)}]

  defp definitions({:defdelegate, meta, [{name, _, args}, opts]}) when is_atom(name) do
    to = Keyword.get(opts, :to)
    target = Keyword.get(opts, :as, name)
    [{:def, meta[:line], name, args || [], {:__delegate__, to, target, length(args || [])}}]
  end

  defp definitions(_), do: []

  defp body_of(do: body), do: body
  defp body_of(body) when is_list(body), do: Keyword.get(body, :do, body)
  defp body_of(body), do: body

  defp aliases_in(ast, base, descend?) do
    {_, found} =
      Macro.prewalk(ast, base, fn
        {:defmodule, _, _} = node, acc when descend? ->
          {node, acc}

        {:alias, _, [{:__aliases__, _, mods}]} = node, acc ->
          {node, Map.put(acc, List.last(mods), mods)}

        {:alias, _, [{:__aliases__, _, mods}, [as: {:__aliases__, _, [as]}]]} = node, acc ->
          {node, Map.put(acc, as, mods)}

        {:alias, _, [{{:., _, [{:__aliases__, _, base_mods}, :{}]}, _, subs}]} = node, acc ->
          added = for {:__aliases__, _, s} <- subs, into: %{}, do: {List.last(s), base_mods ++ s}
          {node, Map.merge(acc, added)}

        node, acc ->
          {node, acc}
      end)

    found
  end

  defp describe(module, kind, line, args, body, aliases, statements, path) do
    local = local_functions(statements)
    {calls, writes?, authorizes?, actions} = scan(body, aliases, module, local)

    %{
      module: module,
      kind: kind,
      line: line,
      path: path,
      scoped?: scope_pattern?(List.first(args)),
      calls: calls,
      writes?: writes?,
      authorizes?: authorizes?,
      actions: actions,
      calls_guarded?: false
    }
  end

  defp local_functions(statements) do
    for statement <- statements,
        {_, _, name, args, _} <- definitions(statement),
        into: MapSet.new(),
        do: {name, length(args)}
  end

  defp scope_pattern?({:=, _, [left, right]}), do: scope_pattern?(left) or scope_pattern?(right)
  defp scope_pattern?({:%, _, [{:__aliases__, _, mods}, _]}), do: List.last(mods) == :Scope

  defp scope_pattern?({name, _, ctx}) when is_atom(name) and is_atom(ctx),
    do: name in [:scope, :_scope]

  defp scope_pattern?(_), do: false

  # Rewrites `a |> f(b)` as `f(a, b)` so arities are right, then collects calls.
  defp scan({:__delegate__, to, target, arity}, aliases, module, _local) do
    {[{resolve(to, aliases, module), target, arity}], false, false, []}
  end

  defp scan(body, aliases, module, local) do
    body = Macro.prewalk(body, &unpipe/1)

    {_, {calls, writes?, authorizes?, actions}} =
      Macro.prewalk(body, {[], false, false, []}, fn
        {{:., _, [{:__aliases__, _, mods}, fun]}, _, args} = node, {calls, w, a, acts}
        when is_atom(fun) and is_list(args) ->
          last = List.last(mods)

          write? =
            (last == :Repo and fun in @repo_writes) or (last == :Oban and fun in @oban_writes) or
              (last == :File and fun in @file_writes) or (last == :Settings and fun == :put)

          auth? = last == :Authorization and fun in @guards
          target = {resolve({:__aliases__, [], mods}, aliases, module), fun, length(args)}

          acts =
            if auth? and match?([_, action | _] when is_atom(action), args),
              do: [Enum.at(args, 1) | acts],
              else: acts

          {node, {[target | calls], w or write?, a or auth?, acts}}

        {:&, _, [{:/, _, [{{:., _, [{:__aliases__, _, mods}, fun]}, _, []}, arity]}]} = node,
        {calls, w, a, acts}
        when is_integer(arity) ->
          {node,
           {[{resolve({:__aliases__, [], mods}, aliases, module), fun, arity} | calls], w, a,
            acts}}

        {name, _, args} = node, {calls, w, a, acts} when is_atom(name) and is_list(args) ->
          if MapSet.member?(local, {name, length(args)}),
            do: {node, {[{module, name, length(args)} | calls], w, a, acts}},
            else: {node, {calls, w, a, acts}}

        node, acc ->
          {node, acc}
      end)

    {Enum.uniq(calls), writes?, authorizes?, Enum.uniq(actions)}
  end

  defp unpipe({:|>, _, [left, {{:., _, _} = dot, meta, args}]}) when is_list(args),
    do: {dot, meta, [left | args]}

  defp unpipe({:|>, _, [left, {name, meta, args}]}) when is_atom(name) and is_list(args),
    do: {name, meta, [left | args]}

  defp unpipe(node), do: node

  defp resolve({:__aliases__, _, [first | rest] = mods}, aliases, _module) do
    case Map.get(aliases, first) do
      nil -> Module.concat(mods)
      full -> Module.concat(full ++ rest)
    end
  end

  defp resolve({:__MODULE__, _, _}, _aliases, module), do: module
  defp resolve(other, _aliases, _module) when is_atom(other), do: other
  defp resolve(_, _, module), do: module

  defp merge(entries) do
    Enum.reduce(entries, %{}, fn {key, f}, acc ->
      Map.update(acc, key, f, fn old ->
        %{
          old
          | calls: Enum.uniq(old.calls ++ f.calls),
            writes?: old.writes? or f.writes?,
            authorizes?: old.authorizes? or f.authorizes?,
            actions: Enum.uniq(old.actions ++ f.actions),
            scoped?: old.scoped? or f.scoped?,
            kind: if(old.kind == :def or f.kind == :def, do: :def, else: :defp)
        }
      end)
    end)
  end

  # --- following calls --------------------------------------------------

  defp fixpoint(functions, _name, rule) do
    start = for {key, f} <- functions, f.authorizes?, into: MapSet.new(), do: key
    grow(functions, start, rule)
  end

  defp grow(functions, guarded, rule) do
    next =
      for {key, f} <- functions,
          rule.(%{f | calls_guarded?: Enum.any?(f.calls, &MapSet.member?(guarded, &1))}),
          into: guarded,
          do: key

    if MapSet.size(next) == MapSet.size(guarded), do: guarded, else: grow(functions, next, rule)
  end

  defp propagate_writers(functions) do
    writers = for {key, f} <- functions, f.writes?, into: MapSet.new(), do: key
    writers = spread(functions, writers)

    Map.new(functions, fn {key, f} ->
      {key, Map.put(f, :writer?, MapSet.member?(writers, key))}
    end)
  end

  # A function that calls an unguarded writer is itself a writer; a guarded
  # one is a gate, so what it calls was reached through a permission check.
  defp spread(functions, writers) do
    next =
      for {key, f} <- functions,
          not f.guarded?,
          Enum.any?(f.calls, fn call ->
            MapSet.member?(writers, call) and not guarded?(functions, call)
          end),
          into: writers,
          do: key

    if MapSet.size(next) == MapSet.size(writers), do: writers, else: spread(functions, next)
  end

  defp guarded?(functions, key), do: match?(%{guarded?: true}, functions[key])

  # --- calls from the web layer ----------------------------------------

  defp calls_in_file(ast) do
    aliases = aliases_in(ast, %{}, false)
    ast = Macro.prewalk(ast, &unpipe/1)

    {_, found} =
      Macro.prewalk(ast, [], fn
        {{:., meta, [{:__aliases__, _, mods}, fun]}, _, args} = node, acc
        when is_atom(fun) and is_list(args) ->
          {node,
           [
             {meta[:line] || 0,
              {resolve({:__aliases__, [], mods}, aliases, nil), fun, length(args)}}
             | acc
           ]}

        {:&, meta, [{:/, _, [{{:., _, [{:__aliases__, _, mods}, fun]}, _, []}, arity]}]} = node,
        acc
        when is_integer(arity) ->
          {node,
           [
             {meta[:line] || 0, {resolve({:__aliases__, [], mods}, aliases, nil), fun, arity}}
             | acc
           ]}

        node, acc ->
          {node, acc}
      end)

    Enum.reverse(found)
  end
end
