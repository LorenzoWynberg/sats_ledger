defmodule SatsLedgerWeb.Router do
  use SatsLedgerWeb, :router

  pipeline :api do
    plug :accepts, ["json"]
  end

  # Every route behind this needs `Authorization: Bearer <token>`: an `sk_`
  # key (admin or agent) or a wallet's session token.
  pipeline :authenticated do
    plug SatsLedgerWeb.Plugs.Authenticate
  end

  # Two static pages that call the JSON API below. No pipeline, since they
  # are not JSON.
  get "/", SatsLedgerWeb.PlaygroundController, :wallet
  get "/admin", SatsLedgerWeb.PlaygroundController, :admin
  get "/assets/:file", SatsLedgerWeb.PlaygroundController, :asset

  # MCP for AI agents, with an agent key. No :api pipeline: MCP clients send
  # an Accept header that also lists text/event-stream.
  scope "/mcp", SatsLedgerWeb do
    pipe_through :authenticated

    post "/", MCPController, :create
    get "/", MCPController, :stream
  end

  # Public: the price, and the steps that come before having a session.
  scope "/api", SatsLedgerWeb do
    pipe_through :api

    get "/price", PriceController, :show
    get "/session/challenge", SessionController, :challenge
    post "/session", SessionController, :create
    post "/setup", SessionController, :set_up
  end

  scope "/api", SatsLedgerWeb do
    pipe_through [:api, :authenticated]

    resources "/accounts", AccountController, only: [:index, :create, :show]
    get "/accounts/:id/entries", EntryController, :index
    post "/accounts/:account_id/setup_code", AccountController, :setup_code
    get "/transfers", TransferController, :index
    post "/transfers", TransferController, :create
    resources "/agent_keys", AgentKeyController, only: [:index, :create, :delete]
    get "/me", FriendController, :me
    patch "/me", FriendController, :rename
    post "/friends", FriendController, :add
    post "/invites", FriendController, :invite
  end
end
