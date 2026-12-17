# Predicated Benchmarking Suite

This directory contains a [Benchee](https://hexdocs.pm/benchee)-based benchmarking suite covering both the classic (`Predicated.Query` / `Predicated.test/2`) and strict (`Predicated.compile/2` / `Predicated.evaluate/3`) APIs, plus heap footprint and atom-table safety diagnostics.

## Suites

| Suite | Module(s) Measured | What It Covers |
| --- | --- | --- |
| `query_parse` | `Predicated.Query.new/1`, `Predicated.Query.Parser` | Simple/compound queries, nested groups, dot paths, date/datetime casts, small/large lists, 20-clause queries, invalid syntax |
| `query_eval` | `Predicated.test/2`, `Predicated.to_query/1` | End-to-end string vs pre-parsed evaluation, atom/non-atom string/keyword subjects, 5-level nesting, short-circuit opportunity, dates, list scans, serialization |
| `strict_compile` | `Predicated.compile/2`, `Predicated.Program` | Simple v1 & complex v2 compilation, depth-64 parens, 40-clause expressions, 100-field schemas, declarative function chains, `dump/load`, `print/1` |
| `strict_eval` | `Predicated.evaluate/3` | Atom/string/non-atom keys, `trace: true`, 6-level nesting, short-circuiting, `present/1`, integer/decimal arithmetic, dates/datetimes, string ops, list scans, declarative & host functions, 1,000-candidate batch |

Shortcuts:
- `all` — all four suites (default)
- `query` — `query_parse` + `query_eval`
- `strict` — `strict_compile` + `strict_eval`

## Common Usage

```bash
# List all suites and scenarios
mix bench --list

# Fast iteration run across all suites
mix bench --quick

# Run a single suite
mix bench strict_eval

# Run only matching scenarios (case-insensitive regex)
mix bench strict_eval --filter "decimal|list_scan"

# Thorough run including BEAM reductions
mix bench strict --thorough

# Check compiled heap footprints & atom-leak invariants
mix bench --footprint

# Run a suite file directly
mix run bench/suites/strict_eval.exs -- --quick
```

## Optimization Workflow (Baseline & Comparison)

Benchee snapshots are stored under `bench/snapshots/` (gitignored) so you can measure before/after impact cleanly:

```bash
# 1. Capture a baseline before making changes
mix bench --save baseline

# 2. Iterate quickly on one subsystem while comparing against the baseline
mix bench strict_eval --quick --compare baseline --filter "nested|string"

# 3. Verify full improvement with a thorough run and save the new snapshot
mix bench --thorough --save after-opt --compare baseline

# List saved snapshots
mix bench --snapshots
```

## Legacy Strict Cost Script

`bench/strict.exs` is kept intact for compatibility with the README cost notes:

```bash
MIX_ENV=test mix run bench/strict.exs
```
