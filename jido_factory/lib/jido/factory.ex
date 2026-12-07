defmodule Jido.Factory do
  @moduledoc """
  A Factory is a Jido Agent that runs one `Jido.Blueprint`.

      defmodule MyApp.Factory do
        use Jido.Factory,
          name: "my_factory",
          blueprint: MyApp.Blueprints.Support,
          driver: MyApp.Driver,
          floor: MyApp.Floor
      end

      {:ok, factory} = Jido.Factory.start(MyApp.Jido, MyApp.Factory)
      Jido.Factory.pause(factory, true)

  `use Jido.Factory` is `use Jido.Agent` with three additions. It follows the
  Holon pattern of `jido_praxis`: a specialized Agent is a normal Agent
  definition with one Plugin that adds its profile.

    * **`Jido.Factory.Plugin`** holds the Factory profile in the Agent
      definition. It supervises `Jido.Factory.Runtime` under the Agent, and it
      admits each `factory.*` Signal by running the command on that runtime.
    * **Topology.** Each `agent` part of the Blueprint becomes a topology
      member of the Factory Agent. Jido starts and addresses the members.
    * **Routes and state.** Four routes take the operator commands as Signals.
      The Agent state holds the control values of the floor, so each command
      is a committed Agent Turn.

  A read of the floor goes to the runtime. A command goes to the Agent.

  ## Options

    * `:blueprint` - a module with `blueprint/0`, required
    * `:driver` - the driver module, required. See `Jido.Factory.Runtime`.
    * `:floor` - a module with `timing/0` and `travel/2`, optional

  All other options go to `Jido.Agent`.
  """

  alias Jido.Factory.{Plugin, Runtime}

  @profile_keys [:blueprint, :driver, :floor]

  defmacro __using__(opts) do
    {profile, options} =
      opts |> Jido.Agent.DSL.prepare_options!(__CALLER__) |> Keyword.split(@profile_keys)

    # A module with no blueprint is a base definition. `define/2` adds a
    # Blueprint value to it at run time.
    value =
      if blueprint = profile[:blueprint] do
        Code.ensure_compiled!(blueprint)
        blueprint.blueprint()
      end

    members =
      if value,
        do:
          for(%{kind: :agent} = part <- Jido.Blueprint.parts(value), do: {part.id, part.module}),
        else: []

    revision = if value, do: value.revision, else: 1

    options = Jido.Agent.DSL.prepend_plugin(options, {Plugin, Map.new(profile)})

    quote do
      use Jido.Agent, unquote(Macro.escape(options))

      topology do
        (unquote_splicing(
           for {id, module} <- members, do: quote(do: agent(unquote(id), unquote(module)))
         ))
      end

      state do
        schema(
          Jido.Joi.object(%{
            paused: Jido.Joi.boolean() |> Jido.Joi.default(false),
            speed: Jido.Joi.integer() |> Jido.Joi.default(1),
            gates: Jido.Joi.string() |> Jido.Joi.default("auto"),
            revision: Jido.Joi.integer() |> Jido.Joi.default(unquote(revision)),
            edits: Jido.Joi.integer() |> Jido.Joi.default(0)
          })
        )
      end

      routes do
        signal_source("/jido/factory")

        route "factory.control.set", as: :control do
          action _input, schema: Jido.Joi.map(), context: context do
            Jido.Factory.commit(context)
          end
        end

        route "factory.gate.decide", as: :decide do
          action _input, schema: Jido.Joi.map(), context: context do
            Jido.Factory.commit(context)
          end
        end

        route "factory.stop.release", as: :release do
          action _input, schema: Jido.Joi.map(), context: context do
            Jido.Factory.commit(context)
          end
        end

        route "factory.blueprint.change", as: :change do
          action _input, schema: Jido.Joi.map(), context: context do
            Jido.Factory.commit(context)
          end
        end

        route "factory.item.submit", as: :submit do
          action _input, schema: Jido.Joi.map(), context: context do
            Jido.Factory.commit(context)
          end
        end

        route "factory.item.discard", as: :discard do
          action _input, schema: Jido.Joi.map(), context: context do
            Jido.Factory.commit(context)
          end
        end
      end
    end
  end

  @doc """
  Makes a Factory Agent definition from a Blueprint value.

  The result is a canonical Jido Agent definition, as data. The Blueprint is
  in the Plugin data as JSON. Each `agent` part of the Blueprint is a topology
  member, and a `limit:` is the initial state of that member.

  Options: `:base` is a module that uses `Jido.Factory` (default
  `Jido.Factory.Agent`). `:driver` is the driver module (default
  `Jido.Factory.Driver`).
  """
  def define(%Jido.Blueprint{} = blueprint, opts \\ []) do
    with {:ok, base} <-
           Keyword.get(opts, :base, Jido.Factory.Agent).__jido_definition__(related?: true) do
      data = %{
        blueprint_json: Jido.Blueprint.to_json(blueprint),
        driver: Keyword.get(opts, :driver, Jido.Factory.Driver)
      }

      plugins =
        Enum.map(
          base.plugins,
          &if(&1.provider == Plugin, do: %{&1 | data: Map.merge(&1.data, data)}, else: &1)
        )

      members =
        for %{kind: :agent} = part <- Jido.Blueprint.parts(blueprint) do
          %{
            name: part.id,
            definition: part.module,
            count: 1,
            initial_state: if(part[:limit], do: %{limit: part.limit}, else: %{})
          }
        end

      Jido.Agent.define(%{base | plugins: plugins, topology: %{base.topology | agents: members}})
    end
  end

  @doc "Returns the Factory profile of an Agent definition."
  def profile(%Jido.Agent{plugins: plugins}) do
    case Enum.find(plugins, &(&1.provider == Plugin)) do
      %{data: data} -> {:ok, data}
      nil -> {:error, :missing_factory_profile}
    end
  end

  @doc false
  # The handler of each command route. The Plugin ran the command on the
  # runtime at admission. This handler commits the new control state.
  def commit(context) do
    case context.plugin_inputs[Plugin] do
      %{runtime: {:ok, control}} -> {:ok, Map.merge(context.agent_state, control)}
      %{runtime: {:error, reason}} -> {:error, reason}
      _ -> {:error, :factory_runtime_unavailable}
    end
  end

  # ------------------------------------------------------------- lifecycle

  @doc """
  Starts a Factory Agent in a Jido instance and returns its ID.

  `:id` sets the Agent ID. `:runtime` gives options for this instance only:
  `:pubsub` and `:topic` for floor broadcasts, and `clock: :manual` for tests.
  """
  def start(jido, agent, opts \\ []) do
    id = opts[:id] || "factory-#{System.unique_integer([:positive])}"
    # `agent` is a module that uses Jido.Factory, or a definition from define/2.
    module = if is_atom(agent), do: agent, else: agent.module

    :persistent_term.put({__MODULE__, id}, %{
      jido: jido,
      module: module,
      runtime: Keyword.get(opts, :runtime, [])
    })

    with {:ok, pid} <- Jido.start_agent(jido, agent, id: id),
         :ok <- Jido.AgentServer.await_ready(pid) do
      {:ok, id}
    end
  end

  @doc "Stops a Factory Agent. Its runtime and its topology members stop with it."
  def stop(id) do
    with %{jido: jido} <- :persistent_term.get({__MODULE__, id}, nil) do
      result = Jido.stop_agent(jido, id)
      :persistent_term.erase({__MODULE__, id})
      result
    end
  end

  @doc false
  def instance_options(id) do
    case :persistent_term.get({__MODULE__, id}, nil) do
      %{runtime: options} -> options
      nil -> []
    end
  end

  # ------------------------------------------------------------------ reads

  @doc "The public state of the floor."
  def snapshot(id), do: call(id, :snapshot)
  @doc "The Blueprint value that the Factory runs now."
  def blueprint(id), do: call(id, :blueprint)
  @doc "One item with its journal, or nil."
  def item(id, item_id), do: call(id, {:item, item_id})
  @doc "The committed state of one topology member, for example the Agent that holds a limit."
  def agent_state(id, member), do: call(id, {:agent_state, member})

  @doc "The committed control state of the Factory Agent itself."
  def state(id) do
    %{jido: jido} = :persistent_term.get({__MODULE__, id})

    case Jido.AgentServer.snapshot(Jido.whereis_agent(jido, id)) do
      {:ok, %{agent: %{state: state}}} -> {:ok, state}
      %{agent: %{state: state}} -> {:ok, state}
      other -> {:error, other}
    end
  end

  # --------------------------------------------------------------- commands

  def pause(id, paused?), do: command(id, :control_signal!, %{key: "paused", value: paused?})

  def speed(id, speed) when speed in [1, 2, 4],
    do: command(id, :control_signal!, %{key: "speed", value: speed})

  def gates(id, mode) when mode in [:auto, :manual],
    do: command(id, :control_signal!, %{key: "gates", value: to_string(mode)})

  @doc "Closes the gate that holds an item."
  def decide(id, item_id, %{decision: decision}),
    do: command(id, :decide_signal!, %{item: item_id, decision: to_string(decision)})

  @doc "Releases the stop on an item."
  def release(id, item_id), do: command(id, :release_signal!, %{item: item_id})
  @doc "Changes `:slots` or `:limit` in the Blueprint of the running Factory."
  def edit(id, part, key, value),
    do:
      command(id, :change_signal!, %{
        op: "edit",
        id: to_string(part),
        key: to_string(key),
        value: value
      })

  @doc "Changes the work time of one step in the simulation profile."
  def set_timing(id, part, seconds),
    do: command(id, :change_signal!, %{op: "timing", id: to_string(part), value: seconds})

  @doc "Publishes the next Blueprint revision."
  def publish(id), do: command(id, :change_signal!, %{op: "publish"})

  @doc """
  Publishes a Blueprint with new steps as the next revision. An item in work
  keeps the path of its revision. A revision cannot remove a step.
  """
  def revise(id, %Jido.Blueprint{} = blueprint),
    do: command(id, :change_signal!, %{op: "revise", value: Jido.Blueprint.to_json(blueprint)})

  @doc "Removes all edits."
  def reset_edits(id), do: command(id, :change_signal!, %{op: "reset"})

  @doc """
  Submits one item at a source. `attrs` can have a `:title` and a `:data` map.
  This is the Signal that the source names in the Blueprint, sent by a person.
  """
  def submit(id, source, attrs \\ %{}),
    do:
      command(id, :submit_signal!, %{
        source: to_string(source),
        title: attrs[:title] || "",
        data: attrs[:data] || %{}
      })

  @doc "Removes one item from the floor."
  def discard(id, item_id), do: command(id, :discard_signal!, %{item: item_id})

  # Each command is one Signal to the Factory Agent, and so one Agent Turn.
  defp command(id, builder, data) do
    %{jido: jido, module: module} = :persistent_term.get({__MODULE__, id})

    case Jido.AgentServer.call(
           Jido.whereis_agent(jido, id),
           apply(module, builder, [data]),
           15_000
         ) do
      {:ok, %{status: :committed}} -> :ok
      {:ok, %{status: status} = turn} -> {:error, Map.get(turn, :error) || status}
      {:error, reason} -> {:error, reason}
    end
  end

  # ------------------------------------------------------- simulation hooks

  @doc "Moves the clock forward. Use this with `clock: :manual`."
  def advance(id, seconds), do: GenServer.call(Runtime.via(id), {:advance, seconds}, 60_000)
  @doc "Changes the data of one item. A scenario uses this to set a flag."
  def update_data(id, item_id, fun), do: call(id, {:update_data, item_id, fun})
  @doc "Merges data into the next new item of a type."
  def pending(id, type, data), do: call(id, {:pending, type, data})

  defdelegate sha(term), to: Runtime

  defp call(id, request), do: GenServer.call(Runtime.via(id), request)
end
