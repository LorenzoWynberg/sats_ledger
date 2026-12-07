defmodule SatsLedgerWeb.EntryController do
  use SatsLedgerWeb, :controller

  alias SatsLedger.{Auth, Ledger}

  action_fallback SatsLedgerWeb.FallbackController

  def index(conn, %{"id" => id} = params) do
    # An unknown account is a 404 (rendered by the fallback), not an empty list.
    with :ok <- Auth.authorize_account(conn.assigns.api_key, id),
         {:ok, account} <- Ledger.get_account(id) do
      entries = Ledger.list_entries(account.id, limit: SatsLedgerWeb.Limit.parse(params["limit"]))
      render(conn, :index, entries: entries)
    end
  end
end
