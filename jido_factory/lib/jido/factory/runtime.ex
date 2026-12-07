defmodule Jido.Factory.Runtime do
  @moduledoc """
  The supervised runtime of a Factory Agent. `Jido.Factory.Plugin` starts it
  under the Agent, and it runs one `Jido.Blueprint`.

  The Factory moves items through the steps of each flow. It owns positions,
  queues, slots, and time. It gives each kind of work to a Jido primitive:

  | Work | Jido call |
  | --- | --- |
  | A station does its work | `Jido.Exec.run/3` with the station's Action |
  | A gate waits for a decision | `Jido.Durable.start/4` on a one-await Flow |
  | A decision closes a gate | `Jido.Durable.signal/4` |
  | A flow admits an item | A Signal to the flow's `admit:` Agent |
  | An item changes | An upsert to the Ash Resource of its type |

  The Factory runs one station at a time for each item, so that queues and
  slots stay visible and editable. `Jido.Blueprint.Lower.flow/2` gives the
  same line as one Flow for a run with no floor.

  ## Action contract

  A station Action receives `%{item: item, attempt: n}`. A gate `then:` Action
  also receives `:decision`. Each returns `{:ok, map}` with optional keys:

    * `:item` - changed `:type`, `:label`, `:title`, or `:data`
    * `:events` - journal entries: a string or `%{text: text, kind: kind}`
    * `:effects` - `%{kind: :commit | :commit_state | :record, ...}`
    * `:spawn` - new items: `%{flow: id, type: type, ...}`
    * `:merge_into` - `%{id: id, data: data, event: text}`; this item ends
    * `:consume` - `true` ends this item
    * `:stop` - `%{scope:, reason:, owner:, release:}` opens a stop
    * `:route` - `:otherwise` sends the item to the gate's `otherwise:` sink

  ## Driver

  The driver supplies the world outside the Blueprint:

    * `sources(summary, memo)` returns `{emits, memo}`
    * `decorate(item, n)` sets the ID, label, and data of a new item
    * `decide(step, item)` returns decision data for a gate in automatic mode
  """

  use GenServer

  alias Jido.{Blueprint, Durable, Signal}
  alias Jido.Blueprint.Lower

  require Logger

  @tick_ms 100
  @source "/jido_factory/factory"

  defstruct [
    :name,
    :bp,
    :original,
    :jido,
    :driver,
    :profile,
    :pubsub,
    :topic,
    :clock,
    :first_revision,
    steps: %{},
    flows: %{},
    paths: %{},
    order: [],
    gate_flows: %{},
    agents: %{},
    t: 0.0,
    items: %{},
    seq: %{},
    nseq: 0,
    qseq: 0,
    gate_seq: 0,
    journal: [],
    branches: %{},
    counters: %{},
    sunk: %{},
    paused: false,
    speed: 1,
    gates: :auto,
    samples: [],
    edits: 0,
    edit_at: 0.0,
    baseline: nil,
    memo: %{},
    pending: %{},
    ticks: 0
  ]

  # ------------------------------------------------------------------- API

  @doc "The registered name of the runtime of one Factory Agent."
  def via(agent_id), do: {:via, Registry, {Jido.Factory.Registry, agent_id}}

  def start_link(%Jido.Plugin.Init{} = init),
    do: GenServer.start_link(__MODULE__, init, name: via(init.agent_id))

  @doc "Returns `:ok` when the runtime can take commands."
  def ready(runtime), do: GenServer.call(runtime, :ready)

  @doc """
  Runs one operator command. `Jido.Factory.Plugin` calls this when the Agent
  admits a `factory.*` Signal. The reply is the new control state.
  """
  def command(runtime, type, data), do: GenServer.call(runtime, {:command, type, data}, 15_000)

  @doc "A short mock commit ID."
  def sha(term),
    do:
      :crypto.hash(:sha, :erlang.term_to_binary(term))
      |> Base.encode16(case: :lower)
      |> binary_part(0, 7)

  # ------------------------------------------------------------------ init

  @impl true
  def init(%Jido.Plugin.Init{} = init) do
    # Plugin options come from the Agent definition. A host can add options
    # for one instance, for example a manual clock in a test.
    opts = Keyword.merge(init.options, Jido.Factory.instance_options(init.agent_id))

    blueprint =
      case {opts[:blueprint_json], opts[:blueprint]} do
        {json, _} when is_binary(json) ->
          with({:ok, blueprint} <- Blueprint.from_json(json), do: blueprint)

        {nil, module} when is_atom(module) and not is_nil(module) ->
          module.blueprint()

        _ ->
          {:error, ["the Factory profile has no blueprint"]}
      end

    %Blueprint{} = blueprint
    floor = opts[:floor]
    # The profile is simulation data: work times, and travel times from the layout.
    layout = Blueprint.Layout.build(blueprint)
    profile = %{travel: &Blueprint.Layout.travel(layout, &1, &2)}
    profile = if floor, do: Map.put(profile, :timing, floor.timing()), else: profile
    profile = Map.merge(profile, Map.new(opts[:profile] || %{}))

    state =
      %__MODULE__{
        name: init.agent_id,
        bp: blueprint,
        original: blueprint,
        first_revision: blueprint.revision,
        jido: init.jido,
        driver: Keyword.fetch!(opts, :driver),
        profile: Map.merge(%{timing: %{}, travel: nil, default_work: 3.0}, profile),
        pubsub: opts[:pubsub],
        topic: opts[:topic] || "factory",
        clock: opts[:clock] || :real
      }
      |> index()
      |> seed_branches()

    for %{kind: :store} = part <- Blueprint.parts(blueprint), do: clear_store(blueprint, part)
    if state.clock == :real, do: Process.send_after(self(), :tick, @tick_ms)
    {:ok, state}
  end

  defp index(%{bp: blueprint} = s) do
    flows = Blueprint.flows(blueprint)

    gate_flows =
      for %{kind: :gate} = step <- Blueprint.steps(blueprint), into: %{} do
        {:ok, flow} = Lower.gate(step)
        {step.id, flow}
      end

    %{
      s
      | steps: Map.new(Blueprint.steps(blueprint), &{&1.id, &1}),
        flows: Map.new(flows, &{&1.id, &1}),
        paths: Map.new(flows, &{&1.id, Blueprint.path(&1)}),
        order:
          flows |> Enum.flat_map(fn flow -> Enum.map(flow.steps, & &1.id) end) |> Enum.reverse(),
        gate_flows: gate_flows
    }
  end

  defp seed_branches(s) do
    branches =
      for %{kind: :branch} = part <- Blueprint.parts(s.bp), into: %{} do
        commits =
          for n <- 1..3 do
            %{
              sha: sha("#{part.repo}:seed:#{n}"),
              repo: part.repo,
              branch: part.ref,
              state: "outside",
              outside: true,
              msg: "Earlier history",
              t: 0.0
            }
          end

        {part.repo, commits}
      end

    # A driver can supply the real commits of each branch.
    real = if function_exported?(s.driver, :branches, 1), do: s.driver.branches(s.bp), else: %{}
    %{s | branches: Map.merge(branches, real)}
  end

  # ------------------------------------------------------------- callbacks

  @impl true
  def handle_info(:tick, s) do
    s = if s.paused, do: s, else: step(s, @tick_ms / 1000 * s.speed)
    s = %{s | ticks: s.ticks + 1}
    if rem(s.ticks, 2) == 0, do: broadcast(s)
    Process.send_after(self(), :tick, @tick_ms)
    {:noreply, s}
  end

  def handle_info(_other, s), do: {:noreply, s}

  @impl true
  def handle_call(:snapshot, _from, s), do: {:reply, public(s), s}
  def handle_call(:blueprint, _from, s), do: {:reply, s.bp, s}
  def handle_call({:item, id}, _from, s), do: {:reply, s.items[id], s}

  def handle_call(:ready, _from, s), do: {:reply, :ok, s}

  def handle_call({:agent_state, id}, _from, s) do
    reply =
      case member(s, id) do
        nil ->
          {:error, :not_found}

        pid ->
          case Jido.AgentServer.snapshot(pid) do
            {:ok, %{agent: %{state: state}}} -> {:ok, state}
            %{agent: %{state: state}} -> {:ok, state}
            other -> {:error, other}
          end
      end

    {:reply, reply, s}
  end

  # An operator command, admitted by the Factory Agent as a `factory.*` Signal.
  def handle_call({:command, type, data}, from, s) do
    get = fn key -> Map.get(data, key, Map.get(data, to_string(key))) end
    atom = fn key -> String.to_existing_atom(to_string(get.(key))) end

    request =
      case type do
        "factory.control.set" ->
          case to_string(get.(:key)) do
            "paused" ->
              {:set, :paused, get.(:value) in [true, "true"]}

            "speed" ->
              if(get.(:value) in [1, 2, 4], do: {:set, :speed, get.(:value)}, else: :invalid)

            "gates" ->
              {:set, :gates, atom.(:value)}

            _ ->
              :invalid
          end

        "factory.gate.decide" ->
          {:decide, get.(:item), %{decision: get.(:decision)}}

        "factory.stop.release" ->
          {:release, get.(:item)}

        "factory.item.submit" ->
          {:submit, atom.(:source),
           %{title: to_string(get.(:title) || ""), data: get.(:data) || %{}}}

        "factory.item.discard" ->
          {:discard, get.(:item)}

        "factory.blueprint.change" ->
          case to_string(get.(:op)) do
            "edit" -> {:edit, atom.(:id), atom.(:key), get.(:value)}
            "timing" -> {:timing, atom.(:id), get.(:value)}
            "publish" -> :publish
            "revise" -> {:revise, get.(:value)}
            "reset" -> :reset_edits
            _ -> :invalid
          end

        _ ->
          :invalid
      end

    if request == :invalid do
      {:reply, {:error, :invalid_command}, s}
    else
      {:reply, reply, s} = handle_call(request, from, s)
      {:reply, with(:ok <- reply, do: {:ok, control(s)}), s}
    end
  end

  def handle_call({:advance, seconds}, _from, s) do
    ticks = round(seconds / 0.1)
    s = Enum.reduce(1..max(ticks, 1), s, fn _, s -> step(s, 0.1) end)
    {:reply, :ok, s}
  end

  def handle_call({:set, key, value}, _from, s),
    do: {:reply, :ok, changed(Map.put(s, key, value))}

  def handle_call({:edit, id, key, value}, _from, s) do
    case Blueprint.put(s.bp, id, key, value) do
      {:ok, blueprint} ->
        s = %{s | bp: blueprint} |> index() |> edited("#{key} of #{inspect(id)} is now #{value}")
        if key == :limit, do: agent_call(s, id, :limit_signal!, %{limit: value})
        {:reply, :ok, changed(s)}

      {:error, issues} ->
        {:reply, {:error, issues}, s}
    end
  end

  def handle_call({:timing, id, seconds}, _from, s)
      when is_number(seconds) and seconds >= 0.5 and seconds <= 20 do
    s =
      put_in(s.profile.timing[id], seconds * 1.0)
      |> edited("work time of #{inspect(id)} is now #{seconds} s")

    {:reply, :ok, changed(s)}
  end

  def handle_call({:timing, _id, _seconds}, _from, s),
    do: {:reply, {:error, ["work time must be from 0.5 to 20 s"]}, s}

  def handle_call(:reset_edits, _from, s) do
    blueprint = %{s.original | revision: s.bp.revision}

    s =
      %{
        s
        | bp: blueprint,
          profile: Map.put(s.profile, :timing, s.profile[:original_timing] || s.profile.timing)
      }
      |> index()

    for %{kind: :agent, limit: limit} = part <- Blueprint.parts(blueprint),
        do: agent_call(s, part.id, :limit_signal!, %{limit: limit})

    s =
      %{s | edits: 0, baseline: nil, edit_at: s.t}
      |> journal(nil, "Blueprint edits removed", :sim)

    {:reply, :ok, changed(s)}
  end

  # A revision with new steps. A new step gets `since:`, so an item in work
  # keeps the path of its revision and does not enter the new step.
  def handle_call({:revise, json}, _from, s) when is_binary(json) do
    with {:ok, blueprint} <- Blueprint.from_json(json),
         [] <- Map.keys(s.steps) -- Enum.map(Blueprint.steps(blueprint), & &1.id) do
      revision = s.bp.revision + 1
      known = Map.keys(s.steps)

      zones =
        for zone <- blueprint.zones do
          parts =
            for part <- zone.parts do
              if part.kind == :flow,
                do: %{
                  part
                  | steps:
                      Enum.map(part.steps, fn step ->
                        if step.id in known, do: step, else: Map.put(step, :since, revision)
                      end)
                },
                else: part
            end

          %{zone | parts: parts}
        end

      blueprint = %{blueprint | zones: zones, revision: revision}
      added = for step <- Blueprint.steps(blueprint), step.id not in known, do: step.name
      layout = Blueprint.Layout.build(blueprint)

      text =
        "Blueprint revision #{revision} published." <>
          if(added == [], do: "", else: " It adds #{Enum.join(added, ", ")}.") <>
          " Items in work keep their revision."

      s =
        %{
          s
          | bp: blueprint,
            original: blueprint,
            profile: Map.put(s.profile, :travel, &Blueprint.Layout.travel(layout, &1, &2))
        }
        |> index()
        |> journal(nil, text, :rev)

      {:reply, :ok, changed(s)}
    else
      {:error, issues} ->
        {:reply, {:error, issues}, s}

      removed when is_list(removed) ->
        {:reply, {:error, ["a revision cannot remove the steps #{inspect(removed)}"]}, s}
    end
  end

  def handle_call({:revise, _other}, _from, s),
    do: {:reply, {:error, ["a revision needs a Blueprint as JSON"]}, s}

  def handle_call(:publish, _from, s) do
    blueprint = Blueprint.publish(s.bp)

    added =
      for step <- Blueprint.steps(blueprint), step[:since] == blueprint.revision, do: step.name

    text =
      "Blueprint revision #{blueprint.revision} published." <>
        if(added == [], do: "", else: " It adds #{Enum.join(added, ", ")}.") <>
        " Items in work keep their revision."

    s =
      %{s | bp: blueprint, original: %{s.original | revision: blueprint.revision}}
      |> index()
      |> journal(nil, text, :rev)

    {:reply, :ok, changed(s)}
  end

  def handle_call({:decide, id, data}, _from, s) do
    case s.items[id] do
      %{phase: :waiting} = item -> {:reply, :ok, changed(do_decide(s, item, data))}
      _ -> {:reply, {:error, :not_waiting}, s}
    end
  end

  def handle_call({:release, id}, _from, s) do
    case s.items[id] do
      %{phase: :stopped} = item -> {:reply, :ok, changed(do_release(s, item))}
      _ -> {:reply, {:error, :not_stopped}, s}
    end
  end

  def handle_call({:submit, source_id, attrs}, _from, s) do
    case Blueprint.part(s.bp, source_id) do
      %{kind: :source} -> {:reply, :ok, changed(emit(s, source_id, attrs))}
      _ -> {:reply, {:error, :unknown_source}, s}
    end
  end

  def handle_call({:discard, id}, _from, s) do
    case s.items[id] do
      nil ->
        {:reply, {:error, :not_found}, s}

      item ->
        if item.admitted,
          do: agent_call(s, s.flows[item.flow].admit, :release_signal!, %{id: item.id})

        s = s |> remove(item) |> journal(nil, "#{item.id}: discarded by a person", :sim)
        {:reply, :ok, changed(s)}
    end
  end

  def handle_call({:update_data, id, fun}, _from, s) do
    case s.items[id] do
      nil -> {:reply, {:error, :not_found}, s}
      item -> {:reply, :ok, put(s, %{item | data: fun.(item.data)})}
    end
  end

  def handle_call({:pending, type, data}, _from, s),
    do: {:reply, :ok, %{s | pending: Map.update(s.pending, type, data, &Map.merge(&1, data))}}

  defp changed(s) do
    broadcast(s)
    s
  end

  defp edited(s, text) do
    s =
      if s.profile[:original_timing],
        do: s,
        else: put_in(s.profile[:original_timing], s.profile.timing)

    %{s | baseline: measure(s) || s.baseline, edit_at: s.t, edits: s.edits + 1}
    |> journal(nil, "Blueprint edit: " <> text, :sim)
  end

  # ------------------------------------------------------------------ step

  defp step(s, dt) do
    %{s | t: s.t + dt} |> emit_sources() |> run_items(dt) |> advance_items()
  end

  defp emit_sources(s) do
    {emits, memo} = s.driver.sources(summary(s), s.memo)

    Enum.reduce(emits, %{s | memo: memo}, fn %{source: source_id, item: attrs}, s ->
      emit(s, source_id, attrs)
    end)
  end

  # One item enters at a source: a Signal from a mock source or from a person.
  defp emit(s, source_id, attrs) do
    source = Blueprint.part(s.bp, source_id)

    # A source feeds a flow of its own zone, or any flow that accepts its item type.
    flows = Map.values(s.flows)

    flow =
      Enum.find(flows, &(&1.zone == source.zone and &1.accepts == source.emits)) ||
        Enum.find(flows, &(&1.accepts == source.emits))

    {s, item} = create(s, Map.put(attrs, :type, source.emits), flow.id, source_id, 0.0)

    for %{kind: :agent, starts: starts} = agent <- Blueprint.parts(s.bp), starts == flow.id do
      agent_call(s, agent.id, :observe_signal!, %{source: to_string(source_id)})
    end

    journal(s, item.id, "Signal #{source.signal} from #{source.name}: #{item.title}")
  end

  defp summary(s) do
    %{
      t: s.t,
      counts: s.items |> Map.values() |> Enum.frequencies_by(& &1.node),
      revision: s.bp.revision
    }
  end

  defp run_items(s, dt) do
    s.items
    |> Map.values()
    |> Enum.sort_by(& &1.n)
    |> Enum.reduce(s, fn %{id: id}, s ->
      case s.items[id] do
        nil ->
          s

        %{delay: delay} = item when delay > 0 ->
          put(s, %{item | delay: delay - dt})

        %{phase: :moving} = item ->
          timer(s, item, dt, &arrive/2)

        %{phase: :work} = item ->
          timer(s, item, dt, &complete/2)

        %{phase: :waiting, gate: %{decide_at: at}} = item when s.gates == :auto and s.t >= at ->
          do_decide(s, item, s.driver.decide(s.steps[item.node], view(item)))

        %{phase: :stopped, stop: %{release_at: at, auto: true}} = item
        when s.gates == :auto and s.t >= at ->
          do_release(s, item)

        _ ->
          s
      end
    end)
  end

  defp timer(s, item, dt, fun) do
    item = %{item | timer: item.timer - dt}
    if item.timer <= 0, do: fun.(s, item), else: put(s, item)
  end

  defp arrive(s, item) do
    step = s.steps[item.node]

    case step.kind do
      :queue ->
        put(s, %{item | phase: :ready})

      :sink ->
        s =
          if item.admitted,
            do:
              tap(s, &agent_call(&1, s.flows[item.flow].admit, :release_signal!, %{id: item.id})),
            else: s

        main? = List.last(s.paths[item.flow]) == step.id

        samples =
          if main? and item.t_start,
            do:
              Enum.take(
                [
                  %{t: s.t, lead: s.t - item.t_admit, wait: item.t_start - item.t_admit}
                  | s.samples
                ],
                60
              ),
            else: s.samples

        sunk = [item.id | Map.get(s.sunk, step.id, [])]
        {keep, drop} = Enum.split(sunk, 4)

        %{
          s
          | samples: samples,
            counters: Map.update(s.counters, step.id, 1, &(&1 + 1)),
            sunk: Map.put(s.sunk, step.id, keep),
            items: Map.drop(s.items, drop)
        }
        |> put(%{item | phase: :done, admitted: false})
        |> store(%{item | phase: :done})

      :station ->
        put(s, %{item | phase: :work, timer: work_time(s, step)})

      :gate ->
        open_gate(s, item, step)
    end
  end

  defp work_time(s, step), do: Map.get(s.profile.timing, step.id, s.profile.default_work)

  # A station finished its work time. Run its Action through Jido.Exec.
  defp complete(s, item) do
    step = s.steps[item.node]
    result = run_action(s, step.action, %{item: view(item), attempt: item.attempt})
    apply_result(s, item, step, result, nil)
  end

  defp run_action(s, action, params) do
    context = %{
      t: s.t,
      revision: s.bp.revision,
      heads: Map.new(s.branches, fn {repo, commits} -> {repo, List.last(commits).sha} end),
      items: Enum.map(Map.values(s.items), &view/1)
    }

    case Jido.Exec.run(action, params, context) do
      {:ok, output} -> {:ok, output}
      {:ok, output, _effects} -> {:ok, output}
      {:error, error} -> {:error, error}
      other -> {:error, other}
    end
  end

  defp apply_result(s, item, _step, {:error, error}, _decision) do
    reason = if is_exception(error), do: Exception.message(error), else: inspect(error)

    stop(s, item, %{
      scope: "Run",
      reason: "The Action failed: " <> String.slice(reason, 0, 160),
      owner: "Maintainer",
      release: "the cause is corrected"
    })
  end

  defp apply_result(s, item, step, {:ok, out}, decision) do
    before = item.type
    item = Map.merge(item, Map.take(out[:item] || %{}, [:type, :label, :title, :data]))
    {s, item} = if item.type != before, do: convert(s, item), else: {s, item}

    {s, item} =
      Enum.reduce(out[:events] || [], {s, item}, fn event, {s, item} -> note(s, item, event) end)

    s = Enum.reduce(out[:effects] || [], s, &effect(&2, &1))

    s =
      Enum.reduce(out[:spawn] || [], s, fn attrs, s ->
        elem(
          create(s, Map.drop(attrs, [:flow, :delay]), attrs.flow, step.id, attrs[:delay] || 0.0),
          0
        )
      end)

    cond do
      merge = out[:merge_into] ->
        s = remove(s, item)

        case s.items[merge.id] do
          nil ->
            s

          target ->
            {s, target} =
              note(s, %{target | data: merge.data}, merge[:event] || "Merged #{item.id}")

            s |> put(target) |> store(target)
        end

      out[:consume] ->
        remove(s, item)

      out[:stop] ->
        stop(s, item, out.stop)

      out[:route] == :otherwise ->
        ready(s, %{item | next: step.otherwise})

      decision == "reject" and step[:on_reject] ->
        ready(s, %{item | next: step.on_reject})

      true ->
        ready(s, item)
    end
  end

  defp ready(s, item), do: s |> put(%{item | phase: :ready, gate: nil}) |> store(item)

  defp stop(s, item, info) do
    # `auto: false` marks a stop that only a person can release.
    info =
      Map.merge(
        %{scope: "Run", owner: "Maintainer", release: "the condition is corrected", auto: true},
        info
      )

    {s, item} = note(s, item, %{text: "WorkStop (#{info.scope}): #{info.reason}", kind: :bad})

    item = %{
      item
      | phase: :stopped,
        stop: Map.merge(info, %{since: s.t, release_at: s.t + (info[:after] || 9.0)})
    }

    s |> put(item) |> store(item)
  end

  defp do_release(s, item) do
    stop = item.stop

    {s, item} =
      note(s, item, "WorkStop released by #{stop.owner}. Condition met: #{stop.release}")

    put(s, %{
      item
      | phase: :work,
        timer: 2.0,
        attempt: item.attempt + 1,
        stop: nil,
        stops: [Map.put(stop, :released, s.t) | item.stops]
    })
  end

  # ----------------------------------------------------------------- gates

  # A gate is a Durable execution of a one-await Flow. It waits with no process.
  defp open_gate(s, item, step) do
    seq = s.gate_seq + 1
    id = "#{s.name}:#{item.id}:#{step.id}:#{seq}"

    start =
      Signal.new!("factory.gate.opened", %{item_id: item.id}, id: id <> ":open", source: @source)

    case Durable.start(s.jido, s.gate_flows[step.id], start, id: id) do
      {:ok, %{state: :waiting, waits: [wait | _], ref: ref}} ->
        gate = %{
          ref: ref,
          wait_id: wait.id,
          event: step.await,
          decide_at: s.t + work_time(s, step),
          outcomes: step[:outcomes] || ["approve"]
        }

        put(%{s | gate_seq: seq}, %{item | phase: :waiting, gate: gate})

      other ->
        stop(%{s | gate_seq: seq}, item, %{
          reason: "The gate did not open: " <> String.slice(inspect(other), 0, 120)
        })
    end
  end

  defp do_decide(s, item, data) do
    step = s.steps[item.node]
    gate = item.gate

    data =
      Map.new(data, fn {key, value} ->
        {if(is_binary(key), do: String.to_existing_atom(key), else: key), value}
      end)

    signal =
      Signal.new!(gate.event, Map.put(data, :item_id, item.id),
        id: gate.ref.id <> ":decision",
        source: "/jido_factory/gate"
      )

    with {:ok, %{state: :completed}} <- Durable.signal(s.jido, gate.ref, gate.wait_id, signal),
         {:ok, result} <- Durable.result(s.jido, gate.ref) do
      decision = to_string(result[:decision])
      item = %{item | gate: nil}

      if step[:then] do
        apply_result(
          s,
          item,
          step,
          run_action(s, step.then, %{item: view(item), decision: decision, attempt: item.attempt}),
          decision
        )
      else
        apply_result(s, item, step, {:ok, %{events: ["#{step.name}: #{decision}"]}}, decision)
      end
    else
      other ->
        stop(s, %{item | gate: nil}, %{
          reason: "The gate did not close: " <> String.slice(inspect(other), 0, 120)
        })
    end
  end

  # --------------------------------------------------------------- movement

  defp advance_items(s) do
    Enum.reduce(s.order, s, fn step_id, s ->
      step = s.steps[step_id]

      here =
        s.items
        |> Map.values()
        |> Enum.filter(&(&1.node == step_id and &1.delay <= 0))
        |> Enum.sort_by(&{&1.qseq, &1.n})

      candidates =
        case step.kind do
          :sink -> []
          :queue -> here |> Enum.take(1) |> Enum.filter(&(&1.phase == :ready))
          _ -> Enum.filter(here, &(&1.phase == :ready))
        end

      Enum.reduce(candidates, s, &try_move(&2, &1, step))
    end)
  end

  defp try_move(s, item, step) do
    flow = s.flows[step.flow]
    path = s.paths[flow.id]
    target = s.steps[item.next || next_on_path(path, step.id, item, s)]
    admit? = hd(path) == step.id and is_atom(flow[:admit]) and not is_nil(flow[:admit])

    cond do
      not room?(s, target) ->
        wait(s, item, target.name)

      admit? and wip(s, flow.id) >= limit(s, flow) ->
        wait(s, item, "the limit of #{Blueprint.part(s.bp, flow.admit).name}")

      admit? ->
        case agent_call(s, flow.admit, :admit_signal!, %{id: item.id}) do
          :ok ->
            {s, item} =
              note(s, %{item | admitted: true, rev: s.bp.revision, t_start: s.t}, %{
                text:
                  "Admitted by #{Blueprint.part(s.bp, flow.admit).name}. Blueprint revision #{s.bp.revision} recorded.",
                kind: if(s.bp.revision > s.first_revision, do: :rev, else: :info)
              })

            move(s, item, step, target)

          _ ->
            wait(s, item, "the limit of #{Blueprint.part(s.bp, flow.admit).name}")
        end

      true ->
        move(s, item, step, target)
    end
  end

  defp next_on_path(path, id, item, s) do
    revision = item.rev || s.bp.revision

    path
    |> Enum.drop_while(&(&1 != id))
    |> Enum.drop(1)
    |> Enum.find(fn next -> (s.steps[next][:since] || 0) <= revision end)
  end

  defp room?(_s, %{kind: kind}) when kind in [:queue, :sink], do: true

  defp room?(s, step),
    do: Enum.count(Map.values(s.items), &(&1.node == step.id)) < Blueprint.slots(step)

  defp wip(s, flow_id), do: Enum.count(Map.values(s.items), &(&1.flow == flow_id and &1.admitted))
  defp limit(s, flow), do: Blueprint.part(s.bp, flow.admit)[:limit] || 1_000_000

  defp wait(s, %{wait: wait} = item, wait), do: put(s, item)
  defp wait(s, item, text), do: put(s, %{item | wait: text})

  defp move(s, item, from, target) do
    used = for other <- Map.values(s.items), other.node == target.id, do: other.slot
    slot = Enum.find(0..3, &(&1 not in used)) || 0
    qseq = s.qseq + 1

    item = %{
      item
      | node: target.id,
        prev: from.id,
        phase: :moving,
        timer: travel(s, from.id, target.id),
        next: nil,
        wait: nil,
        slot: slot,
        qseq: qseq
    }

    put(%{s | qseq: qseq}, item)
  end

  defp travel(%{profile: %{travel: travel}}, from, to) when is_function(travel, 2),
    do: travel.(from, to)

  defp travel(_s, _from, _to), do: 1.0

  # ------------------------------------------------------------------ items

  defp create(s, attrs, flow_id, prev, delay) do
    type = attrs.type
    n = Map.get(s.seq, type, 0) + 1
    queue = hd(s.paths[flow_id])
    qseq = s.qseq + 1
    nseq = s.nseq + 1

    item =
      %{
        id: "#{type}-#{n}",
        n: nseq,
        type: type,
        label: nil,
        title: "",
        data: %{},
        node: queue,
        prev: prev,
        flow: flow_id,
        phase: :moving,
        timer: travel(s, prev, queue),
        delay: delay,
        slot: 0,
        qseq: qseq,
        rev: if(s.flows[flow_id][:admit], do: nil, else: s.bp.revision),
        admitted: false,
        attempt: 1,
        next: nil,
        wait: nil,
        gate: nil,
        stop: nil,
        stops: [],
        log: [],
        t_admit: s.t,
        t_start: nil
      }
      |> Map.merge(attrs)
      |> s.driver.decorate(n)

    {pending, rest} = Map.pop(s.pending, type)

    item =
      if pending,
        do: %{item | data: Map.update(item.data, :flags, pending, &Map.merge(&1, pending))},
        else: item

    s = %{s | seq: Map.put(s.seq, type, n), qseq: qseq, nseq: nseq, pending: rest}
    {s |> put(item) |> store(item), item}
  end

  # An item changed its type at a station. Give it the identity of the new type.
  defp convert(s, item) do
    n = Map.get(s.seq, item.type, 0) + 1
    old = item.id
    item = s.driver.decorate(item, n)
    s = %{s | seq: Map.put(s.seq, item.type, n)}
    s = if item.id != old, do: %{s | items: Map.delete(s.items, old)}, else: s
    {s, item}
  end

  defp put(s, item), do: %{s | items: Map.put(s.items, item.id, item)}
  defp remove(s, item), do: %{s | items: Map.delete(s.items, item.id)}

  defp note(s, item, %{text: text} = event) do
    kind = event[:kind] || :info
    entry = %{t: s.t, text: text, kind: kind}

    {push_journal(s, %{entry | text: "#{item.id}: #{text}"}),
     %{item | log: Enum.take([entry | item.log], 60)}}
  end

  defp note(s, item, text) when is_binary(text), do: note(s, item, %{text: text})

  defp journal(s, id, text, kind \\ :info) do
    case id && s.items[id] do
      nil -> push_journal(s, %{t: s.t, text: text, kind: kind})
      item -> with {s, item} <- note(s, item, %{text: text, kind: kind}), do: put(s, item)
    end
  end

  defp push_journal(s, entry), do: %{s | journal: Enum.take([entry | s.journal], 120)}

  @doc false
  def view(item) do
    Map.take(item, [
      :id,
      :type,
      :label,
      :title,
      :node,
      :prev,
      :flow,
      :phase,
      :slot,
      :qseq,
      :n,
      :rev,
      :wait,
      :delay,
      :data,
      :attempt
    ])
    |> Map.merge(%{
      stopped: not is_nil(item.stop),
      gate: item.gate && Map.take(item.gate, [:event, :outcomes])
    })
  end

  # ---------------------------------------------------------------- effects

  defp effect(s, %{kind: :commit} = effect) do
    commits = Map.get(s.branches, effect.repo, [])
    parent = commits |> List.last() |> then(&(&1 && &1.sha))

    commit =
      Map.merge(
        %{branch: "main", state: "delivered", outside: false, parent: parent, t: s.t},
        Map.delete(effect, :kind)
      )

    s = %{s | branches: Map.put(s.branches, effect.repo, Enum.take(commits ++ [commit], -8))}

    if commit.outside,
      do:
        journal(
          s,
          nil,
          "#{effect.repo}@#{commit.branch} moved to #{commit.sha}. This commit is from outside the factory."
        ),
      else: s
  end

  defp effect(s, %{kind: :commit_state, shas: shas, state: state}) do
    branches =
      Map.new(s.branches, fn {repo, commits} ->
        {repo, Enum.map(commits, &if(&1.sha in shas, do: %{&1 | state: state}, else: &1))}
      end)

    %{s | branches: branches}
  end

  defp effect(s, %{kind: :record, type: type} = record) do
    with %{resource: resource} <- s.bp.types[type],
         do: upsert(resource, Map.take(record, [:id, :title, :state, :data]))

    if record[:event], do: journal(s, nil, record.event, record[:event_kind] || :info), else: s
  end

  defp effect(s, _unknown), do: s

  # An item of a stored type keeps one record in the Ash Resource of that type.
  defp store(s, item) do
    with %{resource: resource} <- s.bp.types[item.type] do
      upsert(resource, %{
        id: item.id,
        title: item.title,
        state: item.data[:state] || describe(s, item),
        data: item.data
      })
    end

    s
  end

  defp describe(s, item) do
    name = s.steps[item.node].name

    case item.phase do
      :done ->
        name

      :stopped ->
        "Stopped at #{name}"

      :waiting ->
        "Waits for a decision at #{name}"

      :work ->
        "In work at #{name}"

      :moving ->
        "Moves to #{name}"

      :ready ->
        if(s.steps[item.node].kind == :queue, do: "Waits in #{name}", else: "Complete at #{name}")
    end
  end

  defp upsert(resource, attrs) do
    case resource |> Ash.Changeset.for_create(:put, attrs) |> Ash.create() do
      {:ok, _record} ->
        :ok

      {:error, error} ->
        Logger.warning("store #{inspect(resource)} refused a record: #{Exception.message(error)}")
    end
  end

  defp clear_store(blueprint, part) do
    resource = blueprint.types[part.type].resource
    for record <- Ash.read!(resource), do: Ash.destroy!(record)
  rescue
    _ -> :ok
  end

  # ----------------------------------------------------------------- agents

  defp agent_call(s, agent_id, builder, payload) do
    module = Blueprint.part(s.bp, agent_id).module

    case Jido.AgentServer.call(member(s, agent_id), apply(module, builder, [payload]), 5_000) do
      {:ok, %{status: :committed}} -> :ok
      {:ok, %{status: status}} -> {:error, status}
      {:error, reason} -> {:error, reason}
    end
  end

  # Each `agent` part of the Blueprint is a topology member of the Factory
  # Agent. Jido starts the member. The runtime finds it by its member address.
  defp member(s, id) do
    with nil <- Process.get({:member, id}),
         %{} = part <- Blueprint.part(s.bp, id),
         pid when is_pid(pid) <- Jido.whereis_agent(s.jido, "#{s.name}/$topology/#{id}/1/initial"),
         :ok <- Jido.AgentServer.await_ready(pid) do
      Process.put({:member, id}, pid)

      if limit = part[:limit],
        do: Jido.AgentServer.call(pid, part.module.limit_signal!(%{limit: limit}), 5_000)

      pid
    else
      pid when is_pid(pid) -> pid
      _ -> nil
    end
  end

  defp control(s),
    do: %{
      paused: s.paused,
      speed: s.speed,
      gates: to_string(s.gates),
      revision: s.bp.revision,
      edits: s.edits
    }

  # ----------------------------------------------------------------- public

  defp measure(s) do
    samples = Enum.filter(s.samples, &(&1.t > s.edit_at)) |> Enum.take(8)
    span = min(60.0, s.t - s.edit_at)

    if length(samples) >= 2 do
      n = length(samples)
      rate = if span > 20, do: Enum.count(s.samples, &(&1.t > s.t - span)) / span * 60

      %{
        lead: Enum.sum(Enum.map(samples, & &1.lead)) / n,
        wait: Enum.sum(Enum.map(samples, & &1.wait)) / n,
        rate: rate
      }
    end
  end

  defp public(s) do
    pool = Enum.find(Map.values(s.flows), & &1[:admit])

    %{
      t: s.t,
      revision: s.bp.revision,
      paused: s.paused,
      speed: s.speed,
      gates: s.gates,
      wip: if(pool, do: wip(s, pool.id), else: 0),
      limit: if(pool, do: limit(s, pool), else: 0),
      pool: pool && pool.admit,
      slots: Map.new(s.steps, fn {id, step} -> {id, Blueprint.slots(step)} end),
      timing: s.profile.timing,
      counters: s.counters,
      sunk: s.sunk,
      items: s.items |> Map.values() |> Enum.sort_by(& &1.n) |> Enum.map(&view/1),
      branches: s.branches,
      journal: Enum.take(s.journal, 16),
      measure: measure(s),
      baseline: s.baseline,
      edits: s.edits
    }
  end

  defp broadcast(%{pubsub: nil}), do: :ok
  defp broadcast(s), do: Phoenix.PubSub.broadcast(s.pubsub, s.topic, {:factory, public(s)})
end
