# Changelog

## v1.2.0 - 2026-12-17

### Added
- Add opt-in strict predicate compilation, inspection, replay, traces, and bounded evaluation (`Predicated.compile/2`, `Predicated.evaluate/3`, `Predicated.Program`).
- Add typed formulas, exact decimal arithmetic, and versioned declarative/host functions.
- Support `Decimal` 2 and 3 while preserving exact fixed-point inputs up to 96 coefficient digits.
- Enhance classic query parsing and evaluation with `not contains`, nested grouping, scientific notation, and `nil`/`null` handling.
- Add Benchee benchmarking suite (`mix bench`) with baseline snapshot comparisons and atom-safety/heap diagnostics.

### Changed
- Optimize strict compilation (binary scanner, cached builtins, single-pass AST analysis) and strict evaluation (zero-allocation scalar list validation/scans, pre-computed constant literal lists, scoped `Decimal.Context`, binary fixed-point decimal parsing).
- Optimize classic query parsing (binary list parser, single-pass compilation, streamlined NimbleParsec reducers) and evaluation (short-circuiting AND/OR, value-only lookup, iodata serialization).
- Prevent atom exhaustion in key lookups and reject invalid type casts and unsupported `.length`/`.size` identifiers.

## v1.0.0 - 2023-11-08

- Initial release
