defmodule SatsLedgerWeb do
  @moduledoc """
  The entrypoint for defining the web interface: the router and the
  controllers of the JSON API.

  This can be used in your application as:

      use SatsLedgerWeb, :controller

  The definitions below will be executed for every controller,
  component, etc, so keep them short and clean, focused
  on imports, uses and aliases.

  Do NOT define functions inside the quoted expressions
  below. Instead, define additional modules and import
  those modules here.
  """

  def static_paths, do: ~w(assets fonts images favicon.ico robots.txt)

  def router do
    quote do
      use Phoenix.Router, helpers: false

      # Import common connection and controller functions to use in pipelines
      import Plug.Conn
      import Phoenix.Controller
    end
  end

  def controller do
    quote do
      use Phoenix.Controller, formats: [:json]

      import Plug.Conn

      unquote(verified_routes())
    end
  end

  def verified_routes do
    quote do
      use Phoenix.VerifiedRoutes,
        endpoint: SatsLedgerWeb.Endpoint,
        router: SatsLedgerWeb.Router,
        statics: SatsLedgerWeb.static_paths()
    end
  end

  @doc """
  When used, dispatch to the router or controller definition above.
  """
  defmacro __using__(which) when is_atom(which) do
    apply(__MODULE__, which, [])
  end
end
