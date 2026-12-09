defmodule SatsLedger.LightningConcurrencyTest do
  # Like ledger_concurrency_test.exs: the race needs separate database
  # connections, so it runs outside the SQL sandbox (Sandbox.unboxed_run/2),
  # commits for real, and deletes its own rows in on_exit. async: false so no
  # sandboxed test (which may hold its own lightning account) runs meanwhile.
  use ExUnit.Case, async: false

  import Ecto.Query
  import SatsLedger.LedgerFixtures

  alias Ecto.Adapters.SQL.Sandbox
  alias SatsLedger.{Ledger, Lightning, Repo}
  alias SatsLedger.Auth.ApiKey
  alias SatsLedger.Ledger.{Account, Entry, Transfer}
  alias SatsLedger.Lightning.Payment

  setup do
    {external, ln, agent, key} =
      unboxed(fn ->
        external = external_account_fixture()
        ln = lightning_account_fixture()
        agent = account_fixture(%{name: "agent owner"})
        fund(external, agent, 10_000)
        {external, ln, agent, lightning_key_fixture(agent, 5_000)}
      end)

    on_exit(fn -> unboxed(fn -> delete_rows([external.id, ln.id, agent.id]) end) end)

    %{agent: agent, ln: ln, key: key}
  end

  test "calls racing with one idempotency key debit once", %{agent: agent, ln: ln, key: key} do
    attrs = %{
      idempotency_key: "race-#{key.id}",
      url: "http://seller.test/btc",
      macaroon: "AgEEbHNhdAJCAAA",
      payment_request: "lnbcrt10u1race",
      payment_hash: Base.encode16(:crypto.strong_rand_bytes(32), case: :lower),
      amount_sat: 1_000,
      fee_budget_sat: 10
    }

    results =
      1..10
      |> Task.async_stream(fn _ -> unboxed(fn -> Lightning.reserve(key, attrs) end) end,
        max_concurrency: 10,
        timeout: :infinity
      )
      |> Enum.map(fn {:ok, result} -> result end)

    # One call reserved the payment; every other one got that payment back.
    assert [%Payment{id: id}] = for({:ok, p} <- results, do: p)
    assert Enum.all?(results, &match?({tag, %Payment{id: ^id}} when tag in [:ok, :existing], &1))

    unboxed(fn ->
      assert Repo.aggregate(from(t in Transfer, where: t.to_account_id == ^ln.id), :count) == 1
      assert Ledger.balance(agent.id) == 10_000 - 1_010
      assert Ledger.balance(ln.id) == 1_010
    end)
  end

  defp unboxed(fun), do: Sandbox.unboxed_run(Repo, fun)

  defp delete_rows(account_ids) do
    key_ids = from k in ApiKey, where: k.account_id in ^account_ids, select: k.id
    Repo.delete_all(from p in Payment, where: p.api_key_id in subquery(key_ids))

    transfers =
      from t in Transfer,
        where: t.from_account_id in ^account_ids or t.to_account_id in ^account_ids

    Repo.delete_all(
      from e in Entry, where: e.transfer_id in subquery(select(transfers, [t], t.id))
    )

    Repo.delete_all(transfers)
    Repo.delete_all(from k in ApiKey, where: k.account_id in ^account_ids)
    Repo.delete_all(from a in Account, where: a.id in ^account_ids)
  end
end
