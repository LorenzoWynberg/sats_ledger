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

# BTC/USD price poller: `interval` is milliseconds between fetches;
# `req_options` are merged into every Req request (tests use it to stub HTTP).
config :sats_ledger, SatsLedger.PriceServer,
  interval: 30_000,
  req_options: []

# Which process `GET /api/price` reads from. A test points this at its own
# PriceServer instance with `Application.put_env/3`.
config :sats_ledger, :price_server, SatsLedger.PriceServer

# Configure the endpoint
config :sats_ledger, SatsLedgerWeb.Endpoint,
  url: [host: "localhost"],
  adapter: Bandit.PhoenixAdapter,
  render_errors: [
    formats: [json: SatsLedgerWeb.ErrorJSON],
    layout: false
  ],
  pubsub_server: SatsLedger.PubSub,
  live_view: [signing_salt: "hGQoezdt"]

# Configure Elixir's Logger
config :logger, :default_formatter,
  format: "$time $metadata[$level] $message\n",
  metadata: [:request_id]

# Use Jason for JSON parsing in Phoenix
config :phoenix, :json_library, Jason

# Import environment specific config. This must remain at the bottom
# of this file so it overrides the configuration defined above.
import_config "#{config_env()}.exs"
