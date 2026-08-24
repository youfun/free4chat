defmodule Free4chatWeb.Router do
  use Free4chatWeb, :router

  pipeline :browser do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :fetch_live_flash
    plug :put_root_layout, html: {Free4chatWeb.Layouts, :root}
    plug :protect_from_forgery
    plug :put_secure_browser_headers
  end

  pipeline :api do
    plug :accepts, ["json"]
  end

  scope "/", Free4chatWeb do
    pipe_through :browser

    live "/", HomeLive
    live "/room/:room_id", RoomLive
  end

  scope "/api", Free4chatWeb do
    pipe_through :api

    get("/room/:room_id/stats", RoomController, :scrape)
    get("/healthcheck", PageController, :healthcheck)
  end

  pipeline :dashboard do
    plug :dashboard_auth
  end

  if Mix.env() in [:dev, :prod] do
    import Phoenix.LiveDashboard.Router

    scope "/" do
      pipe_through [:browser, :dashboard]

      live_dashboard "/dashboard", metrics: Free4chatWeb.Telemetry
    end
  end

  defp dashboard_auth(conn, _opts) do
    Plug.BasicAuth.basic_auth(conn,
      username: System.fetch_env!("DASHBOARD_AUTH_USERNAME"),
      password: System.fetch_env!("DASHBOARD_AUTH_PASSWORD")
    )
  end
end
