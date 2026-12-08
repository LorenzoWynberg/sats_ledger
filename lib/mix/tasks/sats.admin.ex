defmodule Mix.Tasks.Sats.Admin do
  @shortdoc "Makes an account an admin, or takes it away"
  @moduledoc """
  Makes a wallet account an admin, by its tag. The person then gets an Admin
  tab in their own wallet: no separate key to paste. Run on the server, since
  someone has to make the first admin.

      mix sats.admin new "Lorenzo"         # a new admin account, with its setup link
      mix sats.admin lorenzo#8272          # make an existing account an admin
      mix sats.admin lorenzo#8272 --revoke # take it away
  """
  use Mix.Task

  alias SatsLedger.{Auth, Ledger}

  @requirements ["app.start"]

  @impl true
  # On a fresh install there is no admin to make the first account, so this
  # makes it, and prints the link to set up its wallet.
  def run(["new", name]) do
    with {:ok, account} <- Ledger.create_account(%{name: name}),
         {:ok, account} <- Auth.set_admin(account.tag, true),
         {:ok, code} <- Auth.new_setup_code(account.id) do
      Mix.shell().info("""
      Created #{account.name} (#{account.tag}), an admin. Open this link to set up the wallet:

          #{SatsLedgerWeb.FriendController.setup_url(code)}
      """)
    else
      {:error, reason} -> Mix.raise("Could not create the account: #{inspect(reason)}")
    end
  end

  def run([tag]), do: set(tag, true)
  def run([tag, "--revoke"]), do: set(tag, false)
  def run(_args), do: Mix.raise("Usage:\n\n" <> @moduledoc)

  defp set(tag, admin?) do
    case Auth.set_admin(tag, admin?) do
      {:ok, account} ->
        Mix.shell().info(
          "#{account.name} (#{account.tag}) is #{if admin?, do: "now", else: "no longer"} an admin."
        )

      {:error, :not_found} ->
        Mix.raise("No account has the tag #{tag}.")
    end
  end
end
