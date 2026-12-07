defmodule SatsLedger.Repo do
  use Ecto.Repo,
    otp_app: :sats_ledger,
    adapter: Ecto.Adapters.Postgres
end
