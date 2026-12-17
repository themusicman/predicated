defmodule Predicated.Strict.Parser do
  @moduledoc false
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

  defguardp is_ws(c) when c == 32 or c in 9..13
  defguardp is_alpha(c) when c in ?a..?z or c in ?A..?Z
  defguardp is_ident_start(c) when c in ?a..?z or c in ?A..?Z or c == ?_
  defguardp is_ident_char(c) when c in ?a..?z or c in ?A..?Z or c in ?0..?9 or c == ?_
  defguardp is_digit(c) when c in ?0..?9

  @doc "Stops compilation with a redacted diagnostic at the supplied span."
  def fail(code, span), do: throw({:strict, code, span})

  @doc "Scans bounded input and builds an untyped expression with byte spans."
  def parse(source) do
    unless is_binary(source) and byte_size(source) <= 16_384, do: fail(:source_limit, {0, 0})
    unless String.valid?(source), do: fail(:invalid_encoding, {0, 0})
    tokens = scan(source, source, 0, 0, [], 0)

    case expr(tokens, 1) do
      {node, [{"", _, _}]} -> node
      {_, [{_, i, j} | _]} -> fail(:trailing_input, {i, j})
    end
  end

  defp scan(_, _, i, depth, _, count) when depth > 64 or count > 2048,
    do: fail(:parse_limit, {i, i})

  defp scan("", _src, i, _depth, acc, _count), do: :lists.reverse([{"", i, i} | acc])

  defp scan(<<c, rest::binary>>, src, i, depth, acc, count) when is_ws(c) do
    skip_ws(rest, src, i + 1, depth, acc, count)
  end

  defp scan(<<?', rest::binary>>, src, i, depth, acc, count) do
    scan_string(rest, src, i, i + 1, depth, acc, count)
  end

  defp scan(<<c, rest::binary>>, src, i, depth, acc, count) when is_ident_start(c) do
    scan_ident(rest, src, i, i + 1, depth, acc, count)
  end

  defp scan(<<c, rest::binary>>, src, i, depth, acc, count) when is_digit(c) do
    scan_number(rest, src, i, i + 1, depth, acc, count)
  end

  defp scan(<<"::", c, rest::binary>>, src, i, depth, acc, count) when is_alpha(c) do
    scan_cast(rest, src, i, i + 3, depth, acc, count)
  end

  defp scan(<<"==", rest::binary>>, src, i, depth, acc, count),
    do: scan(rest, src, i + 2, depth, [{"==", i, i + 2} | acc], count + 1)

  defp scan(<<"!=", rest::binary>>, src, i, depth, acc, count),
    do: scan(rest, src, i + 2, depth, [{"!=", i, i + 2} | acc], count + 1)

  defp scan(<<">=", rest::binary>>, src, i, depth, acc, count),
    do: scan(rest, src, i + 2, depth, [{">=", i, i + 2} | acc], count + 1)

  defp scan(<<"<=", rest::binary>>, src, i, depth, acc, count),
    do: scan(rest, src, i + 2, depth, [{"<=", i, i + 2} | acc], count + 1)

  defp scan(<<"(", rest::binary>>, src, i, depth, acc, count),
    do: scan(rest, src, i + 1, depth + 1, [{"(", i, i + 1} | acc], count + 1)

  defp scan(<<"[", rest::binary>>, src, i, depth, acc, count),
    do: scan(rest, src, i + 1, depth + 1, [{"[", i, i + 1} | acc], count + 1)

  defp scan(<<")", rest::binary>>, src, i, depth, acc, count) do
    if depth < 1, do: fail(:syntax, {i, i + 1})
    scan(rest, src, i + 1, depth - 1, [{")", i, i + 1} | acc], count + 1)
  end

  defp scan(<<"]", rest::binary>>, src, i, depth, acc, count) do
    if depth < 1, do: fail(:syntax, {i, i + 1})
    scan(rest, src, i + 1, depth - 1, [{"]", i, i + 1} | acc], count + 1)
  end

  defp scan(<<c, rest::binary>>, src, i, depth, acc, count)
       when c in [?-, ?+, ?*, ?/, ?>, ?<, ?,] do
    tok = binary_part(src, i, 1)
    scan(rest, src, i + 1, depth, [{tok, i, i + 1} | acc], count + 1)
  end

  defp scan(_, _src, i, _depth, _acc, _count), do: fail(:syntax, {i, i + 1})

  defp skip_ws(<<c, rest::binary>>, src, i, depth, acc, count) when is_ws(c),
    do: skip_ws(rest, src, i + 1, depth, acc, count)

  defp skip_ws(rest, src, i, depth, acc, count), do: scan(rest, src, i, depth, acc, count)

  defp scan_string(<<?', rest::binary>>, src, start, pos, depth, acc, count) do
    finish_token(rest, src, start, pos + 1, depth, acc, count)
  end

  defp scan_string(<<?\\, c, rest::binary>>, src, start, pos, depth, acc, count)
       when c in [?', ?\\] do
    scan_string(rest, src, start, pos + 2, depth, acc, count)
  end

  defp scan_string(<<?\\, _::binary>>, _src, start, _pos, _depth, _acc, _count),
    do: fail(:syntax, {start, start + 1})

  defp scan_string(<<_c, rest::binary>>, src, start, pos, depth, acc, count) do
    scan_string(rest, src, start, pos + 1, depth, acc, count)
  end

  defp scan_string(<<>>, _src, start, _pos, _depth, _acc, _count),
    do: fail(:syntax, {start, start + 1})

  defp scan_ident(<<c, rest::binary>>, src, start, pos, depth, acc, count)
       when is_ident_char(c) do
    scan_ident(rest, src, start, pos + 1, depth, acc, count)
  end

  defp scan_ident(<<".", c, rest::binary>>, src, start, pos, depth, acc, count)
       when is_ident_start(c) do
    scan_ident(rest, src, start, pos + 2, depth, acc, count)
  end

  defp scan_ident(rest, src, start, pos, depth, acc, count) do
    finish_token(rest, src, start, pos, depth, acc, count)
  end

  defp scan_number(<<c, rest::binary>>, src, start, pos, depth, acc, count) when is_digit(c) do
    scan_number(rest, src, start, pos + 1, depth, acc, count)
  end

  defp scan_number(<<".", c, rest::binary>>, src, start, pos, depth, acc, count)
       when is_digit(c) do
    scan_fraction(rest, src, start, pos + 2, depth, acc, count)
  end

  defp scan_number(rest, src, start, pos, depth, acc, count) do
    finish_token(rest, src, start, pos, depth, acc, count)
  end

  defp scan_fraction(<<c, rest::binary>>, src, start, pos, depth, acc, count) when is_digit(c) do
    scan_fraction(rest, src, start, pos + 1, depth, acc, count)
  end

  defp scan_fraction(rest, src, start, pos, depth, acc, count) do
    finish_token(rest, src, start, pos, depth, acc, count)
  end

  defp scan_cast(<<c, rest::binary>>, src, start, pos, depth, acc, count) when is_alpha(c) do
    scan_cast(rest, src, start, pos + 1, depth, acc, count)
  end

  defp scan_cast(rest, src, start, pos, depth, acc, count) do
    finish_token(rest, src, start, pos, depth, acc, count)
  end

  defp finish_token(rest, src, start, stop, depth, acc, count) do
    len = stop - start
    if len > 4096, do: fail(:literal_limit, {start, stop})
    tok = binary_part(src, start, len)
    scan(rest, src, stop, depth, [{tok, start, stop} | acc], count + 1)
  end

  defp expr(tokens, min) do
    {left, rest} = primary(tokens)
    infix(left, rest, min)
  end

  defp infix(left, [{t, i, _} | tail] = tokens, min) do
    {op, rest} =
      case {downcase_op(t), tail} do
        {"not", [{word, _, _} | more]} -> {"not " <> downcase_op(word), more}
        {word, _} -> {word, tail}
      end

    rank = Map.get(@precedence, op, 0)

    if rank >= min do
      {right, remaining} = expr(rest, rank + 1)

      parent =
        node_binary(op, i, {elem(left.span, 0), elem(right.span, 1)}, left, right)

      infix(parent, remaining, min)
    else
      {left, tokens}
    end
  end

  # Fast-path common operators without invoking Unicode String.downcase/1
  defp downcase_op("AND"), do: "and"
  defp downcase_op("and"), do: "and"
  defp downcase_op("OR"), do: "or"
  defp downcase_op("or"), do: "or"
  defp downcase_op("NOT"), do: "not"
  defp downcase_op("not"), do: "not"
  defp downcase_op("IN"), do: "in"
  defp downcase_op("in"), do: "in"
  defp downcase_op("CONTAINS"), do: "contains"
  defp downcase_op("contains"), do: "contains"

  defp downcase_op(t)
       when t in ["==", "!=", ">", "<", ">=", "<=", "+", "-", "*", "/", "", ")", "]", ","], do: t

  defp downcase_op(t), do: String.downcase(t)

  defp primary([{"(", i, _} | rest]) do
    case expr(rest, 1) do
      {n, [{")", _, j} | tail]} -> {%{n | span: {i, j}}, tail}
      {_, [{_, a, b} | _]} -> fail(:syntax, {a, b})
    end
  end

  defp primary([{"[", i, _} | rest]), do: sequence(:list, "", i, rest, "]")

  defp primary([{"-", i, _}, {<<c, _::binary>> = t, _, j} | rest]) when is_digit(c),
    do: {leaf(:literal, "-" <> t, i, {i, j}), rest}

  defp primary([{<<"'", _::binary>> = t, i, _}, {"::" <> cast, _, j} | rest]) do
    {leaf(:literal, t <> "::" <> cast, i, {i, j}), rest}
  end

  defp primary([{<<"'", _::binary>> = t, i, j} | rest]) do
    {leaf(:literal, t, i, {i, j}), rest}
  end

  defp primary([{<<c, _::binary>> = t, i, j} | rest]) when is_digit(c) do
    {leaf(:literal, t, i, {i, j}), rest}
  end

  defp primary([{<<c, _::binary>> = t, i, _j}, {"(", _, _} | rest]) when is_ident_start(c) do
    sequence(:call, t, i, rest, ")")
  end

  defp primary([{<<c, _::binary>> = t, i, j} | rest]) when is_ident_start(c) do
    if keyword_literal?(t) do
      {leaf(:literal, t, i, {i, j}), rest}
    else
      {leaf(:reference, t, i, {i, j}), rest}
    end
  end

  defp primary([{_, i, j} | _]), do: fail(:syntax, {i, j})

  defp keyword_literal?(t)
       when t in ["true", "false", "nil", "null", "TRUE", "FALSE", "NIL", "NULL"],
       do: true

  defp keyword_literal?(t) when byte_size(t) in 3..5,
    do: String.downcase(t) in ["true", "false", "nil", "null"]

  defp keyword_literal?(_), do: false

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
      {arg, [{^stop, _, j} | rest]} -> {:lists.reverse([arg | acc]), j, rest}
      {arg, [{",", _, _} | rest]} -> arguments(rest, stop, [arg | acc])
      {_, [{_, i, j} | _]} -> fail(:syntax, {i, j})
    end
  end

  defp leaf(kind, value, id, span) do
    %{
      kind: kind,
      value: value,
      text: value,
      id: id,
      span: span,
      children: [],
      depth: 1,
      size: 1
    }
  end

  defp node_binary(op, id, span, left, right) do
    depth = 1 + max(left.depth, right.depth)
    size = 1 + left.size + right.size
    if depth > 64 or size > 512, do: fail(:tree_limit, span)

    %{
      kind: :binary,
      value: op,
      text: op,
      id: id,
      span: span,
      children: [left, right],
      depth: depth,
      size: size
    }
  end

  defp node(kind, value, id, span, children) do
    {depth, size, count} = children_stats(children, 0, 1, 0)
    if depth + 1 > 64 or size > 512 or count > 128, do: fail(:tree_limit, span)

    %{
      kind: kind,
      value: value,
      text: value,
      id: id,
      span: span,
      children: children,
      depth: depth + 1,
      size: size
    }
  end

  defp children_stats([], max_depth, size, count), do: {max_depth, size, count}

  defp children_stats([child | rest], max_depth, size, count) do
    children_stats(rest, max(child.depth, max_depth), size + child.size, count + 1)
  end
end
