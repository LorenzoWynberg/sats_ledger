defmodule SatsLedgerWeb.FallbackControllerTest do
  use SatsLedgerWeb.ConnCase, async: true

  alias SatsLedgerWeb.FallbackController

  # Each reason maps to a status and the {"errors": {"detail": ...}} body.
  test "maps error atoms to a status and a detail body" do
    cases = [
      {:not_found, 404},
      {:missing_idempotency_key, 400},
      {:insufficient_funds, 422},
      {:same_account, 422},
      {:idempotency_conflict, 422},
      {:not_ready, 503}
    ]

    for {reason, status} <- cases do
      conn = FallbackController.call(build_conn(), {:error, reason})

      assert json_response(conn, status) ==
               %{"errors" => %{"detail" => Atom.to_string(reason)}}
    end
  end

  test "maps a changeset to 422 with field errors" do
    changeset =
      {%{}, %{amount: :integer}}
      |> Ecto.Changeset.cast(%{amount: 1}, [:amount])
      |> Ecto.Changeset.validate_number(:amount, greater_than: 5)

    # A real request has its format set by the router pipeline; set it by hand here.
    conn =
      FallbackController.call(
        Phoenix.Controller.put_format(build_conn(), "json"),
        {:error, changeset}
      )

    assert %{"errors" => %{"amount" => [message]}} = json_response(conn, 422)
    assert message =~ "greater than 5"
  end
end
