defmodule Free4chatWeb.PeerChannel do
  @moduledoc """
  Phoenix control channel for chat and Cloudflare Raw SFU signaling.

  Each channel owns one Cloudflare session. Negotiations are serialized here;
  RTP/SRTP flows directly between the browser and Cloudflare.
  """

  use Phoenix.Channel

  require Logger

  alias Free4chat.Cloudflare.Realtime.{Client, Error}

  @default_ice_servers [%{"urls" => "stun:stun.cloudflare.com:3478"}]

  @impl true
  def join("room:" <> room_id, %{"displayName" => name}, socket)
      when byte_size(room_id) in 1..64 and byte_size(name) in 1..32 do
    with {:ok, client} <- Client.new(),
         {:ok, room} <- find_or_start_room(room_id) do
      peer_id = UUID.uuid4()
      Process.monitor(room)
      participants = Free4chat.Room.add_peer(room, self(), peer_id, name)

      socket =
        Phoenix.Socket.assign(socket, %{
          local_mids: [],
          media_operation: nil,
          media_ready: false,
          name: name,
          peer_id: peer_id,
          pending_published: [],
          pending_tracks: %{},
          remote_mids: %{},
          room_id: room_id,
          room_pid: room,
          session_id: nil,
          sfu_client: client
        })

      {:ok, %{peerId: peer_id, participants: participants, iceServers: @default_ice_servers},
       socket}
    else
      {:error, %Error{code: :not_configured}} ->
        {:error, %{reason: "media provider is not configured"}}

      {:error, reason} ->
        Logger.error("Failed to join room", reason: inspect(reason))
        {:error, %{reason: "failed to join room"}}
    end
  end

  def join("room:" <> _room_id, _params, _socket),
    do: {:error, %{reason: "invalid room or display name"}}

  @impl true
  def handle_in(
        "media:join",
        %{"sessionDescription" => description, "tracks" => tracks},
        %{assigns: %{session_id: nil}} = socket
      )
      when is_map(description) and is_list(tracks) and tracks != [] do
    client = socket.assigns.sfu_client
    peer_id = socket.assigns.peer_id
    tracks = unique_local_track_names(tracks, peer_id)

    with :ok <- validate_join_payload(description, tracks),
         {:ok, %{"sessionId" => session_id}} <-
           Client.create_session(client, correlation_id: peer_id, third_party: false),
         {:ok, response} <- Client.publish_tracks(client, session_id, description, tracks),
         %{"sessionDescription" => answer} when is_map(answer) <- response do
      published_tracks = published_tracks(response, tracks)

      socket =
        socket
        |> assign(:session_id, session_id)
        |> assign(:local_mids, mids(response, tracks))
        |> assign(:pending_published, published_tracks)
        |> assign(:media_ready, false)

      {:reply,
       {:ok,
        %{
          sessionId: session_id,
          sessionDescription: answer,
          tracks: track_mappings(response, tracks)
        }}, socket}
    else
      {:error, :invalid_payload} ->
        {:reply, {:error, %{error: "invalid media join"}}, socket}

      {:error, %Error{} = error} ->
        media_reply_error(error, socket)

      _invalid ->
        media_reply_error(:invalid_provider_response, socket)
    end
  end

  def handle_in("media:join", _payload, socket),
    do: {:reply, {:error, %{error: "invalid media join"}}, socket}

  def handle_in("media:ready", %{"sessionId" => session_id}, socket)
      when session_id == socket.assigns.session_id do
    if socket.assigns.media_ready do
      {:reply, {:ok, %{}}, socket}
    else
      existing_tracks =
        Free4chat.Room.register_media(
          socket.assigns.room_pid,
          socket.assigns.peer_id,
          session_id,
          socket.assigns.pending_published
        )

      socket =
        socket
        |> assign(:media_ready, true)
        |> assign(:pending_published, [])
        |> enqueue_tracks(existing_tracks)
        |> maybe_start_subscription()

      {:reply, {:ok, %{}}, socket}
    end
  end

  def handle_in("media:ready", _payload, socket),
    do: {:reply, {:error, %{error: "invalid media session"}}, socket}

  def handle_in(
        "media:renegotiate",
        %{
          "negotiationId" => negotiation_id,
          "sessionId" => session_id,
          "sessionDescription" => description
        },
        socket
      ) do
    expected = socket.assigns.media_operation

    if expected == {:awaiting_answer, negotiation_id} and session_id == socket.assigns.session_id and
         valid_description?(description, "answer") do
      case Client.renegotiate(socket.assigns.sfu_client, session_id, description) do
        {:ok, _response} ->
          socket = socket |> assign(:media_operation, nil) |> maybe_start_subscription()
          {:reply, {:ok, %{}}, socket}

        {:error, %Error{} = error} ->
          media_reply_error(error, socket)
      end
    else
      {:reply, {:error, %{error: "stale or invalid negotiation"}}, socket}
    end
  end

  def handle_in("media:mute-changed", %{"muted" => muted}, socket) when is_boolean(muted) do
    Free4chat.Room.set_muted(socket.assigns.room_pid, socket.assigns.peer_id, muted)
    {:reply, {:ok, %{}}, socket}
  end

  def handle_in("media:leave", %{"sessionId" => session_id}, socket)
      when session_id == socket.assigns.session_id do
    close_all_tracks(socket)
    Free4chat.Room.unregister_media(socket.assigns.room_pid, socket.assigns.peer_id)

    socket =
      Phoenix.Socket.assign(socket, %{
        local_mids: [],
        media_operation: nil,
        media_ready: false,
        pending_published: [],
        pending_tracks: %{},
        remote_mids: %{},
        session_id: nil
      })

    {:reply, {:ok, %{}}, socket}
  end

  def handle_in("media:leave", _payload, socket),
    do: {:reply, {:error, %{error: "invalid media session"}}, socket}

  def handle_in("textEvent", %{"data" => text}, socket)
      when is_binary(text) and byte_size(text) <= 4_000 do
    Free4chat.Room.send_text(socket.assigns.room_pid, socket.assigns.peer_id, text)
    {:noreply, socket}
  end

  def handle_in("textEvent", _payload, socket), do: {:noreply, socket}

  @impl true
  def handle_info({:remote_tracks_available, tracks}, socket) do
    {:noreply, socket |> enqueue_tracks(tracks) |> maybe_start_subscription()}
  end

  def handle_info({:subscription_result, operation_ref, tracks, result}, socket) do
    case socket.assigns.media_operation do
      {:requesting_offer, ^operation_ref} -> handle_subscription_result(socket, tracks, result)
      _stale -> {:noreply, socket}
    end
  end

  def handle_info({:remote_tracks_removed, peer_id}, socket) do
    mids = Map.get(socket.assigns.remote_mids, peer_id, [])

    if socket.assigns.session_id && mids != [] do
      close_tracks_async(socket.assigns.sfu_client, socket.assigns.session_id, mids)
    end

    {:noreply, assign(socket, :remote_mids, Map.delete(socket.assigns.remote_mids, peer_id))}
  end

  def handle_info({:peer_joined, peer}, socket) do
    push(socket, "peerJoined", peer)
    {:noreply, socket}
  end

  def handle_info({:peer_left, peer}, socket) do
    push(socket, "peerLeft", peer)
    {:noreply, socket}
  end

  def handle_info({:peer_muted, peer}, socket) do
    push(socket, "peerMuted", peer)
    {:noreply, socket}
  end

  def handle_info({:text_event, event}, socket) do
    push(socket, "textEvent", %{data: event})
    {:noreply, socket}
  end

  def handle_info({:DOWN, _ref, :process, pid, _reason}, socket)
      when pid == socket.assigns.room_pid do
    {:stop, :normal, socket}
  end

  @impl true
  def terminate(_reason, socket) do
    close_all_tracks(socket)
    :ok
  end

  defp find_or_start_room(room_id) do
    case :global.whereis_name(room_id) do
      :undefined ->
        case Free4chat.Room.start(%{room_id: room_id}, name: {:global, room_id}) do
          {:error, {:already_started, room}} -> {:ok, room}
          result -> result
        end

      room ->
        {:ok, room}
    end
  end

  defp enqueue_tracks(socket, tracks) do
    pending =
      Enum.reduce(tracks, socket.assigns.pending_tracks, fn track, acc ->
        case {track["sessionId"], track["trackName"]} do
          {session_id, track_name} when is_binary(session_id) and is_binary(track_name) ->
            Map.put(acc, {session_id, track_name}, track)

          _invalid ->
            acc
        end
      end)

    assign(socket, :pending_tracks, pending)
  end

  defp maybe_start_subscription(%{assigns: %{session_id: nil}} = socket), do: socket

  defp maybe_start_subscription(%{assigns: %{media_ready: false}} = socket), do: socket

  defp maybe_start_subscription(%{assigns: %{media_operation: operation}} = socket)
       when operation != nil, do: socket

  defp maybe_start_subscription(%{assigns: %{pending_tracks: pending}} = socket)
       when pending == %{}, do: socket

  defp maybe_start_subscription(socket) do
    tracks = Map.values(socket.assigns.pending_tracks)
    request_tracks = Enum.map(tracks, &Map.drop(&1, ["peerId"]))
    operation_ref = make_ref()
    owner = self()
    client = socket.assigns.sfu_client
    session_id = socket.assigns.session_id

    case Task.Supervisor.start_child(Free4chat.RealtimeTaskSupervisor, fn ->
           result = Client.subscribe_tracks(client, session_id, request_tracks)
           send(owner, {:subscription_result, operation_ref, tracks, result})
         end) do
      {:ok, _pid} ->
        Phoenix.Socket.assign(socket, %{
          media_operation: {:requesting_offer, operation_ref},
          pending_tracks: %{}
        })

      {:error, reason} ->
        Logger.error("Failed to start SFU subscription task", reason: inspect(reason))
        push(socket, "mediaError", %{error: "media signaling is unavailable", retryable: true})
        socket
    end
  end

  defp handle_subscription_result(socket, tracks, {:ok, response}) do
    mappings = track_mappings(response, tracks)
    remote_mids = add_remote_mids(socket.assigns.remote_mids, mappings)
    push(socket, "mediaTrackMappings", %{tracks: mappings})

    case response["sessionDescription"] do
      description when is_map(description) ->
        negotiation_id = UUID.uuid4()

        push(socket, "mediaRemoteOffer", %{
          negotiationId: negotiation_id,
          sessionDescription: description,
          tracks: mappings
        })

        {:noreply,
         Phoenix.Socket.assign(socket, %{
           media_operation: {:awaiting_answer, negotiation_id},
           remote_mids: remote_mids
         })}

      _no_negotiation ->
        socket =
          socket
          |> assign(:media_operation, nil)
          |> assign(:remote_mids, remote_mids)
          |> maybe_start_subscription()

        {:noreply, socket}
    end
  end

  defp handle_subscription_result(socket, _tracks, {:error, %Error{} = error}) do
    Logger.warning(
      "Cloudflare SFU track subscription failed " <>
        "operation=#{error.operation} code=#{inspect(error.code)} " <>
        "status=#{inspect(error.status)} retryable=#{error.retryable}"
    )

    push(socket, "mediaError", %{
      error: "failed to subscribe to a participant",
      retryable: error.retryable
    })

    {:noreply, assign(socket, :media_operation, nil)}
  end

  defp media_reply_error(%Error{} = error, socket) do
    {:reply, {:error, %{error: "media signaling failed", retryable: error.retryable}}, socket}
  end

  defp media_reply_error(:invalid_provider_response, socket) do
    {:reply, {:error, %{error: "invalid media provider response", retryable: false}}, socket}
  end

  defp unique_local_track_names(tracks, peer_id) do
    tracks
    |> Enum.with_index(1)
    |> Enum.map(fn {track, index} ->
      suffix = if index == 1, do: "microphone", else: "microphone-#{index}"
      Map.put(track, "trackName", "#{peer_id}:#{suffix}")
    end)
  end

  defp validate_join_payload(description, tracks) do
    if valid_description?(description, "offer") and length(tracks) <= 4 and
         Enum.all?(tracks, &valid_local_track?/1) do
      :ok
    else
      {:error, :invalid_payload}
    end
  end

  defp valid_description?(%{"type" => type, "sdp" => sdp}, expected_type) do
    type == expected_type and is_binary(sdp) and byte_size(sdp) in 1..1_000_000
  end

  defp valid_description?(_description, _expected_type), do: false

  defp valid_local_track?(track) when is_map(track) do
    track["kind"] == "audio" and track["location"] == "local" and
      is_binary(track["mid"]) and byte_size(track["mid"]) <= 16
  end

  defp valid_local_track?(_track), do: false

  defp published_tracks(response, requested_tracks) do
    response_tracks = Map.get(response, "tracks", [])
    tracks = if response_tracks == [], do: requested_tracks, else: response_tracks

    tracks
    |> Enum.with_index()
    |> Enum.map(fn {track, index} ->
      requested = Enum.at(requested_tracks, index, %{})

      %{
        "mid" => track["mid"] || requested["mid"],
        "trackName" => track["trackName"] || requested["trackName"]
      }
    end)
    |> Enum.filter(&is_binary(&1["trackName"]))
  end

  defp track_mappings(response, requested_tracks) do
    response
    |> Map.get("tracks", [])
    |> Enum.with_index()
    |> Enum.flat_map(fn {track, index} ->
      requested = Enum.at(requested_tracks, index, %{})
      mid = track["mid"]

      if is_binary(mid) do
        [
          %{
            mid: mid,
            peerId: requested["peerId"],
            trackName: track["trackName"] || requested["trackName"]
          }
        ]
      else
        []
      end
    end)
  end

  defp mids(response, requested_tracks) do
    response_tracks = Map.get(response, "tracks", [])
    tracks = if response_tracks == [], do: requested_tracks, else: response_tracks

    tracks
    |> Enum.map(& &1["mid"])
    |> Enum.filter(&is_binary/1)
  end

  defp add_remote_mids(remote_mids, mappings) do
    Enum.reduce(mappings, remote_mids, fn mapping, acc ->
      case {mapping.peerId, mapping.mid} do
        {peer_id, mid} when is_binary(peer_id) ->
          Map.update(acc, peer_id, [mid], &([mid | &1] |> Enum.uniq()))

        _local_or_invalid ->
          acc
      end
    end)
  end

  defp close_all_tracks(%{assigns: %{session_id: nil}}), do: :ok
  defp close_all_tracks(%{assigns: assigns}) when not is_map_key(assigns, :session_id), do: :ok

  defp close_all_tracks(socket) do
    mids = socket.assigns.local_mids ++ Enum.flat_map(socket.assigns.remote_mids, &elem(&1, 1))

    if mids != [] do
      close_tracks_async(socket.assigns.sfu_client, socket.assigns.session_id, Enum.uniq(mids))
    end

    :ok
  end

  defp close_tracks_async(client, session_id, mids) do
    Task.Supervisor.start_child(Free4chat.RealtimeTaskSupervisor, fn ->
      Client.close_tracks(client, session_id, mids, force: true)
    end)
  end
end
