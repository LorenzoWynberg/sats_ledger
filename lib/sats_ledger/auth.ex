defmodule SatsLedger.Auth do
  @moduledoc """
  API keys, and what each key may do.

  A key is a random token shown once when it is created. Only its SHA-256 hash
  is stored, so a leaked database does not leak working keys. Because the
  token is 32 random bytes, a plain hash is enough: there is nothing to guess,
  so the slow, salted hashes used for passwords are not needed here.
  """
  import Ecto.Query

  alias SatsLedger.Repo
  alias SatsLedger.Auth.ApiKey
  alias SatsLedger.Ledger
  alias SatsLedger.Ledger.Account

  @prefix "sk_"

  @doc """
  Creates a key and returns `{:ok, token, key}`. The token is never stored:
  hand it to its user now, it cannot be shown again.

  `account_id: nil` makes an admin key. The account must be a user account:
  the external account is the outside world, and nobody acts for it.
  """
  @spec create_key(String.t(), integer() | nil) ::
          {:ok, String.t(), ApiKey.t()} | {:error, :not_found | :not_a_user_account}
  def create_key(name, account_id \\ nil) do
    with :ok <- check_account(account_id) do
      token = @prefix <> Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)

      key =
        Repo.insert!(%ApiKey{name: name, account_id: account_id, token_hash: hash(token)})

      {:ok, token, key}
    end
  end

  defp check_account(nil), do: :ok

  defp check_account(account_id) do
    case Ledger.get_account(account_id) do
      {:ok, %Account{kind: "user"}} -> :ok
      {:ok, _external} -> {:error, :not_a_user_account}
      error -> error
    end
  end

  @doc "Finds the live (not revoked) key for a token."
  @spec authenticate(term()) :: {:ok, ApiKey.t()} | {:error, :unauthorized}
  def authenticate(@prefix <> _ = token) do
    query = from k in ApiKey, where: k.token_hash == ^hash(token) and is_nil(k.revoked_at)

    case Repo.one(query) do
      %ApiKey{} = key -> {:ok, key}
      nil -> {:error, :unauthorized}
    end
  end

  def authenticate(_token), do: {:error, :unauthorized}

  @doc "Revokes a key: it stops working at once and cannot be restored."
  @spec revoke_key(integer()) :: :ok | {:error, :not_found}
  def revoke_key(id) do
    now = DateTime.utc_now(:second)

    case Repo.update_all(from(k in ApiKey, where: k.id == ^id and is_nil(k.revoked_at)),
           set: [revoked_at: now]
         ) do
      {1, _} -> :ok
      {0, _} -> {:error, :not_found}
    end
  end

  @spec admin?(ApiKey.t()) :: boolean()
  def admin?(%ApiKey{account_id: nil}), do: true
  def admin?(%ApiKey{}), do: false

  @doc """
  Whether `key` may see or act on `account_id`: an admin may, an account key
  only for its own account. Used both to read an account and to send from it.
  The id may come straight from a request (`"2"` or `2`), so it is cast first.
  """
  @spec authorize_account(ApiKey.t(), term()) :: :ok | {:error, :forbidden}
  def authorize_account(%ApiKey{account_id: nil}, _account_id), do: :ok

  def authorize_account(%ApiKey{account_id: own}, account_id) do
    case Ecto.Type.cast(:id, account_id) do
      {:ok, ^own} -> :ok
      _ -> {:error, :forbidden}
    end
  end

  @doc "Admin-only actions: creating accounts, deposits, reading everything."
  @spec authorize_admin(ApiKey.t()) :: :ok | {:error, :forbidden}
  def authorize_admin(key), do: if(admin?(key), do: :ok, else: {:error, :forbidden})

  defp hash(token), do: :crypto.hash(:sha256, token)
end
