defmodule Free4chat.Cloudflare.Realtime.Error do
  @moduledoc """
  A sanitized Cloudflare Realtime API failure.

  The exception intentionally excludes request headers, request bodies and SDP
  so it is safe to attach to logs or telemetry.
  """

  defexception [:operation, :status, :code, :description, retryable: false]

  @type t :: %__MODULE__{
          operation: atom(),
          status: non_neg_integer() | nil,
          code: String.t() | atom(),
          description: String.t(),
          retryable: boolean()
        }

  @impl Exception
  def message(%__MODULE__{} = error) do
    status = if error.status, do: " (HTTP #{error.status})", else: ""
    "Cloudflare Realtime #{error.operation} failed#{status}: #{error.description}"
  end
end
