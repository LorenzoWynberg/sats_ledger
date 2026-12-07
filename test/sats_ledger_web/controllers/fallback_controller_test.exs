defmodule SatsLedgerWeb.FallbackControllerTest do
  use SatsLedgerWeb.ConnCase, async: true

  alias SatsLedgerWeb.FallbackController

  # Every other mapping is exercised end to end by the controller tests. This
  # error is not returned by any controller yet, so this is the only place its
  # status and body are pinned.
  test "maps controller-unreachable errors to a status and a detail body" do
    cases = [
      {:idempotency_conflict, 422}
    ]

    for {reason, status} <- cases do
      conn = FallbackController.call(build_conn(), {:error, reason})

      assert json_response(conn, status) ==
               %{"errors" => %{"detail" => Atom.to_string(reason)}}
    end
  end
end
