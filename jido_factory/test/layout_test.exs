defmodule Jido.Blueprint.LayoutTest do
  use ExUnit.Case, async: true

  alias Jido.Blueprint
  alias Jido.Blueprint.{Layout, Render}
  alias JidoFactory.Blueprints.SoftwareFactory

  defmodule Work do
    use Jido.Action,
      name: "layout_test_work",
      schema: Jido.Joi.object(%{item: Jido.Joi.map()}),
      output_schema: Jido.Joi.map()

    @impl true
    def run(%{item: item}, _context), do: {:ok, %{item: item}}
  end

  defmodule Placed do
    use Jido.Blueprint, name: "placed"

    types do
      item(:ticket, fields: [:text])
    end

    zone :desk do
      source(:email, emits: :ticket, signal: "email.received")

      flow :answer, accepts: :ticket do
        queue(:inbox)
        station(:draft, action: Jido.Blueprint.LayoutTest.Work)
        gate(:approve, await: "answer.approval", on_reject: :draft)
        sink(:sent)
      end
    end

    layout do
      place(:inbox, at: {2, 2})
      place(:draft, at: {6, 2})
      place(:approve, at: {4, 5})
    end
  end

  test "the DSL stores positions, and JSON and the source text keep them" do
    blueprint = Placed.blueprint()
    assert blueprint.layout == %{inbox: {2, 2}, draft: {6, 2}, approve: {4, 5}}
    assert {:ok, ^blueprint} = blueprint |> Blueprint.to_json() |> Blueprint.from_json()

    text = blueprint |> Render.dsl() |> Enum.map_join("\n", & &1.text)

    assert text =~
             "  layout do\n    place :inbox, at: {2, 2}\n    place :draft, at: {6, 2}\n    place :approve, at: {4, 5}\n  end"
  end

  test "layout is not behavior" do
    blueprint = Placed.blueprint()
    assert {:ok, moved} = Blueprint.place(blueprint, :draft, {8, 2})
    assert moved.layout.draft == {8, 2}
    assert moved.revision == blueprint.revision
    assert moved != blueprint
    assert Blueprint.same_behavior?(moved, blueprint)

    refute Blueprint.same_behavior?(
             elem(Blueprint.put(blueprint, :draft, :slots, 2), 1),
             blueprint
           )

    assert Blueprint.unplace(moved, :draft).layout == Map.delete(blueprint.layout, :draft)
  end

  test "validation names a place for an unknown part" do
    assert {:error, issues} = Blueprint.place(Placed.blueprint(), :nowhere, {1, 1})
    assert Enum.any?(issues, &(&1 =~ "unknown part :nowhere"))
    assert {:error, issues} = Blueprint.new(%{name: "bad", zones: [], layout: %{x: "left"}})
    assert Enum.any?(issues, &(&1 =~ "must be {x, y}"))
  end

  test "the view data is derived from the positions and the structure" do
    layout = Layout.build(Placed.blueprint())

    # A stored position stays. An unplaced step follows the step before it.
    assert layout.at.draft == [6, 2]
    assert layout.at.sent == [2, 5]
    assert layout.at.email == [0, 2]

    # The belt has square corners, and it does not run back over itself.
    assert layout.belts.answer.flow == [[0.5, 2], [2, 2], [6, 2], [6, 5], [4, 5], [2, 5]]
    assert layout.queues.inbox == %{dir: [-1, 0], sp: 0.36}

    assert layout.rework == %{
             from: :approve,
             to: :draft,
             path: [[4, 5], [4, 3.5], [6, 3.5], [6, 2]]
           }

    assert layout.rails == nil

    [x0, y0, x1, y1] = layout.zones.desk.rect
    assert x0 < 0 and y0 < 2 and x1 > 6 and y1 > 5
    assert {:ok, _} = Jason.encode(layout)
  end

  test "a Blueprint with no layout gets an automatic one" do
    blueprint = %{Placed.blueprint() | layout: %{}}
    layout = Layout.build(blueprint)
    assert layout.at.inbox == [2, 2]
    assert layout.at.sent == [8, 2]
    assert layout.belts.answer.flow == [[0.5, 2], [2, 2], [4, 2], [6, 2], [8, 2]]
  end

  test "the demo Blueprint derives its hand-off belts, queue directions, and rails" do
    layout = Layout.build(SoftwareFactory.blueprint())
    assert layout.belts.plan_cycle.handoff == [[6, 1], [8, 1], [8, 3], [10, 3]]
    assert layout.belts.intake.handoff == [[6.6, 5], [8, 5], [8, 3], [10, 3]]

    assert layout.belts.line.flow == [
             [8.5, 3],
             [10, 3],
             [12, 3],
             [14, 3],
             [16, 3],
             [16, 6],
             [14, 6],
             [12, 6],
             [10, 6],
             [10, 9],
             [12, 9],
             [14, 9],
             [16, 9],
             [18, 9]
           ]

    assert layout.queues.reviewq.dir == [1, 0]
    assert layout.at.foreman == [11.0, 3.78]
    assert layout.rework.path == [[10, 6], [10, 4.5], [16, 4.5], [16, 3]]

    assert layout.rails == %{
             x0: 12,
             x1: 18.8,
             y: %{"jido" => 10.9, "jido_signal" => 12.1},
             drop: :deliver
           }

    assert layout.zones.floor.soft
  end
end
