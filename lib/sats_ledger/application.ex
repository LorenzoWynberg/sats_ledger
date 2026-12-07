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
      SatsLedger.PriceServer,
      {DNSCluster, query: Application.get_env(:sats_ledger, :dns_cluster_query) || :ignore},
      {Phoenix.PubSub, name: SatsLedger.PubSub},
      # Start a worker by calling: SatsLedger.Worker.start_link(arg)
      # {SatsLedger.Worker, arg},
      # Start to serve requests, typically the last entry
      SatsLedgerWeb.Endpoint
    ]

    # See https://elixir.hexdocs.pm/Supervisor.html
    # for other strategies and supported options
    opts = [strategy: :one_for_one, name: SatsLedger.Supervisor]
    Supervisor.start_link(children, opts)
  end

  # Tell Phoenix to update the endpoint configuration
  # whenever the application is updated.
  @impl true
  def config_change(changed, _new, removed) do
    SatsLedgerWeb.Endpoint.config_change(changed, removed)
    :ok
  end
end
