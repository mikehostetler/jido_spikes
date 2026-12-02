defmodule JidoFactory.Game do
  @moduledoc """
  The rules of the floor game. A player acts on a part only when the player
  stands at that part. The rule is the same for a person and for a Jido agent.

  An action goes to the Factory Agent as the same Signal that the floor page
  sends. The game adds presence and position. It adds no second engine.
  """

  alias Jido.{Blueprint, Factory}
  alias JidoFactory.Game.AgentPlayer

  @reach 1.8

  def topic(factory), do: "floor:" <> factory
  def reach, do: @reach

  @doc "The grid position of each part of a factory."
  def positions(factory), do: Blueprint.Layout.build(Factory.blueprint(factory)).at

  @doc "Closes the gate that holds an item. The player must stand at the gate."
  def decide(factory, player, item_id, decision) do
    with %{phase: :waiting, node: node, gate: %{outcomes: outcomes}} <-
           Factory.item(factory, item_id) || :no_item,
         true <- decision in outcomes || :not_an_outcome,
         :ok <- near(factory, node, player),
         :ok <- Factory.decide(factory, item_id, %{decision: decision}) do
      announce(
        factory,
        player,
        "#{player.name} decided #{decision} for #{item_id} at #{name(factory, node)}"
      )
    else
      reason -> refuse(reason, :not_waiting)
    end
  end

  @doc "Releases the stop on an item. The player must stand at the stopped station."
  def release(factory, player, item_id) do
    with %{phase: :stopped, node: node} <- Factory.item(factory, item_id) || :no_item,
         :ok <- near(factory, node, player),
         :ok <- Factory.release(factory, item_id) do
      announce(
        factory,
        player,
        "#{player.name} released the stop on #{item_id} at #{name(factory, node)}"
      )
    else
      reason -> refuse(reason, :not_stopped)
    end
  end

  defp near(factory, node, %{x: x, y: y}) do
    case positions(factory)[node] do
      [gx, gy] -> if :math.sqrt((gx - x) ** 2 + (gy - y) ** 2) <= @reach, do: :ok, else: :too_far
      _ -> :no_such_part
    end
  end

  defp refuse(reason, _default)
       when reason in [:too_far, :no_item, :not_an_outcome, :no_such_part], do: {:error, reason}

  defp refuse({:error, reason}, _default), do: {:error, reason}
  defp refuse(_other, default), do: {:error, default}

  defp name(factory, node), do: Blueprint.step(Factory.blueprint(factory), node).name

  defp announce(factory, player, text) do
    JidoFactoryWeb.Endpoint.broadcast(topic(factory), "event", %{text: text, kind: player.kind})
    :ok
  end

  @doc """
  Starts the Jido agent player of a floor, if it is not there. The floor then
  has manual gates: a player must walk to a gate to close it.
  """
  def open(factory) do
    Factory.gates(factory, :manual)

    case DynamicSupervisor.start_child(
           JidoFactory.Game.Supervisor,
           {AgentPlayer, factory: factory}
         ) do
      {:ok, pid} -> {:ok, pid}
      {:error, {:already_started, pid}} -> {:ok, pid}
      other -> other
    end
  end
end
