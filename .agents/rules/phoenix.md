# Phoenix routes and controllers

- A router `scope` takes an optional alias that prefixes every route inside it. Never add your own alias in route definitions, and watch for doubled module prefixes:

      scope "/api", SatsLedgerWeb do
        pipe_through :api
        post "/transfers", TransferController, :create
      end

  resolves to `SatsLedgerWeb.TransferController`.
- `Phoenix.View` is no longer part of Phoenix; never use it.
- API controllers set `action_fallback SatsLedgerWeb.FallbackController` and return `{:error, reason}` from the action (usually through `with`); never render an error inline. Every error body is `{"errors": ...}`: `{"errors": {"detail": "<reason>"}}` for an atom, `{"errors": {field: [msg]}}` for a changeset. A new error atom needs a clause in `fallback_controller.ex` and a case in the test of the controller that returns it, asserting the status and the body. Only an atom no controller returns yet gets a direct `FallbackController.call/2` test in `test/sats_ledger_web/controllers/fallback_controller_test.exs`, deleted again once a controller test reaches it.
