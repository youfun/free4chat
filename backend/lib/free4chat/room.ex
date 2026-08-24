defmodule Free4chat.Room do
  @moduledoc """
  Named-room registry for Elixir WebRTC peers.

  Each peer owns an ExWebRTC.PeerConnection. This process only tracks
  membership and tells existing peers when someone becomes ICE-ready.
  """

  use GenServer

  require Logger

  alias Free4chat.{Peer, PeerSupervisor}

  @spec start(map(), keyword()) :: GenServer.on_start()
  def start(init_arg, opts), do: GenServer.start(__MODULE__, init_arg, opts)

  @spec add_peer(pid(), pid(), String.t(), String.t()) ::
          {:ok, String.t(), [map()]} | {:error, term()}
  def add_peer(room, channel, peer_id, name) do
    GenServer.call(room, {:add_peer, channel, peer_id, name})
  end

  @spec mark_ready(pid(), String.t()) :: :ok
  def mark_ready(room, peer_id), do: GenServer.cast(room, {:mark_ready, peer_id})

  @spec set_muted(pid(), String.t(), boolean()) :: :ok
  def set_muted(room, peer_id, muted), do: GenServer.cast(room, {:set_muted, peer_id, muted})

  @spec send_text(pid(), String.t(), String.t()) :: :ok
  def send_text(room, peer_id, text), do: GenServer.cast(room, {:text, peer_id, text})

  @spec stats(pid()) :: map()
  def stats(room), do: GenServer.call(room, :stats)

  @impl true
  def init(%{room_id: room_id}) do
    Logger.info("Spawning Elixir WebRTC room", room: room_id)
    {:ok, %{room_id: room_id, peers: %{}}}
  end

  @impl true
  def handle_call({:add_peer, channel, peer_id, name}, _from, state) do
    present_peers = Enum.map(state.peers, fn {_id, peer} -> public_peer(peer) end)
    ready_ids =
      state.peers
      |> Enum.filter(fn {_id, peer} -> peer.ready end)
      |> Enum.map(&elem(&1, 0))

    opts = [
      channel: channel,
      existing_peers: ready_ids,
      peer_id: peer_id,
      room: self()
    ]

    case PeerSupervisor.start_peer(opts) do
      {:ok, peer_pid} ->
        Process.monitor(channel)
        Process.monitor(peer_pid)

        peer = %{
          channel: channel,
          id: peer_id,
          muted: false,
          name: name,
          peer_pid: peer_pid,
          ready: false
        }

        state = put_in(state, [:peers, peer_id], peer)
        broadcast(state, peer_id, {:peer_joined, public_peer(peer)})
        {:reply, {:ok, peer_id, present_peers}, state}

      {:error, reason} ->
        {:reply, {:error, reason}, state}
    end
  end

  def handle_call(:stats, _from, state) do
    media_peers = Enum.count(state.peers, fn {_id, peer} -> peer.ready end)
    {:reply, %{peers: map_size(state.peers), media_peers: media_peers}, state}
  end

  @impl true
  def handle_cast({:mark_ready, peer_id}, state) do
    case state.peers[peer_id] do
      nil ->
        {:noreply, state}

      %{ready: true} ->
        {:noreply, state}

      peer ->
        state = put_in(state, [:peers, peer_id], %{peer | ready: true})
        notify_peers(state, peer_id, {:peer_added, peer_id})
        {:noreply, state}
    end
  end

  def handle_cast({:set_muted, peer_id, muted}, state) do
    state =
      case state.peers[peer_id] do
        nil -> state
        peer -> put_in(state, [:peers, peer_id], %{peer | muted: muted})
      end

    broadcast(state, peer_id, {:peer_muted, %{peerId: peer_id, muted: muted}})
    {:noreply, state}
  end

  def handle_cast({:text, peer_id, text}, state) do
    broadcast(state, peer_id, {:text_event, %{peerId: peer_id, text: text}})
    {:noreply, state}
  end

  @impl true
  def handle_info({:DOWN, _ref, :process, pid, _reason}, state) do
    case Enum.find(state.peers, fn {_id, peer} ->
           peer.channel == pid or peer.peer_pid == pid
         end) do
      {peer_id, peer} ->
        channel_gone? = pid == peer.channel

        if channel_gone? do
          _ = PeerSupervisor.terminate_peer(peer_id)
          state = update_in(state, [:peers], &Map.delete(&1, peer_id))
          notify_peers(state, peer_id, {:peer_removed, peer_id})
          broadcast(state, peer_id, {:peer_left, public_peer(peer)})
          {:noreply, state}
        else
          # ICE/media process died; keep the LiveView occupant in the roster.
          state = put_in(state, [:peers, peer_id], %{peer | ready: false, peer_pid: nil})
          notify_peers(state, peer_id, {:peer_removed, peer_id})
          {:noreply, state}
        end

      nil ->
        {:noreply, state}
    end
  end

  defp public_peer(peer), do: %{peerId: peer.id, name: peer.name, muted: peer.muted}

  defp notify_peers(state, from_id, message) do
    Enum.each(state.peers, fn
      {^from_id, _peer} -> :ok
      {id, _peer} -> Peer.notify(id, message)
    end)
  end

  defp broadcast(state, from_id, message) do
    Enum.each(state.peers, fn
      {^from_id, _peer} -> :ok
      {_id, peer} -> send(peer.channel, message)
    end)
  end
end
