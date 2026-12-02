defmodule JidoFactory.Game.AgentPlayer do
  @moduledoc """
  A Jido agent as a player on the floor.

  This process is the body: it has a presence record, it walks, and it obeys
  the same reach rule as a person. The mind is a `JidoFactory.Game.Reviewer`
  Agent: when the body stands at a gate, it sends that Agent one Signal and
  uses the reply as the decision.

  The agent player gives a person time to act first. It walks to a gate only
  when an item has waited longer than `:patience` seconds.
  """
  use GenServer

  alias Jido.Factory
  alias JidoFactory.Game
  alias JidoFactory.Game.Reviewer
  alias JidoFactoryWeb.{Endpoint, Presence}

  @tick_ms 100

  def start_link(opts) do
    factory = Keyword.fetch!(opts, :factory)

    GenServer.start_link(__MODULE__, opts,
      name: {:via, Registry, {JidoFactory.Game.Registry, factory}}
    )
  end

  def child_spec(opts),
    do: %{
      id: {__MODULE__, opts[:factory]},
      start: {__MODULE__, :start_link, [opts]},
      restart: :temporary
    }

  @impl true
  def init(opts) do
    factory = Keyword.fetch!(opts, :factory)
    positions = Game.positions(factory)
    home = Keyword.get(opts, :home, home(positions))

    player = %{
      id: "agent-reviewer",
      name: "Reviewer",
      kind: "agent",
      x: elem(home, 0),
      y: elem(home, 1)
    }

    {:ok, mind} =
      Jido.start_agent(JidoFactory.Jido, Reviewer,
        id: "floor-reviewer/#{factory}/#{System.unique_integer([:positive])}"
      )

    :ok = Jido.AgentServer.await_ready(mind)
    {:ok, _ref} = Presence.track(self(), Game.topic(factory), player.id, Map.delete(player, :id))
    Process.send_after(self(), :tick, @tick_ms)

    {:ok,
     %{
       factory: factory,
       player: player,
       mind: mind,
       positions: positions,
       home: home,
       speed: Keyword.get(opts, :speed, 3.2),
       patience: Keyword.get(opts, :patience, 5.0),
       seen: %{},
       target: nil
     }}
  end

  # With no work, the agent stands at the middle of the floor.
  defp home(positions) do
    points = Map.values(positions)
    n = length(points)

    {Float.round(Enum.sum(Enum.map(points, &hd/1)) / n, 1),
     Float.round(Enum.sum(Enum.map(points, &List.last/1)) / n, 1) + 0.5}
  end

  @impl true
  def handle_info(:tick, state) do
    case safe_snapshot(state.factory) do
      nil ->
        {:stop, :normal, state}

      snapshot ->
        Process.send_after(self(), :tick, @tick_ms)
        {:noreply, state |> observe(snapshot) |> choose(snapshot) |> walk() |> act()}
    end
  end

  def handle_info(_other, state), do: {:noreply, state}

  @impl true
  def terminate(_reason, state) do
    if Process.alive?(state.mind), do: Jido.stop_agent(JidoFactory.Jido, state.mind)
    :ok
  end

  defp safe_snapshot(factory) do
    Factory.snapshot(factory)
  catch
    :exit, _ -> nil
  end

  # Remember when each waiting item was first seen at its gate.
  defp observe(state, snapshot) do
    waiting = for item <- snapshot.items, item.phase == :waiting, into: %{}, do: {item.id, item}
    now = System.monotonic_time(:millisecond)
    seen = for {id, _item} <- waiting, into: %{}, do: {id, Map.get(state.seen, id, now)}

    %{
      state
      | seen: seen,
        target:
          if(state.target && Map.has_key?(waiting, state.target.id),
            do: waiting[state.target.id],
            else: nil
          )
    }
  end

  defp choose(%{target: nil} = state, snapshot) do
    now = System.monotonic_time(:millisecond)

    target =
      snapshot.items
      |> Enum.filter(
        &(&1.phase == :waiting and now - Map.get(state.seen, &1.id, now) >= state.patience * 1000)
      )
      |> Enum.min_by(&Map.get(state.seen, &1.id), fn -> nil end)

    %{state | target: target}
  end

  defp choose(state, _snapshot), do: state

  defp walk(state) do
    {dx, dy} = destination(state)
    %{x: x, y: y} = state.player
    distance = :math.sqrt((dx - x) ** 2 + (dy - y) ** 2)
    step = state.speed * @tick_ms / 1000

    cond do
      distance < 0.02 ->
        state

      true ->
        ratio = min(1.0, step / distance)
        player = %{state.player | x: x + (dx - x) * ratio, y: y + (dy - y) * ratio}
        Endpoint.broadcast(Game.topic(state.factory), "moved", Map.take(player, [:id, :x, :y]))
        %{state | player: player}
    end
  end

  # The agent stands in front of the gate, on the open side of the belt.
  defp destination(%{target: nil, home: home}), do: home

  defp destination(%{target: target, positions: positions}) do
    [gx, gy] = positions[target.node]
    {gx, gy + 0.95}
  end

  # At the gate, ask the Jido Agent for the decision, then close the gate.
  defp act(%{target: %{} = target} = state) do
    {dx, dy} = destination(state)

    if abs(dx - state.player.x) < 0.05 and abs(dy - state.player.y) < 0.05 do
      flags = target.data[:flags] || %{}
      reject = flags[:reject] == true and not Map.has_key?(flags, :reject_done)

      signal =
        Reviewer.review_signal!(%{
          item: target.id,
          gate: to_string(target.node),
          outcomes: target.gate.outcomes,
          reject: reject
        })

      with {:ok, %{status: :committed, reply: %{data: %{decision: decision}}}} <-
             Jido.AgentServer.call(state.mind, signal, 5_000) do
        Game.decide(state.factory, state.player, target.id, decision)
      end

      %{state | target: nil, seen: Map.delete(state.seen, target.id)}
    else
      state
    end
  end

  defp act(state), do: state
end
