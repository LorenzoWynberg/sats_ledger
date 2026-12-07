defmodule SatsLedgerWeb.PriceJSON do
  @doc """
  The latest BTC/USD price. The price is a string (e.g. "65432.10") so no
  float ever appears in the JSON.
  """
  def show(%{latest: %{price: price, fetched_at: fetched_at}}) do
    %{
      pair: "BTC-USD",
      price: Decimal.to_string(price),
      fetched_at: DateTime.to_iso8601(fetched_at)
    }
  end
end
