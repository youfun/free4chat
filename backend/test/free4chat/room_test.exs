defmodule Free4chat.RoomTest do
  use ExUnit.Case, async: true

  alias Free4chat.Room

  test "tracks peers, media routes, chat and departures without carrying media" do
    {:ok, room} = Room.start(%{room_id: "room-test"}, [])
    peer_one = forwarding_process(self())
    peer_two = forwarding_process(self())

    assert [] = Room.add_peer(room, peer_one, "peer-1", "Alice")

    assert [%{peerId: "peer-1", name: "Alice", muted: false}] =
             Room.add_peer(room, peer_two, "peer-2", "Bob")

    assert_receive {:forwarded, ^peer_one,
                    {:peer_joined, %{peerId: "peer-2", name: "Bob", muted: false}}}

    assert [] =
             Room.register_media(room, "peer-1", "session-1", [
               %{"mid" => "0", "trackName" => "peer-1:microphone"}
             ])

    assert_receive {:forwarded, ^peer_two,
                    {:remote_tracks_available,
                     [
                       %{
                         "location" => "remote",
                         "peerId" => "peer-1",
                         "sessionId" => "session-1",
                         "trackName" => "peer-1:microphone"
                       }
                     ]}}

    assert [
             %{
               "location" => "remote",
               "peerId" => "peer-1",
               "sessionId" => "session-1",
               "trackName" => "peer-1:microphone"
             }
           ] =
             Room.register_media(room, "peer-2", "session-2", [
               %{"mid" => "0", "trackName" => "peer-2:microphone"}
             ])

    Room.set_muted(room, "peer-2", true)
    assert_receive {:forwarded, ^peer_one, {:peer_muted, %{peerId: "peer-2", muted: true}}}

    Room.send_text(room, "peer-2", "hello")
    assert_receive {:forwarded, ^peer_one, {:text_event, %{peerId: "peer-2", text: "hello"}}}

    assert %{peers: 2, media_peers: 2} = Room.stats(room)

    Process.exit(peer_two, :kill)
    assert_receive {:forwarded, ^peer_one, {:peer_left, %{peerId: "peer-2"}}}
    assert_receive {:forwarded, ^peer_one, {:remote_tracks_removed, "peer-2"}}
    assert %{peers: 1, media_peers: 1} = Room.stats(room)

    Process.exit(peer_one, :kill)
  end

  defp forwarding_process(owner) do
    spawn(fn -> forward(owner) end)
  end

  defp forward(owner) do
    receive do
      message ->
        send(owner, {:forwarded, self(), message})
        forward(owner)
    end
  end
end
