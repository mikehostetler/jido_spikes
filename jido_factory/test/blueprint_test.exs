defmodule Jido.BlueprintTest do
  use ExUnit.Case, async: true

  alias Jido.Blueprint
  alias Jido.Blueprint.{Lower, Render}

  defmodule Work do
    use Jido.Action,
      name: "test_work",
      schema: Jido.Joi.object(%{item: Jido.Joi.map()}),
      output_schema: Jido.Joi.map()

    @impl true
    def run(%{item: item}, _context), do: {:ok, %{item: item}}
  end

  defmodule Small do
    use Jido.Blueprint, name: "small"

    types do
      item(:ticket, fields: [:text])
    end

    zone :desk do
      source(:email, emits: :ticket, signal: "email.received")
      agent(:lead, module: JidoFactory.Agents.Foreman, limit: 2)

      flow :answer, accepts: :ticket, admit: :lead do
        queue(:inbox, owner: :lead)
        station(:draft, action: Jido.BlueprintTest.Work, slots: 2)
        gate(:approve, await: "answer.approval", by: :person)
        sink(:sent)
      end
    end
  end

  test "the DSL lowers to a validated value" do
    blueprint = Small.blueprint()
    assert blueprint.name == "small"
    assert Blueprint.path(Blueprint.flow(blueprint, :answer)) == [:inbox, :draft, :approve, :sent]
    assert Blueprint.step(blueprint, :draft).slots == 2
    assert Blueprint.part(blueprint, :lead).limit == 2
  end

  test "data, JSON, and the DSL text describe the same value" do
    blueprint = Small.blueprint()
    assert {:ok, ^blueprint} = blueprint |> Blueprint.to_json() |> Blueprint.from_json()
    text = blueprint |> Render.dsl() |> Enum.map_join("\n", & &1.text)
    assert text =~ ~s(station :draft, action: Jido.BlueprintTest.Work, slots: 2)
    assert text =~ ~s(gate :approve, await: "answer.approval", by: :person)
  end

  test "validation names a broken reference" do
    assert {:error, issues} =
             Blueprint.new(%{
               name: "bad",
               types: %{},
               zones: [
                 %{
                   id: :z,
                   parts: [
                     %{kind: :flow, id: :f, accepts: :nothing, steps: [%{kind: :station, id: :s}]}
                   ]
                 }
               ]
             })

    assert Enum.any?(issues, &(&1 =~ "unknown item type"))
    assert Enum.any?(issues, &(&1 =~ "must start with a queue"))
    assert Enum.any?(issues, &(&1 =~ "needs an action"))
  end

  test "an edit is validated" do
    blueprint = Small.blueprint()
    assert {:ok, edited} = Blueprint.put(blueprint, :draft, :slots, 3)
    assert Blueprint.step(edited, :draft).slots == 3
    assert {:error, _} = Blueprint.put(blueprint, :draft, :slots, 9)
    assert {:error, _} = Blueprint.put(blueprint, :missing, :slots, 2)
  end

  test "a flow lowers to a Jido.Flow that Jido.Exec compiles" do
    blueprint = Small.blueprint()
    assert {:ok, flow} = Lower.flow(blueprint, Blueprint.flow(blueprint, :answer))
    assert {:ok, _} = Jido.Exec.compile(flow, [])
    assert {:ok, gate} = Lower.gate(Blueprint.step(blueprint, :approve))
    assert {:ok, _} = Jido.Exec.compile(gate, [])
    text = blueprint |> Lower.source() |> Enum.map_join("\n", & &1.text)
    assert text =~ ~s(step "draft", action: Jido.BlueprintTest.Work)
    assert text =~ ~s(await "approve", event: "answer.approval")
  end
end
