defmodule Jido.FactoryTest do
  use ExUnit.Case, async: false

  alias Jido.Factory
  alias JidoFactory.{Demo, Stores}

  setup do
    id = "factory-test-#{System.unique_integer([:positive])}"

    {:ok, ^id} =
      Factory.start(JidoFactory.Jido, JidoFactory.Factory, id: id, runtime: [clock: :manual])

    on_exit(fn -> Factory.stop(id) end)
    {:ok, factory: id}
  end

  test "the Factory is a Jido Agent with a profile, topology members, and committed control state",
       %{factory: factory} do
    {:ok, definition} = JidoFactory.Factory.__jido_definition__(related?: true)

    assert {:ok, %{blueprint: JidoFactory.Blueprints.SoftwareFactory, driver: Demo}} =
             Factory.profile(definition)

    assert Enum.map(definition.topology.agents, & &1.name) == [:monitor, :foreman]

    # The Agent runs in the Jido instance, and its members have member addresses.
    assert is_pid(Jido.whereis_agent(JidoFactory.Jido, factory))
    :ok = Factory.advance(factory, 30)
    assert is_pid(Jido.whereis_agent(JidoFactory.Jido, factory <> "/$topology/foreman/1/initial"))

    # A command is a Signal to the Agent. The Agent commits the new control state.
    assert {:ok, %{paused: false, gates: "auto", speed: 1, revision: 3}} = Factory.state(factory)
    assert :ok = Factory.gates(factory, :manual)
    assert :ok = Factory.speed(factory, 4)
    assert {:ok, %{gates: "manual", speed: 4}} = Factory.state(factory)
    assert %{gates: :manual, speed: 4} = Factory.snapshot(factory)
    assert {:error, _} = Factory.decide(factory, "no-such-item", %{decision: "approve"})
  end

  test "the software factory runs from sources to accepted commits", %{factory: factory} do
    :ok = Factory.advance(factory, 200)
    snapshot = Factory.snapshot(factory)

    assert snapshot.counters[:done] >= 6
    assert snapshot.counters[:bin] >= 1
    assert snapshot.wip <= snapshot.limit

    commits = snapshot.branches |> Map.values() |> List.flatten()
    assert Enum.count(commits, &(&1.state == "accepted")) >= 6
    assert Enum.any?(commits, & &1.outside)

    # Stores are Ash Resources. The Factory and the stations wrote these records.
    assert Enum.any?(Stores.list(Stores.Plan), &(&1.state == "Complete. All tickets accepted."))

    assert Enum.any?(
             Stores.list(Stores.Case),
             &(&1.state == "Closed. Verified by fresh evidence.")
           )

    assert Enum.any?(Stores.list(Stores.Case), &(length(&1.data.signals) == 2))
    assert Enum.any?(Stores.list(Stores.WorkOrder), &(&1.state == "Accepted"))

    # The limit is the state of a running Jido Agent.
    assert {:ok, %{active: active, limit: 4}} = Factory.agent_state(factory, :foreman)
    assert length(active) == snapshot.wip

    # The public state must be JSON, because the canvas reads it.
    assert {:ok, _json} = Jason.encode(snapshot)
  end

  test "the three abnormal events occur and each one ends", %{factory: factory} do
    :ok = Factory.advance(factory, 200)
    orders = Stores.list(Stores.WorkOrder)
    order = fn id -> Enum.find(orders, &(&1.id == id)) end

    # Review rejection: the order returns for rework and gets a second candidate.
    assert %{state: "Accepted", data: %{cand: 2, flags: %{reject_done: true}}} = order.("WO-102")

    # Andon stop: the station stops once, a release restarts the work, and the order completes.
    assert %{state: "Accepted", data: %{cand: 1, flags: %{andon_done: true}}} = order.("WO-103")

    # Split delivery: one target stops, then both commits are verified.
    split = Enum.find(orders, &(&1.data[:ticket_id] == "P1.3"))

    assert %{
             state: "Accepted",
             data: %{
               flags: %{split_done: true},
               targets: [%{state: "verified"}, %{state: "verified"}]
             }
           } = split
  end

  test "an edit changes the Blueprint and the Agent limit, and a revision adds a station", %{
    factory: factory
  } do
    assert :ok = Factory.edit(factory, :foreman, :limit, 6)
    assert :ok = Factory.edit(factory, :review, :slots, 2)
    assert {:error, _} = Factory.edit(factory, :review, :slots, 9)
    assert {:ok, %{limit: 6}} = Factory.agent_state(factory, :foreman)
    assert Factory.snapshot(factory).edits == 2

    :ok = Factory.advance(factory, 60)
    refute Enum.any?(Factory.snapshot(factory).items, &(&1.node == :audit))
    :ok = Factory.publish(factory)
    :ok = Factory.advance(factory, 120)
    snapshot = Factory.snapshot(factory)
    assert snapshot.revision == 4
    assert Enum.any?(snapshot.items, &(&1.rev == 4))
    assert snapshot.wip <= 6
  end

  test "in manual mode a gate waits until a person decides, and a reject causes rework", %{
    factory: factory
  } do
    :ok = Factory.gates(factory, :manual)
    :ok = Factory.advance(factory, 40)
    plan = Enum.find(Factory.snapshot(factory).items, &(&1.type == :plan))
    assert plan.phase == :waiting
    assert plan.gate.event == "plan.approval"

    :ok = Factory.decide(factory, plan.id, %{decision: "approve"})
    :ok = Factory.advance(factory, 60)

    order =
      Enum.find(
        Factory.snapshot(factory).items,
        &(&1.type == :order and &1.node == :review and &1.phase == :waiting)
      )

    assert order, "an order waits at the Review gate"

    :ok = Factory.decide(factory, order.id, %{decision: "reject"})
    :ok = Factory.advance(factory, 3)
    assert Factory.item(factory, order.id).node == :implement
    assert Factory.item(factory, order.id).data.cand == 2
  end
end
