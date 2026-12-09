defmodule SatsLedger.Lightning.LND do
  @moduledoc """
  Our LND node, over its REST API, using `Req`.

  Config (`config :sats_ledger, SatsLedger.Lightning.LND, ...`):

    * `:url` - the REST endpoint, e.g. `https://localhost:8080` (env `LND_REST_URL`)
    * `:macaroon_hex` - the admin macaroon as hex (env `LND_MACAROON_HEX`); LND
      reads it from the `Grpc-Metadata-macaroon` header
    * `:cacertfile` - LND's self-signed TLS certificate (env `LND_TLS_CERT`)
    * `:req_options` - extra `Req` options; tests put a `Req.Test` plug here

  LND reports 64-bit integers (amounts, fees, timestamps) as JSON strings,
  because JavaScript numbers cannot hold every 64-bit value exactly; `to_int/1`
  turns them back into integers.
  """

  @behaviour SatsLedger.Lightning.Node

  # Sent to LND: give up finding a route after this long.
  @pay_timeout_seconds 30
  # How long we wait for LND's answer to a payment: its own timeout plus a margin.
  @pay_receive_timeout (@pay_timeout_seconds + 30) * 1_000
  # How long we wait for a tracked payment to reach a final status (see track/1).
  @track_receive_timeout 5_000

  @impl true
  def decode(payment_request) do
    case request(method: :get, url: "/v1/payreq/#{payment_request}") do
      {:ok, %Req.Response{status: 200, body: body}} ->
        body = Jason.decode!(body)

        {:ok,
         %{
           payment_hash: String.downcase(body["payment_hash"]),
           amount_msat: to_int(body["num_msat"]),
           # The invoice is valid for `expiry` seconds after its creation `timestamp`.
           expires_at: DateTime.from_unix!(to_int(body["timestamp"]) + to_int(body["expiry"])),
           destination: body["destination"]
         }}

      {:ok, response} ->
        {:error, {:lnd, error_message(response.body)}}

      {:error, :not_configured} ->
        {:error, :not_configured}

      {:error, _transport_error} ->
        {:error, :unreachable}
    end
  end

  @impl true
  def pay(payment_request, fee_limit_sat) do
    # `/v2/router/send` streams one JSON object per line as the payment
    # progresses. `no_inflight_updates: true` asks LND to send only the final
    # status, and the last line is the one that counts.
    result =
      request(
        method: :post,
        url: "/v2/router/send",
        json: %{
          payment_request: payment_request,
          fee_limit_sat: fee_limit_sat,
          timeout_seconds: @pay_timeout_seconds,
          no_inflight_updates: true
        },
        receive_timeout: @pay_receive_timeout
      )

    case result do
      {:ok, %Req.Response{status: 200, body: body}} -> final_outcome(body)
      {:ok, response} -> {:error, {:lnd, error_message(response.body)}}
      {:error, :not_configured} -> {:error, :not_configured}
      # Connection refused, TLS failure, no answer in time: we cannot tell
      # whether LND started the payment, so the caller must treat it as
      # pending and find out later with track/1, never as failed.
      {:error, _transport_error} -> {:error, :unreachable}
    end
  end

  @impl true
  def track(payment_hash) do
    # The REST gateway decodes a `bytes` path parameter from base64 (URL-safe
    # alphabet), not hex, so the hex hash is turned back into its raw bytes and
    # re-encoded.
    encoded = payment_hash |> Base.decode16!(case: :mixed) |> Base.url_encode64()

    result =
      request(
        method: :get,
        url: "/v2/router/track/#{encoded}",
        params: [no_inflight_updates: true],
        receive_timeout: @track_receive_timeout
      )

    case result do
      {:ok, %Req.Response{status: 200, body: body}} ->
        with {:error, {:lnd, message}} <- final_outcome(body), do: not_found_or(message)

      {:ok, response} ->
        not_found_or(error_message(response.body))

      # With `no_inflight_updates`, LND keeps the stream open until the
      # payment is final. A payment we never started is answered at once
      # (not found), so a stream that stays silent means it is still in flight.
      {:error, %Req.TransportError{reason: :timeout}} ->
        {:ok, :in_flight}

      {:error, :not_configured} ->
        {:error, :not_configured}

      {:error, _transport_error} ->
        {:error, :unreachable}
    end
  end

  ## Helpers

  defp request(options) do
    case config(:url) do
      nil ->
        {:error, :not_configured}

      url ->
        [
          base_url: url,
          headers: [{"grpc-metadata-macaroon", config(:macaroon_hex) || ""}],
          # Streams are newline-separated JSON, which Req's JSON decoder would
          # reject, so every body is decoded here instead.
          decode_body: false,
          # Never resend: a retried payment request is the last thing we want.
          retry: false
        ]
        |> Keyword.merge(tls_options())
        |> Keyword.merge(options)
        |> Keyword.merge(config(:req_options) || [])
        |> Req.request()
    end
  end

  # LND's certificate is self-signed and marked as a CA (CA:TRUE). Erlang's
  # :ssl refuses such a certificate when the server presents it as its own
  # (`selfsigned_peer`), even with that very certificate passed as the trusted
  # one. So we pin it instead: the handshake goes on only if the server shows
  # exactly the certificate in `:cacertfile`, the same trust `lncli` gives
  # tls.cert. Any other certificate, or any other problem, still fails.
  defp tls_options do
    case config(:cacertfile) do
      nil ->
        []

      path ->
        der = pem_certificate!(path)
        pinned = :public_key.pkix_decode_cert(der, :otp)

        [
          connect_options: [
            transport_opts: [cacerts: [der], verify_fun: {&pin/3, pinned}]
          ]
        ]
    end
  end

  # An `:ssl` verify_fun, called for each certificate check of the handshake
  # with the pinned certificate as its state.
  defp pin(cert, {:bad_cert, :selfsigned_peer}, pinned) when cert == pinned, do: {:valid, pinned}
  defp pin(_cert, {:bad_cert, reason}, _pinned), do: {:fail, reason}
  defp pin(_cert, {:extension, _}, pinned), do: {:unknown, pinned}
  defp pin(_cert, _valid_or_valid_peer, pinned), do: {:valid, pinned}

  defp pem_certificate!(path) do
    [{:Certificate, der, _not_encrypted} | _] = path |> File.read!() |> :public_key.pem_decode()
    der
  end

  # Reads a newline-delimited stream of `{"result": Payment}` / `{"error": ...}`
  # objects and maps its last line.
  defp final_outcome(body) do
    last_line =
      body
      |> String.split("\n", trim: true)
      |> List.last()

    case last_line && Jason.decode!(last_line) do
      %{"result" => payment} -> {:ok, outcome(payment)}
      %{"error" => error} -> {:error, {:lnd, error["message"]}}
      _ -> {:error, {:lnd, "empty response"}}
    end
  end

  defp outcome(%{"status" => "SUCCEEDED"} = payment) do
    {:succeeded,
     %{
       preimage: String.downcase(payment["payment_preimage"]),
       fee_msat: to_int(payment["fee_msat"])
     }}
  end

  # Passed through as LND names it, e.g. FAILURE_REASON_NO_ROUTE or
  # FAILURE_REASON_INSUFFICIENT_BALANCE (amount above our outbound liquidity).
  defp outcome(%{"status" => "FAILED"} = payment), do: {:failed, payment["failure_reason"]}

  # IN_FLIGHT, or INITIATED (accepted by LND, no attempt sent yet).
  defp outcome(_payment), do: :in_flight

  # LND answers a lookup of a hash it never tried to pay with this error.
  defp not_found_or(message) do
    if message =~ "isn't initiated",
      do: {:error, :not_found},
      else: {:error, {:lnd, message}}
  end

  # A plain call fails with `{"code": .., "message": ..}`; a stream fails with
  # that object wrapped as `{"error": ...}`.
  defp error_message(body) do
    case Jason.decode(body) do
      {:ok, %{"error" => %{"message" => message}}} -> message
      {:ok, %{"message" => message}} -> message
      _ -> body
    end
  end

  defp to_int(nil), do: 0
  defp to_int(value) when is_integer(value), do: value
  defp to_int(value) when is_binary(value), do: String.to_integer(value)

  defp config(key) do
    :sats_ledger |> Application.get_env(__MODULE__, []) |> Keyword.get(key)
  end
end
