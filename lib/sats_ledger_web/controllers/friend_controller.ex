defmodule SatsLedgerWeb.FriendController do
  @moduledoc """
  A person's own corner: their profile (name and tag), and their friends.
  A wallet session or an agent key may use these; an admin key acts for no
  account, so it is refused.
  """
  use SatsLedgerWeb, :controller

  alias SatsLedger.{Auth, Friends, Ledger}
  alias SatsLedgerWeb.AccountJSON

  action_fallback SatsLedgerWeb.FallbackController

  # `admin` tells the wallet whether to show its admin tab. It may only do
  # anything with it from a wallet session: an agent is never an admin.
  def me(conn, _params) do
    with {:ok, id} <- own_account(conn),
         {:ok, account} <- Ledger.get_account(id) do
      admin? = Auth.authorize_admin(conn.assigns.principal) == :ok
      public_key = account.public_key && Base.url_encode64(account.public_key, padding: false)

      json(
        conn,
        AccountJSON.show(%{account: account, balance: Ledger.balance(id)})
        |> Map.merge(%{
          admin: admin?,
          email: account.email,
          public_key: public_key,
          confirm_payments: account.confirm_payments
        })
      )
    end
  end

  # Body: `name` and/or `confirm_payments`. Only the person, from their
  # wallet, may change how payments are confirmed; an agent may only rename.
  def update(conn, params) do
    fields =
      if match?({:session, _}, conn.assigns.principal),
        do: ["name", "confirm_payments"],
        else: ["name"]

    with {:ok, id} <- own_account(conn),
         {:ok, account} <- Ledger.update_profile(id, Map.take(params, fields)) do
      json(conn, AccountJSON.show(%{account: account, balance: Ledger.balance(id)}))
    end
  end

  # Body: {"tag": "ana#4821"}. Asks them to be friends. Replies 201 with
  # `status: "requested"` while it waits for them, or 200 with
  # `status: "friends"` when they already are, or had asked first.
  def add(conn, params) do
    with {:ok, id} <- own_account(conn),
         {:ok, status, other} <- Friends.request_by_tag(id, params["tag"]) do
      conn
      |> put_status(if status == :requested, do: :created, else: :ok)
      |> json(Map.put(person(other), :status, status))
    end
  end

  # The open requests: `incoming` to answer, `outgoing` waiting on others.
  def requests(conn, _params) do
    with {:ok, id} <- own_account(conn) do
      %{incoming: incoming, outgoing: outgoing} = Friends.requests(id)

      json(conn, %{
        incoming: Enum.map(incoming, &person/1),
        outgoing: Enum.map(outgoing, &person/1)
      })
    end
  end

  # Only the person asked may accept, so an agent key cannot: accepting
  # someone lets the agent pay them. Agents can ask; their owner answers.
  def accept(conn, %{"id" => from_id}) do
    with {:ok, id} <- wallet_account(conn),
         {:ok, from_id} <- parse_id(from_id),
         {:ok, :friends} <- Friends.accept(id, from_id) do
      json(conn, %{status: :friends})
    end
  end

  # Declines a request you received, or cancels one you sent.
  def remove_request(conn, %{"id" => other_id}) do
    with {:ok, id} <- own_account(conn),
         {:ok, other_id} <- parse_id(other_id),
         :ok <- Friends.remove_request(id, other_id) do
      send_resp(conn, :no_content, "")
    end
  end

  defp person(account),
    do: Map.delete(AccountJSON.show(%{account: account, balance: nil}), :balance)

  # A link to send someone who has no account yet. Whoever signs up with it
  # starts as the inviter's friend. Nothing is created, and no email is sent:
  # the person shares the link however they like.
  def invite(conn, _params) do
    with {:ok, id} <- own_account(conn) do
      conn |> put_status(:created) |> json(%{invite_url: SatsLedgerWeb.Session.invite_url(id)})
    end
  end

  defp wallet_account(%{assigns: %{principal: {:session, id}}}), do: {:ok, id}
  defp wallet_account(_conn), do: {:error, :forbidden}

  defp parse_id(value) do
    case Integer.parse(value) do
      {id, ""} -> {:ok, id}
      _ -> {:error, :not_found}
    end
  end

  defp own_account(conn) do
    case Auth.account_id(conn.assigns.principal) do
      nil -> {:error, :forbidden}
      id -> {:ok, id}
    end
  end
end
