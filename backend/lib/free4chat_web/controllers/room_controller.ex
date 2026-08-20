defmodule Free4chatWeb.RoomController do
  use Free4chatWeb, :controller

  def scrape(conn, %{"room_id" => id}) do
    response =
      case :global.whereis_name(id) do
        :undefined -> %{peers: 0, media_peers: 0}
        room -> Free4chat.Room.stats(room)
      end

    json(conn, response)
  end
end
