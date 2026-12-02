defmodule Jido.Blueprint.Lower do
  @moduledoc """
  Lowers Blueprint flows to `Jido.Flow` values.

  A station becomes a `step` that calls its Action. A gate becomes an `await`.
  A queue and a sink are not Flow components: an Agent holds a queue, and the
  Flow output is the sink.

  The Factory uses `gate/1` at run time: each gate is one small Flow that a
  `Jido.Durable` execution holds open until a Signal closes it. `flow/2` gives
  the whole line as one Flow, for inspection and for a run with no floor.
  """

  alias Jido.Blueprint
  alias Jido.Flow
  alias Jido.Flow.Ref

  @doc "One gate as a Flow with one await."
  def gate(%{kind: :gate} = step) do
    Flow.new(%{
      name: "gate_#{step.id}",
      components: [
        %{
          kind: :await,
          name: "decision",
          event: step.await,
          match: %{item_id: Ref.input(:item_id)}
        }
      ],
      output: Ref.result("decision")
    })
  end

  @doc "The Flow components of one Blueprint flow, in order."
  def components(%{steps: steps} = flow) do
    main = Blueprint.path(flow)

    {components, _item, _previous} =
      steps
      |> Enum.filter(&(&1.id in main and &1.kind in [:station, :gate]))
      |> Enum.reduce({[], Ref.input(:item), nil}, fn step, {acc, item, previous} ->
        name = to_string(step.id)
        needs = if previous, do: [previous], else: []

        case step do
          %{kind: :station} ->
            {[
               %{
                 kind: :step,
                 name: name,
                 action: step.action,
                 params: %{item: item},
                 needs: needs
               }
               | acc
             ], Ref.result(name, :item), name}

          %{kind: :gate, then: action} ->
            then = name <> "_then"

            await = %{
              kind: :await,
              name: name,
              event: step.await,
              match: %{item_id: Ref.input(:item_id)},
              needs: needs
            }

            step = %{
              kind: :step,
              name: then,
              action: action,
              params: %{item: item, decision: Ref.result(name, :decision)},
              needs: [name]
            }

            {[step, await | acc], Ref.result(then, :item), then}

          %{kind: :gate} ->
            {[
               %{
                 kind: :await,
                 name: name,
                 event: step.await,
                 match: %{item_id: Ref.input(:item_id)},
                 needs: needs
               }
               | acc
             ], item, name}
        end
      end)

    Enum.reverse(components)
  end

  @doc "One Blueprint flow as one `Jido.Flow`."
  def flow(%Blueprint{} = blueprint, %{kind: :flow} = flow) do
    components = components(flow)

    Flow.new(%{
      name: "#{blueprint.name}_#{flow.id}",
      components: components,
      output: Ref.result(List.last(components).name)
    })
  end

  @doc "Source text for the lowered flows. Each line keeps the ID of its step."
  def source(%Blueprint{} = blueprint) do
    intro = [
      "# What each Blueprint flow lowers to. The Factory builds these values with",
      "# Jido.Flow.new/1. A queue and a sink are not Flow components."
    ]

    lines =
      Enum.flat_map(Blueprint.flows(blueprint), fn flow ->
        components = components(flow)
        module = flow.id |> to_string() |> Macro.camelize()

        body =
          Enum.map(components, fn
            %{kind: :step} = c ->
              %{
                text:
                  "    step #{inspect(c.name)}, action: #{inspect(c.action)}, params: #{params(c.params)}#{needs(c)}",
                id: step_id(c.name)
              }

            %{kind: :await} = c ->
              %{
                text:
                  "    await #{inspect(c.name)}, event: #{inspect(c.event)}, match: %{item_id: input(:item_id)}#{needs(c)}",
                id: step_id(c.name)
              }
          end)

        [
          %{text: "", id: nil},
          %{
            text: "defmodule #{Jido.Blueprint.Render.module_name(blueprint)}.#{module} do",
            id: flow.id
          }
        ] ++
          [
            %{text: "  use Jido.Flow, name: \"#{blueprint.name}_#{flow.id}\"", id: nil},
            %{text: "", id: nil},
            %{text: "  flow do", id: nil}
          ] ++
          body ++
          [
            %{text: "    output result(#{inspect(List.last(components).name)})", id: nil},
            %{text: "  end", id: nil},
            %{text: "end", id: nil}
          ]
      end)

    Enum.map(intro, &%{text: &1, id: nil}) ++ lines
  end

  defp step_id(name), do: name |> String.replace_suffix("_then", "") |> String.to_existing_atom()
  defp needs(%{needs: [need]}), do: ", needs: [#{inspect(need)}]"
  defp needs(_), do: ""

  defp params(params),
    do: "%{" <> Enum.map_join(params, ", ", fn {key, ref} -> "#{key}: #{ref(ref)}" end) <> "}"

  defp ref(%{source: :input, path: path}), do: "input(#{path(path)})"

  defp ref(%{source: :result, component: component, path: path}) when path in [nil, []],
    do: "result(#{inspect(component)})"

  defp ref(%{source: :result, component: component, path: path}),
    do: "result(#{inspect(component)}, #{path(path)})"

  defp ref(other), do: inspect(other)

  defp path([key]), do: inspect(key)
  defp path(path), do: inspect(path)
end
