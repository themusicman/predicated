Process.put(:predicated_bench_runner, true)

Code.require_file("support/fixtures.exs", __DIR__)
Code.require_file("support/runner.exs", __DIR__)
Code.require_file("suites/query_parse.exs", __DIR__)
Code.require_file("suites/query_eval.exs", __DIR__)
Code.require_file("suites/strict_compile.exs", __DIR__)
Code.require_file("suites/strict_eval.exs", __DIR__)

suites = [
  {"query_parse", Predicated.Bench.Suites.QueryParse},
  {"query_eval", Predicated.Bench.Suites.QueryEval},
  {"strict_compile", Predicated.Bench.Suites.StrictCompile},
  {"strict_eval", Predicated.Bench.Suites.StrictEval}
]

aliases = %{
  "all" => Enum.map(suites, &elem(&1, 0)),
  "query" => ["query_parse", "query_eval"],
  "strict" => ["strict_compile", "strict_eval"]
}

usage = """
Predicated Benchmark Suite

Usage:
  mix bench [suites...] [options]

Suites:
  all              Run all suites (default)
  query            Alias for query_parse + query_eval
  strict           Alias for strict_compile + strict_eval
  query_parse      Classic Predicated.Query.new/1 parsing
  query_eval       Classic Predicated.test/2 and Predicated.to_query/1
  strict_compile   Strict Predicated.compile/2 and Program dump/load/print
  strict_eval      Strict Predicated.evaluate/3 across types, lists, and batching

Options:
  -q, --quick            Fast profile (warmup: 0.3s, time: 1.0s, memory: 0.5s)
      --thorough         Thorough profile (warmup: 2.0s, time: 5.0s, memory: 2.0s, reductions: 1.0s)
      --warmup SEC       Warmup duration in seconds (default: 1.0)
      --time SEC         Execution measurement duration in seconds (default: 3.0)
      --memory SEC       Memory measurement duration in seconds (default: 1.0)
      --no-memory        Disable memory measurement
      --reductions SEC   Reductions measurement duration in seconds (default: 0.0)
  -f, --filter PATTERN   Only run scenarios matching regex PATTERN (case-insensitive)
  -s, --save NAME        Save Benchee snapshot to bench/snapshots/<NAME>/<suite>.benchee
  -c, --compare NAME     Compare against saved snapshot <NAME> (repeatable)
      --tag TAG          Tag label when saving snapshots (defaults to --save NAME)
  -l, --list             List matching suites and scenarios without running
      --snapshots        List saved snapshots in bench/snapshots/
      --footprint        Run heap footprint & atom-leak diagnostics
  -h, --help             Show this help message

Examples:
  mix bench --quick
  mix bench strict_eval --save baseline
  mix bench strict_eval --compare baseline --filter decimal
  mix bench strict --thorough --save after-opt --compare baseline
  mix bench --footprint
"""

{opts, positional} = Predicated.Bench.Runner.parse_args(System.argv())

cond do
  opts.help ->
    IO.puts(usage)

  opts.snapshots ->
    Predicated.Bench.Runner.list_snapshots()

  opts.footprint and positional == [] and not opts.list and is_nil(opts.save) and
    opts.compare == [] and is_nil(opts.filter) and System.argv() == ["--footprint"] ->
    Predicated.Bench.Runner.print_footprint()

  true ->
    suite_map = Map.new(suites)
    requested = if positional == [], do: ["all"], else: positional

    selected_names =
      requested
      |> Enum.flat_map(fn name ->
        cond do
          Map.has_key?(aliases, name) -> Map.fetch!(aliases, name)
          Map.has_key?(suite_map, name) -> [name]
          true -> raise ArgumentError, "Unknown suite '#{name}'. Run `mix bench --help`."
        end
      end)
      |> Enum.uniq()

    Enum.each(selected_names, fn name ->
      mod = Map.fetch!(suite_map, name)
      Predicated.Bench.Runner.run_suite(name, mod.scenarios(), opts)
    end)

    if opts.footprint do
      Predicated.Bench.Runner.print_footprint()
    end
end
