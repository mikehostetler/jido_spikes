defmodule JidoFactory.DraftTest do
  use ExUnit.Case, async: false

  alias Jido.{Blueprint, Factory}
  alias JidoFactory.{Draft, Factories, Game, Hozen, Saves, Stores}

  @alice %{id: "human-1", name: "Alice", kind: "human"}
  @bob %{id: "human-2", name: "Bob", kind: "human"}
  @planner %{id: "agent-planner", name: "Planner", kind: "agent"}

  setup do
    File.rm_rf!(Saves.dir())
    {:ok, factory} = Hozen.start(clock: :manual, save: "draft-test")

    on_exit(fn ->
      Factories.stop(factory)
      File.rm_rf!(Saves.dir())
    end)

    {:ok, _pid} = Draft.open(factory)
    on_exit(fn -> stop_draft(factory) end)
    %{factory: factory}
  end

  defp stop_draft(factory) do
    case GenServer.whereis(Draft.via(factory)) do
      nil -> :ok
      pid -> DynamicSupervisor.terminate_child(JidoFactory.Game.Supervisor, pid)
    end
  end

  defp check(x \\ 21.5, y \\ 11.0), do: %{"entry" => "source-check", "x" => x, "y" => y}

  test "a ghost is a proposal: the factory stays on its revision", %{factory: factory} do
    assert {:ok, id} = Draft.add(factory, @alice, check())
    draft = Draft.public(factory)
    assert [%{id: ^id, owner: "Alice", after: "next_steps", before: "handoff"}] = draft.ghosts
    assert Factory.blueprint(factory).revision == 1
    refute Blueprint.step(Factory.blueprint(factory), String.to_atom(id))

    assert {:error, :no_such_entry} =
             Draft.add(factory, @alice, %{"entry" => "x", "x" => 1, "y" => 1})
  end

  test "a held ghost is closed to the other players", %{factory: factory} do
    {:ok, id} = Draft.add(factory, @alice, check())
    assert :ok = Draft.hold(factory, @alice, id)
    assert {:error, :held} = Draft.move(factory, @bob, id, 18.0, 13.5)
    assert {:error, :held} = Draft.remove(factory, @bob, id)
    assert :ok = Draft.drop(factory, @alice)
    assert :ok = Draft.move(factory, @bob, id, 18.5, 9.5)
    assert [%{x: 18.5, after: "sync"}] = Draft.public(factory).ghosts
  end

  test "a second person approves, and the approval publishes a revision", %{factory: factory} do
    JidoFactoryWeb.Endpoint.subscribe(Game.topic(factory))
    {:ok, id} = Draft.add(factory, @alice, check())
    assert {:error, :own_proposal} = Draft.approve(factory, @alice, id)
    assert {:error, :needs_a_person} = Draft.approve(factory, @planner, id)
    assert {:ok, 2} = Draft.approve(factory, @bob, id)

    blueprint = Factory.blueprint(factory)
    step = Blueprint.step(blueprint, String.to_atom(id))
    assert %{since: 2, action: JidoFactory.Hozen.Stations.SourceCheck} = step
    path = Blueprint.path(Blueprint.flow(blueprint, :maintenance))
    assert [:next_steps, _, :handoff] = Enum.slice(path, 4, 3)

    draft = Draft.public(factory)
    assert draft.ghosts == []
    assert [%{"revision" => 2, "proposed_by" => "Alice", "approved_by" => "Bob"}] = draft.records
    assert_received %Phoenix.Socket.Broadcast{event: "revised", payload: %{revision: 2}}
  end

  test "an item in work keeps its revision, and a new item enters the new step", %{
    factory: factory
  } do
    :ok = Factory.advance(factory, 5)
    {:ok, id} = Draft.add(factory, @alice, check())
    {:ok, 2} = Draft.approve(factory, @bob, id)
    :ok = Factory.advance(factory, 150)

    # HZ-1 started on revision 1. It does not enter the new step.
    assert Stores.fetch(Stores.HozenCase, "HZ-1").data[:source_check] == nil
    # HZ-9 started on revision 2.
    assert Stores.fetch(Stores.HozenCase, "HZ-9").data[:source_check] == "current"
    # The item with a moved source stays open. It gives no stop at Source binding.
    assert Stores.fetch(Stores.HozenCase, "HZ-7").data[:source_check] == "moved"

    refute Enum.any?(
             Factory.snapshot(factory).items,
             &(&1.phase == :stopped and &1.node == :bind)
           )
  end

  test "a note stays on its part", %{factory: factory} do
    assert :ok = Draft.note(factory, @alice, "handoff", "  Two people must see a major bump.  ")
    assert {:error, :empty_note} = Draft.note(factory, @bob, "handoff", " ")

    assert %{"handoff" => [%{"by" => "Alice", "text" => "Two people must see a major bump."}]} =
             Draft.public(factory).notes
  end

  test "the evidence compares the current Blueprint with the draft", %{factory: factory} do
    {:ok, _id} = Draft.add(factory, @alice, check())
    assert {:ok, evidence} = Draft.evidence(factory, @alice, 120)
    stops = Enum.find(evidence.rows, &(&1.metric == "WorkStops at Source binding"))
    assert stops.current == 1 and stops.variant == 0
    assert Enum.any?(evidence.differs, &(&1.item == "jido_signal#419"))
    assert Draft.public(factory).evidence.ghosts == ["Source-state check"]
    # The comparison changes nothing on the floor.
    assert Factory.blueprint(factory).revision == 1
  end

  test "the draft runs as a variant factory", %{factory: factory} do
    {:ok, _id} = Draft.add(factory, @alice, check())
    assert {:ok, variant} = Draft.variant(factory, @alice)
    on_exit(fn -> Factories.stop(variant) end)
    assert %{variant_of: ^factory, agents: [], gates: :auto} = Factories.get(variant)

    assert length(Blueprint.steps(Factory.blueprint(variant))) ==
             length(Blueprint.steps(Factory.blueprint(factory))) + 1

    assert Draft.public(factory).variant.id == variant
  end

  test "the save holds the draft, the records, and the published Blueprint", %{factory: factory} do
    {:ok, id} = Draft.add(factory, @alice, check())
    {:ok, 2} = Draft.approve(factory, @bob, id)
    {:ok, _} = Draft.add(factory, @bob, %{"entry" => "notify", "x" => 24.5, "y" => 16.5})
    :ok = Draft.note(factory, @bob, "verify", "Check the proof codes.")

    # A new start of the floor continues from the save.
    {:ok, again} = Hozen.start(clock: :manual, save: "draft-test")
    on_exit(fn -> Factories.stop(again) end)
    {:ok, _pid} = Draft.open(again)
    on_exit(fn -> stop_draft(again) end)

    assert Factory.blueprint(again).revision == 2
    assert Blueprint.step(Factory.blueprint(again), String.to_atom(id))
    draft = Draft.public(again)
    assert [%{entry: "notify", owner: "Bob"}] = draft.ghosts
    assert [%{"revision" => 2}] = draft.records
    assert %{"verify" => [_]} = draft.notes
  end

  test "the Planner agent proposes a ghost after a stop, and a person approves it", %{
    factory: factory
  } do
    {:ok, planner} = start_supervised({JidoFactory.Game.PlannerPlayer, factory: factory})
    :ok = Factory.advance(factory, 60)
    # A manual clock sends no state. The test gives the Planner the state of the floor.
    send(planner, {:factory, Factory.snapshot(factory)})
    :sys.get_state(planner)

    assert [%{id: id, owner: "Planner", owner_kind: "agent", entry: "source-check"} = ghost] =
             Draft.public(factory).ghosts

    assert ghost.reason =~ "WorkStop"
    assert {:ok, 2} = Draft.approve(factory, @alice, id)
  end
end
