defmodule Mix.Tasks.Sats.Key do
  @shortdoc "Creates an admin key, or revokes a key"
  @moduledoc """
  Creates an admin key, or revokes any key. A new key is printed once and
  never stored. (Agent keys are made by each account's owner in their
  wallet, since each carries the owner's signature.)

      mix sats.key admin "lorenzo"   # an admin key
      mix sats.key revoke 7          # revoke key 7
  """
  use Mix.Task

  alias SatsLedger.Auth

  @requirements ["app.start"]

  @impl true
  def run(["admin", name]), do: print(Auth.create_admin_key(name))

  def run(["revoke", id]) do
    case Auth.revoke_key(String.to_integer(id)) do
      :ok -> Mix.shell().info("Revoked key #{id}.")
      {:error, :not_found} -> Mix.raise("No live key with id #{id}.")
    end
  end

  def run(_args), do: Mix.raise("Usage:\n\n" <> @moduledoc)

  defp print({:ok, token, key}) do
    Mix.shell().info("""
    Created admin key #{key.id}: #{key.name}

        #{token}

    Copy it now: it is not stored and cannot be shown again.
    """)
  end
end
