defmodule SatsLedgerWeb.Limit do
  @moduledoc "The `limit` query parameter shared by the list endpoints."

  @default 50
  @max 200

  @doc """
  Anything that is not a positive integer string falls back to the default
  (50); a too-large value is capped at 200. Integer.parse/1 returns
  `{int, rest}` or `:error`.
  """
  def parse(value) when is_binary(value) do
    case Integer.parse(value) do
      {limit, ""} when limit > 0 -> min(limit, @max)
      _ -> @default
    end
  end

  def parse(_value), do: @default
end
