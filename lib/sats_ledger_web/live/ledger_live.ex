defmodule SatsLedgerWeb.LedgerLive do
  @moduledoc """
  The whole ledger, live, for admins: every account's balance, the latest
  transfers, and the check that all entries still sum to 0.

  A LiveView is a process on the server, one per open page. It renders HTML,
  keeps the page's state in `socket.assigns`, and over the websocket sends
  the browser only the parts of the HTML that changed. This one subscribes
  to the ledger's "ledger" topic, so a payment made anywhere (the wallet,
  curl, an agent) shows up here at once, with no polling.

  It also subscribes to the "lightning" topic, where `SatsLedger.Lightning`
  announces every change to a Lightning payment (pending, then succeeded or
  failed). The Lightning panel keeps the latest payments in its assigns and
  swaps in the new version of a row when one arrives, so a payment goes from
  pending to succeeded on screen without a reload.

  The filters live in the URL (`/ledger?account=5&type=payment&q=ana`), so
  a filtered view survives a reload and can be shared. Changing one
  "patches" the URL: LiveView updates the address bar and calls
  `handle_params/3` on this same process, with no page load.
  """
  use SatsLedgerWeb, :live_view

  alias SatsLedger.{Auth, Ledger, Lightning}
  alias SatsLedgerWeb.Session

  # The filters, all off. A module attribute is a compile-time constant, and
  # must be defined above its first use.
  @no_filters %{"q" => "", "account" => "", "type" => ""}

  # How many Lightning payments the panel shows.
  @lightning_rows 20

  # The page is rendered twice: once as plain HTML for the first request,
  # then again once the websocket connects (`connected?/1`). Only the
  # connected one can read the token the browser sends, so the first render
  # shows nothing but "Connecting".
  @impl true
  def mount(_params, _session, socket) do
    socket =
      assign(socket,
        state: :connecting,
        filters: @no_filters,
        filtered?: false,
        flash_ids: MapSet.new(),
        newest_id: 0,
        payments: [],
        key_names: %{},
        flash_payment_id: nil
      )

    if connected?(socket) do
      case admin(get_connect_params(socket)["token"]) do
        # handle_params/3 runs right after mount/3 and does the first load.
        :ok ->
          Ledger.subscribe()
          Lightning.subscribe()
          {:ok, socket |> assign(state: :live) |> load_payments()}

        {:error, state} ->
          {:ok, assign(socket, state: state)}
      end
    else
      {:ok, socket}
    end
  end

  # Runs after mount and on every URL patch. Only the three known filters
  # are kept, so anything else in the query string is ignored.
  @impl true
  def handle_params(params, _uri, socket) do
    filters = Map.merge(@no_filters, Map.take(params, Map.keys(@no_filters)))
    socket = assign(socket, filters: filters, filtered?: filters != @no_filters)

    if socket.assigns.state == :live do
      # A new filter is not news: nothing on the new list is highlighted.
      socket = load(socket)
      {:noreply, assign(socket, new_after: socket.assigns.newest_id, flash_ids: MapSet.new())}
    else
      {:noreply, socket}
    end
  end

  # A filter form changed. Each form sends only its own fields, so they are
  # merged into the current filters, then put in the URL.
  @impl true
  def handle_event("filter", params, socket) do
    filters = Map.merge(socket.assigns.filters, Map.take(params, Map.keys(@no_filters)))
    {:noreply, push_patch(socket, to: ledger_path(filters))}
  end

  defp ledger_path(filters) do
    case Map.reject(filters, fn {_key, value} -> value == "" end) do
      empty when map_size(empty) == 0 -> ~p"/ledger"
      set -> ~p"/ledger?#{set}"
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

  # A Lightning payment changed (it is sent after the change commits). The
  # message carries the whole row, so the panel is updated from it without
  # asking the database, except for a key name it has not seen yet.
  def handle_info({:lightning_payment, payment}, socket) do
    payments =
      [payment | Enum.reject(socket.assigns.payments, &(&1.id == payment.id))]
      # Ids only grow, so the highest id is the newest payment. Sorting puts a
      # row whose status changed back in its place instead of on top.
      |> Enum.sort_by(& &1.id, :desc)
      |> Enum.take(@lightning_rows)

    {:noreply,
     socket
     |> assign(payments: payments, flash_payment_id: payment.id)
     |> assign_key_names()}
  end

  defp drain_transfers do
    receive do
      {:transfer, transfer} -> [transfer | drain_transfers()]
    after
      0 -> []
    end
  end

  defp load(socket) do
    filters = socket.assigns.filters
    accounts = Ledger.list_accounts()
    transfers = Ledger.list_transfers(transfer_filters(filters) ++ [limit: 20])

    assign(socket,
      accounts: accounts,
      # Few enough accounts to search in memory; the database is not asked.
      shown_accounts:
        Enum.filter(accounts, fn {account, _balance} -> matches?(account, filters["q"]) end),
      names: Map.new(accounts, fn {account, _balance} -> {account.id, display_name(account)} end),
      account_id: parse_id(filters["account"]),
      transfers: transfers,
      # What people hold is what came in from outside: the external
      # account's balance, negated. The total of every entry must be 0.
      held: for({%{kind: "user"}, balance} <- accounts, reduce: 0, do: (sum -> sum + balance)),
      people: Enum.count(accounts, fn {account, _balance} -> account.kind == "user" end),
      # nil until the seeds have made the lightning account.
      lightning_balance:
        Enum.find_value(accounts, fn {account, balance} ->
          account.kind == "lightning" && balance
        end),
      total: Ledger.entries_total(),
      # Transfers newer than the newest one already shown get highlighted.
      new_after: socket.assigns.newest_id,
      newest_id: Enum.max([socket.assigns.newest_id | Enum.map(transfers, & &1.id)])
    )
  end

  defp load_payments(socket) do
    socket
    |> assign(payments: Lightning.recent(@lightning_rows), flash_payment_id: nil)
    |> assign_key_names()
  end

  # The panel names the agent key that paid; a payment row only has its id.
  defp assign_key_names(socket) do
    known = socket.assigns.key_names

    missing =
      for p <- socket.assigns.payments, not Map.has_key?(known, p.api_key_id), do: p.api_key_id

    if missing == [] do
      socket
    else
      assign(socket, key_names: Map.merge(known, Auth.key_names(Enum.uniq(missing))))
    end
  end

  defp transfer_filters(filters) do
    account = if id = parse_id(filters["account"]), do: [account_id: id], else: []

    type =
      case filters["type"] do
        "deposit" -> [type: :deposit]
        "payment" -> [type: :payment]
        "lightning" -> [type: :lightning]
        _ -> []
      end

    account ++ type
  end

  defp parse_id(value) do
    case Integer.parse(value) do
      {id, ""} -> id
      _ -> nil
    end
  end

  defp matches?(_account, ""), do: true

  defp matches?(account, q) do
    q = String.downcase(String.trim(q))

    Enum.any?(
      [display_name(account), account.tag || ""],
      &String.contains?(String.downcase(&1), q)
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
          <p class="sum">{sats(@held)}<small>sats</small></p>
          <p>held by {@people} {if @people == 1, do: "person", else: "people"}</p>
          <p :if={@total == 0} class="ok">
            <span class="live-dot"></span>Every balance, the outside world's included, adds up to 0. The ledger balances.
          </p>
          <p :if={@total != 0} class="broken">
            Every balance should add up to 0, and they add up to {sats(@total)}. Something wrote one side of a transfer.
          </p>
        </section>

        <div class="grid">
          <section class="card">
            <h2>Balances</h2>
            <form class="filters" id="balance-filters" phx-change="filter" phx-submit="filter">
              <input
                type="search"
                name="q"
                value={@filters["q"]}
                placeholder="Search a name or tag"
                aria-label="Search a name or tag"
                phx-debounce="200"
                autocomplete="off"
              />
            </form>
            <p :if={@shown_accounts == []} class="empty">No one matches.</p>
            <ul id="balances">
              <li
                :for={{account, balance} <- @shown_accounts}
                id={"account-#{account.id}"}
                class={[
                  MapSet.member?(@flash_ids, account.id) && "flash",
                  @account_id == account.id && "selected"
                ]}
              >
                <.link
                  patch={
                    ledger_path(%{
                      @filters
                      | "account" => if(@account_id == account.id, do: "", else: "#{account.id}")
                    })
                  }
                  class="row-link"
                  title="Show only this account's transfers"
                >
                  <span class="who">
                    {display_name(account)}
                    <small>{account.tag || about(account)}</small>
                  </span>
                  <span class={["num", balance < 0 && "neg"]}>{sats(balance)}</span>
                </.link>
              </li>
            </ul>
          </section>

          <section class="card">
            <div class="card-head">
              <h2>Latest transfers</h2>
              <.link :if={@filtered?} patch={~p"/ledger"}>
                Clear filters
              </.link>
            </div>
            <form class="filters" id="transfer-filters" phx-change="filter">
              <select name="account" aria-label="Whose transfers">
                <option value="">Everyone</option>
                <option
                  :for={{account, _balance} <- @accounts}
                  value={account.id}
                  selected={@account_id == account.id}
                >
                  {display_name(account)}{account.tag && " (#{account.tag})"}
                </option>
              </select>
              <select name="type" aria-label="Which kind">
                <option value="" selected={@filters["type"] == ""}>All kinds</option>
                <option value="payment" selected={@filters["type"] == "payment"}>Payments</option>
                <option value="deposit" selected={@filters["type"] == "deposit"}>Deposits</option>
                <option value="lightning" selected={@filters["type"] == "lightning"}>
                  Lightning
                </option>
              </select>
            </form>
            <p :if={@transfers == [] and not @filtered?} class="empty">
              No transfers yet.
            </p>
            <p :if={@transfers == [] and @filtered?} class="empty">
              No transfers match these filters.
            </p>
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

        <section class="card lightning" id="lightning">
          <div class="card-head">
            <h2>Lightning</h2>
            <p :if={@lightning_balance} class="who">
              <span class="num">{sats(@lightning_balance)}</span> sats paid out
            </p>
          </div>
          <p :if={@payments == []} class="empty">No Lightning payments yet.</p>
          <ul id="lightning-payments">
            <li
              :for={payment <- @payments}
              id={"payment-#{payment.id}"}
              class={payment.id == @flash_payment_id && "flash"}
            >
              <span class="who">
                {host(payment.url)}
                <small>
                  {@key_names[payment.api_key_id]} · {Calendar.strftime(
                    payment.inserted_at,
                    "%H:%M:%S"
                  )}
                </small>
              </span>
              <span class="paid">
                <span class="num">{sats(payment.amount_sat)}</span>
                <small>{fee(payment)}</small>
                <span class={["badge", payment.status]}>{payment.status}</span>
              </span>
            </li>
          </ul>
        </section>
      </div>
    </main>
    """
  end

  defp display_name(%{kind: "external"}), do: "Outside world"
  defp display_name(%{kind: "lightning"}), do: "Lightning network"
  defp display_name(account), do: account.name

  # The line under an account's name when it has no tag.
  defp about(%{kind: "external"}), do: "where deposits come from"
  defp about(%{kind: "lightning"}), do: "where agents' Lightning payments go"
  defp about(_account), do: nil

  defp host(url), do: URI.parse(url).host || url

  # The ledger keeps the real fee (rounded up to a sat) once a payment
  # succeeds; until then only the budget set aside for it is known.
  defp fee(%{fee_sat: fee}) when is_integer(fee), do: "fee #{sats(fee)}"
  defp fee(%{status: "failed"}), do: "refunded"
  defp fee(%{fee_budget_sat: budget}), do: "fee ≤ #{sats(budget)}"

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
