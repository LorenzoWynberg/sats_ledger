defmodule SatsLedgerWeb.MCP.Tools do
  @moduledoc """
  The ledger operations an AI agent can call over MCP, and what each returns.

  An agent connects with an agent key, which the account's owner made in
  their wallet with a daily limit they signed. Every tool acts for that one
  account: it sees that account's balance and payments, and `send` moves sats
  out of it, within the limit, to the account's friends only. There is no
  tool to choose the sender, so an agent cannot spend anyone else's sats, and
  none that deposits. An agent may add friends and invite new people for its
  owner, which costs nothing: a new account starts with 0 sats.

  `send` requires an `idempotency_key`. Agents retry (a timeout, a re-planned
  step), and a retry with the same key returns the original payment instead of
  paying twice.

  The results reuse the HTTP API's JSON views, so an agent sees the same
  shapes a REST client does.
  """

  alias SatsLedger.{Friends, Ledger, PriceServer}
  alias SatsLedger.Auth.ApiKey
  alias SatsLedgerWeb.{AccountJSON, ChangesetJSON, FriendController, PriceJSON, TransferJSON}

  @default_limit 50
  @max_limit 200

  # Each tool: its name, what it is for (the model reads this to decide when to
  # call it), a JSON Schema for its arguments, and hints for the client.
  # `readOnlyHint` lets a client run it without asking; `idempotentHint` says a
  # repeat call with the same arguments has no further effect.
  @tools [
    %{
      name: "my_account",
      description:
        "Your account: its id, name, tag (what friends add you by) and balance in sats (integers, never floats), and how much of today's spending limit is left.",
      inputSchema: %{type: "object", properties: %{}},
      annotations: %{readOnlyHint: true}
    },
    %{
      name: "my_payments",
      description:
        "Payments into and out of your account, newest first. from_id and to_id are account ids; see list_friends for names.",
      inputSchema: %{
        type: "object",
        properties: %{limit: %{type: "integer", minimum: 1, maximum: @max_limit, default: 50}}
      },
      annotations: %{readOnlyHint: true}
    },
    %{
      name: "list_friends",
      description:
        "You and your friends: the only people you can pay. Account ids, names and tags; only your own account shows a balance.",
      inputSchema: %{type: "object", properties: %{}},
      annotations: %{readOnlyHint: true}
    },
    %{
      name: "add_friend",
      description:
        "Add a friend by their tag, such as ana#4821 (they tell you theirs). Friendship is mutual: you can then pay each other.",
      inputSchema: %{
        type: "object",
        properties: %{tag: %{type: "string", description: "Their tag, e.g. ana#4821"}},
        required: ["tag"]
      },
      annotations: %{readOnlyHint: false, destructiveHint: false, idempotentHint: true}
    },
    %{
      name: "invite_friend",
      description:
        "Invite someone new: makes an account for them, as your friend, and returns a setup_url to give them. They open it to create their wallet. Each call makes a new account, so call it once per person.",
      inputSchema: %{
        type: "object",
        properties: %{name: %{type: "string", description: "Their name"}},
        required: ["name"]
      },
      annotations: %{readOnlyHint: false, destructiveHint: false, idempotentHint: false}
    },
    %{
      name: "get_price",
      description: "The latest BTC/USD price. 1 BTC = 100,000,000 sats.",
      inputSchema: %{type: "object", properties: %{}},
      annotations: %{readOnlyHint: true, openWorldHint: true}
    },
    %{
      name: "send",
      description: """
      Send sats from your account to a friend's (see list_friends). Fails if
      you do not have enough, if they are not your friend, or if it would pass
      the daily limit your owner set. Pick a new idempotency_key for each new payment, and reuse the
      SAME key when retrying one: a retry then returns the original payment
      instead of paying twice. Reusing a key for a different payment is an error.
      """,
      inputSchema: %{
        type: "object",
        properties: %{
          to_id: %{type: "integer", minimum: 1, description: "Account id to pay"},
          amount: %{type: "integer", minimum: 1, description: "Whole sats"},
          idempotency_key: %{type: "string", minLength: 1, maxLength: 255}
        },
        required: ["to_id", "amount", "idempotency_key"]
      },
      annotations: %{readOnlyHint: false, destructiveHint: false, idempotentHint: true}
    }
  ]

  @names MapSet.new(@tools, & &1.name)

  def list, do: @tools

  def exists?(name), do: MapSet.member?(@names, name)

  @doc """
  Runs a tool for the account `key` belongs to. Returns `{:ok, data}` or
  `{:error, reason}`, where `reason` is an atom or a map of field errors.
  Both are told to the model as a tool result, not as a protocol error, so it
  can read them and correct itself.
  """
  @spec call(String.t(), map(), ApiKey.t()) :: {:ok, map()} | {:error, atom() | map()}
  def call("my_account", _args, %ApiKey{account_id: id} = key) do
    {:ok, account} = Ledger.get_account(id)
    spent = Ledger.spent_today(key.id)

    limit = %{
      limit: key.daily_limit,
      spent_today: spent,
      left_today: max(key.daily_limit - spent, 0)
    }

    {:ok,
     Map.put(
       AccountJSON.show(%{account: account, balance: Ledger.balance(id)}),
       :daily_limit,
       limit
     )}
  end

  def call("my_payments", args, %ApiKey{account_id: id}) do
    transfers = Ledger.list_transfers(account_id: id, limit: limit(args["limit"]))
    {:ok, TransferJSON.index(%{transfers: transfers})}
  end

  def call("list_friends", _args, %ApiKey{account_id: id}) do
    accounts =
      for {account, balance} <- Ledger.list_accounts([id | Friends.friend_ids(id)]) do
        {account, if(account.id == id, do: balance)}
      end

    {:ok, AccountJSON.index(%{accounts: accounts})}
  end

  def call("add_friend", args, %ApiKey{account_id: id}) do
    with {:ok, friend} <- Friends.add_by_tag(id, args["tag"]) do
      {:ok, Map.delete(AccountJSON.show(%{account: friend, balance: nil}), :balance)}
    end
  end

  def call("invite_friend", args, %ApiKey{account_id: id}) do
    case Friends.invite(id, %{"name" => args["name"]}) do
      {:ok, account, code} ->
        {:ok,
         %{
           account: Map.delete(AccountJSON.show(%{account: account, balance: nil}), :balance),
           setup_url: FriendController.setup_url(code)
         }}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:error, ChangesetJSON.error(%{changeset: changeset}).errors}
    end
  end

  def call("get_price", _args, _key) do
    server = Application.get_env(:sats_ledger, :price_server, PriceServer)

    with {:ok, latest} <- PriceServer.get(server) do
      {:ok, PriceJSON.show(%{latest: latest})}
    end
  end

  # The sender is always the key's own account: it is not an argument.
  def call("send", args, %ApiKey{account_id: id} = api_key) do
    attrs = %{from_id: id, to_id: args["to_id"], amount: args["amount"]}

    with {:ok, key} <- idempotency_key(args["idempotency_key"]) do
      case Ledger.transfer(attrs, key, {:agent, api_key}) do
        {:ok, transfer} ->
          {:ok, Map.put(TransferJSON.show(%{transfer: transfer}), :replayed, transfer.replayed)}

        {:error, %Ecto.Changeset{} = changeset} ->
          {:error, ChangesetJSON.error(%{changeset: changeset}).errors}

        error ->
          error
      end
    end
  end

  # Unlike an HTTP header, a string decoded from JSON is always valid UTF-8,
  # so only presence is checked here; the Transfer changeset checks its length.
  defp idempotency_key(key) when is_binary(key) and key != "", do: {:ok, key}
  defp idempotency_key(_key), do: {:error, :missing_idempotency_key}

  defp limit(limit) when is_integer(limit) and limit > 0, do: min(limit, @max_limit)
  defp limit(_limit), do: @default_limit
end
