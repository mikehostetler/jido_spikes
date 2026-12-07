defmodule JidoFactory.Game.Planner do
  @moduledoc """
  The Jido Agent behind the Planner player. It answers a reported pattern on
  the floor with a proposal for the draft.

  The answer is a fixed rule, not a model: one pattern has one proposal. A
  real system replaces the route handler with an Agent that reasons about the
  pattern. The proposal is a ghost. A person must approve it.
  """
  use Jido.Agent, name: "floor_planner"

  alias Jido.Joi

  state do
    schema(
      Joi.object(%{
        proposed: Joi.integer() |> Joi.default(0),
        decision: Joi.string() |> Joi.default(""),
        entry: Joi.string() |> Joi.default("")
      })
    )
  end

  routes do
    signal_source("/jido_factory/floor")

    route "floor.pattern.reported", as: :pattern do
      action %{entry: entry},
        schema:
          Joi.object(%{
            station: Joi.string(),
            stops: Joi.integer(),
            entry: Joi.string()
          }),
        context: context do
        {:ok, %{proposed: context.agent_state.proposed + 1, decision: "propose", entry: entry}}
      end

      reply("floor.change.proposed", from: output())
    end
  end
end

defmodule JidoFactory.Game.PlannerPlayer do
  @moduledoc """
  The Planner on a floor. It watches the floor state. When a rule of the
  floor matches, it asks its Jido Agent, and then adds a ghost to the draft.
  It does not publish: a person approves the ghost.
  """
  use GenServer

  alias Jido.{Blueprint, Factory}
  alias JidoFactory.{Draft, Factories, Game}
  alias JidoFactory.Game.Planner
  alias JidoFactoryWeb.Presence

  def child_spec(opts),
    do: %{
      id: {__MODULE__, opts[:factory]},
      start: {__MODULE__, :start_link, [opts]},
      restart: :transient
    }

  def start_link(opts),
    do:
      GenServer.start_link(__MODULE__, opts,
        name: {:via, Registry, {JidoFactory.Game.Registry, {opts[:factory], :planner}}}
      )

  @impl true
  def init(opts) do
    factory = opts[:factory]
    %{at: {x, y}, rules: rules} = Factories.get(factory).planner

    {:ok, mind} =
      Jido.start_agent(JidoFactory.Jido, Planner,
        id: "floor-planner/#{factory}/#{System.unique_integer([:positive])}"
      )

    :ok = Jido.AgentServer.await_ready(mind)
    player = %{id: "agent-planner", name: "Planner", kind: "agent", role: "planner", x: x, y: y}
    {:ok, _ref} = Presence.track(self(), Game.topic(factory), player.id, Map.delete(player, :id))
    Phoenix.PubSub.subscribe(JidoFactory.PubSub, "factory:" <> factory)
    {:ok, %{factory: factory, mind: mind, player: player, rules: rules, stops: %{}}}
  end

  @impl true
  def handle_info({:factory, snapshot}, state) do
    # Count each stopped item one time for its station.
    stops =
      Enum.reduce(snapshot.items, state.stops, fn item, stops ->
        if item[:stopped] == true or item.phase == :stopped,
          do: Map.update(stops, item.node, MapSet.new([item.id]), &MapSet.put(&1, item.id)),
          else: stops
      end)

    state = state |> Map.put(:stops, stops) |> Map.put(:counters, snapshot.counters)
    for rule <- state.rules, due?(state, rule), do: propose(state, rule)
    {:noreply, state}
  end

  def handle_info(_message, state), do: {:noreply, state}

  # A rule is due when its station had a stop, and the part is not in the draft or in the Blueprint.
  defp due?(state, rule) do
    entry = Enum.find(Factories.get(state.factory).catalog, &(&1.id == rule.entry))
    draft = Draft.public(state.factory)

    matches?(state, rule) and entry != nil and
      draft != nil and not Enum.any?(draft.ghosts, &(&1.entry == rule.entry)) and
      not Enum.any?(
        Blueprint.steps(Factory.blueprint(state.factory)),
        &(&1[:action] != nil and &1[:action] == entry.step[:action])
      )
  end

  # A rule names a station with a stop, or a counter with a minimum.
  defp matches?(state, %{station: station}),
    do: MapSet.size(Map.get(state.stops, station, MapSet.new())) >= 1

  defp matches?(state, %{counter: counter, min: min}),
    do: (state[:counters][counter] || 0) >= min

  defp propose(state, rule) do
    signal =
      Planner.pattern_signal!(%{
        station: to_string(rule[:station] || rule[:counter]),
        stops: if(rule[:station], do: MapSet.size(state.stops[rule.station]), else: 0),
        entry: rule.entry
      })

    with {:ok, %{status: :committed, reply: %{data: %{decision: "propose", entry: entry}}}} <-
           Jido.AgentServer.call(state.mind, signal, 5_000) do
      {x, y} = rule.at

      Draft.add(state.factory, state.player, %{
        entry: entry,
        x: x * 1.0,
        y: y * 1.0,
        after: rule.after,
        reason: rule.reason
      })
    end
  end
end
