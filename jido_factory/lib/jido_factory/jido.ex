defmodule JidoFactory.Jido do
  @moduledoc "The Jido instance for this app. Agents and Durable executions run in it."
  use Jido, otp_app: :jido_factory, namespace: "jido_factory/demo"
end
