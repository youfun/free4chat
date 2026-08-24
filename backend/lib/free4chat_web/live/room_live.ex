defmodule Free4chatWeb.RoomLive do
  use Free4chatWeb, :live_view

  @impl true
  def mount(%{"room_id" => room_id} = params, _session, socket) do
    nickname = params["nick"] || params["nickname"] || ""

    {:ok,
     assign(socket,
       page_title: "Room##{room_id}",
       room_id: room_id,
       nickname: nickname,
       peer_id: nil,
       error: nil,
       muted: false,
       draft: "",
       peers: [],
       messages: []
     )}
  end

  @impl true
  def handle_event("set_nick", %{"nickname" => nickname}, socket) do
    nickname = String.trim(nickname)

    if nickname == "" do
      {:noreply, assign(socket, error: "Nick name is required")}
    else
      {:noreply, assign(socket, nickname: nickname, error: nil)}
    end
  end

  def handle_event("signaling_joined", %{"peerId" => peer_id, "peers" => peers}, socket) do
    {:noreply,
     assign(socket,
       peer_id: peer_id,
       peers: Enum.map(peers, &public_peer/1),
       error: nil
     )}
  end

  def handle_event("signaling_error", %{"reason" => reason}, socket) do
    {:noreply, assign(socket, error: reason)}
  end

  def handle_event("peer_joined", peer, socket) do
    {:noreply, update(socket, :peers, &upsert_peer(&1, public_peer(peer)))}
  end

  def handle_event("peer_left", peer, socket) do
    peer_id = peer["peerId"] || peer[:peerId]
    {:noreply, update(socket, :peers, &Enum.reject(&1, fn p -> p.peer_id == peer_id end))}
  end

  def handle_event("peer_muted", payload, socket) do
    peer_id = payload["peerId"] || payload[:peerId]
    muted = payload["muted"] || payload[:muted]

    {:noreply,
     update(socket, :peers, fn peers ->
       Enum.map(peers, fn
         %{peer_id: ^peer_id} = peer -> %{peer | muted: muted}
         peer -> peer
       end)
     end)}
  end

  def handle_event("text_event", payload, socket) do
    peer_id = payload["peerId"] || payload[:peerId]
    text = payload["text"] || payload[:text]

    name =
      socket.assigns.peers
      |> Enum.find(%{name: "unknown"}, &(&1.peer_id == peer_id))
      |> Map.get(:name)

    {:noreply,
     update(socket, :messages, &(&1 ++ [%{peer_id: peer_id, name: name, text: text, local?: false}]))}
  end

  def handle_event("mute", %{"muted" => muted}, socket) do
    muted? = muted in [true, "true"]

    {:noreply,
     socket
     |> assign(muted: muted?)
     |> push_event("channel_mute", %{muted: muted?})}
  end

  def handle_event("send_text", %{"text" => text}, socket) do
    text = String.trim(text)

    if text == "" do
      {:noreply, socket}
    else
      message = %{
        peer_id: socket.assigns.peer_id,
        name: socket.assigns.nickname,
        text: text,
        local?: true
      }

      {:noreply,
       socket
       |> assign(draft: "")
       |> update(:messages, &(&1 ++ [message]))
       |> push_event("channel_text", %{text: text})}
    end
  end

  def handle_event("draft", %{"text" => text}, socket) do
    {:noreply, assign(socket, draft: text)}
  end

  defp public_peer(%{"peerId" => id, "name" => name} = peer),
    do: %{peer_id: id, name: name, muted: peer["muted"] || false}

  defp public_peer(%{peerId: id, name: name, muted: muted}),
    do: %{peer_id: id, name: name, muted: muted}

  defp public_peer(%{peer_id: id, name: name, muted: muted}),
    do: %{peer_id: id, name: name, muted: muted}

  defp upsert_peer(peers, peer) do
    case Enum.find_index(peers, &(&1.peer_id == peer.peer_id)) do
      nil -> peers ++ [peer]
      index -> List.replace_at(peers, index, peer)
    end
  end

  defp color(name) do
    hue = :erlang.phash2(name, 360)
    "hsl(#{hue} 45% 28%)"
  end

  defp mic_icon(assigns) do
    ~H"""
    <%= if @muted do %>
      <svg class="mic" fill="currentColor" height="16" viewBox="0 0 16 16" width="16" aria-hidden="true">
        <path d="M13 8c0 .564-.094 1.107-.266 1.613l-.814-.814A4.02 4.02 0 0 0 12 8V7a.5.5 0 0 1 1 0v1zm-5 4c.818 0 1.578-.245 2.212-.667l.718.719a4.973 4.973 0 0 1-2.43.923V15h3a.5.5 0 0 1 0 1h-7a.5.5 0 0 1 0-1h3v-2.025A5 5 0 0 1 3 8V7a.5.5 0 0 1 1 0v1a4 4 0 0 0 4 4zm3-9v4.879l-1-1V3a2 2 0 0 0-3.997-.118l-.845-.845A3.001 3.001 0 0 1 11 3z" />
        <path d="m9.486 10.607-.748-.748A2 2 0 0 1 6 8v-.878l-1-1V8a3 3 0 0 0 4.486 2.607zm-7.84-9.253 12 12 .708-.708-12-12-.708.708z" />
      </svg>
    <% else %>
      <svg class="mic" fill="currentColor" height="16" viewBox="0 0 16 16" width="16" aria-hidden="true">
        <path d="M3.5 6.5A.5.5 0 0 1 4 7v1a4 4 0 0 0 8 0V7a.5.5 0 0 1 1 0v1a5 5 0 0 1-4.5 4.975V15h3a.5.5 0 0 1 0 1h-7a.5.5 0 0 1 0-1h3v-2.025A5 5 0 0 1 3 8V7a.5.5 0 0 1 .5-.5z" />
        <path d="M10 8a2 2 0 1 1-4 0V3a2 2 0 1 1 4 0v5zM8 0a3 3 0 0 0-3 3v5a3 3 0 0 0 6 0V3a3 3 0 0 0-3-3z" />
      </svg>
    <% end %>
    """
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="page">
      <%= if @nickname == "" do %>
        <div class="nick-wrap">
          <form phx-submit="set_nick" class="nick-box">
            <h2>Input Your Nick Name</h2>
            <input type="text" name="nickname" placeholder="Nick Name" />
            <button class="go">Go</button>
          </form>
        </div>
      <% else %>
        <div
          id="webrtc"
          phx-hook="WebRTC"
          phx-update="ignore"
          data-room-id={@room_id}
          data-nickname={@nickname}
        >
        </div>

        <div class="room-shell">
          <header class="room-head">
            <div class="room-head-main">
              <h1>#{@room_id}</h1>
              <span class="online-count">{1 + length(@peers)} online</span>
            </div>
            <button
              id="copy-link"
              type="button"
              class="copy-link"
              phx-hook="CopyLink"
              data-room-id={@room_id}
            >
              Copy link
            </button>
          </header>

          <%= if @error do %>
            <p class="alert">{@error}</p>
          <% end %>

          <section class="voice" aria-label="Voice">
            <div class="peers">
              <div class="card" style={"background: #{color(@nickname)}"}>
                <div class="card-top">
                  <span>{@nickname} (ME)</span>
                  <button
                    type="button"
                    phx-click="mute"
                    phx-value-muted={if @muted, do: "false", else: "true"}
                    class="mute"
                    aria-label={if @muted, do: "Unmute", else: "Mute"}
                  >
                    <.mic_icon muted={@muted} />
                  </button>
                </div>
                <audio id="local-audio" autoplay muted></audio>
                <canvas id="viz-local" class="visualizer" width="160" height="48"></canvas>
              </div>

              <%= for peer <- @peers do %>
                <div class="card" style={"background: #{color(peer.name)}"}>
                  <div class="card-top">
                    <span>{peer.name}</span>
                    <span class="mic-status" aria-label={if peer.muted, do: "Muted", else: "Unmuted"}>
                      <.mic_icon muted={peer.muted} />
                    </span>
                  </div>
                  <audio id={"audio-#{peer.peer_id}"} data-peer-id={peer.peer_id} autoplay></audio>
                  <canvas id={"viz-#{peer.peer_id}"} class="visualizer" width="160" height="48"></canvas>
                </div>
              <% end %>
            </div>
          </section>

          <section class="chat" aria-label="Chat">
            <div class="chat-log">
              <%= for message <- @messages do %>
                <div class={["bubble", if(message.local?, do: "right", else: "left")]}>
                  <span style={"background: #{color(message.name)}"}>{message.text}</span>
                </div>
              <% end %>
            </div>
            <form phx-submit="send_text" phx-change="draft" class="composer">
              <input
                type="text"
                name="text"
                value={@draft}
                placeholder="type your message here..."
                autocomplete="off"
              />
              <button type="submit" class="send">Send</button>
            </form>
          </section>
        </div>
      <% end %>
    </div>
    """
  end
end
