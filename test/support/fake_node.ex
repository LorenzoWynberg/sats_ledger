defmodule SatsLedger.FakeNode do
  @moduledoc """
  An in-test Lightning node: answers `decode/1`, `pay/2` and `track/1` from
  what the test set up, and remembers every `pay/2` call.

      FakeNode.start(
        invoices: %{"lnbcrt1..." => %{payment_hash: "ab..", amount_msat: 100_000, ...}},
        pay: {:succeeded, %{preimage: "cd..", fee_msat: 1_000}},
        track: %{"ab.." => {:error, :not_found}}
      )

  `pay` and each `track` value is either an outcome (returned as `{:ok, outcome}`)
  or an `{:error, reason}` tuple (returned as is). A request missing from
  `invoices` decodes to `{:error, :invalid_payment_request}`, a hash missing
  from `track` to `{:error, :not_found}`.

  The state lives in an `Agent` registered under this module's name, so tests
  using it must be `async: false`. `config/test.exs` makes it the configured node.
  """

  @behaviour SatsLedger.Lightning.Node

  @doc """
  Starts the fake under the calling test's supervisor (`start_supervised!/1`),
  so it is stopped when the test ends. Call it from a test or its `setup`.
  """
  def start(opts \\ []) do
    state = %{
      invoices: Keyword.get(opts, :invoices, %{}),
      pay: Keyword.get(opts, :pay, {:error, :pay_not_set_up}),
      track: Keyword.get(opts, :track, %{}),
      calls: []
    }

    ExUnit.Callbacks.start_supervised!(%{
      id: __MODULE__,
      start: {Agent, :start_link, [fn -> state end, [name: __MODULE__]]}
    })
  end

  @doc "The `pay/2` calls made so far, oldest first, as `{payment_request, fee_limit_sat}`."
  def calls, do: Agent.get(__MODULE__, &Enum.reverse(&1.calls))

  @impl true
  def decode(payment_request) do
    case Agent.get(__MODULE__, &Map.fetch(&1.invoices, payment_request)) do
      {:ok, invoice} -> {:ok, invoice}
      :error -> {:error, :invalid_payment_request}
    end
  end

  @impl true
  def pay(payment_request, fee_limit_sat) do
    Agent.get_and_update(__MODULE__, fn state ->
      call = {payment_request, fee_limit_sat}
      {reply(state.pay), %{state | calls: [call | state.calls]}}
    end)
  end

  @impl true
  def track(payment_hash) do
    Agent.get(__MODULE__, &reply(Map.get(&1.track, payment_hash, {:error, :not_found})))
  end

  defp reply({:error, _reason} = error), do: error
  defp reply(outcome), do: {:ok, outcome}
end
