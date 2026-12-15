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
    functions = Registry.build(Keyword.get(opts, :functions, []))
    env = %{bindings: schema, version: version, functions: functions}
    registry = Map.new(functions, fn {name, f} -> {name, compile_body(f, env)} end)
    Registry.reachable(Enum.map(Map.keys(registry), &{&1, {0, 0}}), registry)
    root = check(source, env, Keyword.get(opts, :expect, :boolean))
    if version == 1 and root.type != :boolean, do: fail(:unexpected_type, root.span)
    used = Registry.reachable(Registry.calls(root), registry)

    paths =
      for %{kind: k, value: path} <- Registry.nodes(root),
          k in [:fields, :params, :computed],
          do: {k, path}

    {:ok,
     %Predicated.Program{
       source: source,
       version: version,
       root: root,
       type: root.type,
       paths: Enum.uniq(paths),
       functions: used,
       pins: Map.new(used, fn {k, f} -> {k, f.version} end)
     }}
  catch
    {:strict, code, span} -> {:error, %{phase: :compile, code: code, span: span}}
    {:body, code, span, name} -> {:error, %{phase: :compile, code: code, span: span, scope: name}}
  end

  defp bindings(opts) do
    for kind <- [:fields, :params, :computed],
        {path, spec} <- Keyword.get(opts, kind, %{}),
        reduce: %{} do
      acc ->
        key = if is_atom(path), do: Atom.to_string(path), else: path

        type =
          case spec do
            %{type: t} -> t
            t -> t
          end

        unless is_binary(key) and Registry.valid_type?(type), do: fail(:invalid_schema, {0, 0})
        if Map.has_key?(acc, key), do: fail(:ambiguous_binding, {0, 0})
        nullable = is_map(spec) and Map.get(spec, :nullable, false) == true
        Map.put(acc, key, {kind, type, nullable})
    end
  end

  defp compile_body(%{kind: :declarative} = f, env) do
    params = Map.new(Enum.zip(f.params, f.args))
    body = check(f.body, %{env | bindings: bindings(params: params), version: 2}, f.returns)
    %{f | body: body}
  catch
    {:strict, code, span} -> throw({:body, code, span, f.name})
  end

  defp compile_body(f, _), do: f

  defp check(source, env, expect) do
    root = source |> Parser.parse() |> annotate(env)
    unless expect in [:any, root.type], do: fail(:unexpected_type, root.span)
    root
  end

  defp annotate(n, env) do
    children = Enum.map(n.children, &annotate(&1, env))
    node = infer(%{n | children: children}, env)
    if env.version == 1 and advanced?(node), do: fail(:unsupported_feature, n.span)
    node
  catch
    code when is_atom(code) -> fail(code, n.span)
  end

  defp advanced?(%{kind: :call, value: name}), do: name != "present"

  defp advanced?(%{kind: :binary, value: op, children: [_, rhs]}),
    do: op in ["+", "-", "*", "/"] or (op not in ["and", "or"] and rhs.kind == :fields)

  defp advanced?(n), do: n.type == :decimal or n.kind in [:computed, :params]

  defp infer(%{kind: :reference, value: path} = n, env) do
    segments = String.split(path, ".")
    if length(segments) > 16, do: fail(:path_limit, n.span)

    {kind, type, nullable} =
      Map.get_lazy(env.bindings, path, fn -> fail(:unknown_path, n.span) end)

    Map.merge(n, %{kind: kind, type: type, segments: segments, nullable: nullable})
  end

  defp infer(%{kind: :literal, value: raw} = n, _) do
    {type, value} = literal(raw)
    Map.merge(n, %{type: type, value: value})
  end

  defp infer(%{kind: :list, children: items} = n, _) do
    types = Enum.uniq(Enum.map(items, & &1.type))

    if length(types) > 1 or Enum.any?(types, &is_tuple/1) or :null in types,
      do: fail(:invalid_list, n.span)

    Map.put(n, :type, {:list, List.first(types) || :empty})
  end

  defp infer(%{kind: :binary, value: op, children: [a, b]} = n, _) do
    type = operator(op, a.type, b.type)
    unless type, do: fail(:type_mismatch, n.span)
    Map.put(n, :type, type)
  end

  defp infer(%{kind: :call, value: name, children: args} = n, env) do
    f = Map.get_lazy(env.functions, name, fn -> fail(:unknown_function, n.span) end)
    if length(args) != length(f.args), do: fail(:arity, n.span)

    Enum.each(Enum.zip(args, f.args), fn {arg, t} ->
      unless arg.type == t or (t == :number and arg.type in @numeric) or
               (t == :reference and arg.kind in [:fields, :params, :computed]),
             do: fail(:type_mismatch, arg.span)
    end)

    Map.put(n, :type, f.returns)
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
    [_, raw, cast] = Regex.run(~r/\A'(.*)'((?:::[A-Za-z]+)?)\z/s, s)
    value = Regex.replace(~r/\\(['\\])/, raw, "\\1")

    case {String.upcase(cast), value} do
      {"", v} ->
        {:string, v}

      {"::DATE", v} ->
        case Date.from_iso8601(v) do
          {:ok, date} -> {:date, date}
          _ -> throw(:invalid_date)
        end

      {"::DATETIME", v} ->
        case DateTime.from_iso8601(v) do
          {:ok, time, _} -> {:datetime, time}
          _ -> throw(:invalid_datetime)
        end

      _ ->
        throw(:invalid_cast)
    end
  end

  defp literal(raw) do
    case String.downcase(raw) do
      "true" ->
        {:boolean, true}

      "false" ->
        {:boolean, false}

      t when t in ["nil", "null"] ->
        {:null, nil}

      s when byte_size(s) > 146 ->
        throw(:overflow)

      s ->
        if String.contains?(s, "."),
          do: {:decimal, Number.decimal(s)},
          else: {:integer, Number.checked(String.to_integer(s))}
    end
  end
end
