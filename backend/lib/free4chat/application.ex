defmodule Free4chat.Application do
  @moduledoc false

  use Application

  @impl true
  def start(_type, _args) do
    topologies = Application.get_env(:libcluster, :topologies) || []

    children = [
      Free4chatWeb.Telemetry,
      {Phoenix.PubSub, name: Free4chat.PubSub},
      {Registry, keys: :unique, name: Free4chat.PeerRegistry},
      Free4chat.PeerSupervisor,
      Free4chatWeb.Endpoint,
      {Cluster.Supervisor, [topologies, [name: Free4chat.ClusterSupervisor]]}
    ]

    opts = [strategy: :one_for_one, name: Free4chat.Supervisor]
    Supervisor.start_link(children, opts)
  end

  @impl true
  def config_change(changed, _new, removed) do
    Free4chatWeb.Endpoint.config_change(changed, removed)
    :ok
  end
end
