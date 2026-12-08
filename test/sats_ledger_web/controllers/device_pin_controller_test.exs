defmodule SatsLedgerWeb.DevicePinControllerTest do
  use SatsLedgerWeb.ConnCase, async: true

  import SatsLedger.LedgerFixtures

  @device "device-0123456789abcdef"

  setup do
    ana = account_fixture(%{name: "Ana"})
    %{ana: ana, conn: session_conn(ana)}
  end

  defp set_pin(conn, pin), do: post(conn, ~p"/api/device_pins", %{device_id: @device, pin: pin})

  defp check(conn, pin),
    do: post(conn, ~p"/api/device_pins/check", %{device_id: @device, pin: pin})

  test "the right PIN gets the device's secret back", %{conn: conn} do
    %{"secret" => secret} = json_response(set_pin(conn, "123456"), 201)
    assert %{"secret" => ^secret} = json_response(check(conn, "123456"), 200)
  end

  test "a PIN is exactly 6 digits", %{conn: conn} do
    for pin <- ["12345", "1234567", "12345a", ""] do
      assert json_response(set_pin(conn, pin), 422)["errors"]["detail"] == "invalid_pin"
    end
  end

  test "wrong PINs count down; the right one resets the count", %{conn: conn} do
    set_pin(conn, "123456")

    assert %{"errors" => %{"detail" => "wrong_pin", "attempts_left" => 4}} =
             json_response(check(conn, "000000"), 422)

    assert %{"errors" => %{"attempts_left" => 3}} = json_response(check(conn, "000000"), 422)

    assert json_response(check(conn, "123456"), 200)
    assert %{"errors" => %{"attempts_left" => 4}} = json_response(check(conn, "000000"), 422)
  end

  test "five wrong PINs in a row delete the secret for good", %{conn: conn} do
    set_pin(conn, "123456")
    for _ <- 1..4, do: json_response(check(conn, "000000"), 422)

    assert json_response(check(conn, "000000"), 422)["errors"]["detail"] == "pin_locked"
    # Even the right PIN can't bring it back: the words need the 12 words now.
    assert json_response(check(conn, "123456"), 404)
  end

  test "a new PIN replaces the old one, with a new secret", %{conn: conn} do
    %{"secret" => old} = json_response(set_pin(conn, "123456"), 201)
    %{"secret" => new} = json_response(set_pin(conn, "654321"), 201)
    assert old != new
    assert json_response(check(conn, "123456"), 422)
    assert %{"secret" => ^new} = json_response(check(conn, "654321"), 200)
  end

  test "a device's PIN belongs to its account", %{conn: conn} do
    set_pin(conn, "123456")
    other = session_conn(account_fixture())
    assert json_response(check(other, "123456"), 404)
  end

  test "forgetting the device removes its PIN", %{conn: conn} do
    set_pin(conn, "123456")
    assert response(delete(conn, ~p"/api/device_pins/#{@device}"), 204)
    assert json_response(check(conn, "123456"), 404)
  end

  test "an agent key can't set or check a PIN, or change payment confirmation", %{
    ana: ana,
    conn: conn
  } do
    agent = agent_conn(ana)
    assert json_response(set_pin(agent, "123456"), 403)
    assert json_response(check(agent, "123456"), 403)

    patch(agent, ~p"/api/me", %{confirm_payments: true})
    refute json_response(get(conn, ~p"/api/me"), 200)["confirm_payments"]

    patch(conn, ~p"/api/me", %{confirm_payments: true})
    assert json_response(get(conn, ~p"/api/me"), 200)["confirm_payments"]
  end
end
