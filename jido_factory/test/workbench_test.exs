defmodule JidoFactory.WorkbenchTest do
  use ExUnit.Case, async: false

  alias Jido.{Blueprint, Factory}
  alias Jido.Blueprint.{Lower, Render}
  alias Jido.Blueprint.Layout
  alias JidoFactory.{Catalog, Stores, Workbench}

  defp design do
    draft = Workbench.new()
    {:ok, draft} = Workbench.add(draft, {:station, "work/normalize"})
    {:ok, draft} = Workbench.add(draft, {:station, "work/validate"})
    {:ok, draft} = Workbench.add(draft, {:station, "work/word-count"})
    {:ok, draft} = Workbench.add(draft, :gate)
    {:ok, draft} = Workbench.add(draft, {:station, "work/checksum"})
    gate = Enum.find(draft.steps, &(&1.kind == :gate))
    target = draft |> Workbench.rework_targets(gate.id) |> hd()
    Workbench.update(draft, gate.id, &Map.put(&1, :on_reject, target.id))
  end

  defp start(blueprint, runtime \\ []) do
    {:ok, definition} = Factory.define(blueprint)
    id = "designed-#{System.unique_integer([:positive])}"

    {:ok, ^id} =
      Factory.start(JidoFactory.Jido, definition,
        id: id,
        runtime: Keyword.merge([clock: :manual, profile: %{default_work: 1.0}], runtime)
      )

    on_exit(fn -> Factory.stop(id) end)
    id
  end

  test "the catalog is a Jido.Catalog of Action modules" do
    assert %Jido.Catalog{} = Catalog.catalog()
    assert {:ok, JidoFactory.Work.Normalize} = Catalog.resolve("work/normalize")
    assert {:error, :not_in_catalog} = Catalog.resolve("work/none")
    assert length(Catalog.stations()) == 8
    assert Enum.all?(Catalog.stations(), &(is_binary(&1.description) and &1.description != ""))
  end

  test "a draft makes a valid Blueprint, its DSL, its lowered Flow, and a layout" do
    draft = design()
    assert {:ok, blueprint} = Workbench.blueprint(draft)
    assert [:inbox, _, _, _, gate, _, :done] = Blueprint.path(Blueprint.flow(blueprint, :line))
    assert Blueprint.step(blueprint, gate).on_reject

    text = blueprint |> Render.dsl() |> Enum.map_join("\n", & &1.text)
    assert text =~ "action: JidoFactory.Work.Normalize"
    assert text =~ "defmodule Blueprints.DocumentWorks do"
    lowered = blueprint |> Lower.source() |> Enum.map_join("\n", & &1.text)
    assert lowered =~ "defmodule Blueprints.DocumentWorks.Line do"
    assert lowered =~ ~s|params: %{item: input(:item)}|
    assert lowered =~ ~s[decision: result("#{gate}", :decision)]
    assert {:ok, flow} = Lower.flow(blueprint, Blueprint.flow(blueprint, :line))
    assert {:ok, _} = Jido.Exec.compile(flow, [])
    assert {:ok, ^blueprint} = blueprint |> Blueprint.to_json() |> Blueprint.from_json()

    layout = Layout.build(blueprint)
    assert Enum.all?(Blueprint.steps(blueprint), &match?([_, _], layout.at[&1.id]))
    assert layout.rework.from == gate
    assert {:ok, _} = Jason.encode(layout)

    # Moving and removing keep the draft valid.
    draft =
      draft
      |> Workbench.move(gate, -2)
      |> Workbench.remove(hd(Workbench.rework_targets(design(), gate)).id)

    assert {:ok, _} = Workbench.blueprint(draft)
  end

  test "a designed factory is a Jido Agent that runs submitted work through real Actions" do
    {:ok, blueprint} = Workbench.blueprint(design())
    factory = start(blueprint)

    # The limit Agent is a topology member, and its limit is its initial state.
    assert {:ok, %{limit: 2, active: []}} = Factory.agent_state(factory, :lead)

    text =
      "  Jido   agents are durable.\n\n\n\nWrite to  ops@example.com for the durable agents guide.  "

    assert :ok =
             Factory.submit(factory, :intake, %{title: "Durable agents note", data: %{text: text}})

    assert :ok = Factory.submit(factory, :intake, %{title: "Empty note", data: %{text: "   "}})
    assert {:error, _} = Factory.submit(factory, :nowhere, %{title: "x"})

    :ok = Factory.advance(factory, 40)
    snapshot = Factory.snapshot(factory)
    assert snapshot.counters[:done] == 1

    doc = Stores.fetch(Stores.Document, "DOC-1")
    assert doc.state == "Complete"

    assert doc.data.text ==
             "Jido agents are durable.\n\nWrite to ops@example.com for the durable agents guide."

    assert %{words: 12, lines: 2, characters: 80, valid: true, reviews: ["approve"]} = doc.data
    assert doc.data.sha256 == Base.encode16(:crypto.hash(:sha256, doc.data.text), case: :lower)

    # The empty document stops at Validate. A person discards it.
    stopped = Enum.find(snapshot.items, & &1.stopped)
    assert stopped.id == "DOC-2"
    assert :ok = Factory.discard(factory, "DOC-2")
    refute Enum.any?(Factory.snapshot(factory).items, &(&1.id == "DOC-2"))
    assert {:ok, %{active: []}} = Factory.agent_state(factory, :lead)
  end

  test "a person at the gate can reject, and the item returns for rework" do
    {:ok, blueprint} = Workbench.blueprint(design())
    factory = start(blueprint)
    :ok = Factory.gates(factory, :manual)
    :ok = Factory.submit(factory, :intake, %{title: "Review me", data: %{text: "One two three."}})
    :ok = Factory.advance(factory, 20)

    item = Enum.find(Factory.snapshot(factory).items, &(&1.phase == :waiting))
    assert item.gate.event == "doc.review"
    :ok = Factory.decide(factory, item.id, %{decision: "reject"})
    :ok = Factory.advance(factory, 20)
    item = Enum.find(Factory.snapshot(factory).items, &(&1.phase == :waiting))
    :ok = Factory.decide(factory, item.id, %{decision: "approve"})
    :ok = Factory.advance(factory, 12)

    assert %{state: "Complete", data: %{reviews: ["reject", "approve"]}} =
             Stores.fetch(Stores.Document, item.id)
  end
end
