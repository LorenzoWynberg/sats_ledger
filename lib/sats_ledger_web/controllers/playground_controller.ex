defmodule SatsLedgerWeb.PlaygroundController do
  use SatsLedgerWeb, :controller

  # The page is a plain HTML file with its own JavaScript; there are no
  # templates in this app, so it is sent as a file. `app_dir` finds `priv/`
  # both in development and in a release.
  def index(conn, _params) do
    conn
    |> put_resp_content_type("text/html")
    |> send_file(200, Application.app_dir(:sats_ledger, "priv/playground/index.html"))
  end
end
