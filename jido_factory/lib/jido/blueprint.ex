defmodule Jido.Blueprint do
  @moduledoc """
  A Blueprint is the versioned definition of a Factory.

  A Blueprint holds item types and zones. A zone is a group with no behavior.
  It holds parts: sources, agents, stores, branches, and flows. A flow is an
  ordered list of steps: queues, stations, gates, and sinks.

  | Part | Jido primitive |
  | --- | --- |
  | `source` | `Jido.Signal` |
  | `station` | `Jido.Action`, run through `Jido.Exec` |
  | `gate` | `Jido.Flow` await, held as a `Jido.Durable` wait |
  | `queue` | State of the owner `Jido.Agent` |
  | `agent` | `Jido.Agent` |
  | `store` | `Ash.Resource` |
  | `flow` | Lowers to one `Jido.Flow` |

  A Blueprint has the same three authoring forms as `Jido.Flow`: the module
  DSL in `Jido.Blueprint.DSL`, map data through `new/1`, and JSON through
  `to_json/1` and `from_json/2`.

  ## Layout

  A Blueprint can hold a layout: the grid position of each part. The layout
  is optional, and it can be partial. `Jido.Blueprint.Layout` gives each
  unplaced part an automatic position and derives the belts, zones, queue
  directions, and rails. The layout is not behavior: it is not in the
  revision, and `same_behavior?/2` ignores it.
  """

  @doc "Loads the module DSL. See `Jido.Blueprint.DSL`."
  defmacro __using__(opts) do
    quote do
      use Jido.Blueprint.DSL, unquote(opts)
    end
  end

  @enforce_keys [:name]
  defstruct [:name, :module, revision: 1, types: %{}, zones: [], layout: %{}]

  @type id :: atom()
  @type t :: %__MODULE__{
          name: String.t(),
          module: module() | nil,
          revision: pos_integer(),
          types: map(),
          zones: [map()]
        }

  @part_kinds [:source, :agent, :store, :branch, :flow]
  @step_kinds [:queue, :station, :gate, :sink]
  @module_keys [:action, :module, :connect, :resource, :then]
  @atom_keys [
    :kind,
    :id,
    :emits,
    :converts,
    :splits,
    :merges,
    :to,
    :by,
    :otherwise,
    :on_reject,
    :admit,
    :accepts,
    :starts,
    :owner,
    :type,
    :external
  ]
  @limits %{slots: 1..4, limit: 1..12}

  @doc "Builds and validates a Blueprint from map data."
  @spec new(map()) :: {:ok, t()} | {:error, [String.t()]}
  def new(attrs) when is_map(attrs) do
    blueprint = %__MODULE__{
      name: attrs[:name],
      module: attrs[:module],
      revision: attrs[:revision] || 1,
      types: attrs[:types] || %{},
      zones: Enum.map(attrs[:zones] || [], &zone/1),
      layout: Map.new(attrs[:layout] || %{}, fn {id, at} -> {id, point(at)} end)
    }

    case validate(blueprint) do
      [] -> {:ok, blueprint}
      issues -> {:error, issues}
    end
  end

  @spec new!(map()) :: t()
  def new!(attrs) do
    case new(attrs) do
      {:ok, blueprint} -> blueprint
      {:error, issues} -> raise ArgumentError, "invalid blueprint: " <> Enum.join(issues, "; ")
    end
  end

  defp zone(zone) do
    %{
      id: zone.id,
      name: zone[:name] || humanize(zone.id),
      parts: Enum.map(zone[:parts] || [], &part/1)
    }
  end

  defp part(%{kind: :flow} = flow),
    do: Map.put(flow, :steps, Enum.map(flow[:steps] || [], &named/1))

  defp part(part), do: named(part)

  defp named(part), do: Map.put_new(part, :name, humanize(part.id))

  defp humanize(id), do: id |> to_string() |> String.replace("_", " ") |> String.capitalize()

  defp point({x, y}), do: {x, y}
  defp point([x, y]), do: {x, y}
  defp point(other), do: other

  # ---------------------------------------------------------------- queries

  @doc "All parts that are not flows, with the zone ID added."
  def parts(%__MODULE__{zones: zones}) do
    for zone <- zones, part <- zone.parts, part.kind != :flow, do: Map.put(part, :zone, zone.id)
  end

  @doc "All flows, with the zone ID added."
  def flows(%__MODULE__{zones: zones}) do
    for zone <- zones, %{kind: :flow} = flow <- zone.parts, do: Map.put(flow, :zone, zone.id)
  end

  @doc "All steps of all flows, with the flow ID and zone ID added."
  def steps(%__MODULE__{} = blueprint) do
    for flow <- flows(blueprint),
        step <- flow.steps,
        do: Map.merge(step, %{flow: flow.id, zone: flow.zone})
  end

  def flow(blueprint, id), do: Enum.find(flows(blueprint), &(&1.id == id))
  def step(blueprint, id), do: Enum.find(steps(blueprint), &(&1.id == id))
  def part(blueprint, id), do: Enum.find(parts(blueprint), &(&1.id == id))

  @doc "Finds a part or a step by ID."
  def find(blueprint, id), do: step(blueprint, id) || part(blueprint, id) || flow(blueprint, id)

  @doc """
  The main path of a flow as step IDs. A sink that a gate names with
  `otherwise:` is a side exit and is not on the main path.
  """
  def path(%{steps: steps}) do
    side = for %{otherwise: sink} <- steps, do: sink
    for step <- steps, step.id not in side, do: step.id
  end

  @doc "The number of work positions of a station or a gate."
  def slots(step), do: Map.get(step, :slots, 1)

  # ------------------------------------------------------------------ edits

  @doc """
  Changes one option of a part or a step and validates the result.

  This spike permits `:slots` on a station or a gate and `:limit` on an agent.
  """
  @spec put(t(), id(), atom(), term()) :: {:ok, t()} | {:error, [String.t()]}
  def put(%__MODULE__{} = blueprint, id, key, value) when is_map_key(@limits, key) do
    cond do
      value not in @limits[key] ->
        {:error, ["#{key} must be in #{inspect(@limits[key])}"]}

      is_nil(find(blueprint, id)) ->
        {:error, ["no part has the ID #{inspect(id)}"]}

      true ->
        updated = update_all(blueprint, id, &Map.put(&1, key, value))

        case validate(updated) do
          [] -> {:ok, updated}
          issues -> {:error, issues}
        end
    end
  end

  def put(_blueprint, _id, key, _value), do: {:error, ["#{key} is not an editable option"]}

  defp update_all(blueprint, id, fun) do
    zones =
      for zone <- blueprint.zones do
        parts =
          for part <- zone.parts do
            cond do
              part.id == id ->
                fun.(part)

              part.kind == :flow ->
                Map.update!(part, :steps, fn steps ->
                  Enum.map(steps, &if(&1.id == id, do: fun.(&1), else: &1))
                end)

              true ->
                part
            end
          end

        %{zone | parts: parts}
      end

    %{blueprint | zones: zones}
  end

  @doc """
  Puts one part at a grid position. The layout is view data: it is not part
  of the revision, and `same_behavior?/2` ignores it.
  """
  @spec place(t(), id(), {number(), number()}) :: {:ok, t()} | {:error, [String.t()]}
  def place(%__MODULE__{} = blueprint, id, {x, y}) do
    placed = %{blueprint | layout: Map.put(blueprint.layout, id, {x, y})}

    case validate(placed) do
      [] -> {:ok, placed}
      issues -> {:error, issues}
    end
  end

  @doc "Removes the stored position of one part. The part then gets an automatic position."
  def unplace(%__MODULE__{} = blueprint, id),
    do: %{blueprint | layout: Map.delete(blueprint.layout, id)}

  @doc "True when two Blueprints have the same parts. Layout and revision are not compared."
  def same_behavior?(%__MODULE__{} = a, %__MODULE__{} = b),
    do: %{a | layout: %{}, revision: 1} == %{b | layout: %{}, revision: 1}

  @doc "Publishes the next revision. Items in work keep the revision they started with."
  def publish(%__MODULE__{revision: revision} = blueprint),
    do: %{blueprint | revision: revision + 1}

  # ------------------------------------------------------------- validation

  @doc "Returns a list of issues. An empty list means that the Blueprint is valid."
  @spec validate(t()) :: [String.t()]
  def validate(%__MODULE__{} = blueprint) do
    parts = parts(blueprint)
    flows = flows(blueprint)
    steps = steps(blueprint)
    ids = Enum.map(parts ++ flows ++ steps, & &1.id)
    types = Map.keys(blueprint.types)

    List.flatten([
      for(
        {id, at} <- blueprint.layout,
        id not in ids,
        do: "the layout places the unknown part #{inspect(id)} at #{inspect(at)}"
      ),
      for(
        {id, at} <- blueprint.layout,
        not match?({x, y} when is_number(x) and is_number(y), at),
        do: "the layout position of #{inspect(id)} must be {x, y}"
      ),
      if(is_binary(blueprint.name) and blueprint.name != "",
        do: [],
        else: ["the name must be a nonempty string"]
      ),
      for(
        id <- Enum.uniq(ids -- Enum.uniq(ids)),
        do: "the ID #{inspect(id)} is used more than once"
      ),
      for(
        part <- parts,
        part.kind not in @part_kinds,
        do: "#{inspect(part.id)} has the unknown kind #{inspect(part.kind)}"
      ),
      for(
        step <- steps,
        step.kind not in @step_kinds,
        do: "#{inspect(step.id)} has the unknown kind #{inspect(step.kind)}"
      ),
      for(
        part <- parts ++ flows ++ steps,
        key <- [:emits, :converts, :splits, :merges, :accepts, :type],
        type = part[key],
        type not in types
      ) do
        "#{inspect(part.id)} names the unknown item type #{inspect(type)}"
      end,
      for(
        flow <- flows,
        agent = flow[:admit],
        not kind?(parts, agent, :agent),
        do: "flow #{inspect(flow.id)} names the unknown agent #{inspect(agent)}"
      ),
      for(
        flow <- flows,
        flow.steps == [] or hd(flow.steps).kind != :queue,
        do: "flow #{inspect(flow.id)} must start with a queue"
      ),
      for(
        step <- steps,
        owner = step[:owner],
        not kind?(parts, owner, :agent),
        do: "#{inspect(step.id)} names the unknown owner #{inspect(owner)}"
      ),
      for(
        step <- steps,
        target = step[:to],
        is_nil(Enum.find(flows, &(&1.id == target))) and
          is_nil(Enum.find(blueprint.zones, &(&1.id == target)))
      ) do
        "#{inspect(step.id)} sends items to the unknown flow or zone #{inspect(target)}"
      end,
      for(
        step <- steps,
        key <- [:otherwise, :on_reject],
        target = step[key],
        not same_flow?(steps, step, target)
      ) do
        "#{inspect(step.id)} names #{inspect(target)} with #{key}:, but that step is not in the same flow"
      end,
      for(
        %{kind: :station} = step <- steps,
        not action?(step[:action]),
        do: "station #{inspect(step.id)} needs an action: module with run/2"
      ),
      for(
        %{kind: :gate} = step <- steps,
        not is_binary(step[:await]),
        do: "gate #{inspect(step.id)} needs an await: event name"
      ),
      for(
        %{kind: :gate, then: module} = step <- steps,
        not action?(module),
        do: "gate #{inspect(step.id)} names a then: module with no run/2"
      ),
      for(
        %{kind: :store} = part <- parts,
        is_nil(get_in(blueprint.types, [part[:type], :resource])),
        do: "store #{inspect(part.id)} needs an item type with a resource"
      ),
      for(
        step <- steps,
        slots = step[:slots],
        slots not in @limits.slots,
        do: "#{inspect(step.id)} has slots outside #{inspect(@limits.slots)}"
      ),
      for(
        %{kind: :agent} = part <- parts,
        limit = part[:limit],
        limit not in @limits.limit,
        do: "#{inspect(part.id)} has a limit outside #{inspect(@limits.limit)}"
      )
    ])
  end

  defp kind?(parts, id, kind), do: Enum.any?(parts, &(&1.id == id and &1.kind == kind))

  defp same_flow?(steps, step, target),
    do: Enum.any?(steps, &(&1.id == target and &1.flow == step.flow))

  # Code.ensure_compiled/1 waits for a module that the compiler has not finished.
  defp action?(module) do
    is_atom(module) and not is_nil(module) and match?({:module, _}, Code.ensure_compiled(module)) and
      function_exported?(module, :run, 2)
  end

  # ------------------------------------------------------------------- data

  @doc "The canonical JSON-safe map. Module names become strings."
  def to_map(%__MODULE__{} = blueprint) do
    %{
      "name" => blueprint.name,
      "module" => blueprint.module && inspect(blueprint.module),
      "revision" => blueprint.revision,
      "types" => Map.new(blueprint.types, fn {id, type} -> {to_string(id), plain(type)} end),
      "zones" => Enum.map(blueprint.zones, &plain/1),
      "layout" => Map.new(blueprint.layout, fn {id, {x, y}} -> {to_string(id), [x, y]} end)
    }
  end

  def to_json(%__MODULE__{} = blueprint), do: Jason.encode!(to_map(blueprint), pretty: true)

  defp plain(map) when is_map(map),
    do: Map.new(map, fn {key, value} -> {to_string(key), plain(value)} end)

  defp plain(list) when is_list(list), do: Enum.map(list, &plain/1)
  defp plain(value) when is_boolean(value) or is_nil(value), do: value
  defp plain(value) when is_atom(value), do: value |> inspect() |> String.trim_leading(":")
  defp plain(value), do: value

  @doc """
  Restores a Blueprint from its JSON form.

  Atoms and modules must exist. Thus a stored Blueprint can name only parts
  that the running system already has.
  """
  @spec from_json(String.t()) :: {:ok, t()} | {:error, [String.t()]}
  def from_json(json) when is_binary(json) do
    with {:ok, map} <- Jason.decode(json) do
      new(%{
        name: map["name"],
        module: map["module"] && module(map["module"]),
        revision: map["revision"],
        types:
          Map.new(map["types"], fn {id, type} -> {String.to_existing_atom(id), restore(type)} end),
        zones: Enum.map(map["zones"], &restore/1),
        layout:
          Map.new(map["layout"] || %{}, fn {id, [x, y]} ->
            {String.to_existing_atom(id), {x, y}}
          end)
      })
    end
  rescue
    error in ArgumentError -> {:error, [Exception.message(error)]}
  end

  defp restore(map) when is_map(map) do
    Map.new(map, fn {key, value} ->
      key = String.to_existing_atom(key)

      value =
        cond do
          key in @module_keys and is_binary(value) -> module(value)
          key in @atom_keys and is_binary(value) -> String.to_existing_atom(value)
          key == :fields -> Enum.map(value, &String.to_existing_atom/1)
          true -> restore(value)
        end

      {key, value}
    end)
  end

  defp restore(list) when is_list(list), do: Enum.map(list, &restore/1)
  defp restore(value), do: value

  defp module(name), do: String.to_existing_atom("Elixir." <> name)
end
