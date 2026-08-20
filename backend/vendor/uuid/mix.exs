defmodule UUID.Compat.MixProject do
  use Mix.Project

  def project do
    [
      app: :uuid,
      version: "1.1.8",
      elixir: "~> 1.20",
      deps: [{:elixir_uuid, "~> 1.2"}]
    ]
  end

  def application do
    [extra_applications: [:elixir_uuid]]
  end
end
