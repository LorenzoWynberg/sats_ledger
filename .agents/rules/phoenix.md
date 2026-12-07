# Phoenix routes and controllers

- A router `scope` takes an optional alias that prefixes every route inside it. Never add your own alias in route definitions, and watch for doubled module prefixes:

      scope "/api", SatsLedgerWeb do
        pipe_through :api
        post "/transfers", TransferController, :create
      end

  resolves to `SatsLedgerWeb.TransferController`.
- `Phoenix.View` is no longer part of Phoenix; never use it.
