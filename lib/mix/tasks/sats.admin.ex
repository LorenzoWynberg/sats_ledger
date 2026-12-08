defmodule Mix.Tasks.Sats.Admin do
  @shortdoc "Makes an account an admin, or takes it away"
  @moduledoc """
  Makes an account an admin, by its email or tag. The person then gets an
  Admin tab in their own wallet: no separate key to paste. Run on the
  server, since someone has to make the first admin: sign up in the wallet,
  then run this with your email.

      mix sats.admin you@example.com           # make an account an admin (email or tag)
      mix sats.admin you@example.com --revoke  # take it away
  """
  use Mix.Task

  alias SatsLedger.Auth

  @requirements ["app.start"]

  @impl true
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
        Mix.raise("No account has the email or tag #{tag}.")
    end
  end
end
