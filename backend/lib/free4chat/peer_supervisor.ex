defmodule Free4chat.PeerSupervisor do
  @moduledoc false

  use DynamicSupervisor

  alias Free4chat.Peer

  def start_link(arg) do
    DynamicSupervisor.start_link(__MODULE__, arg, name: __MODULE__)
  end

  @spec start_peer(keyword()) :: DynamicSupervisor.on_start_child()
  def start_peer(opts) do
    peer_id = Keyword.fetch!(opts, :peer_id)

    child = %{
      id: {Peer, peer_id},
      start: {Peer, :start_link, [opts]},
      restart: :temporary
    }

    DynamicSupervisor.start_child(__MODULE__, child)
  end

  @spec terminate_peer(String.t()) :: :ok
  def terminate_peer(peer_id) do
    try do
      peer_id |> Peer.registry_id() |> GenServer.stop(:shutdown)
    catch
      _exit_or_error, _e -> :ok
    end

    :ok
  end

  @impl true
  def init(_arg) do
    DynamicSupervisor.init(strategy: :one_for_one)
  end
end
