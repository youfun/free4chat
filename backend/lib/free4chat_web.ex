defmodule Free4chatWeb do
  @moduledoc """
  The entrypoint for defining your web interface, such
  as controllers, views, channels and so on.

  This can be used in your application as:

      use Free4chatWeb, :controller
      use Free4chatWeb, :view

  The definitions below will be executed for every view,
  controller, etc, so keep them short and clean, focused
  on imports, uses and aliases.

  Do NOT define functions inside the quoted expressions
  below. Instead, define any helper function in modules
  and import those modules here.
  """

  def controller do
    quote do
      use Phoenix.Controller, formats: [json: "View"]

      import Plug.Conn
      use Gettext, backend: Free4chatWeb.Gettext
      alias Free4chatWeb.Router.Helpers, as: Routes
    end
  end

  def view do
    quote do
      use Phoenix.View,
        root: "lib/free4chat_web/templates",
        namespace: Free4chatWeb

      # Import convenience functions from controllers
      import Phoenix.Controller,
        only: [get_flash: 1, get_flash: 2, view_module: 1, view_template: 1]

      # Include shared imports and aliases for views
      unquote(view_helpers())
    end
  end

  def router do
    quote do
      use Phoenix.Router, helpers: false

      import Plug.Conn
      import Phoenix.Controller
      import Phoenix.LiveView.Router
    end
  end

  def html do
    quote do
      use Phoenix.Component

      import Phoenix.Controller,
        only: [get_csrf_token: 0, view_module: 1, view_template: 1]

      unquote(html_helpers())
    end
  end

  def live_view do
    quote do
      use Phoenix.LiveView,
        layout: {Free4chatWeb.Layouts, :app}

      unquote(html_helpers())
    end
  end

  def live_component do
    quote do
      use Phoenix.LiveComponent
      unquote(html_helpers())
    end
  end

  def channel do
    quote do
      use Phoenix.Channel
      use Gettext, backend: Free4chatWeb.Gettext
    end
  end

  defp view_helpers do
    quote do
      import Phoenix.View
      import Free4chatWeb.ErrorHelpers
      use Gettext, backend: Free4chatWeb.Gettext
      alias Free4chatWeb.Router.Helpers, as: Routes
    end
  end

  defp html_helpers do
    quote do
      import Phoenix.HTML
      alias Phoenix.LiveView.JS
      use Gettext, backend: Free4chatWeb.Gettext

      use Phoenix.VerifiedRoutes,
        endpoint: Free4chatWeb.Endpoint,
        router: Free4chatWeb.Router,
        statics: Free4chatWeb.static_paths()
    end
  end

  @doc """
  When used, dispatch to the appropriate controller/view/etc.
  """
  defmacro __using__(which) when is_atom(which) do
    apply(__MODULE__, which, [])
  end

  def static_paths, do: ~w(assets fonts images favicon.ico robots.txt)
end
