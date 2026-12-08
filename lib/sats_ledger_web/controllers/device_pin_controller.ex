defmodule SatsLedgerWeb.DevicePinController do
  @moduledoc """
  PINs that unlock a wallet on one device (see `SatsLedger.DevicePins`).
  Only a wallet session may use these: an agent key never unlocks a wallet.
  """
  use SatsLedgerWeb, :controller

  alias SatsLedger.DevicePins

  action_fallback SatsLedgerWeb.FallbackController

  # Body: {"device_id": "...", "pin": "123456"}. Replies with the device's
  # new secret, which the wallet mixes with the PIN to seal the 12 words.
  def create(conn, %{"device_id" => device_id, "pin" => pin}) do
    with {:ok, id} <- wallet_account(conn),
         {:ok, secret} <- DevicePins.set_pin(id, device_id, pin) do
      conn |> put_status(:created) |> json(%{secret: b64(secret)})
    end
  end

  def create(_conn, _params), do: {:error, :invalid_pin}

  # Body: {"device_id": "...", "pin": "123456"}. The right PIN gets the secret
  # back. A wrong one says how many tries are left; the last one wipes it.
  def check(conn, %{"device_id" => device_id, "pin" => pin}) do
    with {:ok, id} <- wallet_account(conn) do
      case DevicePins.check_pin(id, device_id, pin) do
        {:ok, secret} ->
          json(conn, %{secret: b64(secret)})

        {:error, {:wrong_pin, left}} ->
          conn
          |> put_status(:unprocessable_entity)
          |> json(%{errors: %{detail: "wrong_pin", attempts_left: left}})

        {:error, :no_pin} ->
          {:error, :not_found}

        {:error, :pin_locked} ->
          {:error, :pin_locked}
      end
    end
  end

  def check(_conn, _params), do: {:error, :not_found}

  def delete(conn, %{"device_id" => device_id}) do
    with {:ok, id} <- wallet_account(conn) do
      :ok = DevicePins.forget(id, device_id)
      send_resp(conn, :no_content, "")
    end
  end

  defp wallet_account(%{assigns: %{principal: {:session, id}}}), do: {:ok, id}
  defp wallet_account(_conn), do: {:error, :forbidden}

  defp b64(bytes), do: Base.url_encode64(bytes, padding: false)
end
