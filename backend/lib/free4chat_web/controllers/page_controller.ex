defmodule Free4chatWeb.PageController do
  use Free4chatWeb, :controller

  def healthcheck(conn, _params) do
    conn
    |> send_resp(200, "ok")
  end

  def index(conn, _params) do
    json(conn, %{
      service: "free4chat",
      health: "/api/healthcheck",
      socket: "/socket"
    })
  end
end
