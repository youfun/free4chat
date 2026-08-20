defmodule Free4chat.Cloudflare.Realtime.Client do
  @moduledoc """
  Server-side client for the Cloudflare Realtime Raw SFU Connection API.

  This module performs signaling HTTP requests only. Browser SDP and media
  continue to flow through the caller and the browser's RTCPeerConnection.
  """

  alias Free4chat.Cloudflare.Realtime.{Error, HTTP}

  @default_base_url "https://rtc.live.cloudflare.com/v1"

  @enforce_keys [
    :base_url,
    :app_id,
    :api_token,
    :connect_timeout,
    :receive_timeout,
    :request
  ]
  @derive {Inspect, except: [:api_token, :request]}
  defstruct @enforce_keys

  @type session_description :: %{
          required(String.t()) => String.t()
        }

  @type track :: %{required(String.t()) => term()}

  @type t :: %__MODULE__{
          base_url: String.t(),
          app_id: String.t(),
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

    with {:ok, app_id} <- required(config, :app_id),
         {:ok, api_token} <- required(config, :api_token),
         {:ok, base_url} <- base_url(config),
         {:ok, connect_timeout} <- positive_integer(config, :connect_timeout, 3_000),
         {:ok, receive_timeout} <- positive_integer(config, :receive_timeout, 10_000) do
      {:ok,
       %__MODULE__{
         base_url: base_url,
         app_id: app_id,
         api_token: api_token,
         connect_timeout: connect_timeout,
         receive_timeout: receive_timeout,
         request: Keyword.get(config, :request, &Req.request/1)
       }}
    end
  end

  @spec create_session(t(), keyword()) :: {:ok, map()} | {:error, Error.t()}
  def create_session(%__MODULE__{} = client, opts \\ []) do
    params =
      []
      |> put_param(:correlationId, Keyword.get(opts, :correlation_id))
      |> put_param(:thirdparty, Keyword.get(opts, :third_party))

    with {:ok, body} <-
           HTTP.request(client, :create_session, :post, app_path(client, "/sessions/new"),
             params: params
           ),
         session_id when is_binary(session_id) and session_id != "" <- body["sessionId"] do
      {:ok, body}
    else
      {:error, %Error{} = error} -> {:error, error}
      _invalid -> invalid_response(:create_session)
    end
  end

  @spec publish_tracks(t(), String.t(), session_description(), [track()]) ::
          {:ok, map()} | {:error, Error.t()}
  def publish_tracks(client, session_id, session_description, tracks) do
    add_tracks(client, session_id, tracks, session_description: session_description)
  end

  @spec subscribe_tracks(t(), String.t(), [track()]) :: {:ok, map()} | {:error, Error.t()}
  def subscribe_tracks(client, session_id, tracks) do
    add_tracks(client, session_id, tracks)
  end

  @spec add_tracks(t(), String.t(), [track()], keyword()) ::
          {:ok, map()} | {:error, Error.t()}
  def add_tracks(client, session_id, tracks, opts \\ [])

  def add_tracks(client, session_id, tracks, opts)
      when is_binary(session_id) and session_id != "" and is_list(tracks) and tracks != [] do
    body =
      %{"tracks" => tracks}
      |> put_body("sessionDescription", Keyword.get(opts, :session_description))
      |> put_body("autoDiscover", Keyword.get(opts, :auto_discover))

    HTTP.request(client, :add_tracks, :post, session_path(client, session_id, "/tracks/new"),
      json: body
    )
  end

  def add_tracks(_client, _session_id, _tracks, _opts),
    do: invalid_argument(:add_tracks, "session ID and at least one track are required")

  @spec renegotiate(t(), String.t(), session_description()) ::
          {:ok, map()} | {:error, Error.t()}
  def renegotiate(%__MODULE__{} = client, session_id, session_description)
      when is_binary(session_id) and session_id != "" and is_map(session_description) do
    HTTP.request(client, :renegotiate, :put, session_path(client, session_id, "/renegotiate"),
      json: %{"sessionDescription" => session_description}
    )
  end

  def renegotiate(_client, _session_id, _session_description),
    do: invalid_argument(:renegotiate, "session ID and session description are required")

  @spec close_tracks(t(), String.t(), [String.t()], keyword()) ::
          {:ok, map()} | {:error, Error.t()}
  def close_tracks(client, session_id, mids, opts \\ [])

  def close_tracks(client, session_id, mids, opts)
      when is_binary(session_id) and session_id != "" and is_list(mids) and mids != [] do
    tracks = Enum.map(mids, &%{"mid" => &1})

    body =
      %{"tracks" => tracks, "force" => Keyword.get(opts, :force, true)}
      |> put_body("sessionDescription", Keyword.get(opts, :session_description))

    HTTP.request(client, :close_tracks, :put, session_path(client, session_id, "/tracks/close"),
      json: body
    )
  end

  def close_tracks(_client, _session_id, _mids, _opts),
    do: invalid_argument(:close_tracks, "session ID and at least one mid are required")

  @spec get_session(t(), String.t()) :: {:ok, map()} | {:error, Error.t()}
  def get_session(%__MODULE__{} = client, session_id)
      when is_binary(session_id) and session_id != "" do
    HTTP.request(client, :get_session, :get, session_path(client, session_id, ""))
  end

  def get_session(_client, _session_id),
    do: invalid_argument(:get_session, "session ID is required")

  defp app_path(client, suffix),
    do: "/apps/#{HTTP.segment(client.app_id)}#{suffix}"

  defp session_path(client, session_id, suffix),
    do: app_path(client, "/sessions/#{HTTP.segment(session_id)}#{suffix}")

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
       operation: :configure_sfu,
       code: :not_configured,
       description: "missing or invalid #{key}",
       retryable: false
     }}
  end

  defp invalid_argument(operation, description) do
    {:error,
     %Error{
       operation: operation,
       code: :invalid_argument,
       description: description,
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

  defp put_param(params, _key, nil), do: params
  defp put_param(params, key, value), do: Keyword.put(params, key, value)

  defp put_body(body, _key, nil), do: body
  defp put_body(body, key, value), do: Map.put(body, key, value)
end
