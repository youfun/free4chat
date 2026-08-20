import Config

defmodule ConfigParser do
  def parse_metrics_scrape_interval(nil), do: nil

  def parse_metrics_scrape_interval(interval) do
    with {number, _sufix} when number >= 1 <- Integer.parse(interval) do
      number
    else
      _var ->
        raise "Bad METRICS_SCRAPE_INTERVAL enviroment variable value. Expected positive integer, got: #{interval}"
    end
  end

  def parse_positive_integer(nil, default, _var_name), do: default

  def parse_positive_integer(value, _default, var_name) do
    case Integer.parse(value) do
      {number, ""} when number > 0 -> number
      _ -> raise "Bad #{var_name} value. Expected a positive integer, got: #{inspect(value)}"
    end
  end
end

config :free4chat,
  metrics_scrape_interval:
    System.get_env("METRICS_SCRAPE_INTERVAL", "1")
    |> ConfigParser.parse_metrics_scrape_interval()

realtime_base_url =
  System.get_env("CLOUDFLARE_REALTIME_BASE_URL", "https://rtc.live.cloudflare.com/v1")

realtime_connect_timeout =
  System.get_env("CLOUDFLARE_REALTIME_CONNECT_TIMEOUT_MS")
  |> ConfigParser.parse_positive_integer(3_000, "CLOUDFLARE_REALTIME_CONNECT_TIMEOUT_MS")

realtime_receive_timeout =
  System.get_env("CLOUDFLARE_REALTIME_REQUEST_TIMEOUT_MS")
  |> ConfigParser.parse_positive_integer(10_000, "CLOUDFLARE_REALTIME_REQUEST_TIMEOUT_MS")

config :free4chat, Free4chat.Cloudflare.Realtime.Client,
  base_url: realtime_base_url,
  app_id: System.get_env("CLOUDFLARE_REALTIME_APP_ID"),
  api_token: System.get_env("CLOUDFLARE_REALTIME_APP_TOKEN"),
  connect_timeout: realtime_connect_timeout,
  receive_timeout: realtime_receive_timeout

config :free4chat, Free4chat.Cloudflare.Realtime.Turn,
  base_url: realtime_base_url,
  key_id: System.get_env("CLOUDFLARE_TURN_KEY_ID"),
  api_token: System.get_env("CLOUDFLARE_TURN_API_TOKEN"),
  connect_timeout: realtime_connect_timeout,
  receive_timeout: realtime_receive_timeout

protocol = if System.get_env("USE_TLS") == "true", do: :https, else: :http

get_env = fn env, default ->
  if config_env() == :prod do
    System.fetch_env!(env)
  else
    System.get_env(env, default)
  end
end

host = get_env.("VIRTUAL_HOST", "localhost")
port = String.to_integer(System.get_env("PORT", "4000"))

bind_ip =
  case System.get_env("BIND_IP", "0.0.0.0") do
    "127.0.0.1" -> {127, 0, 0, 1}
    "0.0.0.0" -> {0, 0, 0, 0}
    _ -> {0, 0, 0, 0}
  end

args =
  if protocol == :https do
    [
      keyfile: get_env.("KEY_FILE_PATH", "priv/certs/key.pem"),
      certfile: get_env.("CERT_FILE_PATH", "priv/certs/certificate.pem"),
      cipher_suite: :strong
    ]
  else
    []
  end
  |> Keyword.merge(otp_app: :free4chat, port: port, ip: bind_ip)

url_scheme = System.get_env("URL_SCHEME", if(protocol == :https, do: "https", else: "http"))
url_port = String.to_integer(System.get_env("URL_PORT", if(url_scheme == "https", do: "443", else: "80")))

origin_hosts =
  [host | String.split(System.get_env("CHECK_ORIGIN_HOSTS", ""), ",", trim: true)]
  |> Enum.map(&String.trim/1)
  |> Enum.reject(&(&1 == ""))
  |> Enum.uniq()

check_origins =
  Enum.flat_map(origin_hosts, fn origin_host ->
    ["//" <> origin_host, "https://" <> origin_host, "http://" <> origin_host]
  end)

config :free4chat, Free4chatWeb.Endpoint, [
  {:url, [host: host, scheme: url_scheme, port: url_port]},
  {protocol, args},
  {:check_origin, check_origins}
]

# config/runtime.exs is executed for all environments, including
# during releases. It is executed after compilation and before the
# system starts, so it is typically used to load production configuration
# and secrets from environment variables or elsewhere. Do not define
# any compile-time configuration in here, as it won't be applied.
# The block below contains prod specific runtime configuration.

# ## Using releases
#
# If you use `mix release`, you need to explicitly enable the server
# by passing the PHX_SERVER=true when you start it:
#
#     PHX_SERVER=true bin/free4chat start
#
# Alternatively, you can use `mix phx.gen.release` to generate a `bin/server`
# script that automatically sets the env var above.
if System.get_env("PHX_SERVER") do
  config :free4chat, Free4chatWeb.Endpoint, server: true
end

if config_env() == :prod do
  # The secret key base is used to sign/encrypt cookies and other secrets.
  # A default value is used in config/dev.exs and config/test.exs but you
  # want to use a different value for prod and you most likely don't want
  # to check this value into version control, so we use an environment
  # variable instead.
  secret_key_base =
    System.get_env("SECRET_KEY_BASE") ||
      raise """
      environment variable SECRET_KEY_BASE is missing.
      You can generate one by calling: mix phx.gen.secret
      """

  config :free4chat, Free4chatWeb.Endpoint, secret_key_base: secret_key_base
end

cluster_hosts =
  System.get_env("LIBCLUSTER_HOSTS", "")
  |> String.split(",", trim: true)
  |> Enum.map(&String.trim/1)
  |> Enum.reject(&(&1 == ""))
  |> Enum.map(&String.to_atom/1)

cluster_topologies =
  case cluster_hosts do
    [] ->
      []

    hosts ->
      [
        free4chat: [
          strategy: Cluster.Strategy.Epmd,
          config: [hosts: hosts]
        ]
      ]
  end

config :libcluster,
  debug: System.get_env("LIBCLUSTER_DEBUG") == "true",
  topologies: cluster_topologies
