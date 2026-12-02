defmodule Jido.Blueprint.Render do
  @moduledoc "Renders a Blueprint value as DSL source text. Each line keeps the ID of its part."

  alias Jido.Blueprint

  @order [
    :name,
    :action,
    :await,
    :then,
    :module,
    :signal,
    :connect,
    :repo,
    :ref,
    :by,
    :slots,
    :limit,
    :owner,
    :emits,
    :converts,
    :merges,
    :splits,
    :to,
    :otherwise,
    :on_reject,
    :effect,
    :starts,
    :routes,
    :since
  ]

  @type line :: %{text: String.t(), id: atom() | nil}

  @spec dsl(Blueprint.t()) :: [line()]
  def dsl(%Blueprint{} = blueprint) do
    head = [
      line("defmodule #{module_name(blueprint)} do"),
      line(
        "  use Jido.Blueprint, name: #{inspect(blueprint.name)}, revision: #{blueprint.revision}"
      ),
      line(""),
      line("  types do")
    ]

    types =
      for {id, type} <- Enum.sort(blueprint.types) do
        line("    item #{inspect(id)}, " <> options(type, [:resource, :fields, :external]))
      end

    zones =
      Enum.flat_map(blueprint.zones, fn zone ->
        parts =
          Enum.flat_map(zone.parts, fn
            %{kind: :flow} = flow ->
              admit = if flow[:admit], do: ", admit: #{inspect(flow.admit)}", else: ""

              [
                line(""),
                line(
                  "    flow #{inspect(flow.id)}, accepts: #{inspect(flow.accepts)}#{admit} do",
                  flow.id
                )
              ] ++
                Enum.map(flow.steps, &line("      " <> part(&1), &1.id)) ++ [line("    end")]

            part ->
              [line("    " <> part(part), part.id)]
          end)

        [line(""), line("  zone #{inspect(zone.id)}, name: #{inspect(zone.name)} do", zone.id)] ++
          parts ++ [line("  end")]
      end)

    layout =
      if blueprint.layout == %{} do
        []
      else
        order = Enum.map(Blueprint.parts(blueprint) ++ Blueprint.steps(blueprint), & &1.id)

        places =
          for id <- order,
              at = blueprint.layout[id],
              do: line("    place #{inspect(id)}, at: #{inspect(at)}", id)

        [line(""), line("  layout do")] ++ places ++ [line("  end")]
      end

    head ++ types ++ [line("  end")] ++ zones ++ layout ++ [line("end")]
  end

  @doc "The module name in the source text. A Blueprint value with no module gets a name from its own name."
  def module_name(%Blueprint{module: nil, name: name}), do: "Blueprints." <> Macro.camelize(name)
  def module_name(%Blueprint{module: module}), do: inspect(module)

  defp line(text, id \\ nil), do: %{text: text, id: id}

  @doc "One part or step as one DSL line."
  def part(part) do
    default = part.id |> to_string() |> String.replace("_", " ") |> String.capitalize()
    part = if part[:name] == default, do: Map.delete(part, :name), else: part
    opts = options(part, @order)
    "#{part.kind} #{inspect(part.id)}" <> if(opts == "", do: "", else: ", " <> opts)
  end

  defp options(map, keys) do
    keys
    |> Enum.filter(&Map.has_key?(map, &1))
    |> Enum.map_join(", ", &"#{&1}: #{inspect(map[&1])}")
  end
end
