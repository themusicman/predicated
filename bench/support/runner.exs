defmodule Predicated.Bench.Runner do
  @moduledoc false

  @snapshots_dir Path.expand("../snapshots", __DIR__)

  @default_opts %{
    warmup: 1.0,
    time: 3.0,
    memory_time: 1.0,
    reduction_time: 0.0,
    save: nil,
    compare: [],
    tag: nil,
    filter: nil,
    list: false,
    snapshots: false,
    footprint: false,
    help: false
  }

  @doc """
  Parses CLI flags and positional suite names from `argv`.
  """
  def parse_args(["--" | rest]), do: parse_args(rest)

  def parse_args(argv) do
    switches = [
      quick: :boolean,
      thorough: :boolean,
      warmup: :float,
      time: :float,
      memory: :float,
      no_memory: :boolean,
      reductions: :float,
      save: :string,
      compare: :keep,
      tag: :string,
      filter: :string,
      list: :boolean,
      snapshots: :boolean,
      footprint: :boolean,
      help: :boolean
    ]

    aliases = [
      h: :help,
      q: :quick,
      f: :filter,
      s: :save,
      c: :compare,
      l: :list
    ]

    {parsed, positional, invalid} =
      OptionParser.parse(argv, strict: switches, aliases: aliases)

    if invalid != [] do
      bad = Enum.map_join(invalid, ", ", fn {flag, _} -> flag end)
      raise ArgumentError, "Unknown benchmark option(s): #{bad}. Run `mix bench --help`."
    end

    opts =
      @default_opts
      |> apply_profile(parsed)
      |> apply_overrides(parsed)

    {opts, positional}
  end

  @doc """
  Runs a single named benchmark suite with Benchee.

  `scenarios` must be a list of `{name, fun}` pairs so ordering is deterministic
  and each scenario can be smoke-verified before Benchee timing begins.
  """
  def run_suite(suite_name, scenarios, opts) do
    filtered = filter_scenarios(scenarios, opts.filter)

    cond do
      filtered == [] ->
        IO.puts("\n=== Suite: #{suite_name} (no matching scenarios for filter) ===")
        :skipped

      opts.list ->
        IO.puts("\nSuite: #{suite_name} (#{length(filtered)} scenarios)")

        Enum.each(filtered, fn {name, _fun} ->
          IO.puts("  - #{name}")
        end)

        :listed

      true ->
        IO.puts("\n=== Suite: #{suite_name} (#{length(filtered)} scenarios) ===")
        verify_scenarios!(suite_name, filtered)

        jobs = Map.new(filtered)
        benchee_opts = build_benchee_opts(suite_name, opts)
        suite = Benchee.run(jobs, benchee_opts)
        print_comparison_deltas(suite_name, filtered, suite, opts)
        suite
    end
  end

  @doc """
  Lists all saved snapshot directories under `bench/snapshots/`.
  """
  def list_snapshots do
    if File.dir?(@snapshots_dir) do
      dirs =
        @snapshots_dir
        |> File.ls!()
        |> Enum.filter(&File.dir?(Path.join(@snapshots_dir, &1)))
        |> Enum.sort()

      if dirs == [] do
        IO.puts("No saved snapshots in #{@snapshots_dir}")
      else
        IO.puts("Saved snapshots in #{@snapshots_dir}:")

        Enum.each(dirs, fn name ->
          files =
            @snapshots_dir
            |> Path.join(name)
            |> File.ls!()
            |> Enum.filter(&String.ends_with?(&1, ".benchee"))
            |> Enum.map(&String.trim_trailing(&1, ".benchee"))
            |> Enum.sort()

          IO.puts("  - #{name} (#{Enum.join(files, ", ")})")
        end)
      end
    else
      IO.puts("No saved snapshots yet. Use `mix bench --save baseline` to create one.")
    end
  end

  @doc """
  Prints compiled/parsed heap footprints and verifies zero atom table growth.
  """
  def print_footprint do
    IO.puts("\n=== Footprint & Safety Diagnostics ===")
    wordsize = :erlang.system_info(:wordsize)

    # Atom table stability for strict compile + evaluate
    probe_strict(1..100)
    before_strict = :erlang.system_info(:atom_count)
    probe_strict(101..5100)
    after_strict = :erlang.system_info(:atom_count)

    IO.puts(
      "Strict atom delta across 5,000 dynamic keys: #{after_strict - before_strict} " <>
        "(expected: 0)"
    )

    if after_strict != before_strict do
      raise "Atom leak detected in strict mode: #{after_strict - before_strict} new atoms"
    end

    # Atom table stability for classic test/2
    probe_classic(1..100)
    before_classic = :erlang.system_info(:atom_count)
    probe_classic(101..2100)
    after_classic = :erlang.system_info(:atom_count)

    IO.puts(
      "Classic atom delta across 2,000 dynamic keys: #{after_classic - before_classic} " <>
        "(expected: 0)"
    )

    if after_classic != before_classic do
      raise "Atom leak detected in classic mode: #{after_classic - before_classic} new atoms"
    end

    # Heap sizes of representative compiled/parsed structures
    strict_compile = Predicated.Bench.Fixtures.strict_compile_fixtures()
    strict_eval = Predicated.Bench.Fixtures.strict_eval_fixtures()
    query_eval = Predicated.Bench.Fixtures.query_eval_fixtures()

    items = [
      {"strict simple program", strict_eval.simple_prog},
      {"strict complex v2 program", strict_compile.complex_program},
      {"strict decimal program", strict_eval.decimal_prog},
      {"strict declarative fn program", strict_eval.declarative_fn_prog},
      {"classic compound predicates", query_eval.compound_preds},
      {"classic nested predicates", query_eval.nested_preds}
    ]

    IO.puts("\nTerm heap sizes (excluding shared off-heap binaries):")

    Enum.each(items, fn {label, term} ->
      bytes = :erts_debug.size(term) * wordsize
      IO.puts("  #{String.pad_trailing(label, 32)} #{bytes} bytes")
    end)
  end

  defp probe_strict(range) do
    Enum.each(range, fn i ->
      key = "bench_strict_probe_#{i}"
      {:ok, p} = Predicated.compile(key, fields: %{key => :boolean})
      {:ok, true} = Predicated.evaluate(p, %{key => true})
    end)
  end

  defp probe_classic(range) do
    Enum.each(range, fn i ->
      key = "bench_classic_probe_#{i}"
      true = Predicated.test("#{key} == true", %{key => true})
    end)
  end

  defp apply_profile(opts, parsed) do
    cond do
      Keyword.get(parsed, :quick, false) ->
        %{opts | warmup: 0.3, time: 1.0, memory_time: 0.5, reduction_time: 0.0}

      Keyword.get(parsed, :thorough, false) ->
        %{opts | warmup: 2.0, time: 5.0, memory_time: 2.0, reduction_time: 1.0}

      true ->
        opts
    end
  end

  defp apply_overrides(opts, parsed) do
    compare = Keyword.get_values(parsed, :compare)

    memory_time =
      cond do
        Keyword.get(parsed, :no_memory, false) -> 0.0
        Keyword.has_key?(parsed, :memory) -> Keyword.fetch!(parsed, :memory)
        true -> opts.memory_time
      end

    %{
      opts
      | warmup: Keyword.get(parsed, :warmup, opts.warmup),
        time: Keyword.get(parsed, :time, opts.time),
        memory_time: memory_time,
        reduction_time: Keyword.get(parsed, :reductions, opts.reduction_time),
        save: Keyword.get(parsed, :save, opts.save),
        compare: compare,
        tag: Keyword.get(parsed, :tag, opts.tag),
        filter: Keyword.get(parsed, :filter, opts.filter),
        list: Keyword.get(parsed, :list, opts.list),
        snapshots: Keyword.get(parsed, :snapshots, opts.snapshots),
        footprint: Keyword.get(parsed, :footprint, opts.footprint),
        help: Keyword.get(parsed, :help, opts.help)
    }
  end

  defp filter_scenarios(scenarios, nil), do: scenarios

  defp filter_scenarios(scenarios, pattern) do
    regex = Regex.compile!(pattern, "i")
    Enum.filter(scenarios, fn {name, _fun} -> Regex.match?(regex, name) end)
  end

  defp verify_scenarios!(suite_name, scenarios) do
    Enum.each(scenarios, fn {name, fun} ->
      try do
        fun.()
      rescue
        e ->
          reraise "Smoke check failed for #{suite_name}/#{name}: #{Exception.message(e)}",
                  __STACKTRACE__
      end
    end)
  end

  defp build_benchee_opts(suite_name, opts) do
    base = [
      warmup: opts.warmup,
      time: opts.time,
      memory_time: opts.memory_time,
      reduction_time: opts.reduction_time,
      print: [
        benchmarking: true,
        configuration: true,
        fast_warning: false
      ],
      formatters: [
        {Benchee.Formatters.Console, extended_statistics: true}
      ]
    ]

    base
    |> maybe_put_save(suite_name, opts)
    |> maybe_put_load(suite_name, opts)
  end

  defp maybe_put_save(benchee_opts, _suite_name, %{save: nil}), do: benchee_opts

  defp maybe_put_save(benchee_opts, suite_name, %{save: save_name, tag: tag}) do
    dir = Path.join(@snapshots_dir, save_name)
    File.mkdir_p!(dir)
    path = Path.join(dir, "#{suite_name}.benchee")
    effective_tag = tag || save_name
    IO.puts("Saving snapshot to #{Path.relative_to_cwd(path)} (tag: #{effective_tag})")
    Keyword.put(benchee_opts, :save, path: path, tag: effective_tag)
  end

  defp maybe_put_load(benchee_opts, _suite_name, %{compare: []}), do: benchee_opts

  defp maybe_put_load(benchee_opts, suite_name, %{compare: names}) do
    paths =
      Enum.flat_map(names, fn name ->
        path = Path.join([@snapshots_dir, name, "#{suite_name}.benchee"])

        if File.exists?(path) do
          IO.puts("Loading baseline snapshot from #{Path.relative_to_cwd(path)}")
          [path]
        else
          IO.puts(
            "Warning: snapshot #{Path.relative_to_cwd(path)} not found; skipping comparison for '#{name}'"
          )

          []
        end
      end)

    case paths do
      [] ->
        benchee_opts

      list ->
        benchee_opts
        |> Keyword.put(:load, list)
        |> sync_loaded_metrics(list)
    end
  end

  defp sync_loaded_metrics(benchee_opts, paths) do
    {has_mem?, has_red?} =
      Enum.reduce(paths, {false, false}, fn path, {mem_acc, red_acc} ->
        suite = path |> File.read!() |> :erlang.binary_to_term()
        scenarios = Map.get(suite, :scenarios, [])

        mem =
          mem_acc or
            Enum.any?(
              scenarios,
              &(get_in(&1, [
                  Access.key(:memory_usage_data),
                  Access.key(:statistics),
                  Access.key(:sample_size)
                ]) not in [nil, 0])
            )

        red =
          red_acc or
            Enum.any?(
              scenarios,
              &(get_in(&1, [
                  Access.key(:reductions_data),
                  Access.key(:statistics),
                  Access.key(:sample_size)
                ]) not in [nil, 0])
            )

        {mem, red}
      end)

    benchee_opts
    |> maybe_floor_metric(:memory_time, has_mem?)
    |> maybe_floor_metric(:reduction_time, has_red?)
  end

  defp maybe_floor_metric(opts, key, true) do
    if Keyword.get(opts, key, 0.0) <= 0, do: Keyword.put(opts, key, 0.2), else: opts
  end

  defp maybe_floor_metric(opts, _key, false), do: opts

  defp print_comparison_deltas(_suite_name, _filtered, _suite, %{compare: []}), do: :ok

  defp print_comparison_deltas(suite_name, filtered, %{scenarios: scenarios}, opts) do
    job_names = Enum.map(filtered, &elem(&1, 0))

    by_key =
      Map.new(scenarios, fn s ->
        {{s.job_name, s.tag}, s}
      end)

    Enum.each(opts.compare, fn base_tag ->
      rows =
        Enum.flat_map(job_names, fn job ->
          case {Map.get(by_key, {job, base_tag}), Map.get(by_key, {job, nil})} do
            {nil, _} -> []
            {_, nil} -> []
            {base, curr} -> [{job, base, curr}]
          end
        end)

      if rows != [] do
        IO.puts("\nDirect comparison vs '#{base_tag}' (#{suite_name}):")

        name_width =
          rows |> Enum.map(fn {j, _, _} -> String.length(j) end) |> Enum.max() |> max(10)

        header =
          String.pad_trailing("Scenario", name_width + 2) <>
            String.pad_leading("Base med", 12) <>
            String.pad_leading("Curr med", 12) <>
            String.pad_leading("Speedup", 16) <>
            String.pad_leading("Base mem", 12) <>
            String.pad_leading("Curr mem", 12) <>
            String.pad_leading("Mem delta", 12)

        IO.puts(header)
        IO.puts(String.duplicate("-", String.length(header)))

        Enum.each(rows, fn {job, base, curr} ->
          base_med = base.run_time_data.statistics.median
          curr_med = curr.run_time_data.statistics.median
          base_mem = base.memory_usage_data.statistics.average
          curr_mem = curr.memory_usage_data.statistics.average

          line =
            String.pad_trailing(job, name_width + 2) <>
              String.pad_leading(format_ns(base_med), 12) <>
              String.pad_leading(format_ns(curr_med), 12) <>
              String.pad_leading(format_speedup(base_med, curr_med), 16) <>
              String.pad_leading(format_bytes(base_mem), 12) <>
              String.pad_leading(format_bytes(curr_mem), 12) <>
              String.pad_leading(format_mem_delta(base_mem, curr_mem), 12)

          IO.puts(line)
        end)
      end
    end)
  end

  defp format_ns(nil), do: "-"
  defp format_ns(ns) when ns >= 1_000_000_000, do: "#{Float.round(ns / 1_000_000_000, 2)} s"
  defp format_ns(ns) when ns >= 1_000_000, do: "#{Float.round(ns / 1_000_000, 2)} ms"
  defp format_ns(ns) when ns >= 1_000, do: "#{Float.round(ns / 1_000, 2)} μs"
  defp format_ns(ns), do: "#{Float.round(ns * 1.0, 2)} ns"

  defp format_speedup(base, curr) when is_number(base) and is_number(curr) and curr > 0 do
    if base >= curr do
      "#{Float.round(base / curr, 2)}x faster"
    else
      "#{Float.round(curr / base, 2)}x slower"
    end
  end

  defp format_speedup(_, _), do: "-"

  defp format_bytes(nil), do: "-"
  defp format_bytes(b) when b >= 1_048_576, do: "#{Float.round(b / 1_048_576, 2)} MB"
  defp format_bytes(b) when b >= 1_024, do: "#{Float.round(b / 1_024, 2)} KB"
  defp format_bytes(b), do: "#{round(b)} B"

  defp format_mem_delta(base, curr) when is_number(base) and is_number(curr) and base > 0 do
    pct = Float.round((curr - base) / base * 100, 1)
    if pct > 0, do: "+#{pct}%", else: "#{pct}%"
  end

  defp format_mem_delta(_, _), do: "-"
end
