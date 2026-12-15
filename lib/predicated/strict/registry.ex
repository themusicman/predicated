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
  @doc "Returns the signatures, versions and costs of the built-in functions."
  def builtins do
    Map.new(@builtins, fn {name, args, result, description} ->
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
  end

  @doc "Checks a declared scalar or homogeneous list type."
  def valid_type?({:list, t}), do: scalar?(t)
  def valid_type?(t), do: scalar?(t)
  defp scalar?(t), do: t in [:integer, :decimal, :string, :boolean, :date, :datetime]

  @doc "Validates host signatures and merges them with reserved built-in names."
  def build(definitions) do
    if length(definitions) > 64, do: fail(:registry_limit, {0, 0})

    Enum.reduce(definitions, builtins(), fn definition, acc ->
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
    unless Regex.match?(~r/\A[a-zA-Z_]\w*\z/, name) and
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
      Enum.all?(params, &(is_binary(&1) and Regex.match?(~r/\A[a-zA-Z_]\w*\z/, &1)))
  end

  @doc "Lists call sites with their source spans."
  def calls(node) do
    for %{kind: :call} = n <- nodes(node), do: {n.value, n.span}
  end

  @doc "Returns nodes in preorder."
  def nodes(node), do: [node | Enum.flat_map(node.children, &nodes/1)]

  @doc "Resolves transitive dependencies and rejects cycles."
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
