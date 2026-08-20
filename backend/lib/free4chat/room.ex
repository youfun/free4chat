defmodule Free4chat.Room do
  @moduledoc """
  Ephemeral room registry for peers, chat metadata and Cloudflare track routes.

  Media never passes through this process. Each peer's channel owns its
  Cloudflare session and the browser sends media directly to the Raw SFU.
  """

  use GenServer

  require Logger

  @type remote_track :: %{
          required(String.t()) => String.t()
        }

  @spec start(map(), keyword()) :: GenServer.on_start()
  def start(init_arg, opts), do: GenServer.start(__MODULE__, init_arg, opts)

  @spec add_peer(pid(), pid(), String.t(), String.t()) :: [map()]
  def add_peer(room, channel, peer_id, name) do
    GenServer.call(room, {:add_peer, channel, peer_id, name})
  end

  @spec register_media(pid(), String.t(), String.t(), [map()]) :: [remote_track()]
  def register_media(room, peer_id, session_id, tracks) do
    GenServer.call(room, {:register_media, peer_id, session_id, tracks})
  end

  @spec unregister_media(pid(), String.t()) :: :ok
  def unregister_media(room, peer_id) do
    GenServer.call(room, {:unregister_media, peer_id})
  end

  @spec set_muted(pid(), String.t(), boolean()) :: :ok
  def set_muted(room, peer_id, muted) do
    GenServer.cast(room, {:set_muted, peer_id, muted})
  end

  @spec send_text(pid(), String.t(), String.t()) :: :ok
  def send_text(room, peer_id, text) do
    GenServer.cast(room, {:text, peer_id, text})
  end

  @spec stats(pid()) :: map()
  def stats(room), do: GenServer.call(room, :stats)

  @impl true
  def init(%{room_id: room_id}) do
    Logger.info("Spawning room registry", room: room_hash(room_id))
    {:ok, %{room_id: room_id, peers: %{}}}
  end

  @impl true
  def handle_call({:add_peer, channel, peer_id, name}, _from, state) do
    Process.monitor(channel)
    existing = state.peers |> Map.values() |> Enum.map(&public_peer/1)

    peer = %{
      channel: channel,
      id: peer_id,
      muted: false,
      name: name,
      published_tracks: [],
      session_id: nil
    }

    broadcast(state, peer_id, {:peer_joined, public_peer(peer)})
    {:reply, existing, put_in(state, [:peers, peer_id], peer)}
  end

  def handle_call({:register_media, peer_id, session_id, tracks}, _from, state) do
    case state.peers[peer_id] do
      nil ->
        {:reply, [], state}

      peer ->
        existing_tracks =
          state.peers
          |> Enum.reject(fn {id, _peer} -> id == peer_id end)
          |> Enum.flat_map(fn {_id, existing_peer} -> remote_tracks(existing_peer) end)

        peer = %{peer | session_id: session_id, published_tracks: tracks}
        state = put_in(state, [:peers, peer_id], peer)
        available = remote_tracks(peer)

        if available != [] do
          broadcast(state, peer_id, {:remote_tracks_available, available})
        end

        {:reply, existing_tracks, state}
    end
  end

  def handle_call({:unregister_media, peer_id}, _from, state) do
    state = update_media(state, peer_id, nil, [])
    broadcast(state, peer_id, {:remote_tracks_removed, peer_id})
    {:reply, :ok, state}
  end

  def handle_call(:stats, _from, state) do
    media_peers = Enum.count(state.peers, fn {_id, peer} -> peer.session_id != nil end)
    {:reply, %{peers: map_size(state.peers), media_peers: media_peers}, state}
  end

  @impl true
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
  def handle_info({:DOWN, _ref, :process, channel, _reason}, state) do
    case Enum.find(state.peers, fn {_id, peer} -> peer.channel == channel end) do
      nil ->
        {:noreply, state}

      {peer_id, _peer} ->
        state = %{state | peers: Map.delete(state.peers, peer_id)}
        broadcast(state, peer_id, {:peer_left, %{peerId: peer_id}})
        broadcast(state, peer_id, {:remote_tracks_removed, peer_id})

        if state.peers == %{} do
          {:stop, :normal, state}
        else
          {:noreply, state}
        end
    end
  end

  defp update_media(state, peer_id, session_id, tracks) do
    case state.peers[peer_id] do
      nil ->
        state

      peer ->
        put_in(state, [:peers, peer_id], %{
          peer
          | session_id: session_id,
            published_tracks: tracks
        })
    end
  end

  defp remote_tracks(%{session_id: nil}), do: []

  defp remote_tracks(peer) do
    Enum.map(peer.published_tracks, fn track ->
      %{
        "location" => "remote",
        "peerId" => peer.id,
        "sessionId" => peer.session_id,
        "trackName" => track["trackName"]
      }
    end)
  end

  defp public_peer(peer) do
    %{peerId: peer.id, name: peer.name, muted: peer.muted}
  end

  defp broadcast(state, excluded_peer_id, message) do
    Enum.each(state.peers, fn
      {^excluded_peer_id, _peer} -> :ok
      {_peer_id, peer} -> send(peer.channel, message)
    end)
  end

  defp room_hash(room_id) do
    :crypto.hash(:sha256, room_id) |> Base.encode16(case: :lower) |> binary_part(0, 12)
  end
end
