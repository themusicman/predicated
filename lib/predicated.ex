defmodule Predicated do
  @moduledoc """
  Predicated is a library for building and evaluating predicates against in-memory data structures.

  It provides a flexible way to test complex conditions using either struct-based predicates
  or query strings with support for:

  - Logical operators (AND, OR)
  - Comparison operators (==, !=, >, >=, <, <=, contains, in)
  - Nested/grouped predicates
  - Type support for strings, numbers, booleans, dates, and datetimes
  - Dot notation for nested field access

  ## Examples

      # Using query strings
      Predicated.test("name == 'John' AND age > 21", %{name: "John", age: 25})
      #=> true

      # Using predicate structs
      predicates = [
        %Predicate{
          condition: %Condition{
            identifier: "status",
            comparison_operator: "==",
            expression: "active"
          },
          logical_operator: :and
        },
        %Predicate{
          condition: %Condition{
            identifier: "score",
            comparison_operator: ">",
            expression: 75
          }
        }
      ]
      
      Predicated.test(predicates, %{status: "active", score: 80})
      #=> true

      # Nested field access
      Predicated.test("user.profile.verified == true", %{
        user: %{profile: %{verified: true}}
      })
      #=> true
  """

  require Logger
  alias Predicated.Query
  alias Predicated.Predicate

  @spec test(String.t() | [Predicate.t()], map() | keyword(), list()) :: boolean()
  def test(predicates, subject, acc \\ [])

  def test(query, subject, acc) when is_binary(query) do
    case Query.new(query) do
      {:ok, predicates} ->
        test(predicates, subject, acc)

      {:error, reason} ->
        Logger.error("Could not parse the query: #{inspect(reason)}")
        false
    end
  end

  @doc """
  Tests predicates against a subject data structure.

  Accepts either a query string or a list of predicate structs and evaluates
  them against the provided subject. Returns a boolean indicating whether
  all conditions are satisfied.

  ## Parameters
    - `predicates` - Either a query string or list of %Predicate{} structs
    - `subject` - The data structure to test against (map or struct)
    - `acc` - Accumulator for internal use (optional, defaults to [])

  ## Examples

      # Query string
      iex> Predicated.test("status == 'active'", %{status: "active"})
      true

      # Predicate structs  
      iex> predicates = [%Predicated.Predicate{condition: %Predicated.Condition{identifier: "age", comparison_operator: ">", expression: 18}}]
      iex> Predicated.test(predicates, %{age: 21})
      true

      # Grouped predicates
      iex> Predicated.test("(role == 'admin' OR role == 'moderator') AND active == true", %{role: "admin", active: true})
      true
  """
  def test(predicates, subject, []) when is_list(predicates) do
    eval_predicates(predicates, subject)
  end

  # Handles callers explicitly passing a pre-populated accumulator
  def test([%{condition: nil, predicates: [_ | _] = predicates} = predicate | rest], subject, acc) do
    result = {predicate.logical_operator, eval_predicates(predicates, subject), nil}
    test(rest, subject, [result | acc])
  end

  def test(
        [%{condition: condition, predicates: []} = predicate | rest],
        subject,
        acc
      )
      when not is_nil(condition) do
    result = {predicate.logical_operator, eval(predicate.condition, subject), nil}
    test(rest, subject, [result | acc])
  end

  def test([], _subject, acc) do
    compile(:lists.reverse(acc), nil, true)
  end

  # Short-circuiting AND-before-OR evaluator with zero intermediate allocations
  defp eval_predicates([], _subject), do: false

  defp eval_predicates([predicate | rest], subject) do
    passed = !!eval_single(predicate, subject)

    case predicate.logical_operator do
      op when op in [:or, nil] ->
        if passed, do: true, else: eval_predicates(rest, subject)

      _ ->
        if passed, do: eval_predicates(rest, subject), else: skip_and_group(rest, subject)
    end
  end

  defp eval_single(%{condition: nil, predicates: [_ | _] = predicates}, subject) do
    eval_predicates(predicates, subject)
  end

  defp eval_single(%{condition: condition, predicates: []}, subject) when not is_nil(condition) do
    eval(condition, subject)
  end

  defp skip_and_group([], _subject), do: false

  defp skip_and_group([%{logical_operator: op} | rest], subject) when op in [:or, nil] do
    eval_predicates(rest, subject)
  end

  defp skip_and_group([_ | rest], subject), do: skip_and_group(rest, subject)

  @doc """
  Compiles the final result of testing all predicates.

  Takes the accumulated test results and applies logical operators to determine
  the final boolean outcome. Processes results sequentially, respecting operator
  precedence (AND before OR).

  ## Parameters
    - `results` - List of tuples containing {operator, boolean_result, _}
    - `previous` - The previous result tuple for operator context
    - `acc` - The accumulated boolean result

  ## Returns
    Final boolean result after applying all logical operators
  """
  @spec compile(list(), any(), any()) :: boolean()
  def compile(results, _previous, _acc) do
    compile_results(results, true)
  end

  defp compile_results([], _acc_and), do: false

  defp compile_results([{op, bool, _} | rest], acc_and) do
    new_and = acc_and && bool

    case op do
      o when o in [:or, nil] ->
        if new_and, do: true, else: compile_results(rest, true)

      _ ->
        compile_results(rest, new_and)
    end
  end

  @doc """
  Evaluates a single condition against the subject.

  Supports multiple comparison operators and automatically handles type conversions
  for dates, datetimes, and other supported types.

  ## Supported Operators
    - `==` - Equality comparison
    - `!=` - Inequality comparison  
    - `>` - Greater than
    - `>=` - Greater than or equal
    - `<` - Less than
    - `<=` - Less than or equal
    - `contains` - Check if subject value contains expression (for lists)
    - `in` - Check if subject value is in expression list

  ## Type Support
    - Strings, numbers, booleans - Direct comparison
    - Dates - Uses Date.compare/2
    - DateTimes - Uses DateTime.compare/2
    - Lists - For contains/in operators

  ## Parameters
    - `condition` - Map with :identifier, :comparison_operator, :expression
    - `subject` - The data structure containing the value to test

  ## Returns
    Boolean result of the comparison, or nil if operator not supported
  """
  @spec eval(Predicated.Condition.t() | map(), map() | keyword()) :: boolean() | nil
  def eval(%{identifier: identifier, comparison_operator: "==", expression: expression}, subject) do
    subject_value = fetch_value(identifier, subject)

    case expression do
      %Date{} ->
        if is_nil(subject_value), do: false, else: Date.compare(subject_value, expression) == :eq

      %DateTime{} ->
        compare_datetimes(subject_value, expression) == :eq

      %NaiveDateTime{} ->
        compare_datetimes(subject_value, expression) == :eq

      _ ->
        subject_value == expression
    end
  end

  def eval(%{identifier: identifier, comparison_operator: "!=", expression: expression}, subject) do
    subject_value = fetch_value(identifier, subject)

    case expression do
      %Date{} ->
        if is_nil(subject_value), do: true, else: Date.compare(subject_value, expression) != :eq

      %DateTime{} ->
        compare_datetimes(subject_value, expression) != :eq

      %NaiveDateTime{} ->
        compare_datetimes(subject_value, expression) != :eq

      _ ->
        subject_value != expression
    end
  end

  def eval(%{identifier: identifier, comparison_operator: ">", expression: expression}, subject) do
    subject_value = fetch_value(identifier, subject)

    cond do
      is_number(subject_value) and is_number(expression) ->
        subject_value > expression

      is_nil(subject_value) ->
        false

      is_struct(expression, Date) ->
        Date.compare(subject_value, expression) == :gt

      is_struct(expression, DateTime) or is_struct(expression, NaiveDateTime) ->
        compare_datetimes(subject_value, expression) == :gt

      true ->
        false
    end
  end

  def eval(%{identifier: identifier, comparison_operator: ">=", expression: expression}, subject) do
    subject_value = fetch_value(identifier, subject)

    cond do
      is_number(subject_value) and is_number(expression) ->
        subject_value >= expression

      is_nil(subject_value) ->
        false

      is_struct(expression, Date) ->
        Date.compare(subject_value, expression) != :lt

      is_struct(expression, DateTime) or is_struct(expression, NaiveDateTime) ->
        compare_datetimes(subject_value, expression) != :lt

      true ->
        false
    end
  end

  def eval(%{identifier: identifier, comparison_operator: "<", expression: expression}, subject) do
    subject_value = fetch_value(identifier, subject)

    cond do
      is_number(subject_value) and is_number(expression) ->
        subject_value < expression

      is_nil(subject_value) ->
        false

      is_struct(expression, Date) ->
        Date.compare(subject_value, expression) == :lt

      is_struct(expression, DateTime) or is_struct(expression, NaiveDateTime) ->
        compare_datetimes(subject_value, expression) == :lt

      true ->
        false
    end
  end

  def eval(%{identifier: identifier, comparison_operator: "<=", expression: expression}, subject) do
    subject_value = fetch_value(identifier, subject)

    cond do
      is_number(subject_value) and is_number(expression) ->
        subject_value <= expression

      is_nil(subject_value) ->
        false

      is_struct(expression, Date) ->
        Date.compare(subject_value, expression) != :gt

      is_struct(expression, DateTime) or is_struct(expression, NaiveDateTime) ->
        compare_datetimes(subject_value, expression) != :gt

      true ->
        false
    end
  end

  def eval(
        %{identifier: identifier, comparison_operator: "contains", expression: expression},
        subject
      ) do
    subject_value = fetch_value(identifier, subject)

    if is_list(subject_value), do: :lists.member(expression, subject_value), else: false
  end

  def eval(
        %{identifier: identifier, comparison_operator: "in", expression: expression},
        subject
      ) do
    subject_value = fetch_value(identifier, subject)

    if is_list(expression), do: :lists.member(subject_value, expression), else: false
  end

  def eval(
        %{identifier: identifier, comparison_operator: "not contains", expression: expression},
        subject
      ) do
    subject_value = fetch_value(identifier, subject)

    if is_list(subject_value), do: not :lists.member(expression, subject_value), else: false
  end

  # TODO: Add support for additional operators:
  # - `like` / `ilike` - Pattern matching with wildcards
  # - `starts_with` - String prefix matching
  # - `ends_with` - String suffix matching  
  # - `regex` / `=~` - Regular expression matching
  # - `is_nil` / `is_not_nil` - Null checks
  # - `between` - Range checks

  # fallback case if no other conditions match 
  def eval(_, _) do
    nil
  end

  @doc """
  Constructs the path used to query into the subject and extracts the value at that path.

  Supports dot notation for nested field access. The identifier is split by dots
  and converted to a list of atoms representing the path through the data structure.

  ## Parameters
    - `identifier` - String identifier, possibly with dot notation (e.g., "user.profile.name")
    - `subject` - The data structure to extract the value from

  ## Returns
    Tuple of {path_list, value} where:
    - `path_list` - List of atoms representing the path
    - `value` - The value found at that path, or nil if not found

  ## Examples

      iex> Predicated.path_and_value("person.first_name", %{person: %{first_name: "Bob"}})
      {[:person, :first_name], "Bob"}

      iex> Predicated.path_and_value("first_name", %{first_name: "Bob"})
      {[:first_name], "Bob"}

      iex> Predicated.path_and_value("user.settings.theme", %{user: %{settings: %{theme: "dark"}}})
      {[:user, :settings, :theme], "dark"}
  """
  @spec path_and_value(String.t(), map() | keyword()) :: {list(), any()}
  def path_and_value(identifier, subject) do
    case :binary.match(identifier, ".") do
      :nomatch ->
        key = safe_to_existing_atom(identifier)
        {[key], step_value(subject, key)}

      _ ->
        walk_path_and_value(:binary.split(identifier, ".", [:global]), subject, [])
    end
  end

  defp fetch_value(identifier, subject) do
    case :binary.match(identifier, ".") do
      :nomatch ->
        step_value(subject, safe_to_existing_atom(identifier))

      _ ->
        walk_value(:binary.split(identifier, ".", [:global]), subject)
    end
  end

  defp walk_value([], acc), do: acc

  defp walk_value([key_string | rest], acc) when is_map(acc) do
    key = safe_to_existing_atom(key_string)
    walk_value(rest, Map.get(acc, key))
  end

  defp walk_value([key_string | rest], acc) when is_list(acc) do
    key = safe_to_existing_atom(key_string)

    if is_atom(key) and Keyword.keyword?(acc) do
      walk_value(rest, Keyword.get(acc, key))
    else
      nil
    end
  end

  defp walk_value(_, _), do: nil

  defp walk_path_and_value([], acc, path_acc), do: {:lists.reverse(path_acc), acc}

  defp walk_path_and_value([key_string | rest], acc, path_acc) when is_map(acc) do
    key = safe_to_existing_atom(key_string)
    walk_path_and_value(rest, Map.get(acc, key), [key | path_acc])
  end

  defp walk_path_and_value([key_string | rest], acc, path_acc) when is_list(acc) do
    key = safe_to_existing_atom(key_string)
    new_path = [key | path_acc]

    if is_atom(key) and Keyword.keyword?(acc) do
      walk_path_and_value(rest, Keyword.get(acc, key), new_path)
    else
      {:lists.reverse(new_path), nil}
    end
  end

  defp walk_path_and_value([key_string | _rest], _acc, path_acc) do
    key = safe_to_existing_atom(key_string)
    {:lists.reverse([key | path_acc]), nil}
  end

  defp step_value(acc, key) when is_map(acc), do: Map.get(acc, key)

  defp step_value(acc, key) when is_list(acc) and is_atom(key) do
    if Keyword.keyword?(acc), do: Keyword.get(acc, key), else: nil
  end

  defp step_value(_acc, _key), do: nil

  # Only try to convert to existing atoms to prevent atom exhaustion.
  # Never create new atoms from user input.
  defp safe_to_existing_atom(key_string) do
    :erlang.binary_to_existing_atom(key_string, :utf8)
  catch
    :error, :badarg -> key_string
  end

  @doc """
  Returns true if the value is a Date struct.
  """
  @spec date?(any()) :: boolean()
  def date?(%Date{} = _date), do: true
  def date?(_), do: false

  @doc """
  Returns true if the value is a DateTime or NaiveDateTime struct.
  """
  @spec datetime?(any()) :: boolean()
  def datetime?(%DateTime{} = _datetime), do: true
  def datetime?(%NaiveDateTime{} = _datetime), do: true
  def datetime?(_), do: false

  defp compare_datetimes(%DateTime{} = subject_value, expression) do
    DateTime.compare(subject_value, expression)
  end

  defp compare_datetimes(%NaiveDateTime{} = subject_value, expression) do
    case DateTime.from_naive(subject_value, "Etc/UTC") do
      {:ok, dt} -> DateTime.compare(dt, expression)
      _ -> :lt
    end
  end

  defp compare_datetimes(_subject_value, _expression), do: :lt

  @doc """
  Converts a list of predicate structs back into a query string.

  Useful for debugging, logging, or serializing predicates. The generated
  query string can be parsed back into predicates using `Query.new/1`.

  ## Parameters
    - `predicates` - List of %Predicate{} structs

  ## Returns
    Query string representation of the predicates

  ## Examples

      iex> predicates = [
      ...>   %Predicated.Predicate{
      ...>     condition: %Predicated.Condition{
      ...>       identifier: "name",
      ...>       comparison_operator: "==",
      ...>       expression: "John"
      ...>     },
      ...>     logical_operator: :and
      ...>   },
      ...>   %Predicated.Predicate{
      ...>     condition: %Predicated.Condition{
      ...>       identifier: "age",
      ...>       comparison_operator: ">",
      ...>       expression: 21
      ...>     }
      ...>   }
      ...> ]
      iex> Predicated.to_query(predicates)
      "name == 'John' AND age > 21"
  """
  @spec to_query([Predicate.t()]) :: String.t()
  def to_query(predicates) do
    predicates
    |> Predicate.to_query_iodata_list()
    |> IO.iodata_to_binary()
  end

  @doc "Compiles strict expressions against declared fields. Defaults to a boolean result."
  @spec compile(String.t(), keyword()) :: {:ok, Predicated.Program.t()} | {:error, map()}
  def compile(source, options \\ []), do: Predicated.Strict.Compiler.compile(source, options)

  @doc "Evaluates a compiled program with a fresh work budget and optional trace."
  @spec evaluate(Predicated.Program.t(), map(), keyword()) ::
          {:ok, term()} | {:ok, term(), list()} | {:error, map()}
  def evaluate(program, candidate, options \\ []),
    do: Predicated.Strict.Evaluator.evaluate(program, candidate, options)
end
