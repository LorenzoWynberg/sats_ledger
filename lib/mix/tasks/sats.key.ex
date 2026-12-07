defmodule Mix.Tasks.Sats.Key do
  @shortdoc "Creates or revokes API keys"
  @moduledoc """
  Creates or revokes API keys. A new key is printed once and never stored.

      mix sats.key admin "lorenzo"            # an admin key
      mix sats.key account 2 "alice's agent"  # a key that acts for account 2
      mix sats.key revoke 7                   # revoke key 7
  """
  use Mix.Task

  alias SatsLedger.Auth

  @requirements ["app.start"]

  @impl true
  def run(["admin", name]), do: print(Auth.create_key(name, nil))

  def run(["account", account_id, name]) do
    print(Auth.create_key(name, String.to_integer(account_id)))
  end

  def run(["revoke", id]) do
    case Auth.revoke_key(String.to_integer(id)) do
      :ok -> Mix.shell().info("Revoked key #{id}.")
      {:error, :not_found} -> Mix.raise("No live key with id #{id}.")
    end
  end

  def run(_args), do: Mix.raise("Usage:\n\n" <> @moduledoc)

  defp print({:ok, token, key}) do
    who = if key.account_id, do: "account #{key.account_id}", else: "admin"

    Mix.shell().info("""
    Created key #{key.id} (#{who}): #{key.name}

        #{token}

    Copy it now: it is not stored and cannot be shown again.
    """)
  end

  defp print({:error, reason}), do: Mix.raise("Could not create the key: #{reason}")
end
