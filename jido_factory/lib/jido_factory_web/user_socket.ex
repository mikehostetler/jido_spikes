defmodule JidoFactoryWeb.UserSocket do
  @moduledoc false
  use Phoenix.Socket

  channel "floor:*", JidoFactoryWeb.FloorChannel

  @impl true
  def connect(_params, socket, _connect_info), do: {:ok, socket}

  @impl true
  def id(_socket), do: nil
end
