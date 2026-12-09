defmodule SatsLedger.L402 do
  @moduledoc """
  An L402 client: fetches a URL that may cost sats, paying for it over
  Lightning from an agent's account.

  L402 is HTTP 402 Payment Required plus Lightning. The seller answers an
  unpaid request with a 402 whose `WWW-Authenticate` header carries a
  macaroon (a bearer token, not yet valid) and an invoice. Paying the invoice
  reveals its preimage, the proof of payment; the request is then sent again
  with `Authorization: L402 <macaroon>:<preimage>` and the seller lets it
  through.

  `fetch/4` runs that whole exchange. The money side (debit before paying,
  refund what was not spent) is `SatsLedger.Lightning`; the node that pays is
  `SatsLedger.Lightning.node/0`.

  Config (`config :sats_ledger, ...`):

    * `:l402_allowed_hosts` - the sellers that may be called, as `"host:port"`
    * `SatsLedger.L402, req_options:` - extra `Req` options; tests put a
      `Req.Test` plug here
  """

  alias SatsLedger.Auth.ApiKey
  alias SatsLedger.Lightning
  alias SatsLedger.Lightning.Payment

  # An invoice that expires within this many seconds is refused: it could
  # expire while the payment is still being routed.
  @expiry_margin_seconds 30

  @type result ::
          {:ok,
           %{
             status: integer(),
             body: term(),
             paid_sat: non_neg_integer(),
             fee_sat: non_neg_integer(),
             payment: :none | :succeeded
           }}
          | {:error, atom() | map()}

  @doc """
  Parses one `WWW-Authenticate` header value of the `L402` scheme or the
  older `LSAT` one, with `macaroon="..."` and `invoice="..."` in any order.

      iex> SatsLedger.L402.parse_challenge(~s(L402 macaroon="AgEE", invoice="lnbcrt1"))
      {:ok, %{macaroon: "AgEE", invoice: "lnbcrt1"}}

      iex> SatsLedger.L402.parse_challenge("Basic realm=\\"x\\"")
      :error
  """
  @spec parse_challenge(String.t()) ::
          {:ok, %{macaroon: String.t(), invoice: String.t()}} | :error
  def parse_challenge(header) when is_binary(header) do
    with [_, params] <- Regex.run(~r/\A\s*(?:L402|LSAT)\s+(.+)\z/is, header),
         [_, macaroon] <- Regex.run(~r/(?:\A|[\s,])macaroon\s*=\s*"([^"]+)"/i, params),
         [_, invoice] <- Regex.run(~r/(?:\A|[\s,])invoice\s*=\s*"([^"]+)"/i, params) do
      {:ok, %{macaroon: macaroon, invoice: invoice}}
    else
      _ -> :error
    end
  end

  @doc """
  GETs `url` for the agent holding `key`, paying its L402 challenge if it has
  one, and spending at most `max_sats` (invoice amount plus fee budget).

  `idempotency_key` makes the call safe to retry: the seller hands out a new
  invoice on every unpaid request, so only this key stops a retry from paying
  twice. A call with a key that already paid re-fetches with the stored
  token; one whose payment has no answer yet gets `:payment_pending`.

  Every refusal (`:host_not_allowed`, `:not_l402`, `:amountless_invoice`,
  `:sub_sat_invoice`, `:invoice_expired`, `:over_max_sats`, `:rate_limited`,
  and the ledger's own, like `:lightning_daily_limit_exceeded`) happens
  before anything is debited or paid.

  After paying, a seller that still refuses (402 again, or a 5xx) or cannot
  be reached gives `{:error, %{reason: ..., macaroon: m, preimage: p}}`: the
  agent paid, and that token lets it retry without paying again.
  """
  @spec fetch(ApiKey.t(), String.t(), pos_integer(), String.t()) :: result()
  def fetch(%ApiKey{} = key, url, max_sats, idempotency_key) do
    cond do
      not allowed_host?(url) -> {:error, :host_not_allowed}
      payment = Lightning.get(key.id, idempotency_key) -> replay(payment, url)
      true -> fetch_unpaid(key, url, max_sats, idempotency_key)
    end
  end

  # Only http(s) URLs whose "host:port" is on the allow-list. URI.parse fills
  # in the scheme's default port, so "http://seller.test/x" is "seller.test:80".
  defp allowed_host?(url) do
    case URI.parse(url) do
      %URI{scheme: scheme, host: host, port: port}
      when scheme in ["http", "https"] and is_binary(host) and host != "" ->
        "#{String.downcase(host)}:#{port}" in Application.get_env(
          :sats_ledger,
          :l402_allowed_hosts,
          []
        )

      _ ->
        false
    end
  end

  # This idempotency key has been used before. Never pay again: answer from
  # the payment that is already there.
  defp replay(%Payment{url: stored}, url) when stored != url, do: {:error, :idempotency_conflict}
  defp replay(%Payment{status: "succeeded"} = payment, url), do: fetch_paid(payment, url)

  defp replay(%Payment{status: "failed"} = payment, _url),
    do: {:error, %{reason: :payment_failed, detail: payment.failure_reason}}

  defp replay(%Payment{}, _url), do: {:error, :payment_pending}

  defp fetch_unpaid(key, url, max_sats, idempotency_key) do
    case get(url, []) do
      {:ok, %Req.Response{status: 402} = response} ->
        pay_challenge(key, url, max_sats, idempotency_key, response)

      # The seller (Aperture) limits unpaid requests per client; nothing to pay.
      {:ok, %Req.Response{status: 429}} ->
        {:error, :rate_limited}

      {:ok, response} ->
        {:ok,
         %{status: response.status, body: response.body, paid_sat: 0, fee_sat: 0, payment: :none}}

      {:error, _transport_error} ->
        {:error, :seller_unreachable}
    end
  end

  # Every check here runs before `Lightning.reserve/2`, the first step that
  # moves sats, so a refusal leaves the ledger untouched.
  defp pay_challenge(key, url, max_sats, idempotency_key, response) do
    node = Lightning.node()

    with {:ok, challenge} <- challenge(response),
         {:ok, invoice} <- decode(node, challenge.invoice),
         {:ok, amount_sat} <- whole_sats(invoice.amount_msat),
         :ok <- not_expiring(invoice.expires_at),
         fee_budget_sat = fee_budget(amount_sat),
         :ok <- within_max(amount_sat + fee_budget_sat, max_sats) do
      attrs = %{
        idempotency_key: idempotency_key,
        url: url,
        macaroon: challenge.macaroon,
        payment_request: challenge.invoice,
        payment_hash: invoice.payment_hash,
        amount_sat: amount_sat,
        fee_budget_sat: fee_budget_sat
      }

      case Lightning.reserve(key, attrs) do
        {:ok, payment} -> pay(node, payment, url)
        # Another call with the same idempotency key reserved first.
        {:existing, payment} -> replay(payment, url)
        {:error, reason} -> {:error, reason}
      end
    end
  end

  # Aperture sends two WWW-Authenticate headers, one `LSAT ...` (the old name)
  # and one `L402 ...`. The L402 one is preferred; either works.
  defp challenge(response) do
    {l402, others} =
      response
      |> Req.Response.get_header("www-authenticate")
      |> Enum.split_with(&String.match?(&1, ~r/\A\s*L402\s/i))

    Enum.find_value(l402 ++ others, {:error, :not_l402}, fn header ->
      case parse_challenge(header) do
        {:ok, challenge} -> {:ok, challenge}
        :error -> nil
      end
    end)
  end

  defp decode(node, payment_request) do
    case node.decode(payment_request) do
      {:ok, invoice} -> {:ok, invoice}
      {:error, _reason} -> {:error, :invalid_invoice}
    end
  end

  # The ledger holds whole sats, so an invoice for a fraction of one is refused.
  defp whole_sats(0), do: {:error, :amountless_invoice}
  defp whole_sats(msat) when rem(msat, 1000) != 0, do: {:error, :sub_sat_invoice}
  defp whole_sats(msat), do: {:ok, div(msat, 1000)}

  defp not_expiring(expires_at) do
    if DateTime.diff(expires_at, DateTime.utc_now()) > @expiry_margin_seconds,
      do: :ok,
      else: {:error, :invoice_expired}
  end

  # The most we let the node spend on routing fees: 1% of the amount, at least
  # 10 sats (small payments still need a few sats to route). Integer ceiling of
  # amount / 100, without floats.
  defp fee_budget(amount_sat), do: max(10, div(amount_sat + 99, 100))

  defp within_max(total, max_sats) when total <= max_sats, do: :ok
  defp within_max(_total, _max_sats), do: {:error, :over_max_sats}

  # The account has been debited; now the node pays. Anything but a final
  # answer leaves the payment pending: the sats may or may not have left, so
  # refunding now could give back sats that were in fact paid. The reconciler
  # asks the node later and settles it.
  defp pay(node, payment, url) do
    case node.pay(payment.payment_request, payment.fee_budget_sat) do
      {:ok, :in_flight} ->
        {:error, :payment_pending}

      {:ok, outcome} ->
        {:ok, settled} = Lightning.settle(payment, outcome)
        replay(settled, url)

      {:error, _unreachable_or_unknown} ->
        {:error, :payment_pending}
    end
  end

  # Paid: send the request again with the token.
  defp fetch_paid(payment, url) do
    token = "L402 #{payment.macaroon}:#{payment.preimage}"
    proof = %{macaroon: payment.macaroon, preimage: payment.preimage}

    case get(url, [{"authorization", token}]) do
      {:ok, %Req.Response{status: status}} when status == 402 or status >= 500 ->
        {:error, Map.merge(proof, %{reason: :seller_rejected, status: status})}

      {:ok, response} ->
        {:ok,
         %{
           status: response.status,
           body: response.body,
           paid_sat: payment.amount_sat,
           fee_sat: payment.fee_sat,
           payment: :succeeded
         }}

      {:error, _transport_error} ->
        {:error, Map.put(proof, :reason, :seller_unreachable)}
    end
  end

  defp get(url, headers) do
    [
      url: url,
      headers: headers,
      # Never resend on our own, and never follow a redirect: it could lead
      # to a host that is not on the allow-list.
      retry: false,
      redirect: false
    ]
    |> Keyword.merge(Application.get_env(:sats_ledger, __MODULE__)[:req_options] || [])
    |> Req.get()
  end
end
