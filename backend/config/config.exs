# This file is responsible for configuring your application
# and its dependencies with the aid of the Config module.
#
# This configuration file is loaded before any dependency and
# is restricted to this project.

# General application configuration
import Config

# Configures the endpoint
config :free4chat, Free4chatWeb.Endpoint,
  url: [host: "localhost"],
  render_errors: [
    formats: [html: Free4chatWeb.ErrorHTML, json: Free4chatWeb.ErrorView],
    layout: false
  ],
  pubsub_server: Free4chat.PubSub,
  live_view: [signing_salt: "PwVJ7akS"]

config :esbuild,
  version: "0.25.4",
  free4chat: [
    args:
      ~w(js/app.js --bundle --target=es2017 --outdir=../priv/static/assets --external:/fonts/* --external:/images/*),
    cd: Path.expand("../assets", __DIR__),
    env: %{"NODE_PATH" => Path.expand("../deps", __DIR__)}
  ]

# Configures Elixir's Logger
config :logger, :console,
  format: "$time $metadata[$level] $message\n",
  metadata: [:request_id, :room, :peer]

# Use Jason for JSON parsing in Phoenix
config :phoenix, :json_library, Jason

# Import environment specific config. This must remain at the bottom
# of this file so it overrides the configuration defined above.
import_config "#{config_env()}.exs"
