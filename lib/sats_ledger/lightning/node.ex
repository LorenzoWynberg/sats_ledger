defmodule SatsLedger.Lightning.Node do
  @moduledoc """
  The Lightning node sats_ledger pays through, as a behaviour.

  A behaviour is Elixir's version of an interface: it lists the functions a
  module must define (`@callback`), and a module promises to define them with
  `@behaviour SatsLedger.Lightning.Node`. The real implementation is
  `SatsLedger.Lightning.LND` (our LND node over its REST API); tests use
  `SatsLedger.FakeNode`, so nothing needs a running Lightning network.

  Which module is used comes from config (`config :sats_ledger, :lightning_node, ...`),
  read by `impl/0`.

  Payment hashes and preimages are always lowercase hex strings.
  """

  @typedoc "A decoded BOLT 11 payment request (invoice)."
  @type invoice :: %{
          payment_hash: String.t(),
          amount_msat: non_neg_integer(),
          expires_at: DateTime.t(),
          destination: String.t()
        }

  @typedoc """
  Where a payment stands. `:in_flight` means the node has not reached a final
  answer yet: the sats may or may not arrive, so nothing is refunded.
  """
  @type outcome ::
          {:succeeded, %{preimage: String.t(), fee_msat: non_neg_integer()}}
          | {:failed, String.t()}
          | :in_flight

  @doc "Decodes a payment request without paying it."
  @callback decode(payment_request :: String.t()) :: {:ok, invoice()} | {:error, term()}

  @doc "Pays a payment request, spending at most `fee_limit_sat` on routing fees."
  @callback pay(payment_request :: String.t(), fee_limit_sat :: pos_integer()) ::
              {:ok, outcome()} | {:error, term()}

  @doc "Looks up a payment we made, by its hash. `{:error, :not_found}` if we never started it."
  @callback track(payment_hash :: String.t()) :: {:ok, outcome()} | {:error, :not_found | term()}

  @doc "The configured node module (`config :sats_ledger, :lightning_node`)."
  @spec impl() :: module()
  def impl, do: Application.fetch_env!(:sats_ledger, :lightning_node)
end
