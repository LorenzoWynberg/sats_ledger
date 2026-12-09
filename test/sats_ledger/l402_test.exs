defmodule SatsLedger.L402Test do
  # Not async: SatsLedger.FakeNode is one named process shared by the test.
  use SatsLedger.DataCase, async: false

  import SatsLedger.LedgerFixtures

  alias SatsLedger.{FakeNode, Ledger, Lightning, L402}
  alias SatsLedger.Lightning.Payment

  doctest SatsLedger.L402

  @url "http://seller.test/btc"
  @invoice "lnbcrt1u1pseller"
  @macaroon "AgEEbHNhdAJCAAA"
  @hash "a1b2c3d4e5f60718293a4b5c6d7e8f90a1b2c3d4e5f60718293a4b5c6d7e8f90"
  @preimage "00ff00ff00ff00ff00ff00ff00ff00ff00ff00ff00ff00ff00ff00ff00ff00ff"
  @paid {:succeeded, %{preimage: @preimage, fee_msat: 1_500}}

  setup do
    external = external_account_fixture()
    ln = lightning_account_fixture()
    agent_account = account_fixture(%{name: "agent owner"})
    fund(external, agent_account, 10_000)
    key = lightning_key_fixture(agent_account, 5_000)

    %{a: agent_account, ln: ln, key: key}
  end

  defp invoice(overrides \\ %{}) do
    Enum.into(overrides, %{
      payment_hash: @hash,
      amount_msat: 100_000,
      expires_at: DateTime.add(DateTime.utc_now(), 3600),
      destination: "02seller"
    })
  end

  defp start_node(opts \\ []) do
    FakeNode.start(Keyword.merge([invoices: %{@invoice => invoice()}, pay: @paid], opts))
  end

  # A seller behind Aperture: an unpaid request gets a 402 with both the LSAT
  # and the L402 challenge; a request with the right token gets the data.
  defp seller(paid_response \\ &Req.Test.json(&1, %{"price" => 100_000})) do
    Req.Test.stub(L402, fn conn ->
      case Plug.Conn.get_req_header(conn, "authorization") do
        ["L402 " <> _token] -> paid_response.(conn)
        [] -> challenge(conn)
      end
    end)
  end

  defp challenge(conn, invoice \\ @invoice) do
    conn
    |> Plug.Conn.put_resp_header(
      "www-authenticate",
      ~s(LSAT macaroon="#{@macaroon}", invoice="#{invoice}")
    )
    |> Plug.Conn.prepend_resp_headers([
      {"www-authenticate", ~s(L402 macaroon="#{@macaroon}", invoice="#{invoice}")}
    ])
    |> Plug.Conn.send_resp(402, "Payment Required")
  end

  defp payment_rows, do: Repo.aggregate(Payment, :count)

  # Nothing was debited and nothing was paid.
  defp assert_untouched(a) do
    assert Ledger.balance(a.id) == 10_000
    assert payment_rows() == 0
    assert FakeNode.calls() == []
    assert Ledger.entries_total() == 0
  end

  describe "parse_challenge/1" do
    test "reads the L402 scheme" do
      assert L402.parse_challenge(~s(L402 macaroon="AgEE", invoice="lnbcrt1")) ==
               {:ok, %{macaroon: "AgEE", invoice: "lnbcrt1"}}
    end

    test "reads the older LSAT scheme" do
      assert L402.parse_challenge(~s(LSAT macaroon="AgEE", invoice="lnbcrt1")) ==
               {:ok, %{macaroon: "AgEE", invoice: "lnbcrt1"}}
    end

    test "fields in any order and spacing" do
      assert L402.parse_challenge(~s(l402   invoice = "lnbcrt1",macaroon="AgEE=")) ==
               {:ok, %{macaroon: "AgEE=", invoice: "lnbcrt1"}}
    end

    test "garbage, another scheme or a missing field is an error" do
      assert L402.parse_challenge("garbage") == :error
      assert L402.parse_challenge(~s(Bearer macaroon="AgEE", invoice="lnbcrt1")) == :error
      assert L402.parse_challenge(~s(L402 macaroon="AgEE")) == :error
      assert L402.parse_challenge(~s(L402 invoice="lnbcrt1")) == :error
    end
  end

  describe "fetch/4" do
    test "pays the challenge and returns the paid response", %{a: a, ln: ln, key: key} do
      start_node()

      seller(fn conn ->
        assert Plug.Conn.get_req_header(conn, "authorization") == [
                 "L402 #{@macaroon}:#{@preimage}"
               ]

        Req.Test.json(conn, %{"price" => 100_000})
      end)

      assert {:ok,
              %{
                status: 200,
                body: %{"price" => 100_000},
                paid_sat: 100,
                fee_sat: 2,
                payment: :succeeded
              }} =
               L402.fetch(key, @url, 200, "call-1")

      # Fee budget is max(10, 1%) = 10; the fee was 1.5 sats, kept as 2.
      assert FakeNode.calls() == [{@invoice, 10}]
      assert Ledger.balance(a.id) == 10_000 - 102
      assert Ledger.balance(ln.id) == 102
      assert Ledger.entries_total() == 0

      assert %Payment{status: "succeeded", macaroon: @macaroon, preimage: @preimage} =
               Lightning.get(key.id, "call-1")
    end

    test "a response that is not a 402 is returned as it is, nothing paid", %{a: a, key: key} do
      start_node()
      Req.Test.stub(L402, &Req.Test.json(&1, %{"free" => true}))

      assert {:ok,
              %{status: 200, body: %{"free" => true}, paid_sat: 0, fee_sat: 0, payment: :none}} =
               L402.fetch(key, @url, 200, "call-1")

      assert_untouched(a)
    end

    test "a host that is not allowed is refused before any request", %{a: a, key: key} do
      start_node()
      Req.Test.stub(L402, fn _conn -> flunk("no request should be made") end)

      assert L402.fetch(key, "http://localhost:4000/api", 200, "k1") ==
               {:error, :host_not_allowed}

      assert L402.fetch(key, "http://seller.test:8080/btc", 200, "k2") ==
               {:error, :host_not_allowed}

      assert L402.fetch(key, "file:///etc/passwd", 200, "k3") == {:error, :host_not_allowed}
      assert_untouched(a)
    end

    test "a 402 without a parsable challenge is :not_l402", %{a: a, key: key} do
      start_node()

      Req.Test.stub(L402, fn conn ->
        conn
        |> Plug.Conn.put_resp_header("www-authenticate", ~s(L402 macaroon="#{@macaroon}"))
        |> Plug.Conn.send_resp(402, "pay me")
      end)

      assert L402.fetch(key, @url, 200, "call-1") == {:error, :not_l402}
      assert_untouched(a)
    end

    test "a 429 from the seller is :rate_limited, nothing paid", %{a: a, key: key} do
      start_node()

      Req.Test.stub(L402, fn conn ->
        conn
        |> Plug.Conn.put_resp_header("retry-after", "1")
        |> Plug.Conn.send_resp(429, "slow down")
      end)

      assert L402.fetch(key, @url, 200, "call-1") == {:error, :rate_limited}
      assert_untouched(a)
    end

    for {name, invoice_overrides, max_sats, error} <- [
          {"an amountless invoice", %{amount_msat: 0}, 200, :amountless_invoice},
          {"an invoice for part of a sat", %{amount_msat: 100_500}, 200, :sub_sat_invoice},
          {"an invoice expiring within 30 s", %{expires_at: :soon}, 200, :invoice_expired},
          {"amount + fee budget over max_sats", %{}, 109, :over_max_sats}
        ] do
      test "#{name} is refused before any debit", %{a: a, key: key} do
        overrides =
          case unquote(Macro.escape(invoice_overrides)) do
            %{expires_at: :soon} -> %{expires_at: DateTime.add(DateTime.utc_now(), 20)}
            other -> other
          end

        start_node(invoices: %{@invoice => invoice(overrides)})
        seller()

        assert L402.fetch(key, @url, unquote(max_sats), "call-1") == {:error, unquote(error)}
        assert_untouched(a)
      end
    end

    test "the ledger's refusal (over the Lightning limit) pays nothing", %{a: a, key: key} do
      start_node(invoices: %{@invoice => invoice(%{amount_msat: 5_000_000})})
      seller()

      assert L402.fetch(key, @url, 10_000, "call-1") == {:error, :lightning_daily_limit_exceeded}
      assert Ledger.balance(a.id) == 10_000
      assert FakeNode.calls() == []
      assert Ledger.entries_total() == 0
    end

    test "a retry with the same key after success re-fetches with the token, no second payment",
         %{a: a, key: key} do
      start_node()
      seller()

      assert {:ok, %{payment: :succeeded}} = L402.fetch(key, @url, 200, "call-1")

      assert {:ok, %{status: 200, paid_sat: 100, fee_sat: 2, payment: :succeeded}} =
               L402.fetch(key, @url, 200, "call-1")

      assert length(FakeNode.calls()) == 1
      assert Ledger.balance(a.id) == 10_000 - 102
    end

    test "the same key for a different URL is :idempotency_conflict, nothing paid",
         %{a: a, key: key} do
      start_node()
      seller()

      assert {:ok, %{payment: :succeeded}} = L402.fetch(key, @url, 200, "call-1")

      assert L402.fetch(key, "http://seller.test/other", 200, "call-1") ==
               {:error, :idempotency_conflict}

      assert length(FakeNode.calls()) == 1
      assert Ledger.balance(a.id) == 10_000 - 102
    end

    test "a seller that 402s again after payment gives the token back, no second payment",
         %{a: a, key: key} do
      start_node()
      seller(&challenge(&1, "lnbcrt1u1psecond"))

      assert L402.fetch(key, @url, 200, "call-1") ==
               {:error,
                %{reason: :seller_rejected, status: 402, macaroon: @macaroon, preimage: @preimage}}

      assert length(FakeNode.calls()) == 1
      assert Ledger.balance(a.id) == 10_000 - 102
      assert Ledger.entries_total() == 0
    end

    test "a seller failing with a 5xx after payment gives the token back", %{key: key} do
      start_node()
      seller(&Plug.Conn.send_resp(&1, 503, "down"))

      assert {:error, %{reason: :seller_rejected, status: 503, preimage: @preimage}} =
               L402.fetch(key, @url, 200, "call-1")
    end

    test "an unreachable node leaves the payment pending, debited, not refunded",
         %{a: a, key: key} do
      start_node(pay: {:error, :unreachable})
      seller()

      assert L402.fetch(key, @url, 200, "call-1") == {:error, :payment_pending}
      assert %Payment{status: "pending"} = Lightning.get(key.id, "call-1")
      assert Ledger.balance(a.id) == 10_000 - 110

      # A retry with the same key does not pay again while it is pending.
      assert L402.fetch(key, @url, 200, "call-1") == {:error, :payment_pending}
      assert length(FakeNode.calls()) == 1
    end

    test "an in-flight payment is pending too", %{key: key} do
      start_node(pay: :in_flight)
      seller()

      assert L402.fetch(key, @url, 200, "call-1") == {:error, :payment_pending}
      assert %Payment{status: "pending"} = Lightning.get(key.id, "call-1")
    end

    test "a failed payment is refunded in full and reported, also on retry", %{a: a, key: key} do
      start_node(pay: {:failed, "FAILURE_REASON_NO_ROUTE"})
      seller()

      failed = {:error, %{reason: :payment_failed, detail: "FAILURE_REASON_NO_ROUTE"}}
      assert L402.fetch(key, @url, 200, "call-1") == failed
      assert L402.fetch(key, @url, 200, "call-1") == failed

      assert length(FakeNode.calls()) == 1
      assert Ledger.balance(a.id) == 10_000
      assert Ledger.entries_total() == 0
    end
  end
end
