defmodule JidoFactory.GameTest do
  use ExUnit.Case, async: false

  import Phoenix.ChannelTest

  alias Jido.Factory
  alias JidoFactory.{Demo, Game}
  alias JidoFactory.Game.AgentPlayer
  alias JidoFactoryWeb.{Presence, UserSocket}

  @endpoint JidoFactoryWeb.Endpoint

  setup do
    start_supervised!(JidoFactoryWeb.Endpoint)
    {:ok, id} = Demo.start(clock: :manual)
    on_exit(fn -> Factory.stop(id) end)
    {:ok, factory: id}
  end

  defp enter(factory, name) do
    {:ok, reply, socket} =
      UserSocket |> socket() |> subscribe_and_join("floor:" <> factory, %{"name" => name})

    {reply, socket}
  end

  # Runs the factory until a plan waits at the Approve plan gate.
  defp plan_at_gate(factory) do
    :ok = Factory.gates(factory, :manual)
    :ok = Factory.advance(factory, 14)
    Enum.find(Factory.snapshot(factory).items, &(&1.type == :plan and &1.phase == :waiting))
  end

  test "a player joins a floor, gets the Blueprint and layout, and is present", %{
    factory: factory
  } do
    {reply, _socket} = enter(factory, "Mike")

    assert %{
             you: %{id: "human-" <> _, name: "Mike", kind: "human"},
             layout: %{at: at},
             blueprint: %{"name" => "software_factory"}
           } = reply

    assert at.review == [10, 6]
    assert_push "presence_state", _
    assert_push "state", %{items: _, gates: :manual}

    # A person and the Jido agent player are on the floor.
    kinds =
      factory
      |> Game.topic()
      |> Presence.list()
      |> Map.values()
      |> Enum.flat_map(& &1.metas)
      |> Enum.map(& &1.kind)
      |> Enum.sort()

    assert kinds == ["agent", "human"]

    assert {:error, %{reason: "no such factory"}} =
             UserSocket |> socket() |> subscribe_and_join("floor:none", %{})
  end

  test "a move goes to the other players", %{factory: factory} do
    {_, mike} = enter(factory, "Mike")
    {%{you: %{id: ana_id}}, ana} = enter(factory, "Ana")
    push(ana, "move", %{"x" => 4.5, "y" => 2.0})
    assert_broadcast "moved", %{id: ^ana_id, x: 4.5, y: 2.0}
    assert mike.assigns.player.x != 4.5
  end

  test "a player must stand at a gate to decide", %{factory: factory} do
    plan = plan_at_gate(factory)
    {_, socket} = enter(factory, "Mike")

    ref = push(socket, "decide", %{"item" => plan.id, "decision" => "approve"})
    assert_reply ref, :error, %{reason: :too_far}, 3_000

    push(socket, "move", %{"x" => 6.0, "y" => 1.9})
    ref = push(socket, "decide", %{"item" => plan.id, "decision" => "discard"})
    assert_reply ref, :error, %{reason: :not_an_outcome}, 3_000
    ref = push(socket, "decide", %{"item" => plan.id, "decision" => "approve"})
    assert_reply ref, :ok, _payload, 3_000
    assert_broadcast "event", %{text: "Mike decided approve for " <> _, kind: "human"}, 3_000
    assert Enum.count(Factory.snapshot(factory).items, &(&1.type == :order)) == 3
  end

  test "the Jido agent player walks to a gate and decides through its Agent", %{factory: factory} do
    plan = plan_at_gate(factory)
    @endpoint.subscribe(Game.topic(factory))

    {:ok, pid} =
      start_supervised(
        {AgentPlayer, factory: factory, patience: 0.0, speed: 60.0, home: {9.0, 1.0}}
      )

    assert_receive %Phoenix.Socket.Broadcast{event: "moved", payload: %{id: "agent-reviewer"}},
                   2_000

    assert_receive %Phoenix.Socket.Broadcast{
                     event: "event",
                     payload: %{text: "Reviewer decided approve for " <> _, kind: "agent"}
                   },
                   3_000

    refute Enum.any?(Factory.snapshot(factory).items, &(&1.id == plan.id))

    # The decision was one committed Turn of the Reviewer Agent.
    %{mind: mind} = :sys.get_state(pid)

    assert %{agent: %{state: %{reviewed: reviewed}}} = Jido.AgentServer.snapshot(mind)
    assert reviewed >= 1
  end
end
