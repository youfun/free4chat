defmodule Free4chatWeb.PeerChannel do
  @moduledoc """
  Signaling channel: SDP offer/answer, trickle ICE, mute, and text chat.
  """

  use Phoenix.Channel

  require Logger

  alias Free4chat.{Peer, Room}

  @impl true
  def join("room:" <> room_id, params, socket) do
    name = params["displayName"] || "anonymous"

    case find_or_start_room(room_id) do
      {:ok, room_pid} ->
        do_join(socket, room_pid, room_id, name)

      {:error, reason} ->
        Logger.error("Failed to start room #{inspect(room_id)}: #{inspect(reason)}")
        {:error, %{reason: "failed to start room"}}
    end
  end

  defp find_or_start_room(room_id) do
    case :global.whereis_name(room_id) do
      :undefined -> Room.start(%{room_id: room_id}, name: {:global, room_id})
      pid -> {:ok, pid}
    end
    |> case do
      {:ok, pid} -> {:ok, pid}
      {:error, {:already_started, pid}} -> {:ok, pid}
      {:error, reason} -> {:error, reason}
    end
  end

  defp do_join(socket, room_pid, room_id, name) do
    peer_id = UUID.uuid4()
    Process.monitor(room_pid)

    case Room.add_peer(room_pid, self(), peer_id, name) do
      {:ok, peer_id, peers} ->
        {:ok, %{peerId: peer_id, peers: peers},
         Phoenix.Socket.assign(socket, %{
           name: name,
           peer_id: peer_id,
           room_id: room_id,
           room_pid: room_pid
         })}

      {:error, _reason} ->
        {:error, %{reason: "failed to start peer"}}
    end
  end

  @impl true
  def handle_in("sdp_answer", %{"body" => body}, socket) do
    :ok = Peer.apply_sdp_answer(socket.assigns.peer_id, body)
    {:noreply, socket}
  end

  def handle_in("sdp_offer", %{"body" => _body}, socket) do
    Logger.warning("Ignoring client SDP offer from #{socket.assigns.peer_id}")
    {:noreply, socket}
  end

  def handle_in("ice_candidate", %{"body" => body}, socket) do
    :ok = Peer.add_ice_candidate(socket.assigns.peer_id, body)
    {:noreply, socket}
  end

  def handle_in("mute", %{"muted" => muted}, socket) do
    Room.set_muted(socket.assigns.room_pid, socket.assigns.peer_id, muted)
    {:noreply, socket}
  end

  def handle_in("textEvent", %{"data" => event}, socket) do
    Room.send_text(socket.assigns.room_pid, socket.assigns.peer_id, event)
    {:noreply, socket}
  end

  @impl true
  def handle_info({:sdp_offer, sdp, streams}, socket) do
    push(socket, "sdp_offer", %{body: sdp, streams: streams})
    {:noreply, socket}
  end

  def handle_info({:ice_candidate, body}, socket) do
    push(socket, "ice_candidate", %{body: body})
    {:noreply, socket}
  end

  def handle_info({:peer_joined, peer}, socket) do
    push(socket, "peer_joined", peer)
    {:noreply, socket}
  end

  def handle_info({:peer_left, peer}, socket) do
    push(socket, "peer_left", peer)
    {:noreply, socket}
  end

  def handle_info({:peer_muted, payload}, socket) do
    push(socket, "peer_muted", payload)
    {:noreply, socket}
  end

  def handle_info({:text_event, event}, socket) do
    push(socket, "textEvent", %{data: event})
    {:noreply, socket}
  end

  def handle_info({:DOWN, _ref, :process, _pid, _reason}, socket) do
    {:stop, :normal, socket}
  end

  def handle_info(_msg, socket), do: {:noreply, socket}
end
