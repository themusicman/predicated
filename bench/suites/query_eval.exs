unless Code.ensure_loaded?(Predicated.Bench.Runner) do
  Code.require_file("../support/fixtures.exs", __DIR__)
  Code.require_file("../support/runner.exs", __DIR__)
end

defmodule Predicated.Bench.Suites.QueryEval do
  @moduledoc false

  def suite_name, do: "query_eval"

  def scenarios do
    f = Predicated.Bench.Fixtures.query_eval_fixtures()

    [
      {"end_to_end_string",
       fn -> true = Predicated.test(f.compound_query, f.flat_atom_subject) end},
      {"preparsed_flat_atom_keys",
       fn -> true = Predicated.test(f.compound_preds, f.flat_atom_subject) end},
      {"preparsed_flat_nonatom_string_keys",
       fn -> true = Predicated.test(f.unknown_key_preds, f.flat_string_subject) end},
      {"preparsed_nested_5_levels",
       fn -> true = Predicated.test(f.deep_preds, f.deep_subject) end},
      {"preparsed_keyword_list",
       fn -> true = Predicated.test(f.simple_preds, f.keyword_subject) end},
      {"short_circuit_10_and_first_false",
       fn -> false = Predicated.test(f.ten_and_preds, f.ten_and_first_false_subject) end},
      {"date_datetime_eval", fn -> true = Predicated.test(f.date_preds, f.date_subject) end},
      {"list_in_50_miss",
       fn -> false = Predicated.test(f.list_50_preds, f.list_miss_subject) end},
      {"list_contains_500_miss",
       fn -> false = Predicated.test(f.contains_preds, f.tags_500_subject) end},
      {"to_query_nested", fn -> _ = Predicated.to_query(f.nested_preds) end}
    ]
  end
end

unless Process.get(:predicated_bench_runner) do
  {opts, _} = Predicated.Bench.Runner.parse_args(System.argv())

  Predicated.Bench.Runner.run_suite(
    Predicated.Bench.Suites.QueryEval.suite_name(),
    Predicated.Bench.Suites.QueryEval.scenarios(),
    opts
  )
end
