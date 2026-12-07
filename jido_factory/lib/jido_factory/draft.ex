defmodule JidoFactory.Draft do
  @moduledoc """
  The shared draft of one floor. Each player of the floor edits the same
  draft, and each edit is one operation.

  A ghost is a proposed step. It has an owner, a position, and the step that
  it follows. The factory continues on its current revision. A second person
  approves a ghost, and the approval publishes the next revision.

  The draft also holds the notes on parts, the evolution records, the variant
  factory, and the evidence of the last comparison. It keeps versions (the
  Blueprint), plans (the ghosts), and records separate.
  """
  use GenServer

  alias Jido.{Blueprint, Factory}
  alias JidoFactory.{Factories, Game, Saves}
  alias JidoFactoryWeb.Endpoint

  @max_ghosts 6
  @max_notes 20

  # ------------------------------------------------------------------ client

  def via(factory), do: {:via, Registry, {JidoFactory.Game.Registry, {factory, :draft}}}

  def child_spec(opts),
    do: %{
      id: {__MODULE__, opts[:factory]},
      start: {__MODULE__, :start_link, [opts]},
      restart: :transient
    }

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: via(opts[:factory]))

  @doc "Starts the draft of a floor, if it is not there."
  def open(factory) do
    case DynamicSupervisor.start_child(
           JidoFactory.Game.Supervisor,
           {__MODULE__, factory: factory}
         ) do
      {:ok, pid} -> {:ok, pid}
      {:error, {:already_started, pid}} -> {:ok, pid}
      other -> other
    end
  end

  @doc "The draft as view data, or nil when the floor has no draft."
  def public(factory), do: call(factory, :public, nil)

  @doc "Adds a ghost. `params` has `entry`, `x`, `y`, and optionally `after` and `reason`."
  def add(factory, player, params), do: call(factory, {:add, who(player), params})
  def move(factory, player, id, x, y), do: call(factory, {:move, who(player), id, x, y})
  def remove(factory, player, id), do: call(factory, {:remove, who(player), id})
  def set(factory, player, id, key, value), do: call(factory, {:set, who(player), id, key, value})

  @doc "Holds one ghost for a player. Another player cannot change a held ghost."
  def hold(factory, player, id), do: call(factory, {:hold, who(player), id})
  @doc "Releases the holds of a player."
  def drop(factory, player), do: call(factory, {:drop, who(player)}, :ok)

  @doc "Approves a ghost and publishes it. The approver is a person, and not the owner."
  def approve(factory, player, id), do: call(factory, {:approve, who(player), id})
  def note(factory, player, target, text), do: call(factory, {:note, who(player), target, text})

  @doc "Starts the draft as a second factory. It gets the same script of Signals."
  def variant(factory, player), do: call(factory, {:variant, who(player)})

  @doc """
  Runs the current Blueprint and the draft on the same Signals, each in a
  factory with a manual clock, and compares the results.
  """
  def evidence(factory, player, seconds \\ 150) do
    with %{current: current, draft: draft, info: info} = input <- call(factory, :evidence_input) do
      a = run(current, info, seconds)
      b = run(draft, info, seconds)
      call(factory, {:evidence, who(player), compare(a, b, seconds, input)})
    end
  end

  defp call(factory, request, default \\ {:error, :no_draft}) do
    GenServer.call(via(factory), request, 60_000)
  catch
    :exit, {:noproc, _} -> default
  end

  defp who(player), do: Map.take(player, [:id, :name, :kind])

  # ------------------------------------------------------------------ server

  @impl true
  def init(opts) do
    factory = opts[:factory]
    info = Factories.get(factory) || %{}
    saved = Saves.read(info[:save]) || %{}

    state = %{
      factory: factory,
      save: info[:save],
      catalog: info[:catalog] || [],
      ghosts: Enum.map(saved["ghosts"] || [], &ghost_from/1),
      notes: saved["notes"] || %{},
      records: saved["records"] || [],
      blueprint: saved["blueprint"],
      atoms: saved["atoms"] || [],
      n: saved["n"] || 0,
      variant: nil,
      evidence: nil,
      sent: 0
    }

    {:ok, state}
  end

  @impl true
  def handle_call(:public, _from, s), do: {:reply, view(s), s}

  def handle_call({:add, player, params}, _from, s) do
    entry = Enum.find(s.catalog, &(&1.id == to_string(params["entry"] || params[:entry])))
    x = params["x"] || params[:x]
    y = params["y"] || params[:y]

    cond do
      is_nil(entry) ->
        {:reply, {:error, :no_such_entry}, s}

      not (is_number(x) and is_number(y)) ->
        {:reply, {:error, :no_position}, s}

      length(s.ghosts) >= @max_ghosts ->
        {:reply, {:error, :draft_full}, s}

      true ->
        n = s.n + 1
        id = "#{String.replace(entry.id, "-", "_")}_#{n}"

        ghost =
          %{
            id: id,
            entry: entry.id,
            kind: to_string(entry.kind),
            name: entry.name,
            doc: entry.doc,
            x: snap(x),
            y: snap(y),
            owner: player.name,
            owner_id: player.id,
            owner_kind: player.kind,
            reason: clip(params["reason"] || params[:reason] || "", 240),
            slots: 1,
            hold: nil
          }
          |> link(s, params["after"] || params[:after])

        case check(s, [ghost]) do
          {:ok, _blueprint} ->
            s = %{s | n: n, ghosts: s.ghosts ++ [ghost], atoms: Enum.uniq([id | s.atoms])}
            announce(s, player, "#{player.name} proposed #{ghost.name} after #{ghost.after_name}")
            {:reply, {:ok, id}, changed(s)}

          {:error, issues} ->
            {:reply, {:error, issues}, s}
        end
    end
  end

  def handle_call({:move, player, id, x, y}, _from, s) when is_number(x) and is_number(y) do
    edit(s, player, id, fn ghost -> link(%{ghost | x: snap(x), y: snap(y)}, s, nil) end)
  end

  def handle_call({:set, player, id, "slots", value}, _from, s) when value in 1..4 do
    edit(s, player, id, fn ghost ->
      if ghost.kind == "queue", do: ghost, else: %{ghost | slots: value}
    end)
  end

  def handle_call({:set, _player, _id, _key, _value}, _from, s),
    do: {:reply, {:error, :not_an_option}, s}

  def handle_call({:remove, player, id}, _from, s) do
    with %{} = ghost <- find(s, id) || :no_such_ghost,
         :ok <- free(ghost, player) do
      announce(s, player, "#{player.name} removed the proposal #{ghost.name}")
      {:reply, :ok, changed(%{s | ghosts: Enum.reject(s.ghosts, &(&1.id == id))})}
    else
      reason -> {:reply, {:error, reason}, s}
    end
  end

  def handle_call({:hold, player, id}, _from, s) do
    case find(s, id) do
      nil ->
        {:reply, {:error, :no_such_ghost}, s}

      %{hold: %{id: other}} when other != player.id ->
        {:reply, {:error, :held}, s}

      _ghost ->
        ghosts =
          Enum.map(s.ghosts, fn ghost ->
            cond do
              ghost.id == id -> %{ghost | hold: Map.take(player, [:id, :name])}
              match?(%{id: _}, ghost.hold) and ghost.hold.id == player.id -> %{ghost | hold: nil}
              true -> ghost
            end
          end)

        {:reply, :ok, changed(%{s | ghosts: ghosts}, false)}
    end
  end

  def handle_call({:drop, player}, _from, s) do
    ghosts =
      Enum.map(s.ghosts, fn ghost ->
        if match?(%{id: _}, ghost.hold) and ghost.hold.id == player.id,
          do: %{ghost | hold: nil},
          else: ghost
      end)

    if ghosts == s.ghosts,
      do: {:reply, :ok, s},
      else: {:reply, :ok, changed(%{s | ghosts: ghosts}, false)}
  end

  def handle_call({:approve, player, id}, _from, s) do
    with %{} = ghost <- find(s, id) || :no_such_ghost,
         :ok <- if(player.kind == "human", do: :ok, else: :needs_a_person),
         :ok <- if(player.id == ghost.owner_id, do: :own_proposal, else: :ok),
         :ok <- free(ghost, player),
         {:ok, blueprint} <- check(s, [ghost]),
         :ok <- Factory.revise(s.factory, blueprint) do
      published = Factory.blueprint(s.factory)

      record = %{
        "revision" => published.revision,
        "part" => ghost.name,
        "after" => ghost.after_name,
        "proposed_by" => ghost.owner,
        "proposed_by_kind" => ghost.owner_kind,
        "approved_by" => player.name,
        "reason" => ghost.reason,
        "evidence" => s.evidence && Map.take(s.evidence, [:rows, :seconds]),
        "at" => DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.to_iso8601()
      }

      s = %{
        s
        | ghosts:
            s.ghosts |> Enum.reject(&(&1.id == id)) |> Enum.map(&link(&1, s, nil, published)),
          records: [record | s.records],
          blueprint: Blueprint.to_json(published),
          evidence: nil
      }

      Endpoint.broadcast(Game.topic(s.factory), "revised", %{
        revision: published.revision,
        blueprint: Blueprint.to_map(published),
        layout: Blueprint.Layout.build(published)
      })

      announce(
        s,
        player,
        "#{player.name} approved #{ghost.name} by #{ghost.owner}: revision #{published.revision} is published"
      )

      {:reply, {:ok, published.revision}, changed(s)}
    else
      {:error, reason} -> {:reply, {:error, reason}, s}
      reason -> {:reply, {:error, reason}, s}
    end
  end

  def handle_call({:note, player, target, text}, _from, s) do
    text = clip(text, 200)

    if text == "" or not is_binary(target) do
      {:reply, {:error, :empty_note}, s}
    else
      note = %{"by" => player.name, "kind" => player.kind, "text" => text}

      notes =
        Map.update(s.notes, target, [note], &Enum.take(&1 ++ [note], -@max_notes))

      {:reply, :ok, changed(%{s | notes: notes})}
    end
  end

  def handle_call({:variant, player}, _from, s) do
    info = Factories.get(s.factory)

    with {:ok, blueprint} <- check(s, s.ghosts),
         %{agent: agent} when not is_nil(agent) <- info || :no_agent do
      if s.variant, do: Factories.stop(s.variant.id)
      id = "#{s.factory}-variant-#{System.unique_integer([:positive])}"
      json = blueprint |> retype(info[:stores][:variant]) |> Blueprint.to_json()

      {:ok, ^id} =
        Factory.start(JidoFactory.Jido, agent,
          id: id,
          runtime: [blueprint_json: json, pubsub: JidoFactory.PubSub, topic: "factory:" <> id]
        )

      Factory.speed(id, 2)

      Factories.put(
        id,
        Map.merge(info, %{
          title: info.title <> " · variant",
          about: "The draft of #{info.title}, as a second factory on the same script of Signals.",
          agents: [],
          gates: :auto,
          catalog: nil,
          planner: nil,
          save: nil,
          variant_of: s.factory
        })
      )

      Phoenix.PubSub.subscribe(JidoFactory.PubSub, "factory:" <> id)

      variant = %{
        id: id,
        ghosts: Enum.map(s.ghosts, & &1.name),
        by: player.name,
        summary: %{in_work: 0, stops: 0, done: 0, t: 0}
      }

      announce(s, player, "#{player.name} started the draft as a variant factory")
      {:reply, {:ok, id}, changed(%{s | variant: variant}, false)}
    else
      {:error, reason} -> {:reply, {:error, reason}, s}
      reason -> {:reply, {:error, reason}, s}
    end
  end

  def handle_call(:evidence_input, _from, s) do
    case check(s, s.ghosts) do
      {:ok, draft} ->
        {:reply,
         %{
           current: Factory.blueprint(s.factory),
           draft: draft,
           info: Factories.get(s.factory),
           ghosts: Enum.map(s.ghosts, & &1.name)
         }, s}

      {:error, reason} ->
        {:reply, {:error, reason}, s}
    end
  end

  def handle_call({:evidence, player, evidence}, _from, s) do
    announce(s, player, "#{player.name} ran the evidence comparison")
    {:reply, {:ok, evidence}, changed(%{s | evidence: evidence}, false)}
  end

  # The variant publishes its state. The draft keeps a summary of it for the world view.
  @impl true
  def handle_info({:factory, snapshot}, %{variant: %{} = variant} = s) do
    live = Enum.reject(snapshot.items, &(&1.phase == :done))

    summary = %{
      in_work: length(live),
      stops: Enum.count(live, &stopped?/1),
      done: snapshot.counters |> Map.values() |> Enum.sum(),
      t: Float.round(snapshot.t * 1.0, 1)
    }

    s = %{s | variant: %{variant | summary: summary}}
    now = System.monotonic_time(:millisecond)

    if now - s.sent > 1000 do
      Endpoint.broadcast(Game.topic(s.factory), "draft", view(s))
      {:noreply, %{s | sent: now}}
    else
      {:noreply, s}
    end
  end

  def handle_info(_message, s), do: {:noreply, s}

  # ----------------------------------------------------------------- helpers

  defp edit(s, player, id, fun) do
    with %{} = ghost <- find(s, id) || :no_such_ghost,
         :ok <- free(ghost, player),
         changed_ghost = fun.(ghost),
         {:ok, _} <- check(s, [changed_ghost]) do
      ghosts = Enum.map(s.ghosts, &if(&1.id == id, do: changed_ghost, else: &1))
      {:reply, :ok, changed(%{s | ghosts: ghosts})}
    else
      {:error, reason} -> {:reply, {:error, reason}, s}
      reason -> {:reply, {:error, reason}, s}
    end
  end

  defp find(s, id), do: Enum.find(s.ghosts, &(&1.id == id))

  # A ghost that another player holds is not free.
  defp free(%{hold: %{id: holder}}, %{id: id}) when holder != id, do: :held
  defp free(_ghost, _player), do: :ok

  defp snap(v), do: Float.round(v * 2.0) / 2.0
  defp clip(text, n), do: text |> to_string() |> String.trim() |> String.slice(0, n)
  defp stopped?(item), do: item[:stopped] == true or item.phase == :stopped

  defp changed(s, save? \\ true) do
    Endpoint.broadcast(Game.topic(s.factory), "draft", view(s))
    if save?, do: save(s)
    s
  end

  defp save(s) do
    Saves.write(s.save, %{
      "blueprint" => s.blueprint,
      "ghosts" => Enum.map(s.ghosts, &Map.put(&1, :hold, nil)),
      "notes" => s.notes,
      "records" => s.records,
      "atoms" => s.atoms,
      "n" => s.n
    })
  end

  defp ghost_from(map) do
    keys =
      ~w(id entry kind name doc x y owner owner_id owner_kind reason slots after after_name before before_name)a

    Map.new(keys, &{&1, map[to_string(&1)]}) |> Map.put(:hold, nil)
  end

  defp announce(s, player, text),
    do: Endpoint.broadcast(Game.topic(s.factory), "event", %{text: text, kind: player.kind})

  defp view(s) do
    %{
      revision: Factory.blueprint(s.factory).revision,
      ghosts: s.ghosts,
      notes: s.notes,
      records: Enum.take(s.records, 8),
      evidence: s.evidence,
      variant: s.variant,
      saved: s.save
    }
  end

  # The main flow of the floor: a ghost goes into this flow.
  defp flow(blueprint), do: hd(Blueprint.flows(blueprint))

  # Sets the step that the ghost follows. With no named step, it is the path
  # segment nearest to the ghost.
  defp link(ghost, s, named, blueprint \\ nil) do
    blueprint = blueprint || Factory.blueprint(s.factory)
    path = Blueprint.path(flow(blueprint))
    at = Blueprint.Layout.build(blueprint).at
    pairs = Enum.zip(path, tl(path))

    {a, b} =
      Enum.find(pairs, fn {a, _b} -> named != nil and to_string(a) == to_string(named) end) ||
        Enum.min_by(pairs, fn {a, b} -> distance({ghost.x, ghost.y}, at[a], at[b]) end)

    Map.merge(ghost, %{
      after: to_string(a),
      after_name: Blueprint.step(blueprint, a).name,
      before: to_string(b),
      before_name: Blueprint.step(blueprint, b).name
    })
  end

  # The distance from a point to a segment.
  defp distance({px, py}, [ax, ay], [bx, by]) do
    {dx, dy} = {bx - ax, by - ay}
    len = dx * dx + dy * dy
    t = if len == 0, do: 0.0, else: max(0.0, min(1.0, ((px - ax) * dx + (py - ay) * dy) / len))
    :math.sqrt((px - ax - t * dx) ** 2 + (py - ay - t * dy) ** 2)
  end

  # The current Blueprint with the ghosts as steps. Returns `{:ok, blueprint}` or `{:error, issues}`.
  defp check(s, ghosts) do
    blueprint = Factory.blueprint(s.factory)
    flow_id = flow(blueprint).id

    blueprint =
      Enum.reduce(ghosts, blueprint, fn ghost, blueprint ->
        entry = Enum.find(s.catalog, &(&1.id == ghost.entry))
        # A step ID is an atom, because a Blueprint uses atoms. The count is
        # bounded: a draft has a ghost limit, and the names come from the catalog.
        id = String.to_atom(ghost.id)

        step =
          entry.step
          |> Map.merge(%{id: id, name: ghost.name, doc: entry.doc})
          |> then(
            &if(ghost.slots > 1 and &1.kind != :queue,
              do: Map.put(&1, :slots, ghost.slots),
              else: &1
            )
          )

        zones =
          for zone <- blueprint.zones do
            parts =
              for part <- zone.parts do
                if part.kind == :flow and part.id == flow_id do
                  index = Enum.find_index(part.steps, &(to_string(&1.id) == ghost.after)) || 0
                  %{part | steps: List.insert_at(part.steps, index + 1, step)}
                else
                  part
                end
              end

            %{zone | parts: parts}
          end

        %{blueprint | zones: zones, layout: Map.put(blueprint.layout, id, {ghost.x, ghost.y})}
      end)

    case Blueprint.validate(blueprint) do
      [] -> {:ok, blueprint}
      issues -> {:error, issues}
    end
  end

  # Gives each item type the store of a variant or of an evidence run.
  defp retype(blueprint, nil), do: blueprint

  defp retype(blueprint, stores) do
    types =
      Map.new(blueprint.types, fn {id, type} ->
        {id, if(stores[id], do: Map.put(type, :resource, stores[id]), else: type)}
      end)

    %{blueprint | types: types}
  end

  # ---------------------------------------------------------------- evidence

  # One run: a factory with a manual clock and automatic gates. It gets the script of the driver.
  defp run(blueprint, info, seconds) do
    id = "evidence-#{System.unique_integer([:positive])}"
    json = blueprint |> retype(info[:stores][:scratch]) |> Blueprint.to_json()

    {:ok, ^id} =
      Factory.start(JidoFactory.Jido, info.agent,
        id: id,
        runtime: [blueprint_json: json, clock: :manual]
      )

    seen =
      Enum.reduce(1..seconds, %{}, fn _, seen ->
        :ok = Factory.advance(id, 1)

        Enum.reduce(Factory.snapshot(id).items, seen, fn item, seen ->
          was = seen[item.id] || %{stops: []}

          stops =
            if stopped?(item), do: Enum.uniq([item.node | was.stops]), else: was.stops

          Map.put(seen, item.id, %{
            label: item.label || item.id,
            node: item.node,
            done: item.phase == :done,
            stops: stops
          })
        end)
      end)

    snapshot = Factory.snapshot(id)
    Factory.stop(id)
    name = fn node -> (Blueprint.step(blueprint, node) || %{name: to_string(node)}).name end

    %{
      counters: snapshot.counters,
      measure: snapshot.measure,
      sinks: for(%{kind: :sink} = step <- Blueprint.steps(blueprint), do: {step.id, step.name}),
      stops: seen |> Map.values() |> Enum.flat_map(& &1.stops) |> Enum.frequencies_by(name),
      items:
        Map.new(seen, fn {_id, item} ->
          outcome =
            if(item.done, do: name.(item.node), else: "in work at " <> name.(item.node)) <>
              Enum.map_join(item.stops, "", &(", stop at " <> name.(&1)))

          {item.label, outcome}
        end)
    }
  end

  defp compare(a, b, seconds, input) do
    lead = fn run -> run.measure && Float.round(run.measure.lead, 1) end

    rows =
      [%{metric: "Items", current: map_size(a.items), variant: map_size(b.items)}] ++
        for {id, name} <- a.sinks do
          %{metric: name, current: a.counters[id] || 0, variant: b.counters[id] || 0}
        end ++
        for station <- Enum.uniq(Map.keys(a.stops) ++ Map.keys(b.stops)) do
          %{
            metric: "WorkStops at " <> station,
            current: a.stops[station] || 0,
            variant: b.stops[station] || 0
          }
        end ++
        if(lead.(a) || lead.(b),
          do: [%{metric: "Lead time, s", current: lead.(a), variant: lead.(b)}],
          else: []
        )

    differs =
      for {label, outcome} <- Enum.sort(a.items), b.items[label] && b.items[label] != outcome do
        %{item: label, current: outcome, variant: b.items[label]}
      end

    %{
      seconds: seconds,
      base_revision: input.current.revision,
      ghosts: input.ghosts,
      rows: rows,
      differs: Enum.take(differs, 8)
    }
  end
end
