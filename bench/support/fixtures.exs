defmodule Predicated.Bench.Fixtures do
  @moduledoc false

  @doc """
  Builds deterministic fixtures for the classic `Predicated.Query` parsing suite.
  """
  def query_parse_fixtures do
    list_50 = Enum.map_join(1..50, ", ", &"'code_#{&1}'")

    large_20 =
      Enum.map_join(1..20, " AND ", fn i ->
        case rem(i, 4) do
          0 -> "(field_#{i} == 'val_#{i}' OR flag_#{i} == true)"
          1 -> "user.metrics.score_#{i} >= #{i * 10}"
          2 -> "created_#{i} > '2024-01-01'::DATE"
          3 -> "tag_#{i} in ['a', 'b', 'c', 'd']"
        end
      end)

    %{
      simple_eq: "status == 'active'",
      compound_and_or: "status == 'active' AND age >= 21 AND verified == true OR role == 'admin'",
      nested_groups:
        "(role == 'admin' OR (role == 'moderator' AND level >= 5)) AND (active == true AND region in ['us', 'eu', 'ap'])",
      dotted_paths:
        "user.profile.address.country == 'US' AND user.account.tier == 'pro' AND user.settings.notifications.email == true",
      date_datetime_casts:
        "created_at >= '2024-01-01'::DATE AND updated_at < '2024-06-15T12:00:00Z'::DATETIME",
      list_small_5: "status in ['draft', 'pending', 'active', 'review', 'archived']",
      list_large_50: "code in [#{list_50}]",
      large_query_20_clauses: large_20,
      invalid_syntax: "status == 'active' AND (broken syntax"
    }
  end

  @doc """
  Builds deterministic fixtures for the classic `Predicated.test/2` evaluation suite.
  """
  def query_eval_fixtures do
    parse_fixtures = query_parse_fixtures()

    {:ok, compound_preds} = Predicated.Query.new(parse_fixtures.compound_and_or)
    {:ok, nested_preds} = Predicated.Query.new(parse_fixtures.nested_groups)
    {:ok, deep_preds} = Predicated.Query.new("a.b.c.d.e == 'target'")
    {:ok, simple_preds} = Predicated.Query.new(parse_fixtures.simple_eq)
    {:ok, list_50_preds} = Predicated.Query.new(parse_fixtures.list_large_50)
    {:ok, contains_preds} = Predicated.Query.new("tags contains 'needle'")

    {:ok, date_preds} =
      Predicated.Query.new(
        "created_at >= '2024-01-01'::DATE AND updated_at < '2024-06-15T12:00:00Z'::DATETIME AND seen_at > '2024-01-01T00:00:00Z'::DATETIME"
      )

    ten_and_query =
      Enum.map_join(1..10, " AND ", fn i -> "f#{i} == #{i}" end)

    {:ok, ten_and_preds} = Predicated.Query.new(ten_and_query)

    unknown_key_query =
      "bench_nonatom_alpha == 'active' AND bench_nonatom_beta >= 21 AND bench_nonatom_gamma == true"

    {:ok, unknown_key_preds} = Predicated.Query.new(unknown_key_query)

    %{
      compound_query: parse_fixtures.compound_and_or,
      compound_preds: compound_preds,
      nested_preds: nested_preds,
      deep_preds: deep_preds,
      simple_preds: simple_preds,
      list_50_preds: list_50_preds,
      contains_preds: contains_preds,
      date_preds: date_preds,
      ten_and_preds: ten_and_preds,
      unknown_key_preds: unknown_key_preds,
      flat_atom_subject: %{status: "active", age: 30, verified: true, role: "user"},
      flat_string_subject: %{
        "bench_nonatom_alpha" => "active",
        "bench_nonatom_beta" => 30,
        "bench_nonatom_gamma" => true
      },
      deep_subject: %{a: %{b: %{c: %{d: %{e: "target"}}}}},
      keyword_subject: [status: "active", age: 30, verified: true],
      date_subject: %{
        created_at: ~D[2024-03-15],
        updated_at: ~U[2024-05-01 09:30:00Z],
        seen_at: ~N[2024-04-10 14:00:00]
      },
      ten_and_first_false_subject: %{
        f1: 0,
        f2: 2,
        f3: 3,
        f4: 4,
        f5: 5,
        f6: 6,
        f7: 7,
        f8: 8,
        f9: 9,
        f10: 10
      },
      list_miss_subject: %{code: "missing"},
      tags_500_subject: %{tags: Enum.map(1..500, &"tag_#{&1}")}
    }
  end

  @doc """
  Builds deterministic fixtures for the strict `Predicated.compile/2` suite.
  """
  def strict_compile_fixtures do
    simple_v1_source = "tier == 'enterprise' AND category == 'billing'"
    simple_v1_opts = [fields: %{tier: :string, category: :string}, version: 1]

    complex_v2_source =
      "(present(user.tier) AND user.tier in ['pro', 'enterprise'] AND (order.subtotal * order.tax_rate) >= threshold) " <>
        "OR (lower(user.email) contains '@corp.example' AND date_diff(order.ship_date, order.created_date) <= 7)"

    complex_v2_opts = [
      fields: %{
        "user.tier" => %{type: :string, nullable: true},
        "user.email" => :string,
        "order.subtotal" => :decimal,
        "order.tax_rate" => :decimal,
        "order.ship_date" => :date,
        "order.created_date" => :date
      },
      params: %{threshold: :decimal}
    ]

    deep_parens_64 = String.duplicate("(", 64) <> "true" <> String.duplicate(")", 64)

    large_fields = Map.new(1..40, fn i -> {"f_#{i}", :integer} end)

    large_expr_source =
      Enum.map_join(1..40, " AND ", fn i -> "f_#{i} >= #{i}" end)

    large_schema_100 =
      Map.new(1..100, fn i ->
        {"section_#{div(i, 10)}.field_#{i}",
         case rem(i, 4) do
           0 -> :string
           1 -> :integer
           2 -> :decimal
           3 -> :boolean
         end}
      end)

    custom_functions = [
      %{
        name: "add_one",
        params: ["x"],
        body: "x + 1",
        args: [:integer],
        returns: :integer,
        version: 1,
        cost: 1,
        description: "Increment"
      },
      %{
        name: "double",
        params: ["x"],
        body: "x * 2",
        args: [:integer],
        returns: :integer,
        version: 1,
        cost: 2,
        description: "Double"
      },
      %{
        name: "bump_and_double",
        params: ["x"],
        body: "double(add_one(x))",
        args: [:integer],
        returns: :integer,
        version: 1,
        cost: 2,
        description: "Increment then double"
      },
      %{
        name: "score_boost",
        params: ["x", "bonus"],
        body: "bump_and_double(x) + bonus",
        args: [:integer, :integer],
        returns: :integer,
        version: 1,
        cost: 3,
        description: "Apply boost"
      },
      %{
        name: "is_high_score",
        params: ["x", "bonus", "limit"],
        body: "score_boost(x, bonus) >= limit",
        args: [:integer, :integer, :integer],
        returns: :boolean,
        version: 1,
        cost: 2,
        description: "Check score threshold"
      }
    ]

    custom_fn_source = "is_high_score(base_score, bonus, 100)"

    custom_fn_opts = [
      fields: %{base_score: :integer},
      params: %{bonus: :integer},
      functions: custom_functions
    ]

    {:ok, complex_program} = Predicated.compile(complex_v2_source, complex_v2_opts)
    dumped_complex = Predicated.Program.dump(complex_program)

    %{
      simple_v1_source: simple_v1_source,
      simple_v1_opts: simple_v1_opts,
      complex_v2_source: complex_v2_source,
      complex_v2_opts: complex_v2_opts,
      complex_program: complex_program,
      dumped_complex: dumped_complex,
      deep_parens_64: deep_parens_64,
      large_expr_source: large_expr_source,
      large_expr_opts: [fields: large_fields],
      large_schema_source: "section_0.field_1 >= 10 AND section_5.field_52 == 'ok'",
      large_schema_opts: [fields: large_schema_100],
      custom_fn_source: custom_fn_source,
      custom_fn_opts: custom_fn_opts
    }
  end

  @doc """
  Builds deterministic fixtures for the strict `Predicated.evaluate/3` suite.
  """
  def strict_eval_fixtures do
    {:ok, simple_prog} =
      Predicated.compile("tier == 'enterprise' AND category == 'billing'",
        fields: %{tier: :string, category: :string}
      )

    {:ok, unknown_key_prog} =
      Predicated.compile(
        "strict_nonatom_tier == 'enterprise' AND strict_nonatom_cat == 'billing'",
        fields: %{"strict_nonatom_tier" => :string, "strict_nonatom_cat" => :string}
      )

    {:ok, nested_prog} =
      Predicated.compile("a.b.c.d.e.f == 'ok'", fields: %{"a.b.c.d.e.f" => :string})

    ten_and_fields = Map.new(1..10, fn i -> {"f_#{i}", :integer} end)
    ten_and_src = Enum.map_join(1..10, " AND ", fn i -> "f_#{i} == #{i}" end)
    {:ok, short_circuit_prog} = Predicated.compile(ten_and_src, fields: ten_and_fields)

    {:ok, present_prog} =
      Predicated.compile("present(user.status) AND user.status == 'active'",
        fields: %{"user.status" => %{type: :string, nullable: true}},
        version: 1
      )

    {:ok, int_arith_prog} =
      Predicated.compile("(a * b + c - d) > 100",
        fields: %{a: :integer, b: :integer, c: :integer, d: :integer}
      )

    {:ok, decimal_prog} =
      Predicated.compile("divide(price * 1.07, 3, 2, 'half_even')",
        fields: %{price: :decimal},
        expect: :decimal
      )

    {:ok, date_prog} =
      Predicated.compile(
        "date_diff(end_date, start_date) > 30 AND duration(now, created_at, 'hour') >= 24",
        fields: %{start_date: :date, end_date: :date, created_at: :datetime},
        params: %{now: :datetime}
      )

    {:ok, string_short_prog} =
      Predicated.compile("lower(name) contains 'alice' AND length(concat(first, last)) > 5",
        fields: %{name: :string, first: :string, last: :string}
      )

    {:ok, string_upper_prog} =
      Predicated.compile("upper(text)", fields: %{text: :string}, expect: :string)

    {:ok, string_contains_prog} =
      Predicated.compile("text contains 'needle'", fields: %{text: :string})

    {:ok, list_scan_prog} =
      Predicated.compile("items contains 0", fields: %{items: {:list, :integer}})

    list_50_literal = Enum.map_join(1..50, ", ", &"'code_#{&1}'")

    {:ok, list_in_50_prog} =
      Predicated.compile("code in [#{list_50_literal}]", fields: %{code: :string})

    double_fn = %{
      name: "double",
      params: ["x"],
      body: "x * 2",
      args: [:integer],
      returns: :integer,
      version: 1,
      cost: 2,
      description: "Double an integer"
    }

    host_fn = %{
      name: "host_double",
      args: [:integer],
      returns: :integer,
      version: 1,
      cost: 2,
      description: "Host callback doubling",
      callback: fn x -> x * 2 end
    }

    {:ok, declarative_fn_prog} =
      Predicated.compile("double(double(double(x)))",
        fields: %{x: :integer},
        expect: :integer,
        functions: [double_fn]
      )

    {:ok, host_fn_prog} =
      Predicated.compile("host_double(host_double(host_double(x)))",
        fields: %{x: :integer},
        expect: :integer,
        functions: [host_fn]
      )

    {:ok, batch_prog} =
      Predicated.compile(
        "tier in ['pro', 'enterprise'] AND score >= 50 AND active == true AND amount > 10.00",
        fields: %{tier: :string, score: :integer, active: :boolean, amount: :decimal}
      )

    tiers = {"free", "starter", "pro", "enterprise"}

    batch_candidates =
      Enum.map(1..1000, fn i ->
        %{
          tier: elem(tiers, rem(i, 4)),
          score: rem(i * 17, 100),
          active: rem(i, 3) != 0,
          amount: Decimal.new(rem(i * 7, 50) + 1)
        }
      end)

    %{
      simple_prog: simple_prog,
      simple_atom_candidate: %{tier: "enterprise", category: "billing"},
      simple_string_candidate: %{"tier" => "enterprise", "category" => "billing"},
      unknown_key_prog: unknown_key_prog,
      unknown_key_candidate: %{
        "strict_nonatom_tier" => "enterprise",
        "strict_nonatom_cat" => "billing"
      },
      nested_prog: nested_prog,
      nested_atom_candidate: %{a: %{b: %{c: %{d: %{e: %{f: "ok"}}}}}},
      nested_string_candidate: %{
        "a" => %{"b" => %{"c" => %{"d" => %{"e" => %{"f" => "ok"}}}}}
      },
      short_circuit_prog: short_circuit_prog,
      short_circuit_candidate: Map.new(1..10, fn i -> {"f_#{i}", if(i == 1, do: 0, else: i)} end),
      present_prog: present_prog,
      present_hit_candidate: %{"user" => %{"status" => "active"}},
      present_miss_candidate: %{},
      int_arith_prog: int_arith_prog,
      int_arith_candidate: %{a: 12, b: 15, c: 20, d: 5},
      decimal_prog: decimal_prog,
      decimal_struct_candidate: %{price: Decimal.new("49.99")},
      decimal_string_candidate: %{price: "49.99"},
      date_prog: date_prog,
      date_struct_candidate: %{
        start_date: ~D[2024-01-01],
        end_date: ~D[2024-03-01],
        created_at: ~U[2024-02-28 00:00:00Z]
      },
      date_string_candidate: %{
        start_date: "2024-01-01",
        end_date: "2024-03-01",
        created_at: "2024-02-28T00:00:00Z"
      },
      date_params: [params: %{now: ~U[2024-03-01 12:00:00Z]}],
      string_short_prog: string_short_prog,
      string_short_candidate: %{name: "Dr. Alice Smith", first: "Alice", last: "Smith"},
      string_upper_prog: string_upper_prog,
      string_contains_prog: string_contains_prog,
      string_4kb_ascii: %{text: String.duplicate("abcdefgh", 512)},
      string_4kb_eszett: %{text: String.duplicate("ß", 2048)},
      list_scan_prog: list_scan_prog,
      list_500_candidate: %{items: List.duplicate(1, 500)},
      list_5000_candidate: %{items: List.duplicate(1, 5000)},
      list_in_50_prog: list_in_50_prog,
      list_in_50_candidate: %{code: "missing"},
      declarative_fn_prog: declarative_fn_prog,
      host_fn_prog: host_fn_prog,
      fn_candidate: %{x: 7},
      batch_prog: batch_prog,
      batch_candidates: batch_candidates
    }
  end
end
