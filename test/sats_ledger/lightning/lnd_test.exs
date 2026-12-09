defmodule SatsLedger.Lightning.LNDTest do
  # Async is safe: Req.Test stubs are owned by this test process, and the
  # client runs in it (no other process makes the HTTP calls).
  use ExUnit.Case, async: true

  alias SatsLedger.Lightning.LND

  @hash "a1b2c3d4e5f60718293a4b5c6d7e8f90a1b2c3d4e5f60718293a4b5c6d7e8f90"
  @preimage "00ff00ff00ff00ff00ff00ff00ff00ff00ff00ff00ff00ff00ff00ff00ff00ff"

  defp stub(fun), do: Req.Test.stub(LND, fun)

  # LND streams one JSON object per line.
  defp send_lines(conn, objects) do
    body = Enum.map_join(objects, "\n", &Jason.encode!/1) <> "\n"

    conn
    |> Plug.Conn.put_resp_content_type("application/json")
    |> Plug.Conn.send_resp(200, body)
  end

  describe "decode/1" do
    test "maps LND's fields and computes when the invoice expires" do
      stub(fn conn ->
        assert conn.method == "GET"
        assert conn.request_path == "/v1/payreq/lnbcrt1000n1test"
        assert Plug.Conn.get_req_header(conn, "grpc-metadata-macaroon") == ["0201036c6e64"]

        Req.Test.json(conn, %{
          "destination" => "02abcdef",
          "payment_hash" => String.upcase(@hash),
          "num_satoshis" => "100",
          "num_msat" => "100000",
          "timestamp" => "1765000000",
          "expiry" => "3600"
        })
      end)

      assert LND.decode("lnbcrt1000n1test") ==
               {:ok,
                %{
                  payment_hash: @hash,
                  amount_msat: 100_000,
                  expires_at: DateTime.from_unix!(1_765_003_600),
                  destination: "02abcdef"
                }}
    end

    test "an invoice LND cannot parse is an error with LND's message" do
      stub(fn conn ->
        conn
        |> Plug.Conn.put_resp_content_type("application/json")
        |> Plug.Conn.send_resp(500, ~s({"code":2,"message":"invalid index of 1","details":[]}))
      end)

      assert LND.decode("garbage") == {:error, {:lnd, "invalid index of 1"}}
    end
  end

  describe "pay/2" do
    test "reads the stream to its last line: SUCCEEDED gives the preimage and fee" do
      stub(fn conn ->
        {:ok, body, conn} = Plug.Conn.read_body(conn)

        assert conn.method == "POST"
        assert conn.request_path == "/v2/router/send"

        assert Jason.decode!(body) == %{
                 "payment_request" => "lnbcrt1000n1test",
                 "fee_limit_sat" => 10,
                 "timeout_seconds" => 30,
                 "no_inflight_updates" => true
               }

        send_lines(conn, [
          %{"result" => %{"payment_hash" => @hash, "status" => "IN_FLIGHT"}},
          %{
            "result" => %{
              "payment_hash" => @hash,
              "status" => "SUCCEEDED",
              "payment_preimage" => @preimage,
              "fee_msat" => "1500",
              "failure_reason" => "FAILURE_REASON_NONE"
            }
          }
        ])
      end)

      assert LND.pay("lnbcrt1000n1test", 10) ==
               {:ok, {:succeeded, %{preimage: @preimage, fee_msat: 1500}}}
    end

    test "FAILED passes LND's failure reason through" do
      stub(fn conn ->
        send_lines(conn, [
          %{"result" => %{"status" => "FAILED", "failure_reason" => "FAILURE_REASON_NO_ROUTE"}}
        ])
      end)

      assert LND.pay("lnbcrt1000n1test", 10) == {:ok, {:failed, "FAILURE_REASON_NO_ROUTE"}}
    end

    test "an error line in the stream is an error with LND's message" do
      stub(fn conn ->
        send_lines(conn, [%{"error" => %{"code" => 6, "message" => "invoice is already paid"}}])
      end)

      assert LND.pay("lnbcrt1000n1test", 10) == {:error, {:lnd, "invoice is already paid"}}
    end

    test "a transport error is :unreachable, since the payment may or may not have started" do
      stub(&Req.Test.transport_error(&1, :econnrefused))

      assert LND.pay("lnbcrt1000n1test", 10) == {:error, :unreachable}
    end
  end

  describe "track/1" do
    test "puts the hash in the path as base64url of its raw bytes" do
      expected_path =
        "/v2/router/track/" <> Base.url_encode64(Base.decode16!(@hash, case: :lower))

      stub(fn conn ->
        assert conn.request_path == expected_path
        assert conn.query_params == %{"no_inflight_updates" => "true"}

        send_lines(conn, [
          %{
            "result" => %{
              "status" => "SUCCEEDED",
              "payment_preimage" => @preimage,
              "fee_msat" => "0"
            }
          }
        ])
      end)

      assert LND.track(@hash) == {:ok, {:succeeded, %{preimage: @preimage, fee_msat: 0}}}
    end

    test "a payment LND never started is :not_found" do
      stub(fn conn ->
        conn
        |> Plug.Conn.put_resp_content_type("application/json")
        |> Plug.Conn.send_resp(
          404,
          ~s({"error":{"code":5,"message":"payment isn't initiated","details":[]}})
        )
      end)

      assert LND.track(@hash) == {:error, :not_found}
    end

    test "a stream that gives no final status in time is still in flight" do
      stub(&Req.Test.transport_error(&1, :timeout))

      assert LND.track(@hash) == {:ok, :in_flight}
    end
  end
end
