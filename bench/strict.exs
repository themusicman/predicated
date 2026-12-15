# MIX_ENV=test mix run bench/strict.exs
defmodule StrictBench do
  def measure(label, count, fun) do
    fun.()
    {elapsed, _} = :timer.tc(fn -> Enum.each(1..count, fn _ -> fun.() end) end)
    IO.puts("#{label} #{Float.round(elapsed / count, 2)} us/op")
  end

  def probe(range) do
    for i <- range do
      key = "unknown_#{i}"
      {:ok, p} = Predicated.compile(key, fields: %{key => :boolean})
      {:ok, true} = Predicated.evaluate(p, %{key => true})
    end
  end
end

StrictBench.probe(1..100)
count = :erlang.system_info(:atom_count)
StrictBench.probe(101..5100)
^count = :erlang.system_info(:atom_count)
IO.puts("No atom growth across 5,000 new names")

source = "tier == 'enterprise' AND category == 'billing'"
opts = [fields: %{tier: :string, category: :string}]
ticket = %{"tier" => "enterprise", "category" => "billing"}
{:ok, p} = Predicated.compile(source, opts)
StrictBench.measure("compile", 1000, fn -> {:ok, _} = Predicated.compile(source, opts) end)
StrictBench.measure("evaluate", 10000, fn -> {:ok, true} = Predicated.evaluate(p, ticket) end)

StrictBench.measure("trace", 10000, fn ->
  {:ok, true, _} = Predicated.evaluate(p, ticket, trace: true)
end)

deep = String.duplicate("(", 64) <> "true" <> String.duplicate(")", 64)
StrictBench.measure("compile depth 64", 500, fn -> {:ok, _} = Predicated.compile(deep) end)
{:ok, scan} = Predicated.compile("items contains 0", fields: %{items: {:list, :integer}})

for {size, budget} <- [{4900, 10000}, {49900, 100_000}] do
  data = %{items: List.duplicate(1, size)}

  StrictBench.measure("scan #{size}", 50, fn ->
    {:ok, false} = Predicated.evaluate(scan, data, budget: budget)
  end)
end

{:ok, formula} =
  Predicated.compile("divide(price * 1.07, 3, 2, 'half_even')",
    fields: %{price: :decimal},
    expect: :decimal
  )

StrictBench.measure("decimal", 5000, fn ->
  {:ok, _} = Predicated.evaluate(formula, %{price: "49.99"})
end)

f = %{
  name: "double",
  params: ["x"],
  body: "x*2",
  args: [:integer],
  returns: :integer,
  version: 1,
  cost: 2,
  description: "Double an integer"
}

{:ok, nested} = Predicated.compile("double(double(double(1)))", expect: :integer, functions: [f])
StrictBench.measure("nested calls", 5000, fn -> {:ok, 8} = Predicated.evaluate(nested, %{}) end)
{:ok, expand} = Predicated.compile("upper(text)", expect: :string, fields: %{text: :string})
text = String.duplicate("ß", 8192)

StrictBench.measure("uppercase expansion", 100, fn ->
  {:ok, _} = Predicated.evaluate(expand, %{text: text})
end)

for {label, program} <- [{"ticket", p}, {"nested", nested}, {"decimal", formula}] do
  IO.puts(
    "#{label} program heap #{:erts_debug.size(program) * :erlang.system_info(:wordsize)} bytes excluding shared binary data"
  )
end
