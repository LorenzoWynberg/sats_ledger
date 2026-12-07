defmodule SatsLedgerWeb.PlaygroundController do
  use SatsLedgerWeb, :controller

  # Two plain HTML pages with their own JavaScript; there are no templates in
  # this app, so each is sent as a file. `app_dir` finds `priv/` both in
  # development and in a release. Neither page holds any data: each asks for
  # a key and calls the JSON API with it.

  @doc "The wallet: one account, signed in with that account's key."
  def wallet(conn, _params), do: send_page(conn, "wallet.html")

  @doc "The admin console: every account, signed in with an admin key."
  def admin(conn, _params), do: send_page(conn, "admin.html")

  # The few files the pages load. Only these names are served, so a request
  # cannot reach any other file under priv/.
  @assets %{
    "bip39-english.txt" => "text/plain",
    "keys.js" => "text/javascript"
  }

  def asset(conn, %{"file" => file}) when is_map_key(@assets, file) do
    conn
    |> put_resp_content_type(@assets[file])
    |> send_file(200, Application.app_dir(:sats_ledger, Path.join("priv/playground", file)))
  end

  def asset(conn, _params), do: send_resp(conn, :not_found, "")

  defp send_page(conn, file) do
    conn
    |> put_resp_content_type("text/html")
    |> send_file(200, Application.app_dir(:sats_ledger, Path.join("priv/playground", file)))
  end
end
