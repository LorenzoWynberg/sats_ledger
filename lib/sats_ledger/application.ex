defmodule SatsLedger.Application do
  # See https://elixir.hexdocs.pm/Application.html
  # for more information on OTP Applications
  @moduledoc false

  use Application

  @impl true
  def start(_type, _args) do
    children = [
      SatsLedgerWeb.Telemetry,
      SatsLedger.Repo,
      # Messages between processes by topic: a transfer announces itself on
      # "ledger", and every open live ledger page is subscribed to it.
      {Phoenix.PubSub, name: SatsLedger.PubSub},
      SatsLedger.PriceServer,
      # Settles Lightning payments left in doubt; it needs the Repo, so it
      # starts after it. `nil` (dropped below) when turned off.
      reconciler(),
      # Start to serve requests, typically the last entry
      SatsLedgerWeb.Endpoint
    ]

    # See https://elixir.hexdocs.pm/Supervisor.html
    # for other strategies and supported options
    opts = [strategy: :one_for_one, name: SatsLedger.Supervisor]
    Supervisor.start_link(Enum.reject(children, &is_nil/1), opts)
  end

  # Tests turn the reconciler off (config/test.exs) and call
  # `Reconciler.run_once/0` themselves, inside their database sandbox.
  defp reconciler do
    if Application.get_env(:sats_ledger, :start_reconciler, true),
      do: SatsLedger.Lightning.Reconciler
  end

  # Tell Phoenix to update the endpoint configuration
  # whenever the application is updated.
  @impl true
  def config_change(changed, _new, removed) do
    SatsLedgerWeb.Endpoint.config_change(changed, removed)
    :ok
  end
end
