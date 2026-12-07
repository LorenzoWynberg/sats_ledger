defmodule SatsLedgerWeb.Router do
  use SatsLedgerWeb, :router

  pipeline :api do
    plug :accepts, ["json"]
  end

  # The playground page: one static HTML file that calls the JSON API below.
  # It goes through no pipeline, since it is not JSON.
  get "/", SatsLedgerWeb.PlaygroundController, :index

  # MCP for AI agents. No :api pipeline: MCP clients send an Accept header
  # that also lists text/event-stream, and the protocol sets its own replies.
  post "/mcp", SatsLedgerWeb.MCPController, :create
  get "/mcp", SatsLedgerWeb.MCPController, :stream

  scope "/api", SatsLedgerWeb do
    pipe_through :api

    resources "/accounts", AccountController, only: [:index, :create, :show]
    get "/accounts/:id/entries", EntryController, :index
    get "/price", PriceController, :show
    get "/transfers", TransferController, :index
    post "/transfers", TransferController, :create
  end
end
