defmodule SatsLedgerWeb.Endpoint do
  use Phoenix.Endpoint, otp_app: :sats_ledger

  # The live ledger page (LiveView) keeps a websocket open at /live. Its
  # session is a signed cookie; the API itself uses no cookies at all.
  @session_options [
    store: :cookie,
    key: "_sats_ledger_key",
    signing_salt: "livepage",
    same_site: "Lax"
  ]

  socket "/live", Phoenix.LiveView.Socket,
    websocket: [connect_info: [session: @session_options]],
    longpoll: false

  # The two browser scripts LiveView needs, served straight from the deps,
  # since this app has no asset build.
  plug Plug.Static, at: "/vendor", from: {:phoenix, "priv/static"}, only: ~w(phoenix.min.js)

  plug Plug.Static,
    at: "/vendor",
    from: {:phoenix_live_view, "priv/static"},
    only: ~w(phoenix_live_view.min.js)

  # Code reloading can be explicitly enabled under the
  # :code_reloader configuration of your endpoint.
  if code_reloading? do
    plug Phoenix.CodeReloader
    plug Phoenix.Ecto.CheckRepoStatus, otp_app: :sats_ledger
  end

  plug Plug.RequestId
  plug Plug.Telemetry, event_prefix: [:phoenix, :endpoint]

  plug Plug.Parsers,
    parsers: [:urlencoded, :multipart, :json],
    pass: ["*/*"],
    json_decoder: Phoenix.json_library()

  plug Plug.Head
  plug Plug.Session, @session_options
  plug SatsLedgerWeb.Router
end
