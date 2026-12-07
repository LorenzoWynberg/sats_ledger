defmodule SatsLedgerWeb.EntryController do
  use SatsLedgerWeb, :controller

  alias SatsLedger.Ledger

  action_fallback SatsLedgerWeb.FallbackController

  @default_limit 50
  @max_limit 200

  def index(conn, %{"id" => id} = params) do
    # An unknown account is a 404 (rendered by the fallback), not an empty list.
    with {:ok, account} <- Ledger.get_account(id) do
      entries = Ledger.list_entries(account.id, limit: parse_limit(params["limit"]))
      render(conn, :index, entries: entries)
    end
  end

  # Anything that is not a positive integer string falls back to the default;
  # a too-large value is capped. Integer.parse/1 returns {int, rest} or :error.
  defp parse_limit(value) when is_binary(value) do
    case Integer.parse(value) do
      {limit, ""} when limit > 0 -> min(limit, @max_limit)
      _ -> @default_limit
    end
  end

  defp parse_limit(_value), do: @default_limit
end
