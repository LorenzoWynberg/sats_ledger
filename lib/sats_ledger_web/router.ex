defmodule SatsLedgerWeb.Router do
  use SatsLedgerWeb, :router

  pipeline :api do
    plug :accepts, ["json"]
  end

  scope "/api", SatsLedgerWeb do
    pipe_through :api

    resources "/accounts", AccountController, only: [:create, :show]
    get "/accounts/:id/entries", EntryController, :index
    get "/price", PriceController, :show
    post "/transfers", TransferController, :create
  end
end
