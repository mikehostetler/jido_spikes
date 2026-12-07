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

  @doc """
  The part where a player must stand to act on an item. It is the part that
  holds the item, unless the item names another place in `data.at`. An action
  on a repository is done at the building of that repository.
  """
  def place(%{data: %{at: at}}) when is_binary(at) and at != "", do: String.to_existing_atom(at)
  def place(%{node: node}), do: node
  def reach, do: @reach

  @doc "The grid position of each part of a factory."
  def positions(factory), do: Blueprint.Layout.build(Factory.blueprint(factory)).at

  @doc "Closes the gate that holds an item. The player must stand at the gate."
  def decide(factory, player, item_id, decision) do
    with %{phase: :waiting, gate: %{outcomes: outcomes}} = item <-
           Factory.item(factory, item_id) || :no_item,
         true <- decision in outcomes || :not_an_outcome,
         :ok <- near(factory, place(item), player),
         :ok <- Factory.decide(factory, item_id, %{decision: decision}) do
      announce(factory, player, decided(factory, player, item, decision))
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

  @doc """
  Submits one item at a source. The player must stand at the source. The demo
  factory takes no submitted items: its driver sends them.
  """
  def submit(factory, player, source, params) do
    info = JidoFactory.Factories.get(factory)
    text = to_string(params["text"] || "")
    path = String.trim(to_string(params["path"] || ""))

    title =
      case String.trim(to_string(params["title"] || "")) do
        "" -> text |> String.trim() |> String.split("\n") |> hd() |> String.slice(0, 48)
        title -> title
      end

    data =
      (info[:data] || %{})
      |> Map.put(:text, text)
      |> Map.merge(if(path == "", do: %{}, else: %{path: path}))

    with :ok <- if(info.demo, do: :not_here, else: :ok),
         %{kind: :source, id: id} <-
           Enum.find(Blueprint.parts(Factory.blueprint(factory)), &(to_string(&1.id) == source)) ||
             :no_such_part,
         :ok <- near(factory, id, player),
         :ok <- Factory.submit(factory, id, %{title: title, data: data}) do
      announce(factory, player, "#{player.name} submitted \"#{title}\" at #{source}")
    else
      reason -> refuse(reason, :refused)
    end
  end

  defp near(factory, node, %{x: x, y: y}) do
    case positions(factory)[node] do
      [gx, gy] -> if :math.sqrt((gx - x) ** 2 + (gy - y) ** 2) <= @reach, do: :ok, else: :too_far
      _ -> :no_such_part
    end
  end

  defp refuse(reason, _default)
       when reason in [:too_far, :no_item, :not_an_outcome, :no_such_part, :not_here],
       do: {:error, reason}

  defp refuse({:error, reason}, _default), do: {:error, reason}
  defp refuse(_other, default), do: {:error, default}

  # An action at a repository names the typed action and its target.
  defp decided(factory, player, %{data: %{at: at, operation: operation}} = item, _decision)
       when is_binary(at),
       do:
         "#{player.name} did #{operation} for #{item.label || item.id} at #{place_name(factory, item)}"

  defp decided(factory, player, item, decision),
    do: "#{player.name} decided #{decision} for #{item.id} at #{place_name(factory, item)}"

  defp place_name(factory, item) do
    case Blueprint.find(Factory.blueprint(factory), place(item)) do
      %{name: name} -> name
      _ -> to_string(place(item))
    end
  end

  defp name(factory, node), do: Blueprint.step(Factory.blueprint(factory), node).name

  defp announce(factory, player, text) do
    JidoFactoryWeb.Endpoint.broadcast(topic(factory), "event", %{text: text, kind: player.kind})
    :ok
  end

  @doc """
  Starts the Jido agent players of a floor, if they are not there: a Reviewer
  for the gates, an Operator for the actions at a repository, and a Fixer for
  the stops. The floor then has manual gates: a
  player must walk to a gate to close it, and to a stop to release it.
  """
  def open(factory) do
    info = JidoFactory.Factories.get(factory) || %{}
    Factory.gates(factory, info[:gates] || :manual)

    # A floor with a catalog has a shared draft. A floor with planner rules has a Planner.
    if info[:catalog], do: JidoFactory.Draft.open(factory)

    if info[:catalog] && info[:planner],
      do:
        DynamicSupervisor.start_child(
          JidoFactory.Game.Supervisor,
          {JidoFactory.Game.PlannerPlayer, factory: factory}
        )

    # A role with a count gets that many players. They share the items of the role.
    players =
      Enum.flat_map(info[:agents] || [:reviewer, :operator, :fixer], fn
        {role, count} -> for i <- 0..(count - 1), do: [role: role, share: {i, count}]
        role -> [[role: role]]
      end)

    for opts <- players do
      case DynamicSupervisor.start_child(
             JidoFactory.Game.Supervisor,
             {AgentPlayer, [factory: factory] ++ opts}
           ) do
        {:ok, pid} -> {:ok, pid}
        {:error, {:already_started, pid}} -> {:ok, pid}
        other -> other
      end
    end
  end
end
