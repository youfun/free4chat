defmodule Free4chat.Cloudflare.Realtime.TurnTest do
  use ExUnit.Case, async: true

  alias Free4chat.Cloudflare.Realtime.{Error, Turn}

  @turn_options [
    base_url: "https://realtime.test/v1/",
    key_id: "turn/key",
    api_token: "turn-secret",
    connect_timeout: 123,
    receive_timeout: 456
  ]

  test "requires the server-side TURN key and API token" do
    assert {:error, %Error{operation: :configure_turn, code: :not_configured}} =
             Turn.new(key_id: nil, api_token: nil)
  end

  test "generates browser ICE servers and filters blocked port 53" do
    ice_servers = [
      %{
        "urls" => ["stun:stun.cloudflare.com:3478", "stun:stun.cloudflare.com:53"]
      },
      %{
        "urls" => [
          "turn:turn.cloudflare.com:3478?transport=udp",
          "turn:turn.cloudflare.com:53?transport=udp",
          "turns:turn.cloudflare.com:5349?transport=tcp",
          "turns:turn.cloudflare.com:443?transport=tcp"
        ],
        "username" => "short-lived-user",
        "credential" => "short-lived-credential"
      }
    ]

    request = reply(self(), 201, %{"iceServers" => ice_servers})
    assert {:ok, turn} = Turn.new(Keyword.put(@turn_options, :request, request))

    assert {:ok, filtered} = Turn.generate_ice_servers(turn, 3_600)

    assert filtered == [
             %{"urls" => ["stun:stun.cloudflare.com:3478"]},
             %{
               "urls" => [
                 "turn:turn.cloudflare.com:3478?transport=udp",
                 "turns:turn.cloudflare.com:5349?transport=tcp",
                 "turns:turn.cloudflare.com:443?transport=tcp"
               ],
               "username" => "short-lived-user",
               "credential" => "short-lived-credential"
             }
           ]

    assert_receive {:request, options}
    assert options[:method] == :post

    assert options[:url] ==
             "https://realtime.test/v1/turn/keys/turn%2Fkey/credentials/generate-ice-servers"

    assert options[:json] == %{"ttl" => 3_600}
    assert options[:auth] == {:bearer, "turn-secret"}
    assert options[:retry] == false
    refute inspect(turn) =~ "turn-secret"
  end

  test "drops an ICE server when all of its URLs use blocked port 53" do
    request =
      reply(self(), 201, %{
        "iceServers" => [%{"urls" => ["turn:turn.cloudflare.com:53?transport=udp"]}]
      })

    assert {:ok, turn} = Turn.new(Keyword.put(@turn_options, :request, request))
    assert {:ok, []} = Turn.generate_ice_servers(turn, 3_600)
  end

  test "can preserve the provider URL list for non-browser clients" do
    ice_servers = [%{"urls" => ["stun:stun.cloudflare.com:53"]}]
    request = reply(self(), 201, %{"iceServers" => ice_servers})
    assert {:ok, turn} = Turn.new(Keyword.put(@turn_options, :request, request))

    assert {:ok, ^ice_servers} =
             Turn.generate_ice_servers(turn, 3_600, filter_browser_blocked_ports: false)
  end

  test "validates the Cloudflare maximum credential TTL" do
    request = fn _options -> flunk("invalid TTL should not issue an HTTP request") end
    assert {:ok, turn} = Turn.new(Keyword.put(@turn_options, :request, request))

    assert {:error, %Error{operation: :generate_turn_credentials, code: :invalid_argument}} =
             Turn.generate_ice_servers(turn, 172_801)
  end

  test "revokes a short-lived username" do
    request = reply(self(), 204, "")
    assert {:ok, turn} = Turn.new(Keyword.put(@turn_options, :request, request))

    assert :ok = Turn.revoke_credential(turn, "user/name")

    assert_receive {:request, options}
    assert options[:method] == :post

    assert options[:url] ==
             "https://realtime.test/v1/turn/keys/turn%2Fkey/credentials/user%2Fname/revoke"

    refute Keyword.has_key?(options, :json)
  end

  test "rejects a credential response without ICE servers" do
    request = reply(self(), 201, %{})
    assert {:ok, turn} = Turn.new(Keyword.put(@turn_options, :request, request))

    assert {:error, %Error{code: :invalid_response}} = Turn.generate_ice_servers(turn, 3_600)
  end

  defp reply(owner, status, body) do
    fn options ->
      send(owner, {:request, options})
      {:ok, %Req.Response{status: status, body: body}}
    end
  end
end
