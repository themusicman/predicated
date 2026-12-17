unless Code.ensure_loaded?(Predicated.Bench.Runner) do
  Code.require_file("../support/fixtures.exs", __DIR__)
  Code.require_file("../support/runner.exs", __DIR__)
end

defmodule Predicated.Bench.Suites.QueryParse do
  @moduledoc false

  def suite_name, do: "query_parse"

  def scenarios do
    f = Predicated.Bench.Fixtures.query_parse_fixtures()

    [
      {"simple_eq", fn -> {:ok, _} = Predicated.Query.new(f.simple_eq) end},
      {"compound_and_or", fn -> {:ok, _} = Predicated.Query.new(f.compound_and_or) end},
      {"nested_groups", fn -> {:ok, _} = Predicated.Query.new(f.nested_groups) end},
      {"dotted_paths", fn -> {:ok, _} = Predicated.Query.new(f.dotted_paths) end},
      {"date_datetime_casts", fn -> {:ok, _} = Predicated.Query.new(f.date_datetime_casts) end},
      {"list_small_5", fn -> {:ok, _} = Predicated.Query.new(f.list_small_5) end},
      {"list_large_50", fn -> {:ok, _} = Predicated.Query.new(f.list_large_50) end},
      {"large_query_20_clauses",
       fn -> {:ok, _} = Predicated.Query.new(f.large_query_20_clauses) end},
      {"invalid_syntax", fn -> {:error, _} = Predicated.Query.new(f.invalid_syntax) end}
    ]
  end
end

unless Process.get(:predicated_bench_runner) do
  {opts, _} = Predicated.Bench.Runner.parse_args(System.argv())

  Predicated.Bench.Runner.run_suite(
    Predicated.Bench.Suites.QueryParse.suite_name(),
    Predicated.Bench.Suites.QueryParse.scenarios(),
    opts
  )
end
