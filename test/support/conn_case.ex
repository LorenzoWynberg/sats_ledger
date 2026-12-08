defmodule SatsLedgerWeb.ConnCase do
  @moduledoc """
  This module defines the test case to be used by
  tests that require setting up a connection.

  Such tests rely on `Phoenix.ConnTest` and also
  import other functionality to make it easier
  to build common data structures and query the data layer.

  Finally, if the test case interacts with the database,
  we enable the SQL sandbox, so changes done to the database
  are reverted at the end of every test. If you are using
  PostgreSQL, you can even run database tests asynchronously
  by setting `use SatsLedgerWeb.ConnCase, async: true`, although
  this option is not recommended for other databases.
  """

  use ExUnit.CaseTemplate

  using do
    quote do
      # The default endpoint for testing
      @endpoint SatsLedgerWeb.Endpoint

      use SatsLedgerWeb, :verified_routes

      # Import conveniences for testing with connections
      import Plug.Conn
      import Phoenix.ConnTest
      import SatsLedgerWeb.ConnCase
    end
  end

  # Every test's `conn` carries an admin key, so a test that is not about
  # access control can ignore it; `with_key/2` swaps in another token.
  setup tags do
    SatsLedger.DataCase.setup_sandbox(tags)
    {:ok, token, _key} = SatsLedger.Auth.create_admin_key("test admin")
    {:ok, conn: with_key(Phoenix.ConnTest.build_conn(), token)}
  end

  @doc "Sends `token` (an `sk_` key or a session token) as the request's bearer token."
  def with_key(conn, token) do
    Plug.Conn.put_req_header(conn, "authorization", "Bearer " <> token)
  end

  @doc "A conn signed in to `account`'s wallet, as if it had signed a challenge."
  def session_conn(account) do
    token = Phoenix.Token.sign(SatsLedgerWeb.Endpoint, "session", account.id)
    with_key(Phoenix.ConnTest.build_conn(), token)
  end

  @doc "A conn holding a fresh agent key for `account`."
  def agent_conn(account, daily_limit \\ 1_000_000) do
    {token, _key} = SatsLedger.LedgerFixtures.agent_key_fixture(account, daily_limit)
    with_key(Phoenix.ConnTest.build_conn(), token)
  end
end
