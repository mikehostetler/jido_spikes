defmodule JidoFactory.Game.AgentPlayer do
  @moduledoc """
  A Jido agent as a player on the floor.

  This process is the body: it has a presence record, it walks, and it obeys
  the same reach rule as a person. The mind is a Jido Agent. When the body
  stands at a part, it sends that Agent one Signal and acts on the reply.

  A floor has one player for each role:

    * `:reviewer` walks to a gate and decides. Its mind is `JidoFactory.Game.Reviewer`.
    * `:operator` walks to the place that a waiting item names, for example a
      repository, and does the action there. Its mind is a second
      `JidoFactory.Game.Reviewer` Agent.
    * `:fixer` walks to a stopped station and releases the stop. Its mind is
      `JidoFactory.Game.Fixer`.

  The agent player gives a person time to act first. It walks to a part only
  when an item has waited there longer than `:patience` seconds.
  """
  use GenServer

  alias Jido.Factory
  alias JidoFactory.Game
  alias JidoFactory.Game.{Fixer, Reviewer}
  alias JidoFactoryWeb.{Endpoint, Presence}

  @tick_ms 100

  def start_link(opts) do
    factory = Keyword.fetch!(opts, :factory)

    GenServer.start_link(__MODULE__, opts,
      name: {:via, Registry, {JidoFactory.Game.Registry, {factory, role(opts), opts[:share]}}}
    )
  end

  defp role(opts), do: Keyword.get(opts, :role, :reviewer)

  # One of several players of a role: its own ID, name, and home.
  defp shared(profile, {index, _count}),
    do: %{
      profile
      | id: "#{profile.id}-#{index + 1}",
        name: "#{profile.name} #{index + 1}",
        shift: profile.shift - index * 1.2
    }

  defp shared(profile, _share), do: profile

  defp profile(:reviewer),
    do: %{id: "agent-reviewer", name: "Reviewer", mind: Reviewer, phase: :waiting, shift: 0.0}

  defp profile(:operator),
    do: %{id: "agent-operator", name: "Operator", mind: Reviewer, phase: :waiting, shift: -1.4}

  defp profile(:coder),
    do: %{id: "agent-coder", name: "Coding agent", mind: Reviewer, phase: :waiting, shift: -2.6}

  defp profile(:fixer),
    do: %{id: "agent-fixer", name: "Fixer", mind: Fixer, phase: :stopped, shift: 1.4}

  def child_spec(opts),
    do: %{
      id: {__MODULE__, opts[:factory], role(opts), opts[:share]},
      start: {__MODULE__, :start_link, [opts]},
      restart: :temporary
    }

  @impl true
  def init(opts) do
    factory = Keyword.fetch!(opts, :factory)
    positions = Game.positions(factory)
    role = role(opts)
    profile = profile(role) |> shared(opts[:share])
    {hx, hy} = Keyword.get(opts, :home, home(positions))
    home = {hx + profile.shift, hy}

    player = %{
      id: profile.id,
      name: profile.name,
      kind: "agent",
      role: to_string(role),
      x: elem(home, 0),
      y: elem(home, 1)
    }

    {:ok, mind} =
      Jido.start_agent(JidoFactory.Jido, profile.mind,
        id: "floor-#{role}/#{factory}/#{System.unique_integer([:positive])}"
      )

    :ok = Jido.AgentServer.await_ready(mind)
    {:ok, _ref} = Presence.track(self(), Game.topic(factory), player.id, Map.delete(player, :id))
    Process.send_after(self(), :tick, @tick_ms)

    {:ok,
     %{
       factory: factory,
       role: role,
       share: opts[:share],
       phase: profile.phase,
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

  # Remember when each item of this role was first seen at its part.
  defp observe(state, snapshot) do
    waiting =
      for item <- snapshot.items, mine?(state, item), into: %{}, do: {item.id, item}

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
        &(mine?(state, &1) and now - Map.get(state.seen, &1.id, now) >= state.patience * 1000)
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
    [gx, gy] = positions[Game.place(target)]
    {gx, gy + 0.95}
  end

  # At the gate, ask the Jido Agent for the decision, then close the gate.
  defp act(%{target: %{} = target} = state) do
    {dx, dy} = destination(state)

    if abs(dx - state.player.x) < 0.05 and abs(dy - state.player.y) < 0.05 do
      with {:ok, %{status: :committed, reply: %{data: %{decision: decision}}}} <-
             Jido.AgentServer.call(state.mind, signal(state.role, target), 5_000) do
        apply_decision(state, target, decision)
      end

      %{state | target: nil, seen: Map.delete(state.seen, target.id)}
    else
      state
    end
  end

  defp act(state), do: state

  # The Operator takes the waiting items that name a place. The Reviewer takes the other waiting items.
  # Several players of one role divide the items by item ID.
  defp mine?(%{share: {index, count}} = state, item),
    do: :erlang.phash2(item.id, count) == index and mine?(%{state | share: nil}, item)

  # A coding agent takes the items that are handed to an agent session: it
  # takes the prompt at the gate, and then does the work at the repository.
  defp mine?(%{role: :coder}, item), do: item.phase == :waiting and agent_work?(item)

  defp mine?(%{role: :operator}, item),
    do: item.phase == :waiting and away?(item) and not agent_work?(item)

  defp mine?(%{role: :reviewer}, item),
    do: item.phase == :waiting and not away?(item) and not agent_work?(item)

  defp mine?(%{phase: phase}, item), do: item.phase == phase

  defp away?(item), do: Game.place(item) != item.node
  defp agent_work?(item), do: item.data[:handoff] == "agent_session"

  defp signal(role, target) when role in [:operator, :coder], do: signal(:reviewer, target)

  defp signal(:reviewer, target) do
    flags = target.data[:flags] || %{}

    Reviewer.review_signal!(%{
      item: target.id,
      gate: to_string(target.node),
      outcomes: target.gate.outcomes,
      reject: flags[:reject] == true and not Map.has_key?(flags, :reject_done)
    })
  end

  defp signal(:fixer, target) do
    stop = target[:stop] || %{}

    Fixer.stop_signal!(%{
      item: target.id,
      station: to_string(target.node),
      scope: to_string(stop[:scope] || ""),
      reason: to_string(stop[:reason] || "")
    })
  end

  defp apply_decision(%{role: role} = state, target, decision)
       when role in [:reviewer, :operator, :coder],
       do: Game.decide(state.factory, state.player, target.id, decision)

  defp apply_decision(%{role: :fixer} = state, target, "release"),
    do: Game.release(state.factory, state.player, target.id)

  defp apply_decision(_state, _target, _decision), do: :ok
end
