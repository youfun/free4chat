defmodule Free4chatWeb.HomeLive do
  use Free4chatWeb, :live_view

  @impl true
  def mount(_params, _session, socket) do
    {:ok, assign(socket, page_title: "Free4Chat", room_id: "", nickname: "")}
  end

  @impl true
  def handle_event("random_room", _params, socket) do
    {:noreply, assign(socket, room_id: random_name())}
  end

  def handle_event("random_nick", _params, socket) do
    {:noreply, assign(socket, nickname: random_name())}
  end

  def handle_event("join", %{"room_id" => room_id, "nickname" => nickname}, socket) do
    room_id = String.trim(room_id)
    nickname = String.trim(nickname)

    if room_id == "" or nickname == "" do
      {:noreply, put_flash(socket, :error, "Room and nick name are required")}
    else
      {:noreply, push_navigate(socket, to: ~p"/room/#{room_id}?nick=#{nickname}")}
    end
  end

  defp random_name do
    adjectives = ~w(quiet bright calm lucky swift silent coral amber jade)
    animals = ~w(otter fox heron lynx panda whale crane sparrow)

    "#{Enum.random(adjectives)}-#{Enum.random(animals)}-#{:rand.uniform(99)}"
  end

  @impl true
  def render(assigns) do
    ~H"""
    <section class="home">
      <div class="home-inner">
        <h1 class="home-title">Real-time voice rooms</h1>
        <p class="home-copy">
          There is freedom of speech, but I cannot guarantee freedom after speech.
        </p>

        <form phx-submit="join" class="join-form">
          <div class="field">
            <input type="text" name="room_id" value={@room_id} placeholder="Room Name" />
            <button type="button" phx-click="random_room" class="dice" aria-label="Random room">
              🎲
            </button>
          </div>
          <div class="field">
            <input type="text" name="nickname" value={@nickname} placeholder="Nick Name" />
            <button type="button" phx-click="random_nick" class="dice" aria-label="Random nick">
              🎲
            </button>
          </div>
          <button type="submit" class="go">Go</button>
        </form>
      </div>
    </section>
    """
  end
end
