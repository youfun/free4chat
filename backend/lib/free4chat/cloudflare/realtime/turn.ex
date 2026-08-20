defmodule Free4chat.Cloudflare.Realtime.Turn do
  @moduledoc """
  Server-side client for short-lived Cloudflare Realtime TURN credentials.

  The long-lived TURN key and API token remain in Phoenix. Only the returned
  short-lived `iceServers` value may be sent to a browser.
  """

  alias Free4chat.Cloudflare.Realtime.{Error, HTTP}

  @default_base_url "https://rtc.live.cloudflare.com/v1"
  @max_ttl_seconds 48 * 60 * 60

  @enforce_keys [
    :base_url,
    :key_id,
    :api_token,
    :connect_timeout,
    :receive_timeout,
    :request
  ]
  @derive {Inspect, except: [:api_token, :request]}
  defstruct @enforce_keys

  @type t :: %__MODULE__{
          base_url: String.t(),
          key_id: String.t(),
          api_token: String.t(),
          connect_timeout: pos_integer(),
          receive_timeout: pos_integer(),
          request: (keyword() -> {:ok, Req.Response.t()} | {:error, term()})
        }

  @spec new(keyword()) :: {:ok, t()} | {:error, Error.t()}
  def new(overrides \\ []) do
    config =
      Application.get_env(:free4chat, __MODULE__, [])
      |> Keyword.merge(overrides)

    with {:ok, key_id} <- required(config, :key_id),
         {:ok, api_token} <- required(config, :api_token),
         {:ok, base_url} <- base_url(config),
         {:ok, connect_timeout} <- positive_integer(config, :connect_timeout, 3_000),
         {:ok, receive_timeout} <- positive_integer(config, :receive_timeout, 10_000) do
      {:ok,
       %__MODULE__{
         base_url: base_url,
         key_id: key_id,
         api_token: api_token,
         connect_timeout: connect_timeout,
         receive_timeout: receive_timeout,
         request: Keyword.get(config, :request, &Req.request/1)
       }}
    end
  end

  @spec generate_ice_servers(t(), pos_integer(), keyword()) ::
          {:ok, [map()]} | {:error, Error.t()}
  def generate_ice_servers(client, ttl_seconds, opts \\ [])

  def generate_ice_servers(client, ttl_seconds, opts)
      when is_integer(ttl_seconds) and ttl_seconds > 0 and ttl_seconds <= @max_ttl_seconds do
    path = "/turn/keys/#{HTTP.segment(client.key_id)}/credentials/generate-ice-servers"

    with {:ok, %{"iceServers" => ice_servers}} when is_list(ice_servers) <-
           HTTP.request(client, :generate_turn_credentials, :post, path,
             json: %{"ttl" => ttl_seconds}
           ) do
      ice_servers =
        if Keyword.get(opts, :filter_browser_blocked_ports, true) do
          filter_browser_blocked_ports(ice_servers)
        else
          ice_servers
        end

      {:ok, ice_servers}
    else
      {:error, %Error{} = error} -> {:error, error}
      _invalid -> invalid_response(:generate_turn_credentials)
    end
  end

  def generate_ice_servers(_client, _ttl_seconds, _opts) do
    {:error,
     %Error{
       operation: :generate_turn_credentials,
       code: :invalid_argument,
       description: "TTL must be between 1 and #{@max_ttl_seconds} seconds",
       retryable: false
     }}
  end

  @spec revoke_credential(t(), String.t()) :: :ok | {:error, Error.t()}
  def revoke_credential(%__MODULE__{} = client, username)
      when is_binary(username) and username != "" do
    path =
      "/turn/keys/#{HTTP.segment(client.key_id)}/credentials/#{HTTP.segment(username)}/revoke"

    case HTTP.request(client, :revoke_turn_credentials, :post, path) do
      {:ok, _body} -> :ok
      {:error, %Error{} = error} -> {:error, error}
    end
  end

  def revoke_credential(_client, _username) do
    {:error,
     %Error{
       operation: :revoke_turn_credentials,
       code: :invalid_argument,
       description: "username is required",
       retryable: false
     }}
  end

  defp filter_browser_blocked_ports(ice_servers) do
    Enum.flat_map(ice_servers, fn
      %{"urls" => urls} = server when is_list(urls) ->
        case Enum.reject(urls, &blocked_port_53?/1) do
          [] -> []
          allowed_urls -> [Map.put(server, "urls", allowed_urls)]
        end

      server ->
        [server]
    end)
  end

  defp blocked_port_53?(url) when is_binary(url) do
    Regex.match?(~r/:53(?:\?|$)/, url)
  end

  defp blocked_port_53?(_url), do: false

  defp required(config, key) do
    case Keyword.get(config, key) do
      value when is_binary(value) and value != "" -> {:ok, value}
      _value -> configuration_error(key)
    end
  end

  defp base_url(config) do
    case Keyword.get(config, :base_url, @default_base_url) do
      value when is_binary(value) and value != "" -> {:ok, String.trim_trailing(value, "/")}
      _value -> configuration_error(:base_url)
    end
  end

  defp positive_integer(config, key, default) do
    case Keyword.get(config, key, default) do
      value when is_integer(value) and value > 0 -> {:ok, value}
      _value -> configuration_error(key)
    end
  end

  defp configuration_error(key) do
    {:error,
     %Error{
       operation: :configure_turn,
       code: :not_configured,
       description: "missing or invalid #{key}",
       retryable: false
     }}
  end

  defp invalid_response(operation) do
    {:error,
     %Error{
       operation: operation,
       code: :invalid_response,
       description: "provider response is missing required fields",
       retryable: false
     }}
  end
end
