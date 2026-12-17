unless Code.ensure_loaded?(Predicated.Bench.Runner) do
  Code.require_file("../support/fixtures.exs", __DIR__)
  Code.require_file("../support/runner.exs", __DIR__)
end

defmodule Predicated.Bench.Suites.StrictEval do
  @moduledoc false

  def suite_name, do: "strict_eval"

  def scenarios do
    f = Predicated.Bench.Fixtures.strict_eval_fixtures()

    [
      {"simple_atom_keys",
       fn -> {:ok, true} = Predicated.evaluate(f.simple_prog, f.simple_atom_candidate) end},
      {"simple_string_keys",
       fn -> {:ok, true} = Predicated.evaluate(f.simple_prog, f.simple_string_candidate) end},
      {"simple_nonatom_string_keys",
       fn -> {:ok, true} = Predicated.evaluate(f.unknown_key_prog, f.unknown_key_candidate) end},
      {"simple_with_trace",
       fn ->
         {:ok, true, _} =
           Predicated.evaluate(f.simple_prog, f.simple_string_candidate, trace: true)
       end},
      {"nested_6_levels_atom",
       fn -> {:ok, true} = Predicated.evaluate(f.nested_prog, f.nested_atom_candidate) end},
      {"nested_6_levels_string",
       fn -> {:ok, true} = Predicated.evaluate(f.nested_prog, f.nested_string_candidate) end},
      {"short_circuit_and_first_false",
       fn ->
         {:ok, false} = Predicated.evaluate(f.short_circuit_prog, f.short_circuit_candidate)
       end},
      {"present_and_nullable_hit",
       fn -> {:ok, true} = Predicated.evaluate(f.present_prog, f.present_hit_candidate) end},
      {"present_and_nullable_miss",
       fn -> {:ok, false} = Predicated.evaluate(f.present_prog, f.present_miss_candidate) end},
      {"integer_arithmetic",
       fn -> {:ok, true} = Predicated.evaluate(f.int_arith_prog, f.int_arith_candidate) end},
      {"decimal_formula_struct",
       fn -> {:ok, _} = Predicated.evaluate(f.decimal_prog, f.decimal_struct_candidate) end},
      {"decimal_formula_string",
       fn -> {:ok, _} = Predicated.evaluate(f.decimal_prog, f.decimal_string_candidate) end},
      {"date_datetime_structs",
       fn ->
         {:ok, true} = Predicated.evaluate(f.date_prog, f.date_struct_candidate, f.date_params)
       end},
      {"date_datetime_iso_strings",
       fn ->
         {:ok, true} = Predicated.evaluate(f.date_prog, f.date_string_candidate, f.date_params)
       end},
      {"string_ops_short",
       fn -> {:ok, true} = Predicated.evaluate(f.string_short_prog, f.string_short_candidate) end},
      {"string_contains_4kb_miss",
       fn -> {:ok, false} = Predicated.evaluate(f.string_contains_prog, f.string_4kb_ascii) end},
      {"string_upper_4kb_unicode",
       fn -> {:ok, _} = Predicated.evaluate(f.string_upper_prog, f.string_4kb_eszett) end},
      {"list_in_literal_50_miss",
       fn -> {:ok, false} = Predicated.evaluate(f.list_in_50_prog, f.list_in_50_candidate) end},
      {"list_scan_500_miss",
       fn -> {:ok, false} = Predicated.evaluate(f.list_scan_prog, f.list_500_candidate) end},
      {"list_scan_5000_miss",
       fn ->
         {:ok, false} =
           Predicated.evaluate(f.list_scan_prog, f.list_5000_candidate, budget: 20_000)
       end},
      {"declarative_fn_nested",
       fn -> {:ok, 56} = Predicated.evaluate(f.declarative_fn_prog, f.fn_candidate) end},
      {"host_callback_fn_nested",
       fn -> {:ok, 56} = Predicated.evaluate(f.host_fn_prog, f.fn_candidate) end},
      {"batch_1000_candidates",
       fn ->
         Enum.each(f.batch_candidates, fn candidate ->
           {:ok, _} = Predicated.evaluate(f.batch_prog, candidate)
         end)
       end}
    ]
  end
end

unless Process.get(:predicated_bench_runner) do
  {opts, _} = Predicated.Bench.Runner.parse_args(System.argv())

  Predicated.Bench.Runner.run_suite(
    Predicated.Bench.Suites.StrictEval.suite_name(),
    Predicated.Bench.Suites.StrictEval.scenarios(),
    opts
  )
end
