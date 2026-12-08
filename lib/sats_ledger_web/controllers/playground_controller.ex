defmodule SatsLedgerWeb.PlaygroundController do
  use SatsLedgerWeb, :controller

  # One plain HTML page with its own JavaScript; there are no templates in
  # this app, so it is sent as a file. `app_dir` finds `priv/` both in
  # development and in a release. The page holds no data: it signs in with
  # the person's wallet key and calls the JSON API.

  @doc "The wallet. An admin's wallet also has the admin tab."
  def wallet(conn, _params), do: send_page(conn, "wallet.html")

  @doc "Admin is a tab in an admin's own wallet now; the old address leads there."
  def admin(conn, _params), do: redirect(conn, to: "/#/admin")

  # The few files the pages load. Only these names are served, so a request
  # cannot reach any other file under priv/.
  @assets %{
    "bip39-english.txt" => "text/plain",
    "keys.js" => "text/javascript",
    "unlock.js" => "text/javascript"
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
