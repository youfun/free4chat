defmodule Free4chatWeb.PeerChannelTest do
  use ExUnit.Case, async: false
  import Phoenix.ChannelTest

  alias Free4chat.Cloudflare.Realtime.Client

  @endpoint Free4chatWeb.Endpoint

  setup do
    previous = Application.get_env(:free4chat, Client)
    owner = self()
    {:ok, sessions} = Agent.start_link(fn -> 0 end)

    request = fn options ->
      send(owner, {:cloudflare_request, options})

      response =
        case options[:url] do
          url when is_binary(url) ->
            cond do
              String.ends_with?(url, "/sessions/new") ->
                session = Agent.get_and_update(sessions, fn count -> {count + 1, count + 1} end)
                {201, %{"sessionId" => "session-#{session}"}}

              String.ends_with?(url, "/tracks/new") ->
                requested = options[:json]["tracks"]

                if options[:json]["sessionDescription"] do
                  {200,
                   %{
                     "sessionDescription" => %{"type" => "answer", "sdp" => "answer-sdp"},
                     "tracks" =>
                       Enum.map(requested, fn track ->
                         %{"mid" => track["mid"], "trackName" => track["trackName"]}
                       end)
                   }}
                else
                  {200,
                   %{
                     "sessionDescription" => %{"type" => "offer", "sdp" => "remote-offer"},
                     "tracks" =>
                       requested
                       |> Enum.with_index(1)
                       |> Enum.map(fn {track, index} ->
                         %{"mid" => "remote-#{index}", "trackName" => track["trackName"]}
                       end)
                   }}
                end

              true ->
                {200, %{}}
            end
        end

      {status, body} = response
      {:ok, %Req.Response{status: status, body: body}}
    end

    Application.put_env(:free4chat, Client,
      base_url: "https://realtime.test/v1",
      app_id: "app",
      api_token: "secret",
      connect_timeout: 100,
      receive_timeout: 100,
      request: request
    )

    on_exit(fn -> Application.put_env(:free4chat, Client, previous) end)
    :ok
  end

  test "joins a room and translates the browser offer into Raw SFU calls" do
    {:ok, socket} = connect(Free4chatWeb.UserSocket, %{})

    assert {:ok, %{peerId: peer_id, participants: [], iceServers: ice_servers}, socket} =
             subscribe_and_join(socket, "room:channel-test", %{"displayName" => "Alice"})

    assert is_binary(peer_id)
    assert ice_servers != []

    ref =
      push(socket, "media:join", %{
        "sessionDescription" => %{"type" => "offer", "sdp" => "offer-sdp"},
        "tracks" => [
          %{
            "kind" => "audio",
            "location" => "local",
            "mid" => "0",
            "trackName" => "microphone"
          }
        ]
      })

    assert_reply ref, :ok, %{
      sessionId: "session-1",
      sessionDescription: %{"type" => "answer", "sdp" => "answer-sdp"}
    }

    assert_receive {:cloudflare_request, create}
    assert create[:method] == :post
    assert String.ends_with?(create[:url], "/apps/app/sessions/new")
    assert create[:retry] == false

    assert_receive {:cloudflare_request, publish}
    assert String.ends_with?(publish[:url], "/sessions/session-1/tracks/new")

    assert [published] = publish[:json]["tracks"]
    assert published["trackName"] == "#{peer_id}:microphone"
    assert publish[:json]["sessionDescription"]["sdp"] == "offer-sdp"
  end

  test "cleans up safely when a channel terminates before joining" do
    assert :ok = Free4chatWeb.PeerChannel.terminate(:normal, %Phoenix.Socket{assigns: %{}})
  end

  test "serializes remote subscription offers and browser answers" do
    {:ok, first_socket} = connect(Free4chatWeb.UserSocket, %{})

    assert {:ok, %{peerId: first_peer}, first_socket} =
             subscribe_and_join(first_socket, "room:negotiation-test", %{"displayName" => "Alice"})

    first_join = push(first_socket, "media:join", media_join_payload("first-offer"))
    assert_reply first_join, :ok, %{sessionId: "session-1"}
    first_ready = push(first_socket, "media:ready", %{"sessionId" => "session-1"})
    assert_reply first_ready, :ok, %{}

    {:ok, second_socket} = connect(Free4chatWeb.UserSocket, %{})

    assert {:ok, %{peerId: second_peer}, second_socket} =
             subscribe_and_join(second_socket, "room:negotiation-test", %{"displayName" => "Bob"})

    assert_push "peerJoined", %{peerId: ^second_peer, name: "Bob"}

    second_join = push(second_socket, "media:join", media_join_payload("second-offer"))
    assert_reply second_join, :ok, %{sessionId: "session-2"}
    second_ready = push(second_socket, "media:ready", %{"sessionId" => "session-2"})
    assert_reply second_ready, :ok, %{}

    assert_push "mediaRemoteOffer", %{
      negotiationId: negotiation_id,
      sessionDescription: %{"type" => "offer", "sdp" => "remote-offer"},
      tracks: [%{peerId: ^second_peer, mid: "remote-1"}]
    }

    answer =
      push(first_socket, "media:renegotiate", %{
        "negotiationId" => negotiation_id,
        "sessionId" => "session-1",
        "sessionDescription" => %{"type" => "answer", "sdp" => "browser-answer"}
      })

    assert_reply answer, :ok, %{}

    renegotiate = receive_request_ending("/sessions/session-1/renegotiate")
    assert renegotiate[:json]["sessionDescription"]["sdp"] == "browser-answer"

    assert first_peer != second_peer
  end

  defp media_join_payload(sdp) do
    %{
      "sessionDescription" => %{"type" => "offer", "sdp" => sdp},
      "tracks" => [
        %{
          "kind" => "audio",
          "location" => "local",
          "mid" => "0",
          "trackName" => "microphone"
        }
      ]
    }
  end

  defp receive_request_ending(suffix) do
    receive do
      {:cloudflare_request, request} ->
        if String.ends_with?(request[:url], suffix),
          do: request,
          else: receive_request_ending(suffix)
    after
      1_000 -> flunk("expected Cloudflare request ending in #{suffix}")
    end
  end
end
