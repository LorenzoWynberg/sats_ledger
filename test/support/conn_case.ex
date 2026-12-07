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
  # access control can ignore it; `with_key/2` swaps in another key.
  setup tags do
    SatsLedger.DataCase.setup_sandbox(tags)
    {:ok, token, _key} = SatsLedger.Auth.create_key("test admin")
    {:ok, conn: with_key(Phoenix.ConnTest.build_conn(), token)}
  end

  @doc "Sends `token` as the request's API key."
  def with_key(conn, token) do
    Plug.Conn.put_req_header(conn, "authorization", "Bearer " <> token)
  end

  @doc "Creates a key for `account` and returns its token."
  def account_token(account) do
    {:ok, token, _key} = SatsLedger.Auth.create_key("test key", account.id)
    token
  end
end
