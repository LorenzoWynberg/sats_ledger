defmodule SatsLedgerWeb.MCP.Tools do
  @moduledoc """
  The ledger operations an AI agent can call over MCP, and what each returns.

  Every tool reuses the same `Ledger` functions and JSON views as the HTTP API,
  so an agent sees exactly the shapes a REST client does.

  Two rules make the ledger safe to hand to an agent:

    * `transfer` requires an `idempotency_key`. Agents retry (a timeout, a
      re-planned step), and a retry with the same key returns the original
      transfer instead of paying twice.
    * Agents cannot send from the external account. A transfer from it is a
      deposit that creates sats out of nothing, so it stays with the HTTP API.
  """

  alias SatsLedger.{Ledger, PriceServer}
  alias SatsLedger.Ledger.Account
  alias SatsLedgerWeb.{AccountJSON, ChangesetJSON, EntryJSON, PriceJSON, TransferJSON}

  @default_entry_limit 50
  @max_entry_limit 200

  @account_id %{type: "integer", minimum: 1, description: "Account id"}

  # Each tool: its name, what it is for (the model reads this to decide when to
  # call it), a JSON Schema for its arguments, and hints for the client.
  # `readOnlyHint` lets a client run it without asking; `idempotentHint` says a
  # repeat call with the same arguments has no further effect.
  @tools [
    %{
      name: "list_accounts",
      description: "List every account with its balance in sats (integers, never floats).",
      inputSchema: %{type: "object", properties: %{}},
      annotations: %{readOnlyHint: true}
    },
    %{
      name: "get_account",
      description: "Get one account and its balance in sats.",
      inputSchema: %{
        type: "object",
        properties: %{account_id: @account_id},
        required: ["account_id"]
      },
      annotations: %{readOnlyHint: true}
    },
    %{
      name: "list_entries",
      description:
        "List an account's ledger entries, newest first. Negative amounts left the account, positive arrived.",
      inputSchema: %{
        type: "object",
        properties: %{
          account_id: @account_id,
          limit: %{type: "integer", minimum: 1, maximum: @max_entry_limit, default: 50}
        },
        required: ["account_id"]
      },
      annotations: %{readOnlyHint: true}
    },
    %{
      name: "get_price",
      description: "The latest BTC/USD price. 1 BTC = 100,000,000 sats.",
      inputSchema: %{type: "object", properties: %{}},
      annotations: %{readOnlyHint: true, openWorldHint: true}
    },
    %{
      name: "create_account",
      description: "Create a user account. It starts with a balance of 0 sats.",
      inputSchema: %{
        type: "object",
        properties: %{name: %{type: "string", minLength: 1, maxLength: 255}},
        required: ["name"]
      },
      annotations: %{readOnlyHint: false, destructiveHint: false, idempotentHint: false}
    },
    %{
      name: "transfer",
      description: """
      Move sats between two user accounts. Fails if the sender lacks the funds.
      Pick a new idempotency_key for each new payment, and reuse the SAME key
      when retrying one: a retry then returns the original transfer instead of
      paying twice. Reusing a key for a different payment is an error.
      Sending from the external account (deposits) is not available here.
      """,
      inputSchema: %{
        type: "object",
        properties: %{
          from_id: @account_id,
          to_id: @account_id,
          amount: %{type: "integer", minimum: 1, description: "Whole sats"},
          idempotency_key: %{type: "string", minLength: 1, maxLength: 255}
        },
        required: ["from_id", "to_id", "amount", "idempotency_key"]
      },
      annotations: %{readOnlyHint: false, destructiveHint: false, idempotentHint: true}
    }
  ]

  @names MapSet.new(@tools, & &1.name)

  def list, do: @tools

  def exists?(name), do: MapSet.member?(@names, name)

  @doc """
  Runs a tool. Returns `{:ok, data}` or `{:error, reason}`, where `reason` is
  an atom or a map of field errors. Both are told to the model as a tool
  result, not as a protocol error, so it can read them and correct itself.
  """
  @spec call(String.t(), map()) :: {:ok, map()} | {:error, atom() | map()}
  def call("list_accounts", _args) do
    {:ok, AccountJSON.index(%{accounts: Ledger.list_accounts()})}
  end

  def call("get_account", args) do
    with {:ok, account} <- Ledger.get_account(args["account_id"]) do
      {:ok, AccountJSON.show(%{account: account, balance: Ledger.balance(account.id)})}
    end
  end

  def call("list_entries", args) do
    with {:ok, account} <- Ledger.get_account(args["account_id"]) do
      entries = Ledger.list_entries(account.id, limit: entry_limit(args["limit"]))
      {:ok, EntryJSON.index(%{entries: entries})}
    end
  end

  def call("get_price", _args) do
    server = Application.get_env(:sats_ledger, :price_server, PriceServer)

    with {:ok, latest} <- PriceServer.get(server) do
      {:ok, PriceJSON.show(%{latest: latest})}
    end
  end

  def call("create_account", args) do
    case Ledger.create_account(%{name: args["name"]}) do
      {:ok, account} -> {:ok, AccountJSON.show(%{account: account, balance: 0})}
      {:error, changeset} -> {:error, ChangesetJSON.error(%{changeset: changeset}).errors}
    end
  end

  def call("transfer", args) do
    attrs = %{from_id: args["from_id"], to_id: args["to_id"], amount: args["amount"]}

    with :ok <- check_not_external(args["from_id"]),
         {:ok, key} <- idempotency_key(args["idempotency_key"]),
         {:ok, transfer} <- transfer(attrs, key) do
      {:ok, Map.put(TransferJSON.show(%{transfer: transfer}), :replayed, transfer.replayed)}
    end
  end

  defp transfer(attrs, key) do
    case Ledger.transfer(attrs, key) do
      {:error, %Ecto.Changeset{} = changeset} ->
        {:error, ChangesetJSON.error(%{changeset: changeset}).errors}

      result ->
        result
    end
  end

  # The kind of an account never changes after it is created, so checking it
  # before the transfer (outside its transaction and locks) is safe.
  defp check_not_external(from_id) do
    case Ledger.get_account(from_id) do
      {:ok, %Account{kind: "external"}} -> {:error, :deposits_not_allowed}
      _ -> :ok
    end
  end

  # Unlike an HTTP header, a string decoded from JSON is always valid UTF-8,
  # so only presence is checked here; the Transfer changeset checks its length.
  defp idempotency_key(key) when is_binary(key) and key != "", do: {:ok, key}

  defp idempotency_key(_key), do: {:error, :missing_idempotency_key}

  defp entry_limit(limit) when is_integer(limit) and limit > 0, do: min(limit, @max_entry_limit)
  defp entry_limit(_limit), do: @default_entry_limit
end
