defmodule SatsLedger.Friends do
  @moduledoc """
  Who knows whom. A person sees, and may pay, only their friends.

  There are two ways to become friends:

    * ask someone by their tag (such as `ana#4821`), which they share with
      you, the way you would share a phone number. They see the request and
      accept or decline it; until then you are not friends;
    * invite someone new: they sign up with your invite link and start as
      your friend. Signing up with your link is their yes.

  A friendship is mutual, and is stored as one row per direction so that
  "my friends" is a single indexed lookup.
  """
  import Ecto.Query

  alias SatsLedger.Repo
  alias SatsLedger.Friends.{FriendRequest, Friendship}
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
  Asks whoever has `tag` to be friends. Tags are matched without regard to
  case or a leading `@`.

  Returns `{:ok, :requested, account}` when a request now waits for them,
  and `{:ok, :friends, account}` when they are already a friend, or had
  already asked this account: asking back counts as accepting. Asking twice
  is still one request.
  """
  @spec request_by_tag(integer(), String.t()) ::
          {:ok, :requested | :friends, Account.t()} | {:error, :not_found | :same_account}
  def request_by_tag(account_id, tag) when is_binary(tag) do
    tag = tag |> String.trim() |> String.trim_leading("@") |> String.downcase()

    case Repo.get_by(Account, tag: tag, kind: "user") do
      nil -> {:error, :not_found}
      %Account{id: ^account_id} -> {:error, :same_account}
      other -> request(account_id, other)
    end
  end

  def request_by_tag(_account_id, _tag), do: {:error, :not_found}

  defp request(account_id, other) do
    cond do
      friends?(account_id, other.id) ->
        {:ok, :friends, other}

      request_exists?(other.id, account_id) ->
        {:ok, :friends} = accept(account_id, other.id)
        {:ok, :friends, other}

      true ->
        Repo.insert_all(
          FriendRequest,
          [%{from_id: account_id, to_id: other.id, inserted_at: DateTime.utc_now(:second)}],
          on_conflict: :nothing
        )

        {:ok, :requested, other}
    end
  end

  defp request_exists?(from_id, to_id),
    do: Repo.exists?(from r in FriendRequest, where: r.from_id == ^from_id and r.to_id == ^to_id)

  @doc """
  Accepts `from_id`'s request to `account_id`: the request goes, and the
  two become friends, in one transaction so neither happens without the
  other.
  """
  @spec accept(integer(), integer()) :: {:ok, :friends} | {:error, :not_found}
  def accept(account_id, from_id) do
    # Only a request *to* this account can be accepted, never one it sent.
    received = from r in FriendRequest, where: r.from_id == ^from_id and r.to_id == ^account_id

    Repo.transaction(fn ->
      case Repo.delete_all(received) do
        {0, _} ->
          Repo.rollback(:not_found)

        {_, _} ->
          # Also clear one this account had sent the other way, now moot.
          delete_requests(account_id, from_id)
          befriend(account_id, from_id)
      end
    end)
    |> case do
      {:ok, {:ok, :friends}} -> {:ok, :friends}
      {:error, :not_found} -> {:error, :not_found}
    end
  end

  @doc """
  Removes a request between the two accounts, whichever way it goes:
  declining one you received, or cancelling one you sent.
  """
  @spec remove_request(integer(), integer()) :: :ok | {:error, :not_found}
  def remove_request(account_id, other_id) do
    if delete_requests(account_id, other_id) > 0, do: :ok, else: {:error, :not_found}
  end

  # Both directions: declining and cancelling are the same delete.
  defp delete_requests(a, b) do
    {count, _} =
      Repo.delete_all(
        from r in FriendRequest,
          where: (r.from_id == ^a and r.to_id == ^b) or (r.from_id == ^b and r.to_id == ^a)
      )

    count
  end

  @doc """
  The account's open requests, oldest first: `incoming` from people who
  asked it, `outgoing` to people it asked.
  """
  @spec requests(integer()) :: %{incoming: [Account.t()], outgoing: [Account.t()]}
  def requests(account_id) do
    incoming =
      from r in FriendRequest,
        join: a in Account,
        on: a.id == r.from_id,
        where: r.to_id == ^account_id,
        order_by: r.inserted_at,
        select: a

    outgoing =
      from r in FriendRequest,
        join: a in Account,
        on: a.id == r.to_id,
        where: r.from_id == ^account_id,
        order_by: r.inserted_at,
        select: a

    %{incoming: Repo.all(incoming), outgoing: Repo.all(outgoing)}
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
