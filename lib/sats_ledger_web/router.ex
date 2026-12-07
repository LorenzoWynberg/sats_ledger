defmodule SatsLedgerWeb.Router do
  use SatsLedgerWeb, :router

  pipeline :api do
    plug :accepts, ["json"]
  end

  scope "/api", SatsLedgerWeb do
    pipe_through :api
  end
end
