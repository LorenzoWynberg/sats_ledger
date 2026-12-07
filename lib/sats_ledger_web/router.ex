defmodule SatsLedgerWeb.Router do
  use SatsLedgerWeb, :router

  pipeline :api do
    plug :accepts, ["json"]
  end

  # Every route behind this needs `Authorization: Bearer <api key>`.
  pipeline :api_key do
    plug SatsLedgerWeb.Plugs.RequireApiKey
  end

  # The playground page: one static HTML file that calls the JSON API below.
  # It goes through no pipeline, since it is not JSON.
  get "/", SatsLedgerWeb.PlaygroundController, :index

  # MCP for AI agents, with an account key. No :api pipeline: MCP clients send
  # an Accept header that also lists text/event-stream.
  scope "/mcp", SatsLedgerWeb do
    pipe_through :api_key

    post "/", MCPController, :create
    get "/", MCPController, :stream
  end

  # Public: the price is not anyone's data.
  scope "/api", SatsLedgerWeb do
    pipe_through :api

    get "/price", PriceController, :show
  end

  scope "/api", SatsLedgerWeb do
    pipe_through [:api, :api_key]

    resources "/accounts", AccountController, only: [:index, :create, :show]
    get "/accounts/:id/entries", EntryController, :index
    post "/accounts/:account_id/keys", KeyController, :create
    get "/transfers", TransferController, :index
    post "/transfers", TransferController, :create
  end
end
