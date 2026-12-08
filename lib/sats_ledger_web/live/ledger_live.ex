defmodule SatsLedgerWeb.LedgerLive do
  @moduledoc """
  The whole ledger, live, for admins: every account's balance, the latest
  transfers, and the check that all entries still sum to 0.

  A LiveView is a process on the server, one per open page. It renders HTML,
  keeps the page's state in `socket.assigns`, and over the websocket sends
  the browser only the parts of the HTML that changed. This one subscribes
  to the ledger's "ledger" topic, so a payment made anywhere (the wallet,
  curl, an agent) shows up here at once, with no polling.
  """
  use SatsLedgerWeb, :live_view

  alias SatsLedger.{Auth, Ledger}
  alias SatsLedgerWeb.Session

  # The page is rendered twice: once as plain HTML for the first request,
  # then again once the websocket connects (`connected?/1`). Only the
  # connected one can read the token the browser sends, so the first render
  # shows nothing but "Connecting".
  @impl true
  def mount(_params, _session, socket) do
    socket = assign(socket, state: :connecting, flash_ids: MapSet.new(), newest_id: 0)

    if connected?(socket) do
      case admin(get_connect_params(socket)["token"]) do
        :ok ->
          Ledger.subscribe()
          {:ok, socket |> assign(state: :live) |> load()}

        {:error, state} ->
          {:ok, assign(socket, state: state)}
      end
    else
      {:ok, socket}
    end
  end

  defp admin(nil), do: {:error, :signed_out}

  defp admin(token) do
    with {:ok, principal} <- Session.verify(token),
         :ok <- Auth.authorize_admin(principal) do
      :ok
    else
      {:error, :unauthorized} -> {:error, :signed_out}
      {:error, :forbidden} -> {:error, :not_admin}
    end
  end

  # One message per transfer. A burst of payments queues many of them, so
  # first take every other transfer message already waiting in this
  # process's mailbox (`receive ... after 0` returns at once when none is
  # left), then read the database once for all of them.
  @impl true
  def handle_info({:transfer, transfer}, socket) do
    transfers = [transfer | drain_transfers()]

    touched =
      for t <- transfers, id <- [t.from_account_id, t.to_account_id], into: MapSet.new(), do: id

    {:noreply, socket |> load() |> assign(flash_ids: touched)}
  end

  defp drain_transfers do
    receive do
      {:transfer, transfer} -> [transfer | drain_transfers()]
    after
      0 -> []
    end
  end

  defp load(socket) do
    accounts = Ledger.list_accounts()
    transfers = Ledger.list_transfers(limit: 12)

    assign(socket,
      accounts: accounts,
      names: Map.new(accounts, fn {account, _balance} -> {account.id, display_name(account)} end),
      transfers: transfers,
      total: Ledger.entries_total(),
      # Transfers newer than the newest one already shown get highlighted.
      new_after: socket.assigns.newest_id,
      newest_id: Enum.max([socket.assigns.newest_id | Enum.map(transfers, & &1.id)])
    )
  end

  @impl true
  def render(assigns) do
    ~H"""
    <main class="wrap">
      <header class="top">
        <p class="brand">sats ledger <small>live</small></p>
        <a href="/#/admin">Back to the wallet</a>
      </header>

      <p :if={@state == :connecting} class="notice empty">Connecting…</p>
      <p :if={@state == :signed_out} class="notice">
        This page is for admins. <a href="/">Sign in to your wallet</a> first, then come back.
      </p>
      <p :if={@state == :not_admin} class="notice">
        This page is for admins, and your account isn't one.
      </p>

      <div :if={@state == :live}>
        <section class="check" id="check">
          <p class="sum">{sats(@total)}<small>sats</small></p>
          <p :if={@total == 0} class="ok">
            <span class="live-dot"></span>All entries sum to zero. The ledger balances.
          </p>
          <p :if={@total != 0} class="broken">
            All entries should sum to zero, and they don't. Something wrote one side of a transfer.
          </p>
        </section>

        <div class="grid">
          <section class="card">
            <h2>Balances</h2>
            <ul id="balances">
              <li
                :for={{account, balance} <- @accounts}
                id={"account-#{account.id}"}
                class={MapSet.member?(@flash_ids, account.id) && "flash"}
              >
                <span class="who">
                  {display_name(account)}
                  <small>{account.tag || "where deposits come from"}</small>
                </span>
                <span class={["num", balance < 0 && "neg"]}>{sats(balance)}</span>
              </li>
            </ul>
          </section>

          <section class="card">
            <h2>Latest transfers</h2>
            <p :if={@transfers == []} class="empty">No transfers yet.</p>
            <ul id="transfers">
              <li
                :for={transfer <- @transfers}
                id={"transfer-#{transfer.id}"}
                class={transfer.id > @new_after && @new_after > 0 && "flash"}
              >
                <span class="who">
                  {@names[transfer.from_account_id]} → {@names[transfer.to_account_id]}
                  <small>{Calendar.strftime(transfer.inserted_at, "%H:%M:%S")}</small>
                </span>
                <span class="num">{sats(transfer.amount)}</span>
              </li>
            </ul>
          </section>
        </div>
      </div>
    </main>
    """
  end

  defp display_name(%{kind: "external"}), do: "Outside world"
  defp display_name(account), do: account.name

  # 1234567 → "1,234,567"
  defp sats(amount) when amount < 0, do: "-" <> sats(-amount)

  defp sats(amount) do
    amount
    |> Integer.to_string()
    |> String.reverse()
    |> String.replace(~r/(\d{3})(?=\d)/, "\\1,")
    |> String.reverse()
  end
end
