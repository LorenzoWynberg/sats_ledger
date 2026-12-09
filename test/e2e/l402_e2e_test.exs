defmodule SatsLedger.L402E2ETest do
  @moduledoc """
  End to end on a real regtest Lightning network: sats_ledger pays the
  agent-pays seller through Aperture with our node, alice.

  Excluded from `mix test`. With the network up:

      (cd ../agent-pays && make up)
      demo/env.sh && source demo/.env
      mix test --only e2e

  Every other test pays through `SatsLedger.FakeNode` and stubs HTTP with
  `Req.Test` (config/test.exs). This one swaps that config for the real thing
  while it runs: the LND client pointed at alice, no HTTP stubs, and Aperture
  on the allow-list. The ledger still runs in the test's database sandbox and
  is rolled back afterwards; the Lightning payments are real and stay on the
  regtest chain.
  """
  # Not async: it changes application config that other tests read.
  use SatsLedger.DataCase, async: false

  import SatsLedger.LedgerFixtures

  alias SatsLedger.{Ledger, Lightning, L402}
  alias SatsLedger.Lightning.LND

  @moduletag :e2e
  # A payment that cannot be routed may take LND a while to give up on.
  @moduletag timeout: 120_000

  @aperture "http://localhost:8081"

  setup_all do
    env = for name <- ~w(LND_REST_URL LND_MACAROON_HEX LND_TLS_CERT), do: System.get_env(name)

    if Enum.any?(env, &is_nil/1) do
      raise "LND_REST_URL, LND_MACAROON_HEX and LND_TLS_CERT are not set: " <>
              "run demo/env.sh and `source demo/.env` first"
    end

    [url, macaroon_hex, cacertfile] = env

    put_env_for_this_module(:lightning_node, LND)
    put_env_for_this_module(LND, url: url, macaroon_hex: macaroon_hex, cacertfile: cacertfile)
    # No `Req.Test` plug: requests go out over the network.
    put_env_for_this_module(L402, [])
    put_env_for_this_module(:l402_allowed_hosts, ["localhost:8081"])

    :ok
  end

  # Sets an application env value until every test in this module has run,
  # then puts the old one back (on_exit in setup_all runs once, at the end).
  defp put_env_for_this_module(key, value) do
    old = Application.fetch_env(:sats_ledger, key)
    Application.put_env(:sats_ledger, key, value)

    on_exit(fn ->
      case old do
        {:ok, old_value} -> Application.put_env(:sats_ledger, key, old_value)
        :error -> Application.delete_env(:sats_ledger, key)
      end
    end)
  end

  setup do
    external = external_account_fixture()
    ln = lightning_account_fixture()
    agent_account = account_fixture(%{name: "e2e agent owner"})

    %{external: external, ln: ln, agent: agent_account}
  end

  test "pays the 100 sat snapshot once, and a retry with the same key pays nothing", ctx do
    fund(ctx.external, ctx.agent, 10_000)
    key = lightning_key_fixture(ctx.agent, 1_000)
    idempotency_key = Ecto.UUID.generate()
    url = @aperture <> "/v1/snapshot"

    assert {:ok, %{status: 200, paid_sat: 100, fee_sat: fee, payment: :succeeded, body: body}} =
             L402.fetch(key, url, 200, idempotency_key)

    assert is_map(body)

    payment = Lightning.get(key.id, idempotency_key)
    assert payment.status == "succeeded"
    assert payment.fee_sat == fee

    # Same idempotency key: answered from the stored token, nothing new paid.
    assert {:ok, %{status: 200, paid_sat: 100, fee_sat: ^fee}} =
             L402.fetch(key, url, 200, idempotency_key)

    assert Lightning.get(key.id, idempotency_key).id == payment.id
    assert Repo.aggregate(Lightning.Payment, :count) == 1

    # The books: the agent paid amount + fee, the lightning account holds
    # exactly that, and everything still sums to 0.
    assert Ledger.balance(ctx.agent.id) == 10_000 - 100 - fee
    assert Ledger.balance(ctx.ln.id) == 100 + fee
    assert Ledger.entries_total() == 0

    # Our node agrees, looked up by hash: this also checks LND.track/1's
    # base64url path encoding against a real REST gateway.
    assert {:ok, {:succeeded, %{preimage: preimage}}} = LND.track(payment.payment_hash)
    assert preimage == payment.preimage
  end

  test "a 250,000 sat invoice above alice's liquidity fails and is refunded in full", ctx do
    fund(ctx.external, ctx.agent, 300_000)
    key = lightning_key_fixture(ctx.agent, 300_000)
    idempotency_key = Ecto.UUID.generate()

    # Price 250,000 plus a 1% fee budget of 2,500.
    assert {:error, %{reason: :payment_failed, detail: detail}} =
             L402.fetch(key, @aperture <> "/v1/bulk", 252_500, idempotency_key)

    assert detail =~ "FAILURE_REASON"

    payment = Lightning.get(key.id, idempotency_key)
    assert payment.status == "failed"

    assert Ledger.balance(ctx.agent.id) == 300_000
    assert Ledger.balance(ctx.ln.id) == 0
    assert Ledger.entries_total() == 0
  end
end
