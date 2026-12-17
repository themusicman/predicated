defmodule Predicated.Predicate do
  @moduledoc """
  Represents a predicate used for testing conditions against data.

  A predicate can contain either:
  - A single condition to evaluate
  - A group of nested predicates (for grouped expressions)

  Each predicate has an optional logical operator that determines how it
  combines with the next predicate in a list.

  ## Structure

  - `:condition` - A %Condition{} struct defining what to test
  - `:logical_operator` - Either :and or :or (applies to the NEXT predicate)
  - `:predicates` - List of nested predicates for grouped expressions

  ## Examples

      # Simple predicate
      %Predicate{
        condition: %Condition{
          identifier: "status",
          comparison_operator: "==",
          expression: "active"
        },
        logical_operator: :and
      }

      # Grouped predicates: (role == 'admin' OR role == 'moderator')
      %Predicate{
        predicates: [
          %Predicate{
            condition: %Condition{
              identifier: "role",
              comparison_operator: "==",
              expression: "admin"
            },
            logical_operator: :or
          },
          %Predicate{
            condition: %Condition{
              identifier: "role",
              comparison_operator: "==",
              expression: "moderator"
            }
          }
        ],
        logical_operator: :and
      }
  """

  @type t :: %__MODULE__{
          condition: Predicated.Condition.t() | nil,
          logical_operator: :and | :or | nil,
          predicates: [t()]
        }

  defstruct condition: nil, logical_operator: nil, predicates: []

  @doc """
  Converts a predicate struct to its query string representation.

  Handles both simple predicates with conditions and grouped predicates
  with nested predicates. Grouped predicates are wrapped in parentheses.

  ## Parameters
    - `predicate` - A %Predicate{} struct

  ## Returns
    String representation of the predicate

  ## Examples

      iex> predicate = %Predicated.Predicate{
      ...>   condition: %Predicated.Condition{
      ...>     identifier: "age",
      ...>     comparison_operator: ">",
      ...>     expression: 21
      ...>   },
      ...>   logical_operator: :and
      ...> }
      iex> Predicated.Predicate.to_query(predicate)
      "age > 21 AND"
  """
  @spec to_query(t()) :: String.t()
  def to_query(predicate) do
    predicate
    |> to_query_iodata()
    |> IO.iodata_to_binary()
  end

  @doc false
  @spec to_query_iodata_list([t()]) :: iodata()
  def to_query_iodata_list([]), do: []
  def to_query_iodata_list([single]), do: to_query_iodata(single)

  def to_query_iodata_list([first | rest]) do
    [to_query_iodata(first) | Enum.map(rest, &[?\s | to_query_iodata(&1)])]
  end

  defp to_query_iodata(%{predicates: [_ | _] = predicates} = predicate) do
    inner = [?(, to_query_iodata_list(predicates), ?)]

    case predicate.logical_operator do
      nil -> inner
      op -> [inner, ?\s, get_logical_operator(op)]
    end
  end

  defp to_query_iodata(%{condition: condition} = predicate) when not is_nil(condition) do
    base = [
      condition.identifier,
      ?\s,
      condition.comparison_operator,
      ?\s,
      format_expression_iodata(condition.expression)
    ]

    case predicate.logical_operator do
      nil -> base
      op -> [base, ?\s, get_logical_operator(op)]
    end
  end

  defp to_query_iodata(_), do: []

  defp format_expression_iodata(expression) when is_integer(expression),
    do: Integer.to_string(expression)

  defp format_expression_iodata(expression) when is_float(expression),
    do: Float.to_string(expression)

  defp format_expression_iodata(true), do: "true"
  defp format_expression_iodata(false), do: "false"

  defp format_expression_iodata(%DateTime{} = expression),
    do: [?', DateTime.to_iso8601(expression), "'::DATETIME"]

  defp format_expression_iodata(%NaiveDateTime{} = expression),
    do: [?', DateTime.to_iso8601(expression), "'::DATETIME"]

  defp format_expression_iodata(%Date{} = expression),
    do: [?', Date.to_iso8601(expression), "'::DATE"]

  defp format_expression_iodata(expression) when is_binary(expression),
    do: [?', expression, ?']

  defp format_expression_iodata(expression),
    do: [?', to_string(expression), ?']

  @doc """
  Appends a closing parenthesis to a list of query parts.
  """
  @spec append_closing_paran([String.t()]) :: [String.t()]
  def append_closing_paran(parts) do
    parts ++ [")"]
  end

  @doc """
  Appends the string form of a logical operator to query parts.
  """
  @spec append_logical_operator([String.t()], :and | :or | nil) :: [String.t()]
  def append_logical_operator(parts, logical_operator) do
    if logical_operator do
      parts ++ [get_logical_operator(logical_operator)]
    else
      parts
    end
  end

  @doc """
  Returns the string representation of a logical operator atom.
  """
  @spec get_logical_operator(:and | :or) :: String.t()
  def get_logical_operator(:and), do: "AND"
  def get_logical_operator(:or), do: "OR"

  @doc """
  Formats an expression value for inclusion in a query string.
  """
  @spec get_expression_value(any()) :: String.t() | number() | boolean()
  def get_expression_value(expression)
      when is_integer(expression) or is_float(expression) or is_boolean(expression) do
    expression
  end

  def get_expression_value(%DateTime{} = expression) do
    "'#{DateTime.to_iso8601(expression)}'::DATETIME"
  end

  def get_expression_value(%NaiveDateTime{} = expression) do
    "'#{DateTime.to_iso8601(expression)}'::DATETIME"
  end

  def get_expression_value(%Date{} = expression) do
    "'#{Date.to_iso8601(expression)}'::DATE"
  end

  def get_expression_value(expression) do
    "'#{expression}'"
  end
end
