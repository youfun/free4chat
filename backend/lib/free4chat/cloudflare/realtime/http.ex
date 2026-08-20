defmodule Free4chat.Cloudflare.Realtime.HTTP do
  @moduledoc false

  alias Free4chat.Cloudflare.Realtime.Error

  @type client :: %{
          required(:base_url) => String.t(),
          required(:api_token) => String.t(),
          required(:connect_timeout) => pos_integer(),
          required(:receive_timeout) => pos_integer(),
          required(:request) => (keyword() -> {:ok, Req.Response.t()} | {:error, term()})
        }

  @spec request(client(), atom(), atom(), String.t(), keyword()) ::
          {:ok, map()} | {:error, Error.t()}
  def request(client, operation, method, path, opts \\ []) do
    started_at = System.monotonic_time()

    request_opts = [
      method: method,
      url: client.base_url <> path,
      auth: {:bearer, client.api_token},
      headers: [{"accept", "application/json"}],
      params: Keyword.get(opts, :params, []),
      retry: false,
      connect_options: [timeout: client.connect_timeout],
      receive_timeout: client.receive_timeout
    ]

    request_opts =
      case Keyword.fetch(opts, :json) do
        {:ok, body} -> Keyword.put(request_opts, :json, body)
        :error -> request_opts
      end

    result =
      case client.request.(request_opts) do
        {:ok, %Req.Response{status: status, body: body}} when status in 200..299 ->
          parse_success(operation, status, body)

        {:ok, %Req.Response{status: status, body: body}} ->
          {:error, response_error(operation, status, body)}

        {:error, _reason} ->
          {:error,
           %Error{
             operation: operation,
             code: :transport_error,
             description: "transport request failed",
             retryable: true
           }}
      end

    emit_telemetry(operation, started_at, result)
    result
  end

  @spec segment(String.t()) :: String.t()
  def segment(value), do: URI.encode_www_form(value)

  defp parse_success(_operation, _status, body) when body in [nil, ""], do: {:ok, %{}}

  defp parse_success(operation, status, %{} = body) do
    case provider_error(body) do
      nil -> {:ok, body}
      {code, description} -> {:error, api_error(operation, status, code, description)}
    end
  end

  defp parse_success(operation, status, _body) do
    {:error,
     %Error{
       operation: operation,
       status: status,
       code: :invalid_response,
       description: "provider returned an invalid response",
       retryable: false
     }}
  end

  defp response_error(operation, status, body) do
    {code, description} =
      provider_error(body) || {:http_error, "provider returned HTTP #{status}"}

    api_error(operation, status, code, description)
  end

  defp api_error(operation, status, code, description) do
    %Error{
      operation: operation,
      status: status,
      code: code,
      description: description,
      retryable: status == 429 or status >= 500
    }
  end

  defp provider_error(%{"errorCode" => code} = body) when is_binary(code) do
    {code, Map.get(body, "errorDescription", "provider rejected the request")}
  end

  defp provider_error(%{"tracks" => tracks}) when is_list(tracks) do
    Enum.find_value(tracks, fn
      %{"errorCode" => code} = track when is_binary(code) ->
        {code, Map.get(track, "errorDescription", "provider rejected a track")}

      _track ->
        nil
    end)
  end

  defp provider_error(_body), do: nil

  defp emit_telemetry(operation, started_at, result) do
    duration = System.monotonic_time() - started_at

    {outcome, status} =
      case result do
        {:ok, _body} -> {:ok, nil}
        {:error, %Error{status: status}} -> {:error, status}
      end

    :telemetry.execute(
      [:free4chat, :cloudflare, :realtime, :request],
      %{duration: duration},
      %{operation: operation, outcome: outcome, status: status}
    )
  end
end
