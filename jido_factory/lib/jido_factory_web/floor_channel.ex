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
  alias JidoFactory.{Draft, Factories, Game}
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
    case Factories.alive?(factory) && Factories.get(factory) do
      none when none in [nil, false] ->
        {:error, %{reason: "no such factory", successor: Factories.successor(factory)}}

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
          x: elem(info[:spawn] || {9.0, 0.6}, 0) + rem(n, 3),
          y: elem(info[:spawn] || {9.0, 0.6}, 1)
        }

        send(self(), :after_join)

        {:ok,
         %{
           you: player,
           title: info.title,
           reach: Game.reach(),
           submit: not info.demo and info[:submit] != false,
           repos: info[:repos] || %{},
           fetch_at: info[:fetch_at],
           enclosed: info[:enclosed],
           variant_of: info[:variant_of],
           catalog: Enum.map(info[:catalog] || [], &Map.take(&1, [:id, :kind, :name, :doc])),
           path_field: info[:path_field] || false,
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
    if draft = Draft.public(factory), do: push(socket, "draft", draft)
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

  def handle_in("submit", %{"source" => source, "text" => _} = params, socket) do
    {:reply, result(Game.submit(socket.assigns.factory, socket.assigns.player, source, params)),
     socket}
  end

  # ---- the shared draft: one operation for each message

  def handle_in("draft", %{"op" => op} = params, socket) do
    %{factory: factory, player: player} = socket.assigns

    reply =
      case op do
        "add" -> Draft.add(factory, player, params)
        "move" -> Draft.move(factory, player, params["id"], params["x"], params["y"])
        "remove" -> Draft.remove(factory, player, params["id"])
        "set" -> Draft.set(factory, player, params["id"], params["key"], params["value"])
        "hold" -> Draft.hold(factory, player, params["id"])
        "drop" -> Draft.drop(factory, player)
        "approve" -> Draft.approve(factory, player, params["id"])
        "note" -> Draft.note(factory, player, params["target"], params["text"])
        "variant" -> Draft.variant(factory, player)
        "evidence" -> Draft.evidence(factory, player)
        _ -> {:error, :no_such_operation}
      end

    {:reply, result(reply), socket}
  end

  # What a player has selected, and where the pointer of a builder is. Other players see both.
  def handle_in("select", params, socket) do
    broadcast_from!(socket, "selected", %{
      id: socket.assigns.player.id,
      name: socket.assigns.player.name,
      ref: params["ref"]
    })

    {:noreply, socket}
  end

  def handle_in("pointer", %{"x" => x, "y" => y}, socket) when is_number(x) and is_number(y) do
    broadcast_from!(socket, "pointer", %{id: socket.assigns.player.id, x: x, y: y})
    {:noreply, socket}
  end

  # The client asks this when the floor state stops. A factory that is gone names the one that took its place.
  def handle_in("alive", _params, socket) do
    factory = socket.assigns.factory

    if Factories.alive?(factory),
      do: {:reply, :ok, socket},
      else: {:reply, {:error, %{reason: :gone, successor: Factories.successor(factory)}}, socket}
  end

  def handle_in("gates", %{"mode" => mode}, socket) when mode in ["auto", "manual"] do
    {:reply, result(Factory.gates(socket.assigns.factory, String.to_existing_atom(mode))), socket}
  end

  @impl true
  def terminate(_reason, socket) do
    if socket.assigns[:player], do: Draft.drop(socket.assigns.factory, socket.assigns.player)
    :ok
  end

  defp result(:ok), do: :ok
  defp result({:ok, _value}), do: :ok
  defp result({:error, [issue | _]}) when is_binary(issue), do: {:error, %{reason: issue}}
  defp result({:error, reason}) when is_atom(reason), do: {:error, %{reason: reason}}
  defp result({:error, _reason}), do: {:error, %{reason: :refused}}
end
