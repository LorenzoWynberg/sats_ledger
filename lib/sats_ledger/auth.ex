defmodule SatsLedger.Auth do
  @moduledoc """
  Who is calling, and what they may do.

  There are three kinds of caller (a "principal"):

    * `{:admin, key}`: an admin key. Creates accounts, makes deposits and sees
      everything, but cannot send from anyone's account: that needs the
      owner's signature, which only their wallet can make.
    * `{:session, account_id}`: a person signed in to their wallet. Reads their
      own account; each payment they send is signed separately. If their
      account is an admin's (`mix sats.admin`), they may also do what an admin
      key does, and each deposit they make is signed by their wallet too.
    * `{:agent, key}`: an agent key the account's owner granted in their
      wallet. Reads that account and sends from it within a daily limit.

  Keys (`sk_` + 32 random bytes) are shown once when made. Only their SHA-256
  hash is stored, so a leaked database holds no working key. With 256 random
  bits there is nothing to guess, so the slow, salted hashes used for
  passwords are not needed. Setup codes are stored the same way.
  """
  import Ecto.Query

  alias SatsLedger.{Repo, Signing}
  alias SatsLedger.Auth.ApiKey
  alias SatsLedger.Ledger
  alias SatsLedger.Ledger.Account

  @type principal :: {:admin, ApiKey.t()} | {:agent, ApiKey.t()} | {:session, integer()}

  # ---- Admin keys -----------------------------------------------------------

  @doc "Creates an admin key and returns `{:ok, token, key}`; the token is never stored."
  @spec create_admin_key(String.t()) :: {:ok, String.t(), ApiKey.t()}
  def create_admin_key(name) do
    token = new_token("sk_")
    {:ok, token, Repo.insert!(%ApiKey{name: name, token_hash: hash(token)})}
  end

  @doc "Finds the live (not revoked) key for an `sk_` token."
  @spec authenticate_key(term()) :: {:ok, principal()} | {:error, :unauthorized}
  def authenticate_key("sk_" <> _ = token) do
    query = from k in ApiKey, where: k.token_hash == ^hash(token) and is_nil(k.revoked_at)

    case Repo.one(query) do
      %ApiKey{account_id: nil} = key -> {:ok, {:admin, key}}
      %ApiKey{} = key -> {:ok, {:agent, key}}
      nil -> {:error, :unauthorized}
    end
  end

  def authenticate_key(_token), do: {:error, :unauthorized}

  @doc "Revokes any key by id (admin tooling): it stops working at once."
  @spec revoke_key(integer()) :: :ok | {:error, :not_found}
  def revoke_key(id), do: revoke(from(k in ApiKey, where: k.id == ^id))

  # ---- Signing up and signing in ---------------------------------------------

  @doc """
  Creates an account from a sign-up: name, email and password. With
  `inviter_id` (from a friend's invite link) the two start as friends. The
  account has no wallet key yet: the person makes their 12 words next.
  """
  @spec register(map(), integer() | nil) :: {:ok, Account.t()} | {:error, Ecto.Changeset.t()}
  def register(attrs, inviter_id \\ nil) do
    Repo.transact(fn ->
      with {:ok, account} <- Ledger.create_account(attrs, &Account.registration_changeset/2) do
        if inviter_id, do: SatsLedger.Friends.befriend(inviter_id, account.id)
        {:ok, account}
      end
    end)
  end

  @doc "The account for an email and password, or `:unauthorized` either way it fails."
  @spec sign_in(term(), term()) :: {:ok, Account.t()} | {:error, :unauthorized}
  def sign_in(email, password) when is_binary(email) and is_binary(password) do
    account = Repo.get_by(Account, email: email |> String.trim() |> String.downcase())

    if SatsLedger.Password.valid?(password, account && account.password_hash),
      do: {:ok, account},
      else: {:error, :unauthorized}
  end

  def sign_in(_email, _password), do: {:error, :unauthorized}

  @doc """
  Registers the public key made from the person's 12 words. Only once: the
  update matches only an account still without a key, so once it has one,
  no one (admins included, and anyone who learns the password) can swap it.
  """
  @spec set_wallet_key(integer(), binary()) ::
          {:ok, Account.t()} | {:error, :already_set_up | :key_in_use | :invalid_signature}
  def set_wallet_key(account_id, <<_::256>> = public_key) do
    query = from a in Account, where: a.id == ^account_id and is_nil(a.public_key), select: a

    try do
      case Repo.update_all(query, set: [public_key: public_key]) do
        {1, [account]} -> {:ok, account}
        {0, _} -> {:error, :already_set_up}
      end
    rescue
      # The unique index: these words already belong to another account.
      e in Postgrex.Error ->
        if e.postgres.code == :unique_violation,
          do: {:error, :key_in_use},
          else: reraise(e, __STACKTRACE__)
    end
  end

  def set_wallet_key(_account_id, _public_key), do: {:error, :invalid_signature}

  # ---- Forgotten passwords ------------------------------------------------------

  @doc """
  A one-time code to set a new password, made by an admin and handed to the
  person (no email is sent). A new code replaces any earlier one. It changes
  only the password: the wallet key, and so the sats, still need the
  person's 12 words or passkey, so an admin cannot use it to spend for them.
  """
  @spec new_reset_code(term()) :: {:ok, String.t()} | {:error, :not_found}
  def new_reset_code(account_id) do
    case Ledger.get_account(account_id) do
      {:ok, %Account{kind: "user"} = account} ->
        code = new_token("")
        account |> Ecto.Changeset.change(reset_code_hash: hash(code)) |> Repo.update!()
        {:ok, code}

      _ ->
        {:error, :not_found}
    end
  end

  @doc "Sets a new password with a reset code, and uses the code up."
  @spec reset_password(term(), map()) ::
          {:ok, Account.t()} | {:error, :invalid_reset_code | Ecto.Changeset.t()}
  def reset_password(code, attrs) when is_binary(code) do
    case Repo.get_by(Account, reset_code_hash: hash(code)) do
      nil ->
        {:error, :invalid_reset_code}

      account ->
        account
        |> Account.password_changeset(attrs)
        |> Ecto.Changeset.put_change(:reset_code_hash, nil)
        |> Repo.update()
    end
  end

  def reset_password(_code, _attrs), do: {:error, :invalid_reset_code}

  # ---- Agent keys -----------------------------------------------------------

  @doc """
  Creates an agent key for `account_id`, if `signature` is the account
  owner's signature of the grant (`Signing.grant_message/5`). The server
  cannot make that signature, so it cannot hand an agent anyone's account.

  `lightning_daily_limit` is optional: absent or `0` means the agent may not
  pay over Lightning (the grant then signs `0`, and the key stores `nil`).
  """
  @spec create_agent_key(integer(), map()) ::
          {:ok, String.t(), ApiKey.t()} | {:error, :invalid_signature | :invalid_grant}
  def create_agent_key(
        account_id,
        %{name: name, daily_limit: limit, nonce: nonce, signature: sig} = grant
      )
      when is_binary(name) and name != "" and byte_size(name) <= 255 and is_integer(limit) and
             limit > 0 and is_binary(nonce) and byte_size(nonce) in 16..64 do
    with {:ok, lightning_limit} <- lightning_limit(grant[:lightning_daily_limit]) do
      {:ok, account} = Ledger.get_account(account_id)
      message = Signing.grant_message(account_id, name, limit, lightning_limit, nonce)

      if Signing.valid?(message, sig, account.public_key) do
        token = new_token("sk_")

        key =
          Repo.insert!(%ApiKey{
            name: name,
            account_id: account_id,
            daily_limit: limit,
            # The database allows only nil or a positive limit.
            lightning_daily_limit: if(lightning_limit > 0, do: lightning_limit),
            grant_signature: sig,
            token_hash: hash(token)
          })

        {:ok, token, key}
      else
        {:error, :invalid_signature}
      end
    end
  end

  def create_agent_key(_account_id, _grant), do: {:error, :invalid_grant}

  # The Lightning limit as the grant signs it: absent means 0 (no Lightning).
  defp lightning_limit(nil), do: {:ok, 0}
  defp lightning_limit(limit) when is_integer(limit) and limit >= 0, do: {:ok, limit}
  defp lightning_limit(_limit), do: {:error, :invalid_grant}

  @doc "The account's live agent keys, newest first."
  @spec list_agent_keys(integer()) :: [ApiKey.t()]
  def list_agent_keys(account_id) do
    Repo.all(
      from k in ApiKey,
        where: k.account_id == ^account_id and is_nil(k.revoked_at),
        order_by: [desc: k.id]
    )
  end

  @doc "The names of the keys in `ids`, as a map of id => name; unknown ids are left out."
  @spec key_names([integer()]) :: %{integer() => String.t()}
  def key_names(ids) do
    Repo.all(from k in ApiKey, where: k.id in ^ids, select: {k.id, k.name}) |> Map.new()
  end

  @doc "Revokes one of the account's own agent keys. Taking power away needs no signature."
  @spec revoke_agent_key(integer(), term()) :: :ok | {:error, :not_found}
  def revoke_agent_key(account_id, key_id) do
    case Ecto.Type.cast(:id, key_id) do
      {:ok, id} when is_integer(id) ->
        revoke(from(k in ApiKey, where: k.id == ^id and k.account_id == ^account_id))

      _ ->
        {:error, :not_found}
    end
  end

  defp revoke(query) do
    case Repo.update_all(where(query, [k], is_nil(k.revoked_at)),
           set: [revoked_at: DateTime.utc_now(:second)]
         ) do
      {1, _} -> :ok
      {0, _} -> {:error, :not_found}
    end
  end

  # ---- What each principal may do --------------------------------------------

  @doc "The account a principal acts for; nil for an admin."
  @spec account_id(principal()) :: integer() | nil
  def account_id({:admin, _key}), do: nil
  def account_id({:agent, %ApiKey{account_id: id}}), do: id
  def account_id({:session, id}), do: id

  @doc """
  Whether the principal may see `account_id`: an admin may see any account,
  anyone else only their own. The id may come straight from a request
  (`"2"` or `2`), so it is cast first.
  """
  @spec authorize_read(principal(), term()) :: :ok | {:error, :forbidden}
  def authorize_read({:admin, _key}, _account_id), do: :ok

  def authorize_read(principal, account_id) do
    own = account_id(principal)

    case Ecto.Type.cast(:id, account_id) do
      {:ok, ^own} -> :ok
      _ -> {:error, :forbidden}
    end
  end

  @doc """
  Admin-only actions: creating accounts, setup codes, deposits and seeing
  everyone. An admin key, or the wallet of an admin account. The flag is read
  from the database on every request, so taking it away works at once, even
  for a session already open. An agent never has it, whoever its owner is.
  """
  @spec authorize_admin(principal()) :: :ok | {:error, :forbidden}
  def authorize_admin({:admin, _key}), do: :ok

  def authorize_admin({:session, id}) do
    if Repo.exists?(from a in Account, where: a.id == ^id and a.admin),
      do: :ok,
      else: {:error, :forbidden}
  end

  def authorize_admin(_principal), do: {:error, :forbidden}

  @doc """
  Checks a deposit made from an admin's wallet: the admin must have signed
  exactly this payment (from the external account, to, amount and
  idempotency key) with their wallet key, the same way a person signs a
  payment. A stolen session token alone cannot mint sats.
  """
  @spec authorize_signed_deposit(principal(), map(), String.t(), binary()) ::
          :ok | {:error, :forbidden | :invalid_signature}
  def authorize_signed_deposit({:session, id} = principal, attrs, idempotency_key, sig) do
    message = Signing.payment_message(attrs.from_id, attrs.to_id, attrs.amount, idempotency_key)

    with :ok <- authorize_admin(principal),
         {:ok, %Account{public_key: public_key}} <- Ledger.get_account(id) do
      if Signing.valid?(message, sig, public_key), do: :ok, else: {:error, :invalid_signature}
    end
  end

  def authorize_signed_deposit(_principal, _attrs, _key, _sig), do: {:error, :forbidden}

  @doc "Grants or takes away admin rights, by email or tag (`mix sats.admin`)."
  @spec set_admin(String.t(), boolean()) :: {:ok, Account.t()} | {:error, :not_found}
  def set_admin(email_or_tag, admin?) do
    key = if String.contains?(email_or_tag, "@"), do: :email, else: :tag

    case Repo.get_by(Account, [{key, String.downcase(email_or_tag)}, kind: "user"]) do
      nil -> {:error, :not_found}
      account -> {:ok, account |> Ecto.Changeset.change(admin: admin?) |> Repo.update!()}
    end
  end

  defp new_token(prefix),
    do: prefix <> Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)

  defp hash(token), do: :crypto.hash(:sha256, token)
end
