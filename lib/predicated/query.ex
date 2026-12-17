defmodule Predicated.Query do
  @moduledoc """
  Handles parsing and compilation of query strings into predicate structures.

  This module provides the main interface for converting query strings into
  predicate structs that can be evaluated by the Predicated module. It handles
  type casting, operator precedence, and nested expressions.

  ## Query String Syntax

  ### Basic Syntax
  - Identifiers can contain letters, numbers, underscores, and dots
  - String values must be wrapped in single quotes: `'value'`
  - Numbers can be integers or floats: `42`, `3.14`, `-10`
  - Booleans: `true`, `TRUE`, `false`, `FALSE`
  - Lists: `[1, 2, 3]` or `['a', 'b', 'c']`

  ### Operators
  - Comparison: `==`, `!=`, `>`, `>=`, `<`, `<=`, `in`, `IN`, `contains`, `CONTAINS`
  - Logical: `AND`, `and`, `OR`, `or`
  - Grouping: `(` and `)` for precedence

  ### Type Casting
  - Dates: `'2023-01-01'::DATE`
  - DateTimes: `'2023-01-01T10:00:00Z'::DATETIME`

  ## Examples

      # Simple query
      Query.new("status == 'active'")

      # Compound query with AND/OR
      Query.new("status == 'active' AND (role == 'admin' OR role == 'moderator')")

      # Numeric comparisons
      Query.new("age >= 18 AND score > 75.5")

      # Date comparisons
      Query.new("created_at > '2023-01-01'::DATE")

      # List operations
      Query.new("user_id in [123, 456, 789]")
      Query.new("tags contains 'important'")

      # Nested field access
      Query.new("user.profile.verified == true")
  """

  alias Predicated.Query.Parser
  alias Predicated.Predicate
  alias Predicated.Condition

  @doc """
  Parses a query string into a list of predicate structs.

  Takes a query string and returns either a success tuple with the parsed
  predicates or an error tuple with the reason for failure.

  ## Parameters
    - `string` - The query string to parse

  ## Returns
    - `{:ok, predicates}` - Success with list of %Predicate{} structs
    - `{:error, reason}` - Error with the reason (e.g., {:error, unparsed: "remaining text"})

  ## Examples

      iex> {:ok, predicates} = Query.new("name == 'John' AND age > 21")
      iex> length(predicates)
      2

      iex> Query.new("invalid syntax")
      {:error, "expected string while processing..."}
  """
  @spec new(String.t()) :: {:ok, [Predicated.Predicate.t()]} | {:error, any()}
  def new(string) when is_binary(string) do
    # Trim whitespace and normalize multiline queries
    normalized = String.trim(string)

    case Parser.parse(normalized) do
      {:ok, results, "", _, _, _} ->
        results = compile_parsed_tokens(results, [])

        case validate_results(results) do
          :ok -> {:ok, results}
          {:error, reason} -> {:error, reason}
        end

      {:ok, _results, rest, _, _, _} ->
        {:error, unparsed: rest}

      {:error, reason, _rest, _, _, _} ->
        {:error, reason}
    end
  end

  # Single-pass compilation directly from Parser output without intermediate chunks
  defp compile_parsed_tokens([], acc), do: :lists.reverse(acc)

  defp compile_parsed_tokens([{:grouping, group}, op | rest], acc) when is_binary(op) do
    predicate = %Predicate{
      predicates: compile_parsed_tokens(group, []),
      logical_operator: parse_logical_op(op)
    }

    compile_parsed_tokens(rest, [predicate | acc])
  end

  defp compile_parsed_tokens([{:grouping, group}], acc) do
    predicate = %Predicate{
      predicates: compile_parsed_tokens(group, []),
      logical_operator: nil
    }

    :lists.reverse([predicate | acc])
  end

  defp compile_parsed_tokens(
         [{:identifier, id}, {:comparison_operator, cmp}, {expr_kind, expr_val}, op | rest],
         acc
       )
       when is_binary(op) do
    predicate = %Predicate{
      condition: %Condition{
        identifier: id,
        comparison_operator: normalize_comparison_operator(cmp),
        expression: cast_tagged_expression(expr_kind, expr_val)
      },
      logical_operator: parse_logical_op(op)
    }

    compile_parsed_tokens(rest, [predicate | acc])
  end

  defp compile_parsed_tokens(
         [{:identifier, id}, {:comparison_operator, cmp}, {expr_kind, expr_val}],
         acc
       ) do
    predicate = %Predicate{
      condition: %Condition{
        identifier: id,
        comparison_operator: normalize_comparison_operator(cmp),
        expression: cast_tagged_expression(expr_kind, expr_val)
      },
      logical_operator: nil
    }

    :lists.reverse([predicate | acc])
  end

  # Fallback for any unexpected token order
  defp compile_parsed_tokens(tokens, acc) do
    rest_compiled = tokens |> chunk_results() |> compile_results([])
    :lists.reverse(acc, rest_compiled)
  end

  @doc """
  Groups parser results into chunks separated by logical operators.
  """
  @spec chunk_results(list()) :: list()
  def chunk_results(results), do: chunk_loop(results, [], [])

  defp chunk_loop([], [], chunks), do: :lists.reverse(chunks)
  defp chunk_loop([], cur, chunks), do: :lists.reverse([:lists.reverse(cur) | chunks])

  defp chunk_loop([element | rest], cur, chunks) when is_binary(element) do
    chunk_loop(rest, [], [:lists.reverse([element | cur]) | chunks])
  end

  defp chunk_loop([element | rest], cur, chunks) do
    chunk_loop(rest, [element | cur], chunks)
  end

  @doc """
  Compiles chunked parser results into a list of Predicate structs.
  """
  @spec compile_results(list(), [Predicated.Predicate.t()]) :: [Predicated.Predicate.t()]
  def compile_results([], acc) do
    # Return reversed acc since we build it backwards for efficiency
    :lists.reverse(acc)
  end

  def compile_results([result | results], acc) do
    new_predicate = compile_single_result(result)
    compile_results(results, [new_predicate | acc])
  end

  defp compile_single_result([{:grouping, group}, op]) when is_binary(op) do
    %Predicate{
      predicates: compile_parsed_tokens(group, []),
      logical_operator: parse_logical_op(op)
    }
  end

  defp compile_single_result([{:grouping, group}]) do
    %Predicate{
      predicates: compile_parsed_tokens(group, []),
      logical_operator: nil
    }
  end

  defp compile_single_result([
         {:identifier, id},
         {:comparison_operator, cmp},
         {expr_kind, expr_val},
         op
       ])
       when is_binary(op) do
    %Predicate{
      condition: %Condition{
        identifier: id,
        comparison_operator: normalize_comparison_operator(cmp),
        expression: cast_tagged_expression(expr_kind, expr_val)
      },
      logical_operator: parse_logical_op(op)
    }
  end

  defp compile_single_result([
         {:identifier, id},
         {:comparison_operator, cmp},
         {expr_kind, expr_val}
       ]) do
    %Predicate{
      condition: %Condition{
        identifier: id,
        comparison_operator: normalize_comparison_operator(cmp),
        expression: cast_tagged_expression(expr_kind, expr_val)
      },
      logical_operator: nil
    }
  end

  defp compile_single_result(result) do
    case Keyword.get(result, :grouping) do
      nil -> compile_condition(result)
      group -> compile_group(result, group)
    end
  end

  defp compile_group(result, group) do
    {logical_operator, _rest} = result |> Keyword.to_list() |> List.pop_at(1)

    predicates =
      group
      |> chunk_results()
      |> compile_results([])

    %Predicate{
      predicates: predicates,
      logical_operator: get_logical_operator([nil, nil, nil, logical_operator])
    }
  end

  defp compile_condition(result) do
    %Predicate{
      condition: %Condition{
        identifier: Keyword.get(result, :identifier),
        comparison_operator:
          normalize_comparison_operator(Keyword.get(result, :comparison_operator)),
        expression: get_expression(result)
      },
      logical_operator: get_logical_operator(result)
    }
  end

  defp cast_tagged_expression(:string_expression, value) do
    case :binary.match(value, "::") do
      :nomatch ->
        unescape_backslashes(value)

      _ ->
        value |> cast_date() |> cast_datetime() |> cast_string() |> unwrap_ok_or_nil()
    end
  end

  defp cast_tagged_expression(:number_expression, value),
    do: value |> cast_number() |> unwrap_ok_or_nil()

  defp cast_tagged_expression(:boolean_expression, value),
    do: value |> cast_boolean() |> unwrap_ok_or_nil()

  defp cast_tagged_expression(:list_expression, value),
    do: value |> cast_list() |> unwrap_ok_or_nil()

  defp cast_tagged_expression(:nil_expression, value),
    do: value |> cast_nil() |> unwrap_ok_or_nil()

  defp cast_tagged_expression(_, _), do: nil

  defp unwrap_ok_or_nil({:ok, val}), do: val
  defp unwrap_ok_or_nil(_), do: nil

  @doc """
  Extracts and casts the expression value from a parsed result keyword list.
  """
  @spec get_expression(keyword()) :: any()
  def get_expression(result) do
    find_expression(result)
  end

  defp find_expression([]), do: nil

  defp find_expression([{key, value} | _rest])
       when key in [
              :string_expression,
              :number_expression,
              :boolean_expression,
              :list_expression,
              :nil_expression
            ] and not is_nil(value) do
    cast_tagged_expression(key, value)
  end

  defp find_expression([_ | rest]), do: find_expression(rest)

  @doc """
  Returns true if the string value represents a list (enclosed in brackets).
  """
  @spec list?(String.t()) :: boolean()
  def list?(value) when is_binary(value) do
    size = byte_size(value)

    if size >= 2 and :binary.at(value, 0) == ?[ and :binary.at(value, size - 1) == ?] and
         :binary.match(value, "\n") == :nomatch do
      true
    else
      String.match?(value, ~r/\[.*\]/)
    end
  end

  @doc """
  Casts a string value through all type casters in order: nil, datetime, date, boolean, number, string.
  """
  @spec cast(any()) :: any()
  def cast(value) do
    value
    |> cast_nil()
    |> cast_datetime()
    |> cast_date()
    |> cast_boolean()
    |> cast_number()
    |> cast_string()
    |> Flamel.unwrap_ok_or_nil()
  end

  @doc """
  Casts a bracket-enclosed string into a list of typed values.
  """
  @spec cast_list(any()) :: {:ok, list()} | any()
  def cast_list(value) when is_binary(value) do
    if list?(value) do
      inner = trim_brackets(value)
      {:ok, parse_list_elements(inner)}
    else
      value
    end
  end

  def cast_list(value), do: value

  defp trim_brackets(value) do
    trimmed = trim_ascii_ws(value)
    size = byte_size(trimmed)

    start = if size > 0 and :binary.at(trimmed, 0) == ?[, do: 1, else: 0
    stop = if size > start and :binary.at(trimmed, size - 1) == ?], do: size - 1, else: size
    binary_part(trimmed, start, stop - start)
  end

  defp parse_list_elements(""), do: []

  defp parse_list_elements(string) do
    split_and_cast_list(string, string, 0, 0, false, [])
  end

  defp split_and_cast_list(<<>>, src, start, pos, _in_str, acc) do
    elem = cast_list_element(binary_part(src, start, pos - start))
    :lists.reverse([elem | acc])
  end

  defp split_and_cast_list(<<?', rest::binary>>, src, start, pos, in_str, acc) do
    split_and_cast_list(rest, src, start, pos + 1, not in_str, acc)
  end

  defp split_and_cast_list(<<?,, rest::binary>>, src, start, pos, false, acc) do
    elem = cast_list_element(binary_part(src, start, pos - start))
    split_and_cast_list(rest, src, pos + 1, pos + 1, false, [elem | acc])
  end

  defp split_and_cast_list(<<_c, rest::binary>>, src, start, pos, in_str, acc) do
    split_and_cast_list(rest, src, start, pos + 1, in_str, acc)
  end

  defp cast_list_element(raw) do
    v = trim_ascii_ws(raw)
    size = byte_size(v)

    if size >= 2 and :binary.at(v, 0) == ?' do
      cast_quoted_list_element(v, size)
    else
      cast_unquoted_list_element(v)
    end
  end

  defp cast_quoted_list_element(v, size) do
    if :binary.at(v, size - 1) == ?' do
      binary_part(v, 1, size - 2)
    else
      case find_list_closing_quote(v, size - 1) do
        {:ok, quote_idx} ->
          content = binary_part(v, 1, quote_idx - 1)
          suffix = binary_part(v, quote_idx + 1, size - quote_idx - 1)
          cast_quoted_suffix(content, suffix, v)

        :error ->
          cast(v)
      end
    end
  end

  defp find_list_closing_quote(_v, idx) when idx <= 0, do: :error

  defp find_list_closing_quote(v, idx) do
    if :binary.at(v, idx) == ?' do
      {:ok, idx}
    else
      find_list_closing_quote(v, idx - 1)
    end
  end

  defp cast_quoted_suffix(content, "::DATE", _original) do
    case Date.from_iso8601(content) do
      {:ok, date} -> date
      _ -> content <> "::DATE"
    end
  end

  defp cast_quoted_suffix(content, "::DATETIME", _original) do
    case DateTime.from_iso8601(content) do
      {:ok, dt, _} -> dt
      _ -> content <> "::DATETIME"
    end
  end

  defp cast_quoted_suffix(content, "::" <> cast_as, original) do
    if word_only?(cast_as), do: cast("#{content}::#{cast_as}"), else: cast(original)
  end

  defp cast_quoted_suffix(_content, _suffix, original), do: cast(original)

  defp word_only?(<<>>), do: false
  defp word_only?(bin), do: word_chars?(bin)

  defp word_chars?(<<>>), do: true

  defp word_chars?(<<c, rest::binary>>)
       when c in ?a..?z or c in ?A..?Z or c in ?0..?9 or c == ?_,
       do: word_chars?(rest)

  defp word_chars?(_), do: false

  defp cast_unquoted_list_element("true"), do: true
  defp cast_unquoted_list_element("TRUE"), do: true
  defp cast_unquoted_list_element("True"), do: true
  defp cast_unquoted_list_element("false"), do: false
  defp cast_unquoted_list_element("FALSE"), do: false
  defp cast_unquoted_list_element("False"), do: false
  defp cast_unquoted_list_element("nil"), do: nil
  defp cast_unquoted_list_element("NIL"), do: nil
  defp cast_unquoted_list_element("Nil"), do: nil
  defp cast_unquoted_list_element("null"), do: nil
  defp cast_unquoted_list_element("NULL"), do: nil
  defp cast_unquoted_list_element("Null"), do: nil

  defp cast_unquoted_list_element(<<c, _::binary>> = v) when c in ?0..?9 or c == ?- or c == ?. do
    case cast_number(v) do
      {:ok, num} -> num
      _ -> cast(v)
    end
  end

  defp cast_unquoted_list_element(v), do: cast(v)

  defp trim_ascii_ws(bin) do
    size = byte_size(bin)
    left = skip_leading_ws(bin, 0, size)

    if left == size do
      ""
    else
      right = skip_trailing_ws(bin, size - 1, left)
      if left == 0 and right == size - 1, do: bin, else: binary_part(bin, left, right - left + 1)
    end
  end

  defp skip_leading_ws(_bin, pos, size) when pos >= size, do: size

  defp skip_leading_ws(bin, pos, size) do
    c = :binary.at(bin, pos)
    if c == 32 or c in 9..13, do: skip_leading_ws(bin, pos + 1, size), else: pos
  end

  defp skip_trailing_ws(_bin, pos, min_pos) when pos <= min_pos, do: min_pos

  defp skip_trailing_ws(bin, pos, min_pos) do
    c = :binary.at(bin, pos)
    if c == 32 or c in 9..13, do: skip_trailing_ws(bin, pos - 1, min_pos), else: pos
  end

  @doc """
  Returns true if the string contains a `::DATE` type cast suffix.
  """
  @spec date?(any()) :: boolean()
  def date?(string) when is_binary(string), do: :binary.match(string, "::DATE") != :nomatch
  def date?(_), do: false

  @doc """
  Returns true if the string contains a `::DATETIME` type cast suffix.
  """
  @spec datetime?(any()) :: boolean()
  def datetime?(string) when is_binary(string),
    do: :binary.match(string, "::DATETIME") != :nomatch

  def datetime?(_), do: false

  @doc """
  Casts a string with `::DATE` suffix to a `Date` struct.
  """
  @spec cast_date(any()) :: {:ok, Date.t()} | any()
  def cast_date(value) when is_binary(value) do
    case :binary.match(value, "::DATE") do
      :nomatch ->
        value

      _ ->
        {idx, _} = :binary.match(value, "::")

        case Date.from_iso8601(binary_part(value, 0, idx)) do
          {:ok, date} -> {:ok, date}
          _ -> value
        end
    end
  end

  def cast_date(value), do: value

  @doc """
  Casts a string with `::DATETIME` suffix to a `DateTime` struct.
  """
  @spec cast_datetime(any()) :: {:ok, DateTime.t()} | any()
  def cast_datetime(value) when is_binary(value) do
    case :binary.match(value, "::DATETIME") do
      :nomatch ->
        value

      _ ->
        {idx, _} = :binary.match(value, "::")

        case DateTime.from_iso8601(binary_part(value, 0, idx)) do
          {:ok, datetime, _} -> {:ok, datetime}
          _ -> value
        end
    end
  end

  def cast_datetime(value), do: value

  defp contains_cast_suffix?(value) when is_binary(value) do
    case :binary.match(value, "::DATE") do
      :nomatch -> false
      _ -> true
    end
  end

  defp invalid_cast?(value) when is_list(value) do
    Enum.any?(value, &invalid_cast?/1)
  end

  defp invalid_cast?(value) do
    is_binary(value) and contains_cast_suffix?(value)
  end

  @doc """
  Validates parsed predicates for security issues like invalid casts and unsupported features.
  """
  @spec validate_results([Predicated.Predicate.t()]) :: :ok | {:error, atom()}
  def validate_results(results) do
    case validate_loop(results, false) do
      :invalid_cast -> {:error, :invalid_cast}
      :unsupported_length_size -> {:error, :unsupported_length_size}
      :ok -> :ok
    end
  end

  defp validate_loop([], false), do: :ok
  defp validate_loop([], true), do: :unsupported_length_size

  defp validate_loop(
         [%Predicate{condition: %Condition{identifier: id, expression: expr}} | rest],
         unsupported?
       ) do
    if invalid_cast?(expr) do
      :invalid_cast
    else
      next_unsupported = unsupported? or unsupported_identifier?(id)
      validate_loop(rest, next_unsupported)
    end
  end

  defp validate_loop([%Predicate{predicates: predicates} | rest], unsupported?)
       when is_list(predicates) do
    case validate_loop(predicates, false) do
      :invalid_cast -> :invalid_cast
      :unsupported_length_size -> validate_loop(rest, true)
      :ok -> validate_loop(rest, unsupported?)
    end
  end

  defp validate_loop([_ | rest], unsupported?), do: validate_loop(rest, unsupported?)

  defp unsupported_identifier?(id) when is_binary(id) do
    case :binary.match(id, ".") do
      :nomatch ->
        false

      _ ->
        :binary.match(id, ".length") != :nomatch or :binary.match(id, ".size") != :nomatch
    end
  end

  defp unsupported_identifier?(_), do: false

  @doc """
  Casts a boolean string ("true", "false", case-insensitive) to a boolean value.
  """
  @spec cast_boolean(any()) :: {:ok, boolean()} | any()
  def cast_boolean("TRUE"), do: {:ok, true}
  def cast_boolean("True"), do: {:ok, true}
  def cast_boolean("true"), do: {:ok, true}
  def cast_boolean("FALSE"), do: {:ok, false}
  def cast_boolean("False"), do: {:ok, false}
  def cast_boolean("false"), do: {:ok, false}
  def cast_boolean(value), do: value

  @doc """
  Casts nil/null string variants to nil.
  """
  @spec cast_nil(any()) :: {:ok, nil} | any()
  def cast_nil("nil"), do: {:ok, nil}
  def cast_nil("NIL"), do: {:ok, nil}
  def cast_nil("Nil"), do: {:ok, nil}
  def cast_nil("null"), do: {:ok, nil}
  def cast_nil("NULL"), do: {:ok, nil}
  def cast_nil("Null"), do: {:ok, nil}
  def cast_nil(value), do: value

  @doc """
  Returns true if the value is or represents a number (integer, float, or numeric string).
  """
  @spec number?(any()) :: boolean()
  def number?(value) when is_binary(value), do: valid_number_bin?(value)
  def number?(value) when is_integer(value), do: true
  def number?(value) when is_float(value), do: true
  def number?(_), do: false

  # Matches /^-?[0-9]*\.?[0-9]+([eE][+-]?[0-9]+)?$/ without regex overhead
  defp valid_number_bin?(<<"-", rest::binary>>), do: valid_num_start?(rest)
  defp valid_number_bin?(bin), do: valid_num_start?(bin)

  defp valid_num_start?(<<".", c, rest::binary>>) when c in ?0..?9,
    do: valid_num_frac?(rest)

  defp valid_num_start?(<<c, rest::binary>>) when c in ?0..?9,
    do: valid_num_whole?(rest)

  defp valid_num_start?(_), do: false

  defp valid_num_whole?(<<>>), do: true
  defp valid_num_whole?(<<c, rest::binary>>) when c in ?0..?9, do: valid_num_whole?(rest)

  defp valid_num_whole?(<<".", c, rest::binary>>) when c in ?0..?9,
    do: valid_num_frac?(rest)

  defp valid_num_whole?(<<e, rest::binary>>) when e in [?e, ?E], do: valid_num_exp?(rest)
  defp valid_num_whole?(_), do: false

  defp valid_num_frac?(<<>>), do: true
  defp valid_num_frac?(<<c, rest::binary>>) when c in ?0..?9, do: valid_num_frac?(rest)
  defp valid_num_frac?(<<e, rest::binary>>) when e in [?e, ?E], do: valid_num_exp?(rest)
  defp valid_num_frac?(_), do: false

  defp valid_num_exp?(<<sign, c, rest::binary>>) when sign in [?+, ?-] and c in ?0..?9,
    do: valid_num_exp_digits?(rest)

  defp valid_num_exp?(<<c, rest::binary>>) when c in ?0..?9,
    do: valid_num_exp_digits?(rest)

  defp valid_num_exp?(_), do: false

  defp valid_num_exp_digits?(<<>>), do: true

  defp valid_num_exp_digits?(<<c, rest::binary>>) when c in ?0..?9,
    do: valid_num_exp_digits?(rest)

  defp valid_num_exp_digits?(_), do: false

  @doc """
  Casts a numeric string to an integer or float value.
  """
  @spec cast_number(any()) :: {:ok, number()} | any()
  def cast_number(value) when is_binary(value) do
    cond do
      not valid_number_bin?(value) -> value
      float_string?(value) -> parse_float(value)
      true -> parse_integer(value)
    end
  end

  def cast_number(value), do: value

  defp float_string?(value) do
    :binary.match(value, [".", "e", "E"]) != :nomatch
  end

  defp parse_float(value) do
    normalized =
      case value do
        <<"-.", rest::binary>> -> "-0." <> rest
        <<".", _::binary>> -> "0" <> value
        _ -> value
      end

    case Float.parse(normalized) do
      {number, _remainder} -> {:ok, number}
      _ -> value
    end
  end

  defp parse_integer(value) do
    case Integer.parse(value) do
      {number, _remainder} -> {:ok, number}
      _ -> value
    end
  end

  @doc """
  Wraps a string value in an ok tuple, unescaping backslashes.
  """
  @spec cast_string(any()) :: {:ok, any()}
  def cast_string({:ok, _} = value), do: value

  def cast_string(value) when is_binary(value) do
    {:ok, unescape_backslashes(value)}
  end

  def cast_string(value), do: {:ok, value}

  defp unescape_backslashes(value) do
    case :binary.match(value, "\\\\") do
      :nomatch -> value
      _ -> String.replace(value, "\\\\", "\\")
    end
  end

  @doc """
  Extracts the logical operator from a parsed result list.
  """
  @spec get_logical_operator(list()) :: :and | :or | nil
  def get_logical_operator([_, _, _, logical_operator]) when is_binary(logical_operator) do
    parse_logical_op(logical_operator)
  end

  def get_logical_operator(_) do
    nil
  end

  defp parse_logical_op("AND"), do: :and
  defp parse_logical_op("and"), do: :and
  defp parse_logical_op("And"), do: :and
  defp parse_logical_op("OR"), do: :or
  defp parse_logical_op("or"), do: :or
  defp parse_logical_op("Or"), do: :or

  defp parse_logical_op(op) do
    op
    |> String.downcase()
    |> String.to_existing_atom()
  end

  defp normalize_comparison_operator(op)
       when op in ["==", "!=", ">=", "<=", ">", "<", "in", "contains", "not contains"],
       do: op

  defp normalize_comparison_operator("IN"), do: "in"
  defp normalize_comparison_operator("In"), do: "in"
  defp normalize_comparison_operator("CONTAINS"), do: "contains"
  defp normalize_comparison_operator("NOT CONTAINS"), do: "not contains"
  defp normalize_comparison_operator(op) when is_binary(op), do: String.downcase(op)
  defp normalize_comparison_operator(op), do: op
end
