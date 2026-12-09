defmodule SatsLedgerWeb.MCP.Tools do
  @moduledoc """
  The ledger operations an AI agent can call over MCP, and what each returns.

  An agent connects with an agent key, which the account's owner made in
  their wallet with a daily limit they signed. Every tool acts for that one
  account: it sees that account's balance and payments, and `send` moves sats
  out of it, within the limit, to the account's friends only. There is no
  tool to choose the sender, so an agent cannot spend anyone else's sats, and
  none that deposits. An agent may add friends and make invite links for its
  owner, which cost nothing.

  `pay_l402` pays for an API that charges over Lightning (L402: HTTP 402
  plus an invoice), from the same account. It is only for agents whose owner
  also signed a separate Lightning daily limit into the grant, and it only
  calls the sellers on the server's allow-list. The money side and the whole
  exchange are `SatsLedger.L402`; this module checks the arguments and shapes
  the answer.

  `send` and `pay_l402` require an `idempotency_key`. Agents retry (a timeout,
  a re-planned step), and a retry with the same key returns the original
  payment instead of paying twice.

  The results reuse the HTTP API's JSON views, so an agent sees the same
  shapes a REST client does.
  """

  alias SatsLedger.{Friends, L402, Ledger, PriceServer}
  alias SatsLedger.Auth.ApiKey
  alias SatsLedgerWeb.{AccountJSON, ChangesetJSON, PriceJSON, TransferJSON}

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
        "Your account: its id, name, tag (what friends add you by) and balance in sats (integers, never floats), how much of today's spending limit is left, and the same for Lightning payments (lightning is null when you may not pay over Lightning).",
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
        "Ask someone to be friends by their tag, such as ana#4821 (they tell you theirs). They must accept in their wallet before either of you can pay the other; status says whether it is still requested or already friends. You cannot accept requests: your owner does that.",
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
        "A link to give someone who has no account yet. Whoever signs up with it starts as your friend. Nothing is sent: share the link yourself. Good for a week.",
      inputSchema: %{type: "object", properties: %{}},
      annotations: %{readOnlyHint: true}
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
    },
    %{
      name: "pay_l402",
      description: """
      Fetch a URL that charges for access over Lightning (L402), paying real
      sats (on this server: regtest sats) from your account. Only sellers on the
      server's allow-list can be called, and only within the separate Lightning
      daily limit your owner signed (see my_account). Pays at most max_sats,
      invoice plus routing fee; a URL that asks for nothing is fetched for free.
      Returns the seller's status and body, with paid_sat and fee_sat. Pick a
      new idempotency_key for each new purchase, and reuse the SAME key when
      retrying one: a retry then re-fetches with the token already paid for
      instead of paying twice. If the seller fails after you paid, the error
      carries the macaroon and preimage: your proof of payment.
      """,
      inputSchema: %{
        type: "object",
        properties: %{
          url: %{type: "string", description: "The http(s) URL to fetch"},
          max_sats: %{
            type: "integer",
            minimum: 1,
            description: "The most to spend, invoice plus fee, in whole sats"
          },
          idempotency_key: %{type: "string", minLength: 1, maxLength: 255}
        },
        required: ["url", "max_sats", "idempotency_key"]
      },
      annotations: %{
        readOnlyHint: false,
        destructiveHint: false,
        idempotentHint: true,
        openWorldHint: true
      }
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
     AccountJSON.show(%{account: account, balance: Ledger.balance(id)})
     |> Map.put(:daily_limit, limit)
     |> Map.put(:lightning, lightning_limit(key))}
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
    with {:ok, status, other} <- Friends.request_by_tag(id, args["tag"]) do
      person = AccountJSON.show(%{account: other, balance: nil})
      {:ok, person |> Map.delete(:balance) |> Map.put(:status, status)}
    end
  end

  def call("invite_friend", _args, %ApiKey{account_id: id}) do
    {:ok, %{invite_url: SatsLedgerWeb.Session.invite_url(id)}}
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

  # The payer is always the key's own account, as with `send`.
  def call("pay_l402", args, %ApiKey{} = api_key) do
    with {:ok, url} <- url(args["url"]),
         {:ok, max_sats} <- max_sats(args["max_sats"]),
         {:ok, key} <- idempotency_key(args["idempotency_key"]),
         {:ok, result} <- L402.fetch(api_key, url, max_sats, key) do
      {:ok, Map.update!(result, :body, &json_safe/1)}
    end
  end

  # nil when the owner's grant does not let this key pay over Lightning.
  defp lightning_limit(%ApiKey{lightning_daily_limit: nil}), do: nil

  defp lightning_limit(%ApiKey{lightning_daily_limit: limit} = key) do
    spent = Ledger.lightning_spent_today(key.id)
    %{limit: limit, spent_today: spent, left_today: max(limit - spent, 0)}
  end

  # Req has already decoded a JSON body into a map; anything else arrives as
  # a binary. A binary that is not valid UTF-8 (an image, say) cannot go into
  # a JSON reply as it is, and the agent may have paid for it, so it is sent
  # base64-encoded rather than crashing the call.
  defp json_safe(body) when is_binary(body) do
    if String.valid?(body), do: body, else: %{base64: Base.encode64(body)}
  end

  defp json_safe(body), do: body

  defp url(url) when is_binary(url) and url != "", do: {:ok, url}
  defp url(_url), do: {:error, :invalid_url}

  defp max_sats(max) when is_integer(max) and max >= 1, do: {:ok, max}
  defp max_sats(_max), do: {:error, :invalid_max_sats}

  # Unlike an HTTP header, a string decoded from JSON is always valid UTF-8,
  # so only presence is checked here; the Transfer changeset checks its length.
  defp idempotency_key(key) when is_binary(key) and key != "", do: {:ok, key}
  defp idempotency_key(_key), do: {:error, :missing_idempotency_key}

  defp limit(limit) when is_integer(limit) and limit > 0, do: min(limit, @max_limit)
  defp limit(_limit), do: @default_limit
end
