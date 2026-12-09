# This file is responsible for configuring your application
# and its dependencies with the aid of the Config module.
#
# This configuration file is loaded before any dependency and
# is restricted to this project.

# General application configuration
import Config

config :sats_ledger,
  ecto_repos: [SatsLedger.Repo],
  generators: [timestamp_type: :utc_datetime]

# BTC/USD price poller: `req_options` are merged into every Req request (tests
# use it to stub HTTP). The poll interval defaults in PriceServer itself.
config :sats_ledger, SatsLedger.PriceServer, req_options: []

# Which process `GET /api/price` reads from. A test points this at its own
# PriceServer instance with `Application.put_env/3`.
config :sats_ledger, :price_server, SatsLedger.PriceServer

# The Lightning node payments go through (a SatsLedger.Lightning.Node behaviour).
# Its URL, macaroon and TLS certificate are read from the environment in runtime.exs.
config :sats_ledger, :lightning_node, SatsLedger.Lightning.LND
config :sats_ledger, SatsLedger.Lightning.LND, req_options: []

# L402 client (SatsLedger.L402). `req_options` are merged into every request to
# a seller (tests use it to stub HTTP). Only sellers whose "host:port" is on
# the allow-list can be called, so an agent can neither point the server at an
# internal address nor pay a seller nobody approved. Empty: nobody.
config :sats_ledger, SatsLedger.L402, req_options: []
config :sats_ledger, :l402_allowed_hosts, []

# Configure the endpoint
config :sats_ledger, SatsLedgerWeb.Endpoint,
  url: [host: "localhost"],
  adapter: Bandit.PhoenixAdapter,
  render_errors: [
    formats: [json: SatsLedgerWeb.ErrorJSON],
    layout: false
  ],
  pubsub_server: SatsLedger.PubSub,
  live_view: [signing_salt: "ledgerlive"]

# Configure Elixir's Logger
config :logger, :default_formatter,
  format: "$time $metadata[$level] $message\n",
  metadata: [:request_id]

# Use Jason for JSON parsing in Phoenix
config :phoenix, :json_library, Jason

# Import environment specific config. This must remain at the bottom
# of this file so it overrides the configuration defined above.
import_config "#{config_env()}.exs"
