defmodule Free4chat.Peer do
  @moduledoc """
  One ExWebRTC.PeerConnection per browser participant.

  The server is the offerer. Inbound Opus RTP is forwarded to every
  subscriber's outbound audio track.
  """

  use GenServer

  require Logger

  alias ExWebRTC.{
    ICECandidate,
    MediaStreamTrack,
    PeerConnection,
    RTPCodecParameters,
    SessionDescription
  }

  @type id :: String.t()

  @audio_codecs [
    %RTPCodecParameters{
      payload_type: 111,
      mime_type: "audio/opus",
      clock_rate: 48_000,
      channels: 2
    }
  ]

  @ice_servers [%{urls: "stun:stun.l.google.com:19302"}]

  def start_link(opts) do
    peer_id = Keyword.fetch!(opts, :peer_id)
    GenServer.start_link(__MODULE__, opts, name: registry_id(peer_id))
  end

  def registry_id(id), do: {:via, Registry, {Free4chat.PeerRegistry, id}}

  def apply_sdp_answer(id, answer), do: GenServer.call(registry_id(id), {:apply_sdp_answer, answer})
  def add_ice_candidate(id, body), do: GenServer.call(registry_id(id), {:add_ice_candidate, body})
  def notify(id, msg), do: GenServer.cast(registry_id(id), msg)

  def add_subscriber(id, subscriber_id, spec) do
    GenServer.cast(registry_id(id), {:add_subscriber, subscriber_id, spec})
  end

  @impl true
  def init(opts) do
    channel = Keyword.fetch!(opts, :channel)
    peer_id = Keyword.fetch!(opts, :peer_id)
    room = Keyword.fetch!(opts, :room)
    existing_peers = Keyword.get(opts, :existing_peers, [])

    ice_port_range = Application.get_env(:free4chat, :ice_port_range, [0])

    {:ok, pc} =
      PeerConnection.start_link(
        ice_servers: @ice_servers,
        audio_codecs: @audio_codecs,
        ice_port_range: ice_port_range
      )

    Process.monitor(pc)
    Process.link(channel)

    state = %{
      channel: channel,
      inbound_audio: nil,
      outbound: %{},
      pc: pc,
      peer_id: peer_id,
      pending_peers: MapSet.new(),
      peer_tracks: %{},
      room: room
    }

    {:ok, state, {:continue, {:initial_offer, existing_peers}}}
  end

  @impl true
  def handle_continue({:initial_offer, peer_ids}, %{pc: pc} = state) do
    {:ok, _tr} = PeerConnection.add_transceiver(pc, :audio, direction: :recvonly)

    outbound =
      Map.new(peer_ids, fn remote_id ->
        {remote_id, add_outbound_audio(pc)}
      end)

    {:noreply, send_offer(%{state | outbound: outbound})}
  end

  @impl true
  def handle_call({:apply_sdp_answer, answer_sdp}, _from, %{pc: pc} = state) do
    desc = %SessionDescription{type: :answer, sdp: answer_sdp}

    state =
      case PeerConnection.set_remote_description(pc, desc) do
        :ok ->
          state
          |> subscribe_to_new_tracks()
          |> handle_pending_peers()

        {:error, reason} ->
          Logger.warning("SDP answer rejected for #{state.peer_id}: #{inspect(reason)}")
          state
      end

    {:reply, :ok, state}
  end

  def handle_call({:add_ice_candidate, body}, _from, %{pc: pc} = state) do
    candidate =
      body
      |> Jason.decode!()
      |> ICECandidate.from_json()

    :ok = PeerConnection.add_ice_candidate(pc, candidate)
    {:reply, :ok, state}
  end

  @impl true
  def handle_cast({:add_subscriber, subscriber_id, spec}, state) do
    {:noreply, put_in(state, [:peer_tracks, subscriber_id], spec)}
  end

  def handle_cast({:peer_added, id}, %{peer_id: id} = state), do: {:noreply, state}

  def handle_cast({:peer_added, remote_id}, %{pc: pc} = state) do
    if PeerConnection.get_signaling_state(pc) == :have_local_offer do
      {:noreply, %{state | pending_peers: MapSet.put(state.pending_peers, remote_id)}}
    else
      {:noreply, state |> add_peer(remote_id) |> send_offer()}
    end
  end

  def handle_cast({:peer_removed, remote_id}, %{pc: pc} = state) do
    if PeerConnection.get_signaling_state(pc) == :have_local_offer do
      pending =
        if MapSet.member?(state.pending_peers, remote_id) do
          MapSet.delete(state.pending_peers, remote_id)
        else
          MapSet.put(state.pending_peers, {:removed, remote_id})
        end

      {:noreply, %{state | pending_peers: pending}}
    else
      {:noreply, state |> remove_peer(remote_id) |> send_offer()}
    end
  end

  @impl true
  def handle_info({:ex_webrtc, pc, {:ice_candidate, candidate}}, %{pc: pc} = state) do
    body =
      candidate
      |> ICECandidate.to_json()
      |> Jason.encode!()

    send(state.channel, {:ice_candidate, body})
    {:noreply, state}
  end

  def handle_info({:ex_webrtc, pc, {:connection_state_change, :connected}}, %{pc: pc} = state) do
    Free4chat.Room.mark_ready(state.room, state.peer_id)
    {:noreply, state}
  end

  def handle_info({:ex_webrtc, pc, {:connection_state_change, :failed}}, %{pc: pc} = state) do
    Logger.warning("ICE failed for peer #{state.peer_id}")
    {:stop, {:shutdown, :ice_connection_failed}, state}
  end

  def handle_info({:ex_webrtc, pc, {:track, track}}, %{pc: pc} = state) do
    inbound = if track.kind == :audio, do: track.id, else: state.inbound_audio
    {:noreply, %{state | inbound_audio: inbound}}
  end

  def handle_info({:ex_webrtc, pc, {:rtp, track_id, _rid, packet}}, %{pc: pc} = state) do
    if track_id == state.inbound_audio do
      Enum.each(state.peer_tracks, fn {_peer, spec} ->
        _ = PeerConnection.send_rtp(spec.pc, spec.audio, packet)
      end)
    end

    {:noreply, state}
  end

  def handle_info({:ex_webrtc, _pc, {:signaling_state_change, _state}}, state),
    do: {:noreply, state}

  def handle_info({:ex_webrtc, _pc, _event}, state), do: {:noreply, state}

  def handle_info({:DOWN, _ref, :process, pc, reason}, %{pc: pc} = state) do
    Logger.warning("PeerConnection exited for #{state.peer_id}: #{inspect(reason)}")
    {:stop, {:shutdown, :peer_connection_closed}, state}
  end

  def handle_info(_msg, state), do: {:noreply, state}

  defp add_peer(state, remote_id) do
    tracks = add_outbound_audio(state.pc)
    put_in(state, [:outbound, remote_id], tracks)
  end

  defp remove_peer(state, remote_id) do
    {_, state} = pop_in(state, [:peer_tracks, remote_id])
    {spec, state} = pop_in(state, [:outbound, remote_id])

    if spec do
      _ = PeerConnection.stop_transceiver(state.pc, spec.transceiver)
    end

    state
  end

  defp add_outbound_audio(pc) do
    stream_id = MediaStreamTrack.generate_stream_id()
    track = MediaStreamTrack.new(:audio, [stream_id])
    {:ok, tr} = PeerConnection.add_transceiver(pc, :audio, direction: :sendonly)
    :ok = PeerConnection.replace_track(pc, tr.sender.id, track)

    %{
      audio: track.id,
      stream: stream_id,
      subscribed?: false,
      transceiver: tr.id
    }
  end

  defp subscribe_to_new_tracks(state) do
    outbound =
      Map.new(state.outbound, fn {peer, spec} ->
        unless spec.subscribed? do
          add_subscriber(peer, state.peer_id, %{pc: state.pc, audio: spec.audio})
        end

        {peer, %{spec | subscribed?: true}}
      end)

    %{state | outbound: outbound}
  end

  defp handle_pending_peers(state) do
    if Enum.empty?(state.pending_peers) do
      state
    else
      state.pending_peers
      |> Enum.reduce(state, fn
        {:removed, peer}, acc -> remove_peer(acc, peer)
        peer, acc -> add_peer(acc, peer)
      end)
      |> send_offer()
      |> Map.put(:pending_peers, MapSet.new())
    end
  end

  defp send_offer(%{pc: pc} = state) do
    {:ok, offer} = PeerConnection.create_offer(pc)
    :ok = PeerConnection.set_local_description(pc, offer)

    streams =
      Enum.map(state.outbound, fn {peer_id, spec} ->
        %{peerId: peer_id, streamId: spec.stream}
      end)

    send(state.channel, {:sdp_offer, offer.sdp, streams})
    state
  end
end
