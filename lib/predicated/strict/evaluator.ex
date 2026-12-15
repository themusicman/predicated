defmodule Predicated.Strict.Evaluator do
  @moduledoc false
  alias Predicated.Strict.Number
  @units %{"second" => 1, "minute" => 60, "hour" => 3600, "day" => 86_400}

  @doc "Evaluates one candidate with an independent budget and decimal context."
  def evaluate(program, candidate, opts) do
    budget = Keyword.get(opts, :budget, 10_000)

    unless budget in 0..100_000,
      do: throw({:evaluation, :invalid_budget, program.root.span, :root})

    state = %{
      budget: budget,
      trace: if(Keyword.get(opts, :trace, false), do: [], else: nil),
      scope: :root,
      fields: candidate,
      params: Keyword.get(opts, :params, %{}),
      computed: Keyword.get(opts, :computed, %{}),
      functions: program.functions
    }

    Decimal.Context.with(%Decimal.Context{precision: 256}, fn ->
      {value, last} = run(program.root, state)

      if program.type == :boolean and not is_boolean(value),
        do: throw({:evaluation, :type_mismatch, program.root.span, :root})

      if last.trace, do: {:ok, value, Enum.reverse(last.trace)}, else: {:ok, value}
    end)
  catch
    {:evaluation, code, span, scope} ->
      {:error, %{phase: :evaluate, code: code, span: span, scope: scope}}
  end

  defp charge(s, cost) when s.budget >= cost, do: %{s | budget: s.budget - cost}
  defp charge(_, _), do: throw(:budget_exhausted)
  defp record(%{trace: nil} = s, _, _), do: s
  defp record(s, n, event), do: %{s | trace: [{event, s.scope, n.id} | s.trace]}

  defp run(n, s) do
    eval(n, s |> charge(1) |> record(n, :visited))
  rescue
    _ in [ArgumentError, FunctionClauseError, KeyError, ArithmeticError] ->
      throw({:evaluation, :invalid_value, n.span, s.scope})
  catch
    code when is_atom(code) -> throw({:evaluation, code, n.span, s.scope})
  end

  defp eval(%{kind: :literal, value: value}, s), do: {value, meter(value, s)}
  defp eval(%{kind: :list, children: items}, s), do: Enum.map_reduce(items, s, &run/2)

  defp eval(%{kind: kind} = n, s) when kind in [:fields, :params, :computed] do
    case lookup(n, s) do
      {:missing, _} -> throw(:missing_field)
      {{:ok, nil}, s} when n.nullable -> {nil, s}
      {{:ok, value}, s} -> typed(value, n.type, s)
    end
  end

  defp eval(%{kind: :binary, value: op, children: [a, b]}, s) when op in ["and", "or"] do
    {left, s} = run(a, s)
    unless is_boolean(left), do: throw(:type_mismatch)

    if left == (op == "or") do
      {left, record(s, b, :skipped)}
    else
      {right, s} = run(b, s)
      unless is_boolean(right), do: throw(:type_mismatch)
      {right, s}
    end
  end

  defp eval(%{kind: :binary, value: op, children: [a, b]}, s) do
    {left, s} = run(a, s)
    {right, s} = run(b, s)
    binary(op, left, right, s)
  end

  defp eval(%{kind: :call, value: "present", children: [ref]}, s) do
    {result, s} = lookup(ref, s |> charge(2) |> record(ref, :visited))
    {result != :missing, s}
  end

  defp eval(%{kind: :call, value: name, children: args}, s) do
    f = Map.fetch!(s.functions, name)
    {values, s} = Enum.map_reduce(args, s, &run/2)
    if Enum.any?(values, &is_nil/1), do: throw(:type_mismatch)
    {result, s} = invoke(f, values, charge(s, f.cost))
    typed(result, f.returns, s)
  end

  defp lookup(n, s) do
    Enum.reduce_while(n.segments, {{:ok, Map.fetch!(s, n.kind)}, s}, fn key,
                                                                        {{:ok, map}, state} ->
      state = charge(state, 1)
      unless is_map(map), do: throw(:invalid_container)

      case {Map.fetch(map, key), atom_fetch(map, key)} do
        {:error, :error} -> {:halt, {:missing, state}}
        {:error, found} -> {:cont, {found, state}}
        {found, :error} -> {:cont, {found, state}}
        _ -> throw(:ambiguous_key)
      end
    end)
  end

  defp atom_fetch(map, key) do
    Map.fetch(map, String.to_existing_atom(key))
  rescue
    ArgumentError -> :error
  end

  defp meter(v, s) when is_binary(v) do
    if byte_size(v) > 16_384, do: throw(:string_limit)
    charge(s, div(byte_size(v) + 31, 32))
  end

  defp meter(_, s), do: s

  defp typed(v, :integer, s) when is_integer(v), do: {Number.checked(v), s}

  defp typed(v, :decimal, s) when is_binary(v) or is_struct(v, Decimal),
    do: {Number.decimal(v), meter(v, s)}

  defp typed(v, :boolean, s) when is_boolean(v), do: {v, s}

  defp typed(v, :string, s) when is_binary(v) do
    s = meter(v, s)
    unless String.valid?(v), do: throw(:invalid_encoding)
    {v, s}
  end

  defp typed(%Date{calendar: Calendar.ISO} = v, :date, s), do: {v, s}
  defp typed(%DateTime{calendar: Calendar.ISO} = v, :datetime, s), do: {v, s}

  defp typed(v, :date, s) when is_binary(v) do
    s = meter(v, s)

    case Date.from_iso8601(v) do
      {:ok, date} -> {date, s}
      _ -> throw(:invalid_date)
    end
  end

  defp typed(v, :datetime, s) when is_binary(v) do
    s = meter(v, s)

    case DateTime.from_iso8601(v) do
      {:ok, time, _} -> {time, s}
      _ -> throw(:invalid_datetime)
    end
  end

  defp typed(v, {:list, t}, s) when is_list(v), do: elements(v, t, s, [])
  defp typed(_, _, _), do: throw(:type_mismatch)
  defp elements([], _, s, acc), do: {Enum.reverse(acc), s}

  defp elements([v | rest], t, s, acc) do
    {item, s} = typed(v, t, charge(s, 1))
    elements(rest, t, s, [item | acc])
  end

  defp elements(_, _, _, _), do: throw(:type_mismatch)

  defp binary(op, a, b, s) when op in ["==", "!="] and (is_nil(a) or is_nil(b)),
    do: {a == b == (op == "=="), s}

  defp binary(_, a, b, _) when is_nil(a) or is_nil(b), do: throw(:type_mismatch)
  defp binary(op, a, b, s) when op in ["+", "-", "*", "/"], do: {Number.arithmetic(op, a, b), s}
  defp binary("in", a, b, s), do: member(b, a, s)

  defp binary(op, a, b, s) when op in ["contains", "not contains"] do
    {found, s} = if is_binary(a), do: contains(a, b, meter(a, s)), else: member(a, b, s)
    {found == (op == "contains"), s}
  end

  defp binary(op, a, b, s) do
    result = compare(a, b)

    {case op do
       "==" -> result == :eq
       "!=" -> result != :eq
       ">" -> result == :gt
       "<" -> result == :lt
       ">=" -> result != :lt
       "<=" -> result != :gt
     end, s}
  end

  defp contains(a, b, s), do: {String.contains?(a, b), s}

  defp member(list, value, s) do
    Enum.reduce_while(list, {false, s}, fn item, {_, state} ->
      state = charge(state, 1)
      if compare(item, value) == :eq, do: {:halt, {true, state}}, else: {:cont, {false, state}}
    end)
  end

  defp compare(%Date{} = a, b), do: Date.compare(a, b)
  defp compare(%DateTime{} = a, b), do: DateTime.compare(a, b)

  defp compare(a, b) when is_struct(a, Decimal) or is_struct(b, Decimal),
    do: Decimal.compare(a, b)

  defp compare(a, b) when a == b, do: :eq
  defp compare(a, b) when a < b, do: :lt
  defp compare(_, _), do: :gt

  defp invoke(%{kind: :builtin, name: name}, args, s), do: {builtin(name, args), s}

  defp invoke(%{kind: :declarative} = f, args, s) do
    params = Map.new(Enum.zip(f.params, args))
    {result, next} = run(f.body, %{s | params: params, scope: f.name})
    {result, %{next | params: s.params, scope: s.scope}}
  end

  defp invoke(%{kind: :host, callback: cb}, args, s) do
    {apply(cb, args), s}
  catch
    _, _ -> throw(:callback_failed)
  end

  defp builtin("lower", [s]), do: String.downcase(s)
  defp builtin("upper", [s]), do: String.upcase(s)
  defp builtin("length", [s]), do: String.length(s)
  defp builtin("concat", [a, b]), do: a <> b
  defp builtin("round", [n, scale, mode]), do: Number.round_value(n, scale, mode)
  defp builtin("divide", [a, b, scale, mode]), do: Number.divide(a, b, scale, mode)
  defp builtin("date_diff", [a, b]), do: Date.diff(a, b)

  defp builtin("duration", [a, b, unit]) do
    seconds = Map.get_lazy(@units, unit, fn -> throw(:invalid_unit) end)
    div(DateTime.diff(a, b, :second), seconds)
  end
end
