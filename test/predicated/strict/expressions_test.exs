defmodule Predicated.Strict.ExpressionsTest do
  use ExUnit.Case, async: true
  alias Predicated.Program

  defp value(source, opts \\ [], data \\ %{}) do
    with {:ok, p} <- Predicated.compile(source, Keyword.put(opts, :expect, :any)) do
      Predicated.evaluate(p, data)
    end
  end

  test "typed names, precedence and explicit time" do
    opts = [
      fields: %{amount: :integer},
      params: %{factor: :integer},
      computed: %{limit: :integer}
    ]

    assert {:ok, p} = Predicated.compile("amount * factor + 1 > limit", opts)

    assert {:ok, true} =
             Predicated.evaluate(p, %{amount: 4}, params: %{factor: 3}, computed: %{limit: 12})

    assert {:error, %{code: :missing_field}} = Predicated.evaluate(p, %{amount: 4})

    assert {:error, %{code: :ambiguous_binding}} =
             Predicated.compile("true", fields: %{a: :integer}, params: %{a: :integer})

    assert {:error, %{code: :unexpected_type}} = Predicated.compile("1+2")
    assert {:error, %{code: :unsupported_feature}} = Predicated.compile("1+2 == 3", version: 1)
    assert {:ok, 7} = value("1+2*3")
    assert {:ok, 9} = value("(1+2)*3")

    assert {:ok, 1} =
             value("date_diff(today, '2024-02-28'::DATE)", [fields: %{today: :date}], %{
               today: ~D[2024-02-29]
             })

    assert {:ok, 0} =
             value(
               "duration('2020-01-01T12:00:00+02:00'::DATETIME,'2020-01-01T10:00:00Z'::DATETIME,'second')"
             )

    assert {:error, %{code: :invalid_unit}} =
             value("duration(t,t,'month')", [fields: %{t: :datetime}], %{
               t: "2024-01-01T00:00:00Z"
             })

    assert {:error, %{code: :arity}} = value("duration(t,t)", fields: %{t: :datetime})
    assert {:ok, "Été"} = value("concat(upper('é'),lower('TÉ'))")
    assert {:ok, 1} = value("length('é')")
  end

  test "decimal and integer precision are independent of caller context" do
    Decimal.Context.with(%Decimal.Context{precision: 1}, fn ->
      assert {:ok, d} = value("0.10+0.20")
      assert Decimal.to_string(d) == "0.30"
      assert {:ok, ^d} = value("amount+0.20", [fields: %{amount: :decimal}], %{amount: "0.10"})
      assert {:ok, 9_007_199_254_740_994} = value("9007199254740993+1")
      assert Decimal.Context.get().precision == 1
    end)

    assert {:error, %{code: :type_mismatch}} = value("x+1", [fields: %{x: :decimal}], %{x: 0.1})

    assert {:error, %{code: :invalid_decimal}} =
             value("x", [fields: %{x: :decimal}], %{x: "1e99"})

    assert {:error, %{code: :overflow}} = value(String.duplicate("9", 96) <> "+1")

    assert {:error, %{code: :overflow}} =
             value("x*x", [fields: %{x: :integer}], %{x: Integer.pow(10, 60)})
  end

  test "fixed-point inputs retain all 96 coefficient digits" do
    whole = String.duplicate("9", 94)
    amount = whole <> ".25"
    assert {:ok, d} = value(amount <> "+0.01")
    assert Decimal.to_string(d) == whole <> ".26"

    assert {:ok, rounded} =
             value("round(x,1,'half_even')", [fields: %{x: :decimal}], %{x: "-" <> amount})

    assert Decimal.to_string(rounded) == "-" <> whole <> ".2"
    assert {:error, %{code: :overflow}} = value(amount <> "1")
  end

  test "division and signed rounding" do
    for {expr, expected} <- [
          {"1/8", "0.125"},
          {"divide(1,3,2,'half_up')", "0.33"},
          {"divide(-5,2,0,'half_even')", "-2"},
          {"round(-2.5,0,'half_up')", "-3"},
          {"divide(2,3,3,'ceiling')", "0.667"}
        ] do
      assert {:ok, d} = value(expr)
      assert Decimal.to_string(d) == expected
    end

    assert {:error, %{code: :division_by_zero}} = value("1/0")
    assert {:error, %{code: :rounding_required}} = value("1/3")
    assert {:error, %{code: :invalid_rounding}} = value("round(1,49,'up')")
    assert {:ok, true} = value("true OR 1/0 == 0")
  end

  defp function(name, body),
    do: %{
      name: name,
      version: 1,
      description: "test",
      params: ["x"],
      args: [:integer],
      returns: :integer,
      cost: 2,
      body: body
    }

  defp host(cb),
    do: %{
      name: "twice",
      version: "v1",
      description: "double",
      args: [:integer],
      returns: :integer,
      cost: 5,
      callback: cb
    }

  test "activation checks all declarations including unreachable cycles" do
    for {defs, code} <- [
          {[function("f", "f(x)")], :function_cycle},
          {[function("f", "g(x)"), function("g", "f(x)")], :function_cycle},
          {[function("f", "x + amount")], :unknown_path},
          {[function("f", "x > 1")], :unexpected_type},
          {[function("f", "System.cmd(x)")], :unknown_function},
          {[function("f", "lower(x)")], :type_mismatch},
          {[function("f", "f()")], :arity},
          {[host(fn -> 1 end)], :invalid_function}
        ] do
      assert {:error, %{code: ^code}} =
               Predicated.compile("true", functions: defs, fields: %{amount: :integer})
    end
  end

  test "pinned nested calls share one budget and preserve versions" do
    twice =
      host(fn n ->
        send(self(), :called)
        n * 2
      end)

    plus = function("plus", "twice(x)+1")
    assert {:ok, p} = Predicated.compile("plus(2)==5", functions: [twice, plus])
    assert p.pins == %{"twice" => "v1", "plus" => 1}
    assert {:error, %{code: :budget_exhausted}} = Predicated.evaluate(p, %{}, budget: 9)
    refute_received :called
    assert {:ok, true} = Predicated.evaluate(p, %{})
    assert_received :called

    assert {:error, %{code: :version_mismatch}} =
             Program.load(Program.dump(p), functions: [%{twice | version: "v2"}, plus])

    assert {:error, %{code: :unknown_function}} = Program.load(Program.dump(p), functions: [plus])

    assert {:error, %{code: :callback_failed}} =
             value("twice(1)", functions: [host(fn _ -> raise "private" end)])

    assert {:error, %{code: :type_mismatch}} =
             value("twice(1)", functions: [host(fn _ -> false end)])
  end
end
