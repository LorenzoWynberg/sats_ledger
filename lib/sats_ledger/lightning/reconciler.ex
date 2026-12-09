defmodule SatsLedger.Lightning.Reconciler do
  @moduledoc """
  Settles Lightning payments left in doubt.

  A payment can be left open (`"reserving"` or `"pending"`) when the node
  did not answer in time, the node was unreachable, or sats_ledger crashed
  part-way through a payment. Every 30 seconds this process looks at the
  open payments nobody has touched for 60 seconds and asks the node how each
  one ended:

    * a `"reserving"` row never reached the node (nothing is paid before a
      row is `"pending"`), so it is settled as `:never_paid`; `settle/2`
      checks the ledger for a debit and refunds it if there was one;
    * a `"pending"` row is looked up by its payment hash with `track/1`:
      a final outcome is recorded with `Lightning.settle/2`, "not found"
      means the node never started it, so it is refunded, and any other
      error (node unreachable, not configured) leaves the row for the next
      run.

  `run_once/0` does one pass and is what the tests call; the process only
  calls it on a timer.
  """

  use GenServer

  require Logger

  alias SatsLedger.Lightning
  alias SatsLedger.Lightning.Payment

  @interval 30_000
  # A payment touched more recently than this may still have a request
  # working on it; leave it to that request.
  @untouched_for_seconds 60

  ## Client API

  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: Keyword.get(opts, :name, __MODULE__))
  end

  @doc """
  Settles every payment open and untouched for 60 seconds, in the calling
  process. Returns `:ok`; rows the node could not answer for stay open.
  """
  @spec run_once() :: :ok
  def run_once do
    @untouched_for_seconds
    |> Lightning.doubtful()
    |> Enum.each(&reconcile/1)
  end

  ## Server callbacks

  @impl true
  def init(opts) do
    # `{:continue, :run}` makes the first pass run right after `init/1`
    # returns. Doing it inside `init/1` would block the supervisor, and so
    # the app's boot, until every doubtful payment had been looked up.
    {:ok, %{interval: Keyword.get(opts, :interval, @interval)}, {:continue, :run}}
  end

  @impl true
  def handle_continue(:run, state), do: {:noreply, run(state)}

  @impl true
  def handle_info(:run, state), do: {:noreply, run(state)}
  # A stray message must not crash the server.
  def handle_info(_msg, state), do: {:noreply, state}

  ## Helpers

  defp run(state) do
    safe_run_once()
    Process.send_after(self(), :run, state.interval)
    state
  end

  # A pass that raises (the database restarting, say) is logged and retried
  # on the next tick. Letting it crash the process would restart it straight
  # into another pass, and enough of those in a row would take the
  # supervisor, and the app, down with it.
  defp safe_run_once do
    run_once()
  rescue
    exception ->
      Logger.error(Exception.format(:error, exception, __STACKTRACE__))
  end

  defp reconcile(%Payment{status: "reserving"} = payment) do
    {:ok, _} = Lightning.settle(payment, :never_paid)
  end

  defp reconcile(%Payment{status: "pending"} = payment) do
    case Lightning.node().track(payment.payment_hash) do
      {:ok, outcome} ->
        {:ok, _} = Lightning.settle(payment, outcome)

      {:error, :not_found} ->
        {:ok, _} = Lightning.settle(payment, :never_paid)

      {:error, reason} ->
        Logger.warning(
          "Reconciler: could not look up payment #{payment.payment_hash}: #{inspect(reason)}"
        )
    end
  end
end
