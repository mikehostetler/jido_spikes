defmodule JidoFactory.Workbench do
  @moduledoc """
  The designer model. A draft is a small map that a person edits in the
  browser. `blueprint/1` makes a `Jido.Blueprint` value from it.

  A designed factory has one flow: a source, an inbox queue, the steps that
  the person adds, and a sink. A limit adds a Foreman Agent.
  """

  alias Jido.Blueprint
  alias JidoFactory.Agents.Foreman
  alias JidoFactory.{Catalog, Stores, Work}

  @max_steps 14

  def new do
    %{
      name: "Document works",
      limit: 2,
      n: 0,
      steps: [
        %{kind: :queue, id: :inbox, name: "Inbox", fixed: true},
        %{kind: :sink, id: :done, name: "Done", fixed: true}
      ]
    }
  end

  @doc "Adds a step before the sink. `what` is `{:station, catalog_id}`, `:queue`, or `:gate`."
  def add(%{steps: steps}, _what) when length(steps) >= @max_steps + 2,
    do: {:error, "A designed factory can have #{@max_steps} steps"}

  def add(draft, what) do
    n = draft.n + 1

    step =
      case what do
        {:station, catalog_id} ->
          with {:ok, module} <- Catalog.resolve(catalog_id) do
            %{
              kind: :station,
              id: id(Catalog.label(module), n),
              name: Catalog.label(module),
              action: module,
              catalog: catalog_id,
              by: :agent,
              slots: 1
            }
          end

        :queue ->
          %{kind: :queue, id: id("buffer", n), name: "Buffer"}

        :gate ->
          %{
            kind: :gate,
            id: id("review", n),
            name: "Review",
            await: "doc.review",
            then: Work.Decision,
            by: :person,
            outcomes: ["approve", "reject"],
            slots: 1
          }
      end

    case step do
      {:error, reason} -> {:error, reason}
      step -> {:ok, %{draft | n: n, steps: List.insert_at(draft.steps, -2, step)}}
    end
  end

  def remove(draft, id) do
    steps =
      draft.steps
      |> Enum.reject(&(&1.id == id and not Map.get(&1, :fixed, false)))
      |> Enum.map(&if(&1[:on_reject] == id, do: Map.delete(&1, :on_reject), else: &1))

    %{draft | steps: steps}
  end

  @doc "Moves a step one place. The inbox and the sink stay in place."
  def move(draft, id, delta) do
    index = Enum.find_index(draft.steps, &(&1.id == id))
    target = index && index + delta

    if (index && target >= 1) and target <= length(draft.steps) - 2 and
         not Map.get(Enum.at(draft.steps, index), :fixed, false) do
      step = Enum.at(draft.steps, index)
      steps = draft.steps |> List.delete_at(index) |> List.insert_at(target, step) |> fix_rework()
      %{draft | steps: steps}
    else
      draft
    end
  end

  def update(draft, id, fun),
    do: %{draft | steps: Enum.map(draft.steps, &if(&1.id == id, do: fun.(&1), else: &1))}

  @doc "The stations before a gate. A reject can send the item back to one of them."
  def rework_targets(draft, gate_id) do
    draft.steps |> Enum.take_while(&(&1.id != gate_id)) |> Enum.filter(&(&1.kind == :station))
  end

  # A reject target must stay before its gate.
  defp fix_rework(steps) do
    Enum.map(steps, fn step ->
      before = steps |> Enum.take_while(&(&1.id != step.id)) |> Enum.map(& &1.id)

      if step[:on_reject] && step.on_reject not in before,
        do: Map.delete(step, :on_reject),
        else: step
    end)
  end

  @doc "Makes the Blueprint value. Returns `{:ok, blueprint}` or `{:error, issues}`."
  def blueprint(draft) do
    owner = if draft.limit, do: %{owner: :lead}, else: %{}

    steps =
      Enum.map(draft.steps, fn step ->
        step = Map.drop(step, [:fixed, :catalog])
        step = if step.kind == :queue, do: Map.merge(step, owner), else: step

        if step.kind in [:station, :gate] and step[:slots] == 1,
          do: Map.delete(step, :slots),
          else: step
      end)

    flow = %{kind: :flow, id: :line, accepts: :doc, steps: steps}
    flow = if draft.limit, do: Map.put(flow, :admit, :lead), else: flow

    agent =
      if draft.limit,
        do: [
          %{
            kind: :agent,
            id: :lead,
            name: "Lead",
            module: Foreman,
            limit: draft.limit,
            routes: ["factory.admit", "factory.release", "factory.limit"]
          }
        ],
        else: []

    Blueprint.new(%{
      name: slug(draft.name),
      types: %{doc: %{resource: Stores.Document}},
      zones: [
        %{
          id: :works,
          name: draft.name,
          parts:
            [%{kind: :source, id: :intake, name: "Intake", emits: :doc, signal: "doc.submitted"}] ++
              agent ++ [%{kind: :store, id: :results, name: "Results", type: :doc}, flow]
        }
      ]
    })
  end

  def slug(name),
    do:
      name
      |> String.downcase()
      |> String.replace(~r/[^a-z0-9]+/, "_")
      |> String.trim("_")
      |> then(&if(&1 == "", do: "factory", else: &1))

  # Step IDs are atoms, because a Blueprint uses atoms. The count is bounded:
  # a draft has a step limit, and the names come from the catalog.
  defp id(name, n), do: String.to_atom("#{slug(name)}_#{n}")
end
