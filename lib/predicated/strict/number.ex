defmodule Predicated.Strict.Number do
  @moduledoc false
  @limit Integer.pow(10, 96)
  @modes %{
    "half_even" => :half_even,
    "half_up" => :half_up,
    "half_down" => :half_down,
    "up" => :up,
    "down" => :down,
    "floor" => :floor,
    "ceiling" => :ceiling
  }

  @doc "Enforces coefficient and exponent limits on exact values."
  def checked(n) when is_integer(n) and n > -@limit and n < @limit, do: n

  def checked(%Decimal{coef: c, exp: e, sign: s} = n)
      when is_integer(c) and c >= 0 and c < @limit and e in -48..48 and s in [-1, 1],
      do: n

  def checked(_), do: throw(:overflow)

  @doc "Converts bounded fixed-point text or an exact number to Decimal."
  def decimal(s) when is_binary(s) do
    if byte_size(s) > 146, do: throw(:invalid_decimal)

    # Decimal 3 limits text parsing to 34 digits. Apply our own bounds on both majors.
    case s do
      <<"-", c, rest::binary>> when c in ?0..?9 ->
        parse_whole(rest, -1, c - ?0)

      <<c, rest::binary>> when c in ?0..?9 ->
        parse_whole(rest, 1, c - ?0)

      _ ->
        throw(:invalid_decimal)
    end
  end

  def decimal(%Decimal{} = n), do: checked(n)
  def decimal(n) when is_integer(n), do: checked(n) |> Decimal.new()
  def decimal(_), do: throw(:overflow)

  defp parse_whole(<<c, rest::binary>>, sign, acc) when c in ?0..?9 do
    parse_whole(rest, sign, acc * 10 + (c - ?0))
  end

  defp parse_whole(<<".", c, rest::binary>>, sign, acc) when c in ?0..?9 do
    parse_frac(rest, sign, acc * 10 + (c - ?0), 1)
  end

  defp parse_whole(<<>>, sign, acc) do
    checked(%Decimal{sign: sign, coef: acc, exp: 0})
  end

  defp parse_whole(_, _, _), do: throw(:invalid_decimal)

  defp parse_frac(<<c, rest::binary>>, sign, acc, scale) when c in ?0..?9 do
    parse_frac(rest, sign, acc * 10 + (c - ?0), scale + 1)
  end

  defp parse_frac(<<>>, sign, acc, scale) do
    checked(%Decimal{sign: sign, coef: acc, exp: -scale})
  end

  defp parse_frac(_, _, _, _), do: throw(:invalid_decimal)

  @doc "Calculates a bounded result without converting to floating point."
  def arithmetic("/", a, b), do: divide(a, b)

  def arithmetic(op, a, b) when is_integer(a) and is_integer(b) do
    checked(
      case op do
        "+" -> a + b
        "-" -> a - b
        "*" -> a * b
      end
    )
  end

  def arithmetic(op, a, b) do
    checked(
      case op do
        "+" -> Decimal.add(a, b)
        "-" -> Decimal.sub(a, b)
        "*" -> Decimal.mult(a, b)
      end
    )
  end

  @doc "Rounds once under an explicit scale and mode."
  def round_value(n, scale, mode) do
    validate(scale, mode)
    checked(Decimal.round(decimal(n), scale, Map.fetch!(@modes, mode)))
  end

  defp validate(scale, mode) do
    unless scale in 0..48 and Map.has_key?(@modes, mode), do: throw(:invalid_rounding)
  end

  # Work with a rational until the final rounding step to avoid double rounding.
  @doc "Divides exactly or rounds the rational quotient at the requested scale."
  def divide(a, b, scale \\ nil, mode \\ nil) do
    x = decimal(a)
    y = decimal(b)
    if y.coef == 0, do: throw(:division_by_zero)
    if scale, do: validate(scale, mode)
    power = x.exp - y.exp + (scale || 48)

    {num, den} =
      cond do
        power > 0 -> {x.coef * pow10(power), y.coef}
        power < 0 -> {x.coef, y.coef * pow10(-power)}
        true -> {x.coef, y.coef}
      end

    q = div(num, den)
    r = rem(num, den)
    sign = x.sign * y.sign

    if scale do
      extra = increment(mode, sign, q, r, den)
      checked(%Decimal{sign: sign, coef: q + extra, exp: -scale})
    else
      if r != 0, do: inexact(num, den)
      checked(Decimal.normalize(%Decimal{sign: sign, coef: q, exp: -48}))
    end
  end

  defp pow10(0), do: 1
  defp pow10(1), do: 10
  defp pow10(2), do: 100
  defp pow10(3), do: 1_000
  defp pow10(4), do: 10_000
  defp pow10(n), do: Integer.pow(10, n)

  defp inexact(num, den) do
    reduced = div(den, Integer.gcd(num, den))
    if strip(strip(reduced, 2), 5) == 1, do: throw(:overflow), else: throw(:rounding_required)
  end

  defp strip(n, d) when rem(n, d) == 0, do: strip(div(n, d), d)
  defp strip(n, _), do: n
  defp increment(_, _, _, 0, _), do: 0

  defp increment(mode, sign, q, r, d) do
    up =
      case mode do
        "up" -> true
        "down" -> false
        "floor" -> sign < 0
        "ceiling" -> sign > 0
        "half_up" -> 2 * r >= d
        "half_down" -> 2 * r > d
        "half_even" -> half_even(q, r, d)
      end

    if up, do: 1, else: 0
  end

  defp half_even(q, r, d), do: 2 * r > d or (2 * r == d and rem(q, 2) == 1)
end
