defmodule SatsLedgerWeb.PriceController do
  use SatsLedgerWeb, :controller

  alias SatsLedger.PriceServer

  # `{:error, :not_ready}` from the price server becomes a 503 in the FallbackController.
  action_fallback SatsLedgerWeb.FallbackController

  def show(conn, _params) do
    # Read at request time so a test can point this at its own server.
    server = Application.get_env(:sats_ledger, :price_server, PriceServer)

    with {:ok, latest} <- PriceServer.get(server) do
      render(conn, :show, latest: latest)
    end
  end
end
