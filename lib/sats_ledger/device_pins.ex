defmodule SatsLedger.DevicePins do
  @moduledoc """
  PINs that unlock a wallet on one device, like a phone banking app's.

  A 6-digit PIN has only a million values, so it cannot protect the 12 words
  on its own: anyone who copied the browser's storage could try them all in
  seconds. So the key that seals the words is made from the PIN *and* a
  random `secret` that only the server holds, and the server hands the
  secret out only for the right PIN:

    * a copy of the browser's storage is useless without the server;
    * the server alone cannot open the words either: it never has them;
    * guessing goes through here, and after 5 wrong PINs in a row the
      secret is deleted, so the sealed words can never be opened again and
      the person unlocks with their 12 words instead.
  """
  import Ecto.Query

  alias SatsLedger.{Password, Repo}
  alias SatsLedger.DevicePins.DevicePin

  @max_attempts 5

  @doc "How many wrong PINs in a row wipe a device's secret."
  def max_attempts, do: @max_attempts

  @doc """
  Sets the PIN for one of the account's devices, replacing any earlier one,
  and returns the new secret. `device_id` is a random id the browser made.
  """
  @spec set_pin(integer(), String.t(), String.t()) :: {:ok, binary()} | {:error, :invalid_pin}
  def set_pin(account_id, device_id, pin) do
    if valid_pin?(pin) and valid_device?(device_id) do
      secret = :crypto.strong_rand_bytes(32)
      now = DateTime.utc_now(:second)

      Repo.insert_all(
        DevicePin,
        [
          %{
            account_id: account_id,
            device_id: device_id,
            pin_hash: Password.hash(pin),
            secret: secret,
            failed_attempts: 0,
            inserted_at: now,
            updated_at: now
          }
        ],
        on_conflict: {:replace, [:pin_hash, :secret, :failed_attempts, :updated_at]},
        conflict_target: [:account_id, :device_id]
      )

      {:ok, secret}
    else
      {:error, :invalid_pin}
    end
  end

  @doc """
  Checks a PIN. The right one returns the device's secret and resets the
  count of wrong ones; a wrong one counts, and the last allowed wrong one
  deletes the secret for good.
  """
  @spec check_pin(integer(), String.t(), String.t()) ::
          {:ok, binary()} | {:error, :no_pin | :pin_locked | {:wrong_pin, pos_integer()}}
  def check_pin(account_id, device_id, pin) when is_binary(pin) and is_binary(device_id) do
    # FOR UPDATE: two guesses sent at once wait for each other here, so each
    # one sees the other's count and they cannot both slip under the limit.
    # A wrong PIN is not a rollback: its count must be saved.
    {:ok, result} =
      Repo.transaction(fn ->
        query =
          from p in DevicePin,
            where: p.account_id == ^account_id and p.device_id == ^device_id,
            lock: "FOR UPDATE"

        case Repo.one(query) do
          nil -> {:error, :no_pin}
          device -> answer(device, Password.valid?(pin, device.pin_hash))
        end
      end)

    result
  end

  def check_pin(_account_id, _device_id, _pin), do: {:error, :no_pin}

  defp answer(device, true) do
    if device.failed_attempts > 0, do: update_attempts(device, 0)
    {:ok, device.secret}
  end

  defp answer(device, false) do
    attempts = device.failed_attempts + 1

    if attempts >= @max_attempts do
      Repo.delete!(device)
      {:error, :pin_locked}
    else
      update_attempts(device, attempts)
      {:error, {:wrong_pin, @max_attempts - attempts}}
    end
  end

  defp update_attempts(device, attempts) do
    device |> Ecto.Changeset.change(failed_attempts: attempts) |> Repo.update!()
  end

  @doc "Removes a device's PIN, as when the person forgets the device."
  @spec forget(integer(), String.t()) :: :ok
  def forget(account_id, device_id) do
    Repo.delete_all(
      from p in DevicePin, where: p.account_id == ^account_id and p.device_id == ^device_id
    )

    :ok
  end

  defp valid_pin?(pin), do: is_binary(pin) and pin =~ ~r/\A\d{6}\z/
  defp valid_device?(id), do: is_binary(id) and byte_size(id) in 16..64
end
