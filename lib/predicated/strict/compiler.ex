defmodule Predicated.Strict.Compiler do
  @moduledoc false
  alias Predicated.Strict.{Registry, Parser, Number}
  import Parser, only: [fail: 2]
  @numeric [:integer, :decimal]

  @doc "Checks the entire source and registry before returning a versioned program."
  def compile(source, opts) do
    version = Keyword.get(opts, :version, 2)
    unless version in [1, 2], do: fail(:unsupported_version, {0, 0})
    schema = bindings(opts)
    custom_defs = Keyword.get(opts, :functions, [])
    functions = Registry.build(custom_defs)
    env = %{bindings: schema, version: version, functions: functions}
    registry = compile_registry(custom_defs, functions, env)
    root = check(source, env, Keyword.get(opts, :expect, :boolean))
    if version == 1 and root.type != :boolean, do: fail(:unexpected_type, root.span)

    {calls, paths, root_decimal_ctx} = collect_root_info(root)
    used = Registry.reachable(calls, registry)
    needs_decimal = root_decimal_ctx or used_needs_decimal?(used)

    {:ok,
     %Predicated.Program{
       source: source,
       version: version,
       root: Map.put(root, :needs_decimal, needs_decimal),
       type: root.type,
       paths: Enum.uniq(paths),
       functions: used,
       pins: Map.new(used, fn {k, f} -> {k, f.version} end)
     }}
  catch
    {:strict, code, span} -> {:error, %{phase: :compile, code: code, span: span}}
    {:body, code, span, name} -> {:error, %{phase: :compile, code: code, span: span, scope: name}}
  end

  defp compile_registry([], functions, _env), do: functions

  defp compile_registry(_custom_defs, functions, env) do
    {registry, declarative_names} =
      Enum.reduce(functions, {functions, []}, fn
        {name, %{kind: :declarative} = f}, {reg, names} ->
          {Map.put(reg, name, compile_body(f, env)), [{name, {0, 0}} | names]}

        _, acc ->
          acc
      end)

    Registry.reachable(declarative_names, registry)
    registry
  end

  defp bindings(opts) do
    %{}
    |> add_bindings(:fields, Keyword.get(opts, :fields))
    |> add_bindings(:params, Keyword.get(opts, :params))
    |> add_bindings(:computed, Keyword.get(opts, :computed))
  end

  defp add_bindings(acc, _kind, nil), do: acc
  defp add_bindings(acc, _kind, entries) when entries == %{}, do: acc

  defp add_bindings(acc, kind, entries) do
    Enum.reduce(entries, acc, fn {path, spec}, map ->
      key = if is_atom(path), do: Atom.to_string(path), else: path

      {type, nullable} =
        case spec do
          %{type: t} -> {t, Map.get(spec, :nullable, false) == true}
          t -> {t, false}
        end

      unless is_binary(key) and Registry.valid_type?(type), do: fail(:invalid_schema, {0, 0})
      if Map.has_key?(map, key), do: fail(:ambiguous_binding, {0, 0})
      Map.put(map, key, {kind, type, nullable})
    end)
  end

  defp compile_body(%{kind: :declarative} = f, env) do
    params = Map.new(Enum.zip(f.params, f.args))
    body = check(f.body, %{env | bindings: bindings(params: params), version: 2}, f.returns)
    %{f | body: body}
  catch
    {:strict, code, span} -> throw({:body, code, span, f.name})
  end

  defp check(source, env, expect) do
    root = source |> Parser.parse() |> annotate(env)
    unless expect in [:any, root.type], do: fail(:unexpected_type, root.span)
    root
  end

  defp annotate(%{children: []} = n, env) do
    node = infer(n, env)
    if env.version == 1 and advanced?(node), do: fail(:unsupported_feature, n.span)
    node
  catch
    code when is_atom(code) -> fail(code, n.span)
  end

  defp annotate(n, env) do
    children = annotate_children(n.children, env, [])
    node = infer(%{n | children: children}, env)
    if env.version == 1 and advanced?(node), do: fail(:unsupported_feature, n.span)
    node
  catch
    code when is_atom(code) -> fail(code, n.span)
  end

  defp annotate_children([], _env, acc), do: :lists.reverse(acc)

  defp annotate_children([child | rest], env, acc) do
    annotate_children(rest, env, [annotate(child, env) | acc])
  end

  defp advanced?(%{kind: :call, value: name}), do: name != "present"

  defp advanced?(%{kind: :binary, value: op, children: [_, rhs]}),
    do: op in ["+", "-", "*", "/"] or (op not in ["and", "or"] and rhs.kind == :fields)

  defp advanced?(n), do: n.type == :decimal or n.kind in [:computed, :params]

  defp infer(%{kind: :reference, value: path} = n, env) do
    segments = split_segments(path)
    if length(segments) > 16, do: fail(:path_limit, n.span)

    case Map.fetch(env.bindings, path) do
      {:ok, {kind, type, nullable}} ->
        Map.merge(n, %{kind: kind, type: type, segments: segments, nullable: nullable})

      :error ->
        fail(:unknown_path, n.span)
    end
  end

  defp infer(%{kind: :literal, value: raw} = n, _) do
    {type, value} = literal(raw)
    Map.merge(n, %{type: type, value: value})
  end

  defp infer(%{kind: :list, children: items} = n, _) do
    type = list_element_type(items, nil, n.span)
    node = Map.put(n, :type, {:list, type || :empty})
    maybe_const_list(node, items)
  end

  defp infer(%{kind: :binary, value: op, children: [a, b]} = n, _) do
    type = operator(op, a.type, b.type)
    unless type, do: fail(:type_mismatch, n.span)
    Map.put(n, :type, type)
  end

  defp infer(%{kind: :call, value: name, children: args} = n, env) do
    f =
      case Map.fetch(env.functions, name) do
        {:ok, func} -> func
        :error -> fail(:unknown_function, n.span)
      end

    if length(args) != length(f.args), do: fail(:arity, n.span)
    check_call_args(args, f.args)
    Map.put(n, :type, f.returns)
  end

  defp split_segments(path) do
    case :binary.match(path, ".") do
      :nomatch -> [path]
      _ -> :binary.split(path, ".", [:global])
    end
  end

  defp list_element_type([], current, _span), do: current

  defp list_element_type([%{type: t} | _], _current, span) when is_tuple(t) or t == :null do
    fail(:invalid_list, span)
  end

  defp list_element_type([%{type: t} | rest], nil, span) do
    list_element_type(rest, t, span)
  end

  defp list_element_type([%{type: t} | rest], t, span) do
    list_element_type(rest, t, span)
  end

  defp list_element_type(_, _, span), do: fail(:invalid_list, span)

  defp check_call_args([], []), do: :ok

  defp check_call_args([arg | args], [t | types]) do
    unless arg.type == t or (t == :number and arg.type in @numeric) or
             (t == :reference and arg.kind in [:fields, :params, :computed]),
           do: fail(:type_mismatch, arg.span)

    check_call_args(args, types)
  end

  defp maybe_const_list(node, items) do
    if Enum.all?(items, &(&1.kind == :literal)) do
      {values, cost} =
        Enum.map_reduce(items, 0, fn %{value: v}, acc ->
          {v, acc + 1 + literal_meter_cost(v)}
        end)

      Map.merge(node, %{const_values: values, const_cost: cost})
    else
      node
    end
  end

  defp literal_meter_cost(v) when is_binary(v), do: div(byte_size(v) + 31, 32)
  defp literal_meter_cost(_), do: 0

  defp collect_root_info(root) do
    {calls, paths, dec} = walk_info(root, [], [], false)
    {:lists.reverse(calls), :lists.reverse(paths), dec}
  end

  defp walk_info(node, calls, paths, dec) do
    calls = if node.kind == :call, do: [{node.value, node.span} | calls], else: calls

    paths =
      if node.kind in [:fields, :params, :computed],
        do: [{node.kind, node.value} | paths],
        else: paths

    dec = dec or decimal_context_node?(node)
    walk_info_children(node.children, calls, paths, dec)
  end

  defp walk_info_children([], calls, paths, dec), do: {calls, paths, dec}

  defp walk_info_children([child | rest], calls, paths, dec) do
    {calls, paths, dec} = walk_info(child, calls, paths, dec)
    walk_info_children(rest, calls, paths, dec)
  end

  defp decimal_context_node?(%{kind: :binary, value: op, type: :decimal})
       when op in ["+", "-", "*", "/"],
       do: true

  defp decimal_context_node?(_), do: false

  defp used_needs_decimal?(used) when used == %{}, do: false

  defp used_needs_decimal?(used) do
    Enum.any?(Map.values(used), fn
      %{kind: :host} ->
        true

      %{kind: :builtin, name: name} ->
        name in ["round", "divide"]

      %{kind: :declarative, body: body} ->
        {_, _, dec} = walk_info(body, [], [], false)
        dec
    end)
  end

  defp operator(op, :boolean, :boolean) when op in ["and", "or"], do: :boolean

  defp operator(op, a, b) when op in ["+", "-", "*", "/"] and a in @numeric and b in @numeric do
    if op == "/" or :decimal in [a, b], do: :decimal, else: :integer
  end

  defp operator("in", a, {:list, t}) when a != :null and t in [a, :empty], do: :boolean

  defp operator(op, {:list, t}, a)
       when a != :null and op in ["contains", "not contains"] and t in [a, :empty],
       do: :boolean

  defp operator(op, :string, :string) when op in ["contains", "not contains"], do: :boolean
  defp operator(op, a, b) when op in ["==", "!="] and :null in [a, b], do: :boolean

  defp operator(op, a, b) when op in ["==", "!=", ">", "<", ">=", "<="] do
    if (a in @numeric and b in @numeric) or (a == b and a in [:string, :date, :datetime]) or
         (a == b and a == :boolean and op in ["==", "!="]),
       do: :boolean
  end

  defp operator(_, _, _), do: nil

  defp literal("'" <> _ = s) do
    {raw, cast} = split_string_literal(s)
    value = unescape_string(raw)

    case cast do
      "" -> {:string, value}
      _ -> cast_string_literal(String.upcase(cast), value)
    end
  end

  defp literal("true"), do: {:boolean, true}
  defp literal("false"), do: {:boolean, false}
  defp literal("TRUE"), do: {:boolean, true}
  defp literal("FALSE"), do: {:boolean, false}
  defp literal("nil"), do: {:null, nil}
  defp literal("null"), do: {:null, nil}
  defp literal("NIL"), do: {:null, nil}
  defp literal("NULL"), do: {:null, nil}

  defp literal(<<c, _::binary>> = raw) when c in ?0..?9 or c == ?- do
    if byte_size(raw) > 146, do: throw(:overflow)

    case :binary.match(raw, ".") do
      :nomatch -> {:integer, Number.checked(String.to_integer(raw))}
      _ -> {:decimal, Number.decimal(raw)}
    end
  end

  defp literal(raw) do
    case String.downcase(raw) do
      "true" -> {:boolean, true}
      "false" -> {:boolean, false}
      t when t in ["nil", "null"] -> {:null, nil}
    end
  end

  defp split_string_literal(s) do
    size = byte_size(s)

    if :binary.at(s, size - 1) == ?' do
      {binary_part(s, 1, size - 2), ""}
    else
      quote_idx = find_closing_quote(s, size - 1)
      {binary_part(s, 1, quote_idx - 1), binary_part(s, quote_idx + 1, size - quote_idx - 1)}
    end
  end

  defp find_closing_quote(s, idx) do
    if :binary.at(s, idx) == ?', do: idx, else: find_closing_quote(s, idx - 1)
  end

  defp unescape_string(raw) do
    case :binary.match(raw, "\\") do
      :nomatch -> raw
      _ -> unescape_loop(raw, <<>>)
    end
  end

  defp unescape_loop(<<>>, acc), do: acc

  defp unescape_loop(<<?\\, c, rest::binary>>, acc) when c in [?', ?\\],
    do: unescape_loop(rest, <<acc::binary, c>>)

  defp unescape_loop(<<c, rest::binary>>, acc),
    do: unescape_loop(rest, <<acc::binary, c>>)

  defp cast_string_literal("::DATE", v) do
    case Date.from_iso8601(v) do
      {:ok, date} -> {:date, date}
      _ -> throw(:invalid_date)
    end
  end

  defp cast_string_literal("::DATETIME", v) do
    case DateTime.from_iso8601(v) do
      {:ok, time, _} -> {:datetime, time}
      _ -> throw(:invalid_datetime)
    end
  end

  defp cast_string_literal(_, _), do: throw(:invalid_cast)
end
