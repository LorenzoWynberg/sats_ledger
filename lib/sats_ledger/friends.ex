defmodule SatsLedger.Friends do
  @moduledoc """
  Who knows whom. A person sees, and may pay, only their friends.

  There are two ways to become friends:

    * add someone by their tag (such as `ana#4821`), which they share with
      you, the way you would share a phone number;
    * invite someone new: that makes their account, with a setup link for
      them, and the two of you start as friends.

  A friendship is mutual, and is stored as one row per direction so that
  "my friends" is a single indexed lookup.
  """
  import Ecto.Query

  alias SatsLedger.{Auth, Ledger, Repo}
  alias SatsLedger.Friends.Friendship
  alias SatsLedger.Ledger.Account

  @doc "A query that finds a row when `account_id` and `friend_id` are friends."
  def friendship_query(account_id, friend_id) do
    from f in Friendship, where: f.account_id == ^account_id and f.friend_id == ^friend_id
  end

  @doc "The ids of the account's friends."
  @spec friend_ids(integer()) :: [integer()]
  def friend_ids(account_id) do
    Repo.all(from f in Friendship, where: f.account_id == ^account_id, select: f.friend_id)
  end

  @doc "Whether two accounts are friends."
  @spec friends?(integer(), integer()) :: boolean()
  def friends?(account_id, friend_id), do: Repo.exists?(friendship_query(account_id, friend_id))

  @doc """
  Makes the account friends with whoever has `tag`. Tags are matched without
  regard to case or a leading `@`. Adding an existing friend again is fine.
  """
  @spec add_by_tag(integer(), String.t()) ::
          {:ok, Account.t()} | {:error, :not_found | :same_account}
  def add_by_tag(account_id, tag) when is_binary(tag) do
    tag = tag |> String.trim() |> String.trim_leading("@") |> String.downcase()

    case Repo.get_by(Account, tag: tag, kind: "user") do
      nil ->
        {:error, :not_found}

      %Account{id: ^account_id} ->
        {:error, :same_account}

      friend ->
        {:ok, :friends} = befriend(account_id, friend.id)
        {:ok, friend}
    end
  end

  def add_by_tag(_account_id, _tag), do: {:error, :not_found}

  @doc """
  Creates an account for someone new, named `name`, as the inviter's friend,
  and returns it with the one-time setup code for their wallet. All of it
  happens in one transaction: there is never an account without its friend.
  """
  @spec invite(integer(), map()) ::
          {:ok, Account.t(), String.t()} | {:error, Ecto.Changeset.t()}
  def invite(inviter_id, attrs) do
    Repo.transact(fn ->
      with {:ok, account} <- Ledger.create_account(attrs),
           {:ok, _} <- befriend(inviter_id, account.id),
           {:ok, code} <- Auth.new_setup_code(account.id) do
        {:ok, {account, code}}
      end
    end)
    |> case do
      {:ok, {account, code}} -> {:ok, account, code}
      error -> error
    end
  end

  @doc "Writes both directions of a friendship. Already friends is not an error."
  @spec befriend(integer(), integer()) :: {:ok, :friends}
  def befriend(account_id, friend_id) do
    now = DateTime.utc_now(:second)

    Repo.insert_all(
      Friendship,
      [
        %{account_id: account_id, friend_id: friend_id, inserted_at: now},
        %{account_id: friend_id, friend_id: account_id, inserted_at: now}
      ],
      on_conflict: :nothing
    )

    {:ok, :friends}
  end
end
