defmodule Predicated.Strict.Parser do
  @moduledoc false
  @token ~r/\A(?:\s+|'(?:[^'\\]++|\\['\\])*+'|[A-Za-z_]\w*(?:\.[A-Za-z_]\w*)*|\d+(?:\.\d+)?|::[A-Za-z]+|==|!=|>=|<=|[-+*\/><(),\[\]])/
  @precedence %{
    "or" => 1,
    "and" => 2,
    "==" => 3,
    "!=" => 3,
    ">" => 3,
    "<" => 3,
    ">=" => 3,
    "<=" => 3,
    "contains" => 3,
    "not contains" => 3,
    "in" => 3,
    "+" => 4,
    "-" => 4,
    "*" => 5,
    "/" => 5
  }

  @doc "Stops compilation with a redacted diagnostic at the supplied span."
  def fail(code, span), do: throw({:strict, code, span})

  @doc "Scans bounded input and builds an untyped expression with byte spans."
  def parse(source) do
    unless is_binary(source) and byte_size(source) <= 16_384, do: fail(:source_limit, {0, 0})
    unless String.valid?(source), do: fail(:invalid_encoding, {0, 0})
    tokens = scan(source, 0, 0, [], 0)

    case expr(tokens, 1) do
      {node, [{"", _, _}]} -> node
      {_, [{_, i, j} | _]} -> fail(:trailing_input, {i, j})
    end
  end

  defp scan(_, i, depth, _, count) when depth > 64 or count > 2048, do: fail(:parse_limit, {i, i})
  defp scan("", i, _, acc, _), do: Enum.reverse([{"", i, i} | acc])

  defp scan(s, i, depth, acc, count) do
    case Regex.run(@token, s) do
      nil ->
        fail(:syntax, {i, i + 1})

      [t] ->
        j = i + byte_size(t)
        rest = binary_part(s, byte_size(t), byte_size(s) - byte_size(t))

        token(t, rest, i, j, depth, acc, count)
    end
  end

  defp token(<<c, _::binary>>, rest, _i, j, depth, acc, count) when c in 9..13 or c == 32,
    do: scan(rest, j, depth, acc, count)

  defp token(t, rest, i, j, depth, acc, count) do
    if byte_size(t) > 4096, do: fail(:literal_limit, {i, j})
    next = depth + delta(t)
    if next < 0, do: fail(:syntax, {i, j})
    scan(rest, j, next, [{t, i, j} | acc], count + 1)
  end

  defp delta(t) when t in ["(", "["], do: 1
  defp delta(t) when t in [")", "]"], do: -1
  defp delta(_), do: 0

  defp expr(tokens, min) do
    {left, rest} = primary(tokens)
    infix(left, rest, min)
  end

  defp infix(left, [{t, i, _} | tail] = tokens, min) do
    {op, rest} =
      case {String.downcase(t), tail} do
        {"not", [{word, _, _} | more]} -> {"not " <> String.downcase(word), more}
        {word, _} -> {word, tail}
      end

    rank = Map.get(@precedence, op, 0)

    if rank >= min do
      {right, remaining} = expr(rest, rank + 1)
      parent = node(:binary, op, i, {elem(left.span, 0), elem(right.span, 1)}, [left, right])
      infix(parent, remaining, min)
    else
      {left, tokens}
    end
  end

  defp primary([{"(", i, _} | rest]) do
    case expr(rest, 1) do
      {n, [{")", _, j} | tail]} -> {%{n | span: {i, j}}, tail}
      {_, [{_, a, b} | _]} -> fail(:syntax, {a, b})
    end
  end

  defp primary([{"[", i, _} | rest]), do: sequence(:list, "", i, rest, "]")

  defp primary([{"-", i, _}, {<<c, _::binary>> = t, _, j} | rest]) when c in ?0..?9,
    do: primary([{"-" <> t, i, j} | rest])

  defp primary([{<<"'", _::binary>> = t, i, _}, {"::" <> cast, _, j} | rest]) do
    {literal(t <> "::" <> cast, i, j), rest}
  end

  defp primary([{t, i, j} | rest]) do
    cond do
      Regex.match?(~r/^[A-Za-z_]/, t) and match?([{"(", _, _} | _], rest) ->
        sequence(:call, t, i, tl(rest), ")")

      String.downcase(t) in ["true", "false", "nil", "null"] or Regex.match?(~r/^(?:'|-?\d)/, t) ->
        {literal(t, i, j), rest}

      Regex.match?(~r/^[A-Za-z_]/, t) ->
        {node(:reference, t, i, {i, j}, []), rest}

      true ->
        fail(:syntax, {i, j})
    end
  end

  defp literal(t, i, j), do: node(:literal, t, i, {i, j}, [])

  defp sequence(kind, name, i, tokens, stop) do
    {args, j, rest} =
      case tokens do
        [{^stop, _, j} | tail] -> {[], j, tail}
        _ -> arguments(tokens, stop, [])
      end

    {node(kind, name, i, {i, j}, args), rest}
  end

  defp arguments(tokens, stop, acc) do
    case expr(tokens, 1) do
      {arg, [{^stop, _, j} | rest]} -> {Enum.reverse([arg | acc]), j, rest}
      {arg, [{",", _, _} | rest]} -> arguments(rest, stop, [arg | acc])
      {_, [{_, i, j} | _]} -> fail(:syntax, {i, j})
    end
  end

  defp node(kind, value, id, span, children) do
    depth = 1 + Enum.reduce(children, 0, &max(&1.depth, &2))
    size = 1 + Enum.sum(Enum.map(children, & &1.size))
    if depth > 64 or size > 512 or length(children) > 128, do: fail(:tree_limit, span)

    %{
      kind: kind,
      value: value,
      text: value,
      id: id,
      span: span,
      children: children,
      depth: depth,
      size: size
    }
  end
end
