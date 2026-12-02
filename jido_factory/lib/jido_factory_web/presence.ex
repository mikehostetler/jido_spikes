defmodule JidoFactoryWeb.Presence do
  @moduledoc """
  The players on each factory floor. A player is a person in a browser or a
  Jido agent that walks the floor. Both use the same presence record.
  """
  use Phoenix.Presence, otp_app: :jido_factory, pubsub_server: JidoFactory.PubSub
end
