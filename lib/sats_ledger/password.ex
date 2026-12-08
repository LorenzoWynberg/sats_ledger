defmodule SatsLedger.Password do
  @moduledoc """
  Password hashing with PBKDF2-HMAC-SHA256 from Erlang's own `:crypto`, so no
  extra dependency. Each password gets a random 16-byte salt, and 600,000
  rounds (OWASP's figure for PBKDF2-SHA256) make every guess slow.

  A hash is stored as `"pbkdf2-sha256$<rounds>$<salt>$<hash>"`, so the round
  count can be raised later without breaking old hashes.
  """

  @default_rounds 600_000

  @doc "Hashes a password for storage."
  @spec hash(String.t()) :: String.t()
  def hash(password) do
    rounds = Application.get_env(:sats_ledger, :password_rounds, @default_rounds)
    salt = :crypto.strong_rand_bytes(16)

    Enum.join(
      ["pbkdf2-sha256", rounds, b64(salt), b64(derive(password, salt, rounds))],
      "$"
    )
  end

  @doc "Whether `password` matches the stored hash. Takes as long either way."
  @spec valid?(String.t(), String.t() | nil) :: boolean()
  def valid?(password, "pbkdf2-sha256$" <> rest) when is_binary(password) do
    with [rounds, salt, expected] <- String.split(rest, "$"),
         {rounds, ""} <- Integer.parse(rounds),
         {:ok, salt} <- Base.url_decode64(salt, padding: false),
         {:ok, expected} <- Base.url_decode64(expected, padding: false) do
      # A constant-time comparison, so timing does not leak how much matched.
      :crypto.hash_equals(derive(password, salt, rounds), expected)
    else
      _ -> false
    end
  end

  # No such account: still do the same work, so a quick "no" does not tell an
  # attacker which emails have accounts.
  def valid?(_password, _hash) do
    hash("dummy password")
    false
  end

  defp derive(password, salt, rounds),
    do: :crypto.pbkdf2_hmac(:sha256, password, salt, rounds, 32)

  defp b64(bytes), do: Base.url_encode64(bytes, padding: false)
end
