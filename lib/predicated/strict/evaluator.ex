defmodule Predicated.Strict.Evaluator do
  @moduledoc false
  alias Predicated.Strict.Number

  @units %{"second" => 1, "minute" => 60, "hour" => 3600, "day" => 86_400}
  @decimal_context %Decimal.Context{precision: 256}

  # env tuple layout: {fields, params, computed, functions, scope}

  @doc "Evaluates one candidate with an independent budget and decimal context."
  def evaluate(program, candidate, opts) do
    budget = Keyword.get(opts, :budget, 10_000)

    unless budget in 0..100_000,
      do: throw({:evaluation, :invalid_budget, program.root.span, :root})

    trace = if Keyword.get(opts, :trace, false), do: [], else: nil

    env = {
      candidate,
      Keyword.get(opts, :params, %{}),
      Keyword.get(opts, :computed, %{}),
      program.functions,
      :root
    }

    if Map.get(program.root, :needs_decimal, true) do
      Decimal.Context.with(@decimal_context, fn ->
        execute(program, env, budget, trace)
      end)
    else
      execute(program, env, budget, trace)
    end
  catch
    {:evaluation, code, span, scope} ->
      {:error, %{phase: :evaluate, code: code, span: span, scope: scope}}
  end

  defp execute(program, env, budget, trace) do
    {value, _budget, last_trace} = run(program.root, env, budget, trace)

    if program.type == :boolean and not is_boolean(value),
      do: throw({:evaluation, :type_mismatch, program.root.span, :root})

    if last_trace, do: {:ok, value, Enum.reverse(last_trace)}, else: {:ok, value}
  end

  defp record(nil, _env, _node, _event), do: nil
  defp record(trace, env, node, event), do: [{event, elem(env, 4), node.id} | trace]

  defp run(%{kind: :literal, value: value} = n, env, budget, trace) do
    if budget < 1, do: throw({:evaluation, :budget_exhausted, n.span, elem(env, 4)})
    trace = record(trace, env, n, :visited)
    budget = meter_literal(value, budget - 1, n.span, elem(env, 4))
    {value, budget, trace}
  end

  defp run(n, env, budget, trace) do
    if budget < 1, do: throw({:evaluation, :budget_exhausted, n.span, elem(env, 4)})
    trace = record(trace, env, n, :visited)
    eval(n, env, budget - 1, trace)
  rescue
    _ in [ArgumentError, FunctionClauseError, KeyError, ArithmeticError] ->
      throw({:evaluation, :invalid_value, n.span, elem(env, 4)})
  catch
    code when is_atom(code) -> throw({:evaluation, code, n.span, elem(env, 4)})
  end

  defp meter_literal(v, budget, span, scope) when is_binary(v) do
    size = byte_size(v)
    if size > 16_384, do: throw({:evaluation, :string_limit, span, scope})
    cost = div(size + 31, 32)
    if budget < cost, do: throw({:evaluation, :budget_exhausted, span, scope})
    budget - cost
  end

  defp meter_literal(_, budget, _, _), do: budget

  defp eval(%{kind: :list, const_values: values, const_cost: cost}, _env, budget, nil)
       when budget >= cost do
    {values, budget - cost, nil}
  end

  defp eval(%{kind: :list, children: items}, env, budget, trace) do
    run_list(items, env, budget, trace, [])
  end

  defp eval(%{kind: kind} = n, env, budget, trace) when kind in [:fields, :params, :computed] do
    case lookup(n, env, budget) do
      {:missing, _} ->
        throw(:missing_field)

      {{:ok, nil}, budget} when n.nullable ->
        {nil, budget, trace}

      {{:ok, value}, budget} ->
        {typed_val, budget} = typed(value, n.type, budget)
        {typed_val, budget, trace}
    end
  end

  defp eval(%{kind: :binary, value: "and", children: [a, b]}, env, budget, trace) do
    {left, budget, trace} = run(a, env, budget, trace)
    unless is_boolean(left), do: throw(:type_mismatch)

    if left do
      {right, budget, trace} = run(b, env, budget, trace)
      unless is_boolean(right), do: throw(:type_mismatch)
      {right, budget, trace}
    else
      {false, budget, record(trace, env, b, :skipped)}
    end
  end

  defp eval(%{kind: :binary, value: "or", children: [a, b]}, env, budget, trace) do
    {left, budget, trace} = run(a, env, budget, trace)
    unless is_boolean(left), do: throw(:type_mismatch)

    if left do
      {true, budget, record(trace, env, b, :skipped)}
    else
      {right, budget, trace} = run(b, env, budget, trace)
      unless is_boolean(right), do: throw(:type_mismatch)
      {right, budget, trace}
    end
  end

  defp eval(%{kind: :binary, value: op, children: [a, b]}, env, budget, trace) do
    {left, budget, trace} = run(a, env, budget, trace)
    {right, budget, trace} = run(b, env, budget, trace)
    {result, budget} = binary(op, left, right, budget)
    {result, budget, trace}
  end

  defp eval(%{kind: :call, value: "present", children: [ref]}, env, budget, trace) do
    if budget < 2, do: throw(:budget_exhausted)
    trace = record(trace, env, ref, :visited)
    {result, budget} = lookup(ref, env, budget - 2)
    {result != :missing, budget, trace}
  end

  defp eval(%{kind: :call, value: name, children: args}, env, budget, trace) do
    f = Map.fetch!(elem(env, 3), name)
    {values, budget, trace} = run_list(args, env, budget, trace, [])
    if any_nil?(values), do: throw(:type_mismatch)
    if budget < f.cost, do: throw(:budget_exhausted)
    {result, budget, trace} = invoke(f, values, env, budget - f.cost, trace)
    {typed_val, budget} = typed(result, f.returns, budget)
    {typed_val, budget, trace}
  end

  defp run_list([], _env, budget, trace, acc), do: {:lists.reverse(acc), budget, trace}

  defp run_list([item | rest], env, budget, trace, acc) do
    {val, budget, trace} = run(item, env, budget, trace)
    run_list(rest, env, budget, trace, [val | acc])
  end

  defp any_nil?([]), do: false
  defp any_nil?([nil | _]), do: true
  defp any_nil?([_ | rest]), do: any_nil?(rest)

  defp lookup(n, env, budget) do
    container =
      case n.kind do
        :fields -> elem(env, 0)
        :params -> elem(env, 1)
        :computed -> elem(env, 2)
      end

    lookup_segments(n.segments, container, budget)
  end

  defp lookup_segments([], value, budget), do: {{:ok, value}, budget}

  defp lookup_segments([key | rest], map, budget) do
    if budget < 1, do: throw(:budget_exhausted)
    unless is_map(map), do: throw(:invalid_container)
    budget = budget - 1

    if map_size(map) == 0 do
      {:missing, budget}
    else
      fetch_segment(map, key, rest, budget)
    end
  end

  defp fetch_segment(map, key, rest, budget) do
    case Map.fetch(map, key) do
      {:ok, val} ->
        if atom_key_present?(map, key), do: throw(:ambiguous_key)
        lookup_segments(rest, val, budget)

      :error ->
        case atom_fetch(map, key) do
          {:ok, val} -> lookup_segments(rest, val, budget)
          :error -> {:missing, budget}
        end
    end
  end

  defp atom_key_present?(map, key) do
    Map.has_key?(map, :erlang.binary_to_existing_atom(key, :utf8))
  catch
    :error, :badarg -> false
  end

  defp atom_fetch(map, key) do
    Map.fetch(map, :erlang.binary_to_existing_atom(key, :utf8))
  catch
    :error, :badarg -> :error
  end

  defp meter(v, budget) when is_binary(v) do
    size = byte_size(v)
    if size > 16_384, do: throw(:string_limit)
    cost = div(size + 31, 32)
    if budget < cost, do: throw(:budget_exhausted)
    budget - cost
  end

  defp meter(_, budget), do: budget

  defp typed(v, :integer, budget) when is_integer(v), do: {Number.checked(v), budget}

  defp typed(v, :decimal, budget) when is_binary(v) or is_struct(v, Decimal),
    do: {Number.decimal(v), meter(v, budget)}

  defp typed(v, :boolean, budget) when is_boolean(v), do: {v, budget}

  defp typed(v, :string, budget) when is_binary(v) do
    budget = meter(v, budget)
    unless String.valid?(v), do: throw(:invalid_encoding)
    {v, budget}
  end

  defp typed(%Date{calendar: Calendar.ISO} = v, :date, budget), do: {v, budget}
  defp typed(%DateTime{calendar: Calendar.ISO} = v, :datetime, budget), do: {v, budget}

  defp typed(v, :date, budget) when is_binary(v) do
    budget = meter(v, budget)

    case Date.from_iso8601(v) do
      {:ok, date} -> {date, budget}
      _ -> throw(:invalid_date)
    end
  end

  defp typed(v, :datetime, budget) when is_binary(v) do
    budget = meter(v, budget)

    case DateTime.from_iso8601(v) do
      {:ok, time, _} -> {time, budget}
      _ -> throw(:invalid_datetime)
    end
  end

  defp typed(v, {:list, :integer}, budget) when is_list(v) do
    {v, validate_integers(v, budget)}
  end

  defp typed(v, {:list, :boolean}, budget) when is_list(v) do
    {v, validate_booleans(v, budget)}
  end

  defp typed(v, {:list, :string}, budget) when is_list(v) do
    {v, validate_strings(v, budget)}
  end

  defp typed(v, {:list, t}, budget) when is_list(v), do: elements(v, t, budget, [])
  defp typed(_, _, _), do: throw(:type_mismatch)

  defp validate_integers([], budget), do: budget

  defp validate_integers([v | rest], budget) when is_integer(v) do
    if budget < 1, do: throw(:budget_exhausted)
    Number.checked(v)
    validate_integers(rest, budget - 1)
  end

  defp validate_integers([_ | _], budget) do
    if budget < 1, do: throw(:budget_exhausted)
    throw(:type_mismatch)
  end

  defp validate_integers(_, _), do: throw(:type_mismatch)

  defp validate_booleans([], budget), do: budget

  defp validate_booleans([v | rest], budget) when is_boolean(v) do
    if budget < 1, do: throw(:budget_exhausted)
    validate_booleans(rest, budget - 1)
  end

  defp validate_booleans([_ | _], budget) do
    if budget < 1, do: throw(:budget_exhausted)
    throw(:type_mismatch)
  end

  defp validate_booleans(_, _), do: throw(:type_mismatch)

  defp validate_strings([], budget), do: budget

  defp validate_strings([v | rest], budget) when is_binary(v) do
    if budget < 1, do: throw(:budget_exhausted)
    budget = meter(v, budget - 1)
    unless String.valid?(v), do: throw(:invalid_encoding)
    validate_strings(rest, budget)
  end

  defp validate_strings([_ | _], budget) do
    if budget < 1, do: throw(:budget_exhausted)
    throw(:type_mismatch)
  end

  defp validate_strings(_, _), do: throw(:type_mismatch)

  defp elements([], _, budget, acc), do: {:lists.reverse(acc), budget}

  defp elements([v | rest], t, budget, acc) do
    if budget < 1, do: throw(:budget_exhausted)
    {item, budget} = typed(v, t, budget - 1)
    elements(rest, t, budget, [item | acc])
  end

  defp elements(_, _, _, _), do: throw(:type_mismatch)

  defp binary(op, a, b, budget) when op in ["==", "!="] and (is_nil(a) or is_nil(b)),
    do: {a == b == (op == "=="), budget}

  defp binary(_, a, b, _) when is_nil(a) or is_nil(b), do: throw(:type_mismatch)

  defp binary(op, a, b, budget) when op in ["+", "-", "*", "/"],
    do: {Number.arithmetic(op, a, b), budget}

  defp binary("in", a, b, budget), do: member(b, a, budget)

  defp binary(op, a, b, budget) when op in ["contains", "not contains"] do
    {found, budget} =
      if is_binary(a) do
        budget = meter(a, budget)
        {String.contains?(a, b), budget}
      else
        member(a, b, budget)
      end

    {found == (op == "contains"), budget}
  end

  defp binary(op, a, b, budget) do
    result = compare(a, b)

    {case op do
       "==" -> result == :eq
       "!=" -> result != :eq
       ">" -> result == :gt
       "<" -> result == :lt
       ">=" -> result != :lt
       "<=" -> result != :gt
     end, budget}
  end

  defp member(list, value, budget)
       when is_integer(value) or is_binary(value) or is_boolean(value) do
    member_plain(list, value, budget)
  end

  defp member(list, value, budget), do: member_compare(list, value, budget)

  defp member_plain([], _value, budget), do: {false, budget}

  defp member_plain([item | rest], value, budget) do
    if budget < 1, do: throw(:budget_exhausted)

    if item == value do
      {true, budget - 1}
    else
      member_plain(rest, value, budget - 1)
    end
  end

  defp member_compare([], _value, budget), do: {false, budget}

  defp member_compare([item | rest], value, budget) do
    if budget < 1, do: throw(:budget_exhausted)

    if compare(item, value) == :eq do
      {true, budget - 1}
    else
      member_compare(rest, value, budget - 1)
    end
  end

  defp compare(%Date{} = a, b), do: Date.compare(a, b)
  defp compare(%DateTime{} = a, b), do: DateTime.compare(a, b)

  defp compare(a, b) when is_struct(a, Decimal) or is_struct(b, Decimal),
    do: Decimal.compare(a, b)

  defp compare(a, b) when a == b, do: :eq
  defp compare(a, b) when a < b, do: :lt
  defp compare(_, _), do: :gt

  defp invoke(%{kind: :builtin, name: name}, args, _env, budget, trace),
    do: {builtin(name, args), budget, trace}

  defp invoke(%{kind: :declarative} = f, args, env, budget, trace) do
    params = build_params(f.params, args, %{})
    fn_env = {elem(env, 0), params, elem(env, 2), elem(env, 3), f.name}
    run(f.body, fn_env, budget, trace)
  end

  defp invoke(%{kind: :host, callback: cb}, args, _env, budget, trace) do
    {apply(cb, args), budget, trace}
  catch
    _, _ -> throw(:callback_failed)
  end

  defp build_params([], [], acc), do: acc

  defp build_params([k | ks], [v | vs], acc) do
    build_params(ks, vs, Map.put(acc, k, v))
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
