defmodule Free4chatWeb.RoomController do
  use Free4chatWeb, :controller

  def scrape(conn, %{"room_id" => id}) do
    response =
      case :global.whereis_name(id) do
        :undefined -> %{error: "room not found"}
        pid -> Free4chat.Room.stats(pid)
      end
      |> inspect(pretty: true)

    text(conn, response)
  end
end
