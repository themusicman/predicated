unless Code.ensure_loaded?(Predicated.Bench.Runner) do
  Code.require_file("../support/fixtures.exs", __DIR__)
  Code.require_file("../support/runner.exs", __DIR__)
end

defmodule Predicated.Bench.Suites.StrictCompile do
  @moduledoc false

  def suite_name, do: "strict_compile"

  def scenarios do
    f = Predicated.Bench.Fixtures.strict_compile_fixtures()

    [
      {"simple_v1",
       fn -> {:ok, _} = Predicated.compile(f.simple_v1_source, f.simple_v1_opts) end},
      {"complex_v2_expr",
       fn -> {:ok, _} = Predicated.compile(f.complex_v2_source, f.complex_v2_opts) end},
      {"deep_parens_64", fn -> {:ok, _} = Predicated.compile(f.deep_parens_64) end},
      {"large_expr_40_clauses",
       fn -> {:ok, _} = Predicated.compile(f.large_expr_source, f.large_expr_opts) end},
      {"large_schema_100_fields",
       fn -> {:ok, _} = Predicated.compile(f.large_schema_source, f.large_schema_opts) end},
      {"custom_functions_chain",
       fn -> {:ok, _} = Predicated.compile(f.custom_fn_source, f.custom_fn_opts) end},
      {"program_dump_load",
       fn ->
         dumped = Predicated.Program.dump(f.complex_program)
         {:ok, _} = Predicated.Program.load(dumped, f.complex_v2_opts)
       end},
      {"program_print", fn -> _ = Predicated.Program.print(f.complex_program) end}
    ]
  end
end

unless Process.get(:predicated_bench_runner) do
  {opts, _} = Predicated.Bench.Runner.parse_args(System.argv())

  Predicated.Bench.Runner.run_suite(
    Predicated.Bench.Suites.StrictCompile.suite_name(),
    Predicated.Bench.Suites.StrictCompile.scenarios(),
    opts
  )
end
