defmodule Predicated.Strict.ProgramTest do
  use ExUnit.Case, async: false
  import ExUnit.CaptureLog
  alias Predicated.Program

  @schema %{
    "user.status" => %{type: :string, nullable: true},
    "age" => :integer,
    "tags" => {:list, :string}
  }
  defp compile!(text) do
    assert {:ok, p} = Predicated.compile(text, fields: @schema, version: 1)
    p
  end

  test "lookup is independent of existing atoms, including nested collisions" do
    p = compile!("user.status == 'active'")

    for subject <- [
          %{user: %{status: "active"}},
          %{"user" => %{"status" => "active"}},
          %{user: %{"status" => "active"}}
        ] do
      assert {:ok, true} = Predicated.evaluate(p, subject)
    end

    for subject <- [
          %{"user" => %{}, user: %{}},
          %{user: %{"status" => "active", status: "active"}}
        ] do
      assert {:error, %{code: :ambiguous_key}} = Predicated.evaluate(p, subject)
    end

    assert {:error, %{code: :invalid_container}} = Predicated.evaluate(p, %{user: nil})
    assert {:error, %{code: :type_mismatch}} = Predicated.evaluate(p, %{user: %{status: 3}})
  end

  test "literal null membership fails at compile time in both directions" do
    for source <- [
          "null in []",
          "null in [null]",
          "[] contains null",
          "[null] contains null",
          "[] not contains nil",
          "[null] not contains null"
        ] do
      assert {:error, %{phase: :compile, code: code}} = Predicated.compile(source)
      assert code in [:invalid_list, :type_mismatch]
    end
  end

  test "presence distinguishes absent from null" do
    assert {:error, %{code: :missing_field}} =
             Predicated.evaluate(compile!("user.status != 'x'"), %{})

    p = compile!("present(user.status) AND user.status == null")
    assert {:ok, false} = Predicated.evaluate(p, %{})
    assert {:ok, true} = Predicated.evaluate(p, %{user: %{status: nil}})
    assert {:ok, false} = Predicated.evaluate(p, %{user: %{status: "active"}})
  end

  test "precedence, traces and skipped failures" do
    p = compile!("true OR false AND age > 4")

    assert {:ok, true, [{:visited, :root, 5}, {:visited, :root, 0}, {:skipped, :root, 14}]} =
             Predicated.evaluate(p, %{}, trace: true, budget: 2)

    assert {:ok, false} = Predicated.evaluate(compile!("false AND age > 4"), %{})

    for text <- ["(true OR false) AND age > 4", "age > 4 OR true"] do
      assert {:error, %{code: :missing_field}} = Predicated.evaluate(compile!(text), %{})
    end
  end

  test "redacted errors refer to original input" do
    assert capture_log(fn ->
             assert {:error, %{span: {3, 9}, code: :unknown_path} = d} =
                      Predicated.compile("  \nsecret == 'private'")

             refute inspect(d) =~ "secret"
             refute inspect(d) =~ "private"
             assert {:error, %{code: :unknown_function}} = Predicated.compile("true or typo()")
             assert {:error, %{code: :trailing_input}} = Predicated.compile("true false")
             assert {:error, %{code: :type_mismatch}} = Predicated.compile("true > 1")

             for text <- [
                   "1.2.3",
                   "true AND",
                   "'x'::DATE",
                   "'x'::DATETIME",
                   "'x'::BAD",
                   "1 in [1,]",
                   "1 in [1,'x']",
                   "'oops",
                   <<255>>
                 ] do
               assert {:error, %{phase: :compile}} = Predicated.compile(text)
             end
           end) == ""
  end

  test "visitor and printer preserve structure and version" do
    for text <- [
          "user.status == 'it\\'s'",
          "age in [-1,2,3] AND (tags not contains 'x' OR present(user.status))",
          "'2024-02-29'::DATE < '2025-01-01'::DATE",
          "'a\\\\b' == 'a\\\\b'"
        ] do
      p = compile!(text)
      q = compile!(Program.print(p))
      assert structure(p.root) == structure(q.root)
      assert {:ok, ^p} = Program.load(Program.dump(p), fields: @schema)

      assert {:error, %{code: :unsupported_version}} =
               Program.load(%{Program.dump(p) | version: 99}, fields: @schema)
    end

    assert {:ok, p} =
             Predicated.compile("tier == 'enterprise' AND category == 'billing'",
               fields: %{tier: :string, category: :string}
             )

    assert p.paths == [fields: "tier", fields: "category"]
    Program.visit(p, fn n -> send(self(), n.kind) end)
    assert_received :binary
    assert_received :fields
  end

  defp structure(n), do: {n.kind, n.value, n.type, Enum.map(n.children, &structure/1)}

  test "ceilings reject deep and wide inputs before evaluation" do
    assert {:ok, _} =
             Predicated.compile(String.duplicate("(", 64) <> "true" <> String.duplicate(")", 64))

    assert {:ok, _} = Predicated.compile("'" <> String.duplicate("(", 100) <> "' != ''")

    for {text, code} <- [
          {String.duplicate("(", 5000), :parse_limit},
          {String.duplicate(" ", 16_385), :source_limit},
          {String.duplicate("true and ", 64) <> "true", :tree_limit},
          {String.duplicate("a.", 16) <> "b", :path_limit},
          {"'" <> String.duplicate("x", 4095) <> "'", :literal_limit}
        ] do
      assert {:error, %{code: ^code}} = Predicated.compile(text)
    end
  end

  test "evaluation charges nodes, paths and scans" do
    p = compile!("age == 3")
    assert {:ok, true} = Predicated.evaluate(p, %{age: 3}, budget: 4)
    assert {:error, %{code: :budget_exhausted}} = Predicated.evaluate(p, %{age: 3}, budget: 3)
    p = compile!("tags contains 'end'")
    tags = List.duplicate("x", 100) ++ ["end"]

    assert {:error, %{code: :budget_exhausted}} =
             Predicated.evaluate(p, %{tags: tags}, budget: 210)

    assert {:ok, true} = Predicated.evaluate(p, %{tags: tags})
  end

  test "closed schemas reject incompatible runtime values and null conditions" do
    assert {:ok, p} =
             Predicated.compile("enabled", fields: %{enabled: %{type: :boolean, nullable: true}})

    assert {:error, %{code: :type_mismatch}} = Predicated.evaluate(p, %{enabled: nil})
    assert {:ok, false} = Predicated.evaluate(p, %{"enabled" => false})
    assert {:error, %{code: :invalid_budget}} = Predicated.evaluate(p, %{}, budget: 100_001)

    assert {:error, %{code: :string_limit}} =
             Predicated.evaluate(compile!("user.status == 'x'"), %{
               user: %{status: String.duplicate("x", 16_385)}
             })
  end

  test "list and source boundaries include the ceiling" do
    assert {:ok, _} = Predicated.compile(String.duplicate(" ", 16_380) <> "true")
    items = Enum.join(1..128, ",")
    assert {:ok, _} = Predicated.compile("1 in [#{items}]")
    assert {:error, %{code: :tree_limit}} = Predicated.compile("1 in [#{items},129]")
    path = Enum.join(1..16, ".")
    assert {:error, %{code: :syntax}} = Predicated.compile(path)
    valid = Enum.map_join(1..16, ".", &"a#{&1}")
    assert {:ok, _} = Predicated.compile(valid, fields: %{valid => :boolean})
  end
end
