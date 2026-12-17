defmodule Predicated.Program do
  @moduledoc """
  A compiled strict expression. Nodes have a kind, value, type, ordered children,
  byte-offset ID and half-open byte span. IDs are local to a function or root.
  Only load trusted programs produced by the compiler.
  """
  defstruct [:source, :version, :root, :type, :paths, :functions, :pins]

  @type node_info :: %{
          kind: atom(),
          type: term(),
          value: term(),
          span: {non_neg_integer(), non_neg_integer()},
          id: non_neg_integer(),
          children: [node_info()]
        }
  @type t :: %__MODULE__{
          source: String.t(),
          version: 1 | 2,
          root: node_info(),
          paths: [{atom(), String.t()}],
          functions: map(),
          pins: map()
        }

  @doc "Visits the root expression in preorder."
  @spec visit(t(), (node_info() -> term())) :: :ok
  def visit(%__MODULE__{root: root}, fun), do: walk(root, fun)

  defp walk(node, fun) do
    fun.(node)
    Enum.each(node.children, &walk(&1, fun))
  end

  @doc "Prints the expression with explicit grouping."
  @spec print(t()) :: String.t()
  def print(%__MODULE__{root: root, source: source}) do
    text = IO.iodata_to_binary(render(root))
    if byte_size(text) > 16_384, do: source, else: text
  end

  defp render(%{kind: :binary, value: op, children: [a, b]}),
    do: [?(, render(a), ?\s, op, ?\s, render(b), ?)]

  defp render(%{kind: :call, value: name, children: args}),
    do: [name, ?(, render_args(args), ?)]

  defp render(%{kind: :list, children: args}),
    do: [?[, render_args(args), ?]]

  defp render(node), do: node.text

  defp render_args([]), do: []
  defp render_args([a]), do: render(a)
  defp render_args([a | rest]), do: [render(a) | Enum.map(rest, &[", ", render(&1)])]

  @doc "Returns the source, language version and required function versions for storage."
  @spec dump(t()) :: map()
  def dump(program), do: Map.take(program, [:source, :version, :pins])

  @doc "Recompiles stored source with the original schema and trusted registry supplied by the host."
  @spec load(map(), keyword()) :: {:ok, t()} | {:error, map()}
  def load(%{source: source, version: version, pins: pins}, opts) do
    case Predicated.compile(source, Keyword.put(opts, :version, version)) do
      {:ok, %{pins: ^pins}} = result -> result
      {:ok, _} -> {:error, %{phase: :compile, code: :version_mismatch, span: {0, 0}}}
      error -> error
    end
  end

  def load(_, _), do: {:error, %{phase: :compile, code: :invalid_program, span: {0, 0}}}
end
