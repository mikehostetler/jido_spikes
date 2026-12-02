defmodule JidoFactoryWeb.FloorChannel do
  @moduledoc """
  The channel of one factory floor, for the game view.

  On join, a player gets the Blueprint and its layout. The channel then sends
  the floor state as the Factory publishes it. `Phoenix.Presence` holds the
  players. A move is a broadcast, and an action is checked against the
  position of the player.
  """
  use Phoenix.Channel

  alias Jido.{Blueprint, Factory}
  alias JidoFactory.{Factories, Game}
  alias JidoFactoryWeb.Presence

  @state_keys [
    :t,
    :revision,
    :paused,
    :speed,
    :gates,
    :wip,
    :limit,
    :pool,
    :slots,
    :counters,
    :sunk,
    :items,
    :branches
  ]

  @impl true
  def join("floor:" <> factory, params, socket) do
    case Factories.get(factory) do
      nil ->
        {:error, %{reason: "no such factory"}}

      info ->
        blueprint = Factory.blueprint(factory)
        layout = Blueprint.Layout.build(blueprint)
        n = System.unique_integer([:positive])

        name =
          params |> Map.get("name", "") |> to_string() |> String.trim() |> String.slice(0, 16)

        player = %{
          id: "human-#{n}",
          name: if(name == "", do: "Player #{rem(n, 100)}", else: name),
          kind: "human",
          x: 9.0 + rem(n, 3),
          y: 0.6
        }

        send(self(), :after_join)

        {:ok,
         %{
           you: player,
           title: info.title,
           reach: Game.reach(),
           blueprint: Blueprint.to_map(blueprint),
           layout: layout
         }, assign(socket, factory: factory, player: player)}
    end
  end

  @impl true
  def handle_info(:after_join, socket) do
    %{factory: factory, player: player} = socket.assigns
    Phoenix.PubSub.subscribe(JidoFactory.PubSub, "factory:" <> factory)
    {:ok, _ref} = Presence.track(socket, player.id, Map.delete(player, :id))
    push(socket, "presence_state", Presence.list(socket))
    Game.open(factory)
    push(socket, "state", Map.take(Factory.snapshot(factory), @state_keys))
    {:noreply, socket}
  end

  def handle_info({:factory, snapshot}, socket) do
    push(socket, "state", Map.take(snapshot, @state_keys))
    {:noreply, socket}
  end

  @impl true
  def handle_in("move", %{"x" => x, "y" => y}, socket) when is_number(x) and is_number(y) do
    player = %{socket.assigns.player | x: x, y: y}
    broadcast_from!(socket, "moved", Map.take(player, [:id, :x, :y]))
    {:noreply, assign(socket, player: player)}
  end

  def handle_in("decide", %{"item" => item, "decision" => decision}, socket) do
    {:reply, result(Game.decide(socket.assigns.factory, socket.assigns.player, item, decision)),
     socket}
  end

  def handle_in("release", %{"item" => item}, socket) do
    {:reply, result(Game.release(socket.assigns.factory, socket.assigns.player, item)), socket}
  end

  def handle_in("gates", %{"mode" => mode}, socket) when mode in ["auto", "manual"] do
    {:reply, result(Factory.gates(socket.assigns.factory, String.to_existing_atom(mode))), socket}
  end

  defp result(:ok), do: :ok
  defp result({:error, reason}) when is_atom(reason), do: {:error, %{reason: reason}}
  defp result({:error, _reason}), do: {:error, %{reason: :refused}}
end
