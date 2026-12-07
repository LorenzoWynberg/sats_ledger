defmodule SatsLedger.PriceServer do
  @moduledoc """
  Holds the latest BTC/USD spot price, refreshed from Coinbase on a timer.

  Use `get/0` to read it. Until the first successful fetch it returns
  `{:error, :not_ready}`.
  """

  use GenServer

  require Logger

  @url "https://api.coinbase.com/v2/prices/BTC-USD/spot"
  @default_interval 30_000
  # Until the first price arrives, try again sooner than `interval`.
  @retry_delay 2_000

  ## Client API

  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: Keyword.get(opts, :name, __MODULE__))
  end

  @doc "Returns the latest price and when it was fetched, or `{:error, :not_ready}`."
  @spec get(GenServer.server()) ::
          {:ok, %{price: Decimal.t(), fetched_at: DateTime.t()}} | {:error, :not_ready}
  def get(server \\ __MODULE__) do
    GenServer.call(server, :get)
  catch
    # GenServer.call exits (it does not raise) when the server does not answer
    # in time or is not running, e.g. while the supervisor restarts it. A
    # `rescue` cannot see an exit, so `catch :exit` turns it into :not_ready.
    :exit, _reason -> {:error, :not_ready}
  end

  @doc """
  Makes the server raise, so the supervisor restarts it. For the demo and
  tests only; nothing in the app calls it.
  """
  @spec crash(GenServer.server()) :: :ok
  def crash(server \\ __MODULE__), do: GenServer.cast(server, :crash)

  ## Server callbacks

  @impl true
  def init(opts) do
    state = %{latest: nil, interval: interval(opts)}

    # `{:continue, :poll}` makes the first fetch run right after `init/1`
    # returns. A slow network call inside `init/1` would block the supervisor
    # (and so the whole app boot) until it finished.
    {:ok, state, {:continue, :poll}}
  end

  @impl true
  def handle_continue(:poll, state), do: {:noreply, poll(state)}

  @impl true
  def handle_call(:get, _from, %{latest: nil} = state), do: {:reply, {:error, :not_ready}, state}
  def handle_call(:get, _from, state), do: {:reply, {:ok, state.latest}, state}

  @impl true
  def handle_cast(:crash, _state), do: raise("PriceServer crashed on purpose")

  @impl true
  def handle_info(:poll, state), do: {:noreply, poll(state)}
  # A stray message (for example a late reply from an earlier call) must not crash the server.
  def handle_info(_msg, state), do: {:noreply, state}

  ## Helpers

  defp poll(state) do
    state = fetch_and_store(state)
    # Retry quickly while there is no price yet; once one is held, use `interval`.
    delay = if state.latest, do: state.interval, else: @retry_delay
    Process.send_after(self(), :poll, delay)
    state
  end

  # A failed fetch is an expected event, not a bug, so it is handled as data
  # (keep the last price, log, try again later) and never crashes the server.
  # Crashing would only throw away the last good price.
  defp fetch_and_store(state) do
    case fetch_price() do
      {:ok, price} ->
        %{state | latest: %{price: price, fetched_at: DateTime.utc_now()}}

      {:error, reason} ->
        Logger.warning("PriceServer: price fetch failed: #{inspect(reason)}")
        state
    end
  end

  defp fetch_price do
    case Req.get(@url, req_options()) do
      {:ok, %Req.Response{status: 200, body: %{"data" => %{"amount" => amount}}}} ->
        # Decimal.new/1 parses the exact string, so no float rounding creeps in.
        {:ok, Decimal.new(amount)}

      {:ok, %Req.Response{status: status}} ->
        {:error, {:unexpected_response, status}}

      {:error, reason} ->
        {:error, reason}
    end
  rescue
    # Also treat a raise from the HTTP stack as a failed poll. In tests, the
    # app-started instance has no Req.Test stub and lands here: it logs the
    # error with its stacktrace and stays :not_ready instead of dying.
    exception ->
      Logger.error(Exception.format(:error, exception, __STACKTRACE__))
      {:error, exception}
  end

  defp interval(opts) do
    Keyword.get(opts, :interval) || config(:interval, @default_interval)
  end

  defp req_options do
    # `retry: false` keeps a failing poll to one attempt; the next poll is the retry.
    # `connect_options: [timeout: ...]` bounds opening the connection and
    # `receive_timeout` bounds waiting for the response. Together they take at
    # most 2_000 + 2_500 = 4_500 ms, under GenServer.call's 5s default, so a
    # hung Coinbase cannot make `get/0` callers time out while a poll runs.
    Keyword.merge(
      [retry: false, connect_options: [timeout: 2_000], receive_timeout: 2_500],
      config(:req_options, [])
    )
  end

  defp config(key, default) do
    :sats_ledger |> Application.get_env(__MODULE__, []) |> Keyword.get(key, default)
  end
end
