defmodule SatsLedgerWeb.Router do
  use SatsLedgerWeb, :router

  pipeline :api do
    plug :accepts, ["json"]
  end

  # For the one LiveView page: a signed session cookie and a CSRF token,
  # which the page sends back when its websocket connects.
  pipeline :browser do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :protect_from_forgery
    plug :put_root_layout, html: {SatsLedgerWeb.Layouts, :root}
    plug :put_secure_browser_headers
  end

  scope "/", SatsLedgerWeb do
    pipe_through :browser

    live "/ledger", LedgerLive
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
    post "/register", SessionController, :register
    post "/session", SessionController, :create
    post "/password_reset", SessionController, :reset_password
    get "/invites/:token", SessionController, :invite_info
  end

  scope "/api", SatsLedgerWeb do
    pipe_through [:api, :authenticated]

    resources "/accounts", AccountController, only: [:index, :show]
    get "/accounts/:id/entries", EntryController, :index
    post "/accounts/:account_id/reset_code", AccountController, :reset_code
    post "/wallet_key", SessionController, :wallet_key
    get "/transfers", TransferController, :index
    post "/transfers", TransferController, :create
    resources "/agent_keys", AgentKeyController, only: [:index, :create, :delete]
    get "/me", FriendController, :me
    patch "/me", FriendController, :update
    post "/friends", FriendController, :add
    get "/friend_requests", FriendController, :requests
    post "/friend_requests/:id/accept", FriendController, :accept
    delete "/friend_requests/:id", FriendController, :remove_request
    post "/invites", FriendController, :invite
    post "/device_pins", DevicePinController, :create
    post "/device_pins/check", DevicePinController, :check
    delete "/device_pins/:device_id", DevicePinController, :delete
  end
end
