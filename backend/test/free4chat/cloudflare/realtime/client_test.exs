defmodule Free4chat.Cloudflare.Realtime.ClientTest do
  use ExUnit.Case, async: true

  alias Free4chat.Cloudflare.Realtime.{Client, Error}

  @client_options [
    base_url: "https://realtime.test/v1/",
    app_id: "app/id",
    api_token: "sfu-secret",
    connect_timeout: 123,
    receive_timeout: 456
  ]

  test "requires server-side credentials" do
    assert {:error, %Error{operation: :configure_sfu, code: :not_configured}} =
             Client.new(app_id: nil, api_token: nil)
  end

  test "creates a session with correlation parameters and no automatic retry" do
    request = reply(self(), 201, %{"sessionId" => "session-1"})
    assert {:ok, client} = Client.new(Keyword.put(@client_options, :request, request))

    assert {:ok, %{"sessionId" => "session-1"}} =
             Client.create_session(client, correlation_id: "peer-1", third_party: false)

    assert_receive {:request, options}
    assert options[:method] == :post
    assert options[:url] == "https://realtime.test/v1/apps/app%2Fid/sessions/new"
    assert options[:params] == [thirdparty: false, correlationId: "peer-1"]
    refute Keyword.has_key?(options, :json)
    assert options[:auth] == {:bearer, "sfu-secret"}
    assert options[:retry] == false
    assert options[:connect_options] == [timeout: 123]
    assert options[:receive_timeout] == 456
    refute inspect(client) =~ "sfu-secret"
  end

  test "rejects a session response without a session ID" do
    request = reply(self(), 201, %{})
    assert {:ok, client} = Client.new(Keyword.put(@client_options, :request, request))

    assert {:error, %Error{operation: :create_session, code: :invalid_response}} =
             Client.create_session(client)
  end

  test "publishes local tracks with the browser offer" do
    response = %{
      "sessionDescription" => %{"type" => "answer", "sdp" => "answer"},
      "tracks" => [%{"mid" => "0", "trackName" => "peer:mic"}]
    }

    request = reply(self(), 200, response)
    assert {:ok, client} = Client.new(Keyword.put(@client_options, :request, request))

    description = %{"type" => "offer", "sdp" => "offer"}
    tracks = [%{"location" => "local", "mid" => "0", "trackName" => "peer:mic"}]

    assert {:ok, ^response} = Client.publish_tracks(client, "session/1", description, tracks)

    assert_receive {:request, options}

    assert options[:url] ==
             "https://realtime.test/v1/apps/app%2Fid/sessions/session%2F1/tracks/new"

    assert options[:json] == %{"sessionDescription" => description, "tracks" => tracks}
  end

  test "subscribes to remote tracks" do
    request = reply(self(), 200, %{"requiresImmediateRenegotiation" => true})
    assert {:ok, client} = Client.new(Keyword.put(@client_options, :request, request))
    tracks = [%{"location" => "remote", "sessionId" => "publisher", "trackName" => "mic"}]

    assert {:ok, %{"requiresImmediateRenegotiation" => true}} =
             Client.subscribe_tracks(client, "subscriber", tracks)

    assert_receive {:request, options}
    assert options[:json] == %{"tracks" => tracks}
  end

  test "renegotiates and force-closes tracks" do
    request = replies(self(), [{200, %{}}, {200, %{"tracks" => [%{"mid" => "7"}]}}])
    assert {:ok, client} = Client.new(Keyword.put(@client_options, :request, request))
    answer = %{"type" => "answer", "sdp" => "answer"}

    assert {:ok, %{}} = Client.renegotiate(client, "session", answer)
    assert_receive {:request, renegotiate}
    assert renegotiate[:method] == :put
    assert String.ends_with?(renegotiate[:url], "/sessions/session/renegotiate")
    assert renegotiate[:json] == %{"sessionDescription" => answer}

    assert {:ok, %{"tracks" => [%{"mid" => "7"}]}} =
             Client.close_tracks(client, "session", ["7"])

    assert_receive {:request, close}
    assert String.ends_with?(close[:url], "/sessions/session/tracks/close")
    assert close[:json] == %{"force" => true, "tracks" => [%{"mid" => "7"}]}
  end

  test "maps provider and per-track errors without exposing request data" do
    request =
      replies(self(), [
        {401, %{"errorCode" => "unauthorized", "errorDescription" => "bad token"}},
        {200,
         %{
           "tracks" => [
             %{"errorCode" => "track_not_found", "errorDescription" => "missing"}
           ]
         }}
      ])

    assert {:ok, client} = Client.new(Keyword.put(@client_options, :request, request))

    assert {:error,
            %Error{
              operation: :get_session,
              status: 401,
              code: "unauthorized",
              retryable: false
            } = auth_error} = Client.get_session(client, "session")

    refute Exception.message(auth_error) =~ "sfu-secret"

    assert {:error, %Error{operation: :add_tracks, code: "track_not_found", retryable: false}} =
             Client.subscribe_tracks(client, "session", [
               %{"location" => "remote", "sessionId" => "publisher", "trackName" => "mic"}
             ])
  end

  test "marks transport and server failures as retryable without retrying them" do
    request = fn options ->
      send(self(), {:request, options})
      {:error, %RuntimeError{message: "secret transport details"}}
    end

    assert {:ok, client} = Client.new(Keyword.put(@client_options, :request, request))

    assert {:error, %Error{code: :transport_error, retryable: true, description: description}} =
             Client.get_session(client, "session")

    refute description =~ "secret transport details"
    assert_receive {:request, _options}
    refute_receive {:request, _options}
  end

  defp reply(owner, status, body) do
    fn options ->
      send(owner, {:request, options})
      {:ok, %Req.Response{status: status, body: body}}
    end
  end

  defp replies(owner, responses) do
    {:ok, agent} = Agent.start_link(fn -> responses end)

    fn options ->
      send(owner, {:request, options})

      Agent.get_and_update(agent, fn [response | rest] ->
        {status, body} = response
        {{:ok, %Req.Response{status: status, body: body}}, rest}
      end)
    end
  end
end
