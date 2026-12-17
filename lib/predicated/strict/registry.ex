defmodule Predicated.Strict.Registry do
  @moduledoc false
  import Predicated.Strict.Parser, only: [fail: 2]

  @builtins [
    {"present", [:reference], :boolean, "Test whether a path exists, including null."},
    {"lower", [:string], :string, "Unicode lowercase."},
    {"upper", [:string], :string, "Unicode uppercase."},
    {"length", [:string], :integer, "Count graphemes."},
    {"concat", [:string, :string], :string, "Join strings."},
    {"round", [:number, :integer, :string], :decimal, "Round to a scale using a named mode."},
    {"divide", [:number, :number, :integer, :string], :decimal,
     "Divide with explicit scale and mode."},
    {"date_diff", [:date, :date], :integer, "Calendar days, first minus second."},
    {"duration", [:datetime, :datetime, :string], :integer,
     "Elapsed whole units, first minus second."}
  ]

  @builtins_map Map.new(@builtins, fn {name, args, result, description} ->
                  {name,
                   %{
                     name: name,
                     args: args,
                     returns: result,
                     description: description,
                     cost: 1,
                     version: 1,
                     kind: :builtin
                   }}
                end)

  @doc "Returns the signatures, versions and costs of the built-in functions."
  def builtins, do: @builtins_map

  @doc "Checks a declared scalar or homogeneous list type."
  def valid_type?({:list, t}), do: scalar?(t)
  def valid_type?(t), do: scalar?(t)
  defp scalar?(t), do: t in [:integer, :decimal, :string, :boolean, :date, :datetime]

  @doc "Validates host signatures and merges them with reserved built-in names."
  def build([]), do: @builtins_map

  def build(definitions) do
    if length(definitions) > 64, do: fail(:registry_limit, {0, 0})

    Enum.reduce(definitions, @builtins_map, fn definition, acc ->
      f = validate(definition)
      if Map.has_key?(acc, f.name), do: fail(:duplicate_function, {0, 0})
      Map.put(acc, f.name, f)
    end)
  end

  defp validate(
         %{
           name: name,
           version: version,
           args: args,
           returns: result,
           cost: cost,
           description: desc
         } = f
       )
       when is_binary(name) and is_list(args) and is_binary(desc) and cost in 1..100_000 do
    unless valid_ident?(name) and
             version?(version) and
             length(args) <= 32 and Enum.all?(args, &valid_type?/1) and valid_type?(result),
           do: fail(:invalid_function, {0, 0})

    implementation(f, args)
  end

  defp validate(_), do: fail(:invalid_function, {0, 0})

  defp version?(v), do: (is_integer(v) and v > 0) or (is_binary(v) and v != "")

  defp implementation(f, args) do
    case {Map.get(f, :callback), Map.get(f, :body), Map.get(f, :params)} do
      {cb, nil, nil} when is_function(cb, length(args)) ->
        Map.put(f, :kind, :host)

      {nil, body, params}
      when is_binary(body) and is_list(params) and length(params) == length(args) ->
        unless valid_params?(params),
          do: fail(:invalid_parameters, {0, 0})

        Map.put(f, :kind, :declarative)

      _ ->
        fail(:invalid_function, {0, 0})
    end
  end

  defp valid_params?(params) do
    Enum.uniq(params) == params and
      Enum.all?(params, &(is_binary(&1) and valid_ident?(&1)))
  end

  defp valid_ident?(<<c, rest::binary>>)
       when c in ?a..?z or c in ?A..?Z or c == ?_,
       do: valid_ident_rest?(rest)

  defp valid_ident?(_), do: false

  defp valid_ident_rest?(<<>>), do: true

  defp valid_ident_rest?(<<c, rest::binary>>)
       when c in ?a..?z or c in ?A..?Z or c in ?0..?9 or c == ?_,
       do: valid_ident_rest?(rest)

  defp valid_ident_rest?(_), do: false

  @doc "Lists call sites with their source spans."
  def calls(node), do: :lists.reverse(collect_calls(node, []))

  defp collect_calls(%{kind: :call, value: name, span: span, children: children}, acc) do
    collect_calls_list(children, [{name, span} | acc])
  end

  defp collect_calls(%{children: children}, acc) do
    collect_calls_list(children, acc)
  end

  defp collect_calls_list([], acc), do: acc

  defp collect_calls_list([child | rest], acc) do
    collect_calls_list(rest, collect_calls(child, acc))
  end

  @doc "Returns nodes in preorder."
  def nodes(node), do: :lists.reverse(collect_nodes(node, []))

  defp collect_nodes(%{children: children} = node, acc) do
    collect_nodes_list(children, [node | acc])
  end

  defp collect_nodes_list([], acc), do: acc

  defp collect_nodes_list([child | rest], acc) do
    collect_nodes_list(rest, collect_nodes(child, acc))
  end

  @doc "Resolves transitive dependencies and rejects cycles."
  def reachable([], _registry), do: %{}

  def reachable(calls, registry) do
    Enum.reduce(calls, %{}, &visit(&1, &2, registry, []))
  end

  defp visit({name, span}, done, registry, stack) do
    cond do
      name in stack ->
        fail(:function_cycle, span)

      Map.has_key?(done, name) ->
        done

      true ->
        f = Map.fetch!(registry, name)
        refs = if f.kind == :declarative, do: calls(f.body), else: []
        deps = Enum.reduce(refs, done, &visit(&1, &2, registry, [name | stack]))
        Map.put(deps, name, f)
    end
  end
end
