defmodule JidoFactoryWeb.FloorLive do
  @moduledoc """
  The factory floor. One page to watch, inspect, edit, and operate the Factory.

  The canvas is a client hook that draws the Blueprint and the item positions
  that this LiveView pushes. The side panel is server-rendered.
  """
  use Phoenix.LiveView

  alias Jido.{Blueprint, Factory}
  alias Jido.Blueprint.{Lower, Render}
  alias JidoFactory.{Demo, Factories, Stores}

  @state_keys [
    :t,
    :revision,
    :paused,
    :speed,
    :wip,
    :limit,
    :pool,
    :slots,
    :counters,
    :sunk,
    :items,
    :branches
  ]

  @impl true
  def mount(params, _session, socket) do
    # "/" is the demo factory. "/f/:id" is any running factory.
    id = params["id"] || Demo.factory()

    case Factories.get(id) do
      nil ->
        {:ok, push_navigate(socket, to: "/design")}

      info ->
        Process.put(:factory, id)
        if connected?(socket), do: Phoenix.PubSub.subscribe(JidoFactory.PubSub, "factory:" <> id)

        socket =
          socket
          |> assign(
            selected: nil,
            tab: "inspect",
            factory: id,
            info: info,
            demo: info.demo,
            notice: nil
          )
          |> load()

        {:ok, if(connected?(socket), do: socket |> push_init() |> push_state(), else: socket)}
    end
  end

  # The LiveView process shows one factory. Components read its ID from here.
  defp factory, do: Process.get(:factory)

  defp load(socket) do
    snapshot = Factory.snapshot(factory())

    assign(socket,
      snapshot: snapshot,
      bp: Factory.blueprint(factory()),
      bp_key: {snapshot.edits, snapshot.revision}
    )
  end

  defp push_init(socket),
    do:
      push_event(socket, "floor:init", %{
        blueprint: Blueprint.to_map(socket.assigns.bp),
        layout: Blueprint.Layout.build(socket.assigns.bp)
      })

  defp push_state(socket),
    do: push_event(socket, "floor:state", Map.take(socket.assigns.snapshot, @state_keys))

  @impl true
  def handle_info({:factory, snapshot}, socket) do
    socket = assign(socket, snapshot: snapshot)

    socket =
      if {snapshot.edits, snapshot.revision} == socket.assigns.bp_key,
        do: socket,
        else:
          socket
          |> assign(
            bp: Factory.blueprint(factory()),
            bp_key: {snapshot.edits, snapshot.revision}
          )
          |> push_init()

    {:noreply, push_state(socket)}
  end

  @impl true
  def handle_event("select", %{"type" => type, "id" => id}, socket) do
    selected =
      case type do
        "item" -> {:item, id}
        "commit" -> {:commit, id}
        "node" -> {:node, String.to_existing_atom(id)}
        "part" -> {:part, String.to_existing_atom(id)}
        _ -> nil
      end

    {:noreply, assign(socket, selected: selected)}
  end

  def handle_event("tab", %{"tab" => tab}, socket) when tab in ~w(inspect dsl flows data),
    do: {:noreply, assign(socket, tab: tab)}

  def handle_event("pause", _params, socket),
    do: act(socket, &Factory.pause(&1, not socket.assigns.snapshot.paused))

  def handle_event("speed", %{"v" => v}, socket),
    do: act(socket, &Factory.speed(&1, String.to_integer(v)))

  def handle_event("gates", %{"v" => v}, socket),
    do: act(socket, &Factory.gates(&1, String.to_existing_atom(v)))

  def handle_event("publish", _params, socket), do: act(socket, &Factory.publish/1)
  def handle_event("reset_edits", _params, socket), do: act(socket, &Factory.reset_edits/1)

  def handle_event("decide", %{"id" => id, "decision" => decision}, socket),
    do: act(socket, &Factory.decide(&1, id, %{decision: decision}))

  def handle_event("release", %{"id" => id}, socket), do: act(socket, &Factory.release(&1, id))

  def handle_event("trigger", %{"flag" => flag}, socket) when flag in ~w(andon reject split) do
    case Demo.trigger(String.to_existing_atom(flag)) do
      nil ->
        {:noreply, socket}

      id ->
        {:noreply,
         socket
         |> assign(selected: {:item, id})
         |> push_event("floor:select", %{type: "item", id: id})}
    end
  end

  def handle_event("edit", %{"key" => key, "id" => id, "d" => d}, socket) do
    id = String.to_existing_atom(id)
    d = String.to_integer(d)
    bp = socket.assigns.bp

    case key do
      "slots" ->
        act(socket, &Factory.edit(&1, id, :slots, Blueprint.slots(Blueprint.step(bp, id)) + d))

      "limit" ->
        act(socket, &Factory.edit(&1, id, :limit, Blueprint.part(bp, id).limit + d))

      "time" ->
        act(
          socket,
          &Factory.set_timing(&1, id, Map.get(socket.assigns.snapshot.timing, id, 3.0) + d * 0.5)
        )
    end
  end

  def handle_event("restart", _params, socket) do
    Phoenix.PubSub.unsubscribe(JidoFactory.PubSub, "factory:" <> factory())
    {:ok, id} = Demo.restart()
    Process.put(:factory, id)
    Phoenix.PubSub.subscribe(JidoFactory.PubSub, "factory:" <> id)

    {:noreply,
     socket
     |> assign(selected: nil, factory: id, info: Factories.get(id))
     |> load()
     |> push_init()
     |> push_state()}
  end

  def handle_event("stop", _params, socket) do
    Factories.stop(factory())
    {:noreply, push_navigate(socket, to: "/design")}
  end

  def handle_event("submit", %{"title" => title, "text" => text} = params, socket) do
    title =
      if String.trim(title) == "",
        do: text |> String.trim() |> String.split("\n") |> hd() |> String.slice(0, 48),
        else: title

    path = if params["path"], do: %{path: String.trim(params["path"])}, else: %{}
    result = submit(socket, title, Map.merge(%{text: text}, path))

    {:noreply,
     assign(socket,
       notice:
         if(result == :ok, do: "Submitted: #{title}", else: "The factory did not take the item")
     )}
  end

  def handle_event("samples", _params, socket) do
    samples =
      socket.assigns.info[:samples] ||
        for({title, text} <- samples(), do: %{title: title, text: text})

    for sample <- samples, do: submit(socket, sample.title, Map.delete(sample, :title))
    {:noreply, assign(socket, notice: "Submitted #{length(samples)} samples")}
  end

  def handle_event("discard", %{"id" => id}, socket), do: act(socket, &Factory.discard(&1, id))

  # A submit is one Signal to the Factory Agent at the first source of the Blueprint.
  defp submit(socket, title, data) do
    source = socket.assigns.bp |> Blueprint.parts() |> Enum.find(&(&1.kind == :source))

    Factory.submit(factory(), source.id, %{
      title: title,
      data: Map.merge(socket.assigns.info[:data] || %{}, data)
    })
  end

  defp samples do
    [
      {"Durable agents note",
       "  Jido   agents are durable.\n\n\n\nWrite to  ops@example.com for the durable agents guide.  "},
      {"Release checklist",
       "Run the tests. Update the changelog. Tag the release.\nAsk release@example.com and build@example.com before you publish the release."},
      {"Empty note", "    "},
      {"Factory idea",
       "A factory is a blueprint that runs. A blueprint has stations, gates, and queues. Each station is an action."}
    ]
  end

  defp act(socket, fun) do
    fun.(factory())
    {:noreply, socket}
  end

  # ---------------------------------------------------------------- render

  @impl true
  def render(assigns) do
    ~H"""
    <header>
      <div>
        <h1>{@info.title}</h1>
        <p class="note">
          <a href="/">Demo factory</a> · <a href="/design">Design a factory</a>
          <span :for={{id, info} <- Factories.list()} :if={!info.demo}> · <a href={"/f/" <> id}>{info.title}</a></span>
        </p>
        <p :if={@demo} class="sub">
          The stations of the demo are mock Actions: no model, no GitHub, no Git.
        </p>
        <p :if={!@demo} class="sub">
          {@info[:about] ||
            "A designed factory. Each station runs a real Action on the text that you submit."} It is a Jido Agent with the ID <code>{@factory}</code>.
        </p>
      </div>
      <div class="controls">
        <div class="group" id="viewctl" phx-update="ignore">
          <span>View</span><button data-view="1">Isometric</button><button data-view="0" class="on">Top-down</button>
          <span>Lens</span><button data-lens="0" class="on">Factory</button><button data-lens="1">Jido</button>
        </div>
        <div class="group">
          <span>Time</span>
          <button phx-click="pause" class={@snapshot.paused && "on"}>{if @snapshot.paused,
            do: "Resume",
            else: "Pause"}</button>
          <button
            :for={v <- [1, 2, 4]}
            phx-click="speed"
            phx-value-v={v}
            class={@snapshot.speed == v && "on"}
          >{v}×</button>
        </div>
        <div class="group">
          <span>Gates</span>
          <button phx-click="gates" phx-value-v="auto" class={@snapshot.gates == :auto && "on"}>Automatic</button>
          <button phx-click="gates" phx-value-v="manual" class={@snapshot.gates == :manual && "on"}>Manual</button>
        </div>
        <div :if={@demo} class="group">
          <span>Simulate</span>
          <button phx-click="trigger" phx-value-flag="andon">Andon stop</button>
          <button phx-click="trigger" phx-value-flag="reject">Reject review</button>
          <button phx-click="trigger" phx-value-flag="split">Split delivery</button>
        </div>
        <div class="group">
          <button :if={@demo} phx-click="publish" disabled={@snapshot.revision >= 4}>Publish revision 4</button>
          <button phx-click="reset_edits" disabled={@snapshot.edits == 0}>Reset edits</button>
          <button :if={@demo} phx-click="restart">Restart</button>
          <button :if={!@demo} phx-click="stop">Stop factory</button>
        </div>
      </div>
    </header>
    <main>
      <section>
        <div id="hud">
          <span :if={@demo} class="chip"><b>Triage queue</b> {count(@snapshot, :triageq)}</span>
          <span :if={@demo} class="chip"><b>Ready</b> {count(@snapshot, :ready)}</span>
          <span :if={!@demo} class="chip"><b>On the floor</b> {Enum.count(
            @snapshot.items,
            &(&1.phase != :done)
          )}</span>
          <span :if={@snapshot.pool} class="chip">
            <b>WIP</b> {@snapshot.wip}/{@snapshot.limit}
            <i
              :for={i <- 1..@snapshot.limit}
              class={[
                "pip",
                i <= @snapshot.wip && if(@snapshot.wip >= @snapshot.limit, do: "over", else: "full")
              ]}
            ></i>
          </span>
          <span class="chip"><b>Blueprint</b>
          <span class={if @snapshot.revision >= 4, do: "rev", else: ""}>revision {@snapshot.revision}</span></span>
          <span class="chip"><b>Open stops</b>
          <span class={stops(@snapshot) > 0 && "bad"}>{stops(@snapshot)}</span></span>
          <span class="chip"><b>Open gates</b> {Enum.count(@snapshot.items, &(&1.phase == :waiting))}</span>
          <span class="chip"><b>{if @demo, do: "Accepted", else: "Complete"}</b> {Map.get(
            @snapshot.counters,
            :done,
            0
          )}</span>
          <span class="chip">T+{clock(@snapshot.t)}</span>
          <span class="chip"><b>Accepted rate</b> {rate(@snapshot.measure)}{was(
            @snapshot.baseline,
            :rate
          )}</span>
          <span class="chip"><b>Lead time</b> {seconds(@snapshot.measure, :lead)}{was(
            @snapshot.baseline,
            :lead
          )}</span>
          <span class="chip"><b>Queue wait</b> {seconds(@snapshot.measure, :wait)}{was(
            @snapshot.baseline,
            :wait
          )}</span>
          <span :if={@snapshot.edits > 0} class="chip sim">{@snapshot.edits} blueprint {if @snapshot.edits ==
                                                                                             1,
                                                                                           do: "edit",
                                                                                           else:
                                                                                             "edits"}</span>
        </div>
        <div id="floor" phx-hook="Floor" phx-update="ignore">
          <canvas id="floor-canvas" aria-label="Factory floor"></canvas>
        </div>
        <div class="legend">
          <span><i class="sw round" style="background:#e8c547"></i>Idea or chat prompt</span>
          <span><i class="sw" style="background:#5b8def"></i>Draft plan</span>
          <span><i class="sw round" style="background:#8fb85a"></i>GitHub signal</span>
          <span><i class="sw" style="background:#d8894a"></i>Maintenance case</span>
          <span><i class="sw" style="background:#9dbdf0"></i>Order from a plan ticket</span>
          <span><i class="sw" style="background:#e0b064"></i>Order from a case</span>
          <span><i class="sw round" style="background:#a48bf0"></i>Gate waits for a decision</span>
          <span><i class="sw round" style="background:var(--bad)"></i>WorkStop (andon)</span>
          <span><i class="sw round" style="background:#4da3ff"></i>Commit delivered</span>
          <span><i class="sw round" style="background:var(--good)"></i>Commit verified</span>
          <span><i class="sw round" style="background:#6f7a8c"></i>Commit from outside</span>
        </div>
        <div class="legend" id="lens-legend" hidden phx-update="ignore">
          <span><b style="color:#dde3ee">Jido lens:</b></span>
          <span><i class="sw" style="background:#3fb5a5"></i>Station = Action</span>
          <span><i class="sw" style="background:#a48bf0"></i>Gate = Flow await (Durable wait)</span>
          <span><i class="sw" style="background:#5b9dff"></i>Belt in a zone = Flow</span>
          <span><i class="sw" style="background:#ff7eb6"></i>Dock and belt between zones = Signal</span>
          <span><i class="sw" style="background:#f0b23e"></i>Queue and limit = Agent state</span>
          <span><i class="sw" style="background:#62d08f"></i>Store = Ash Resource</span>
          <span><i class="sw" style="background:#9aa7ba"></i>Outside system = Connect</span>
        </div>
      </section>
      <aside>
        <div class="group tabs">
          <button
            :for={
              {id, label} <- [
                {"inspect", "Inspect"},
                {"dsl", "Blueprint DSL"},
                {"flows", "Lowered Flows"},
                {"data", "Data"}
              ]
            }
            phx-click="tab"
            phx-value-tab={id}
            class={@tab == id && "on"}
          >
            {label}
          </button>
        </div>
        <div id="panel">
          <.code :if={@tab == "dsl"} lines={Render.dsl(@bp)} hit={hit(@selected, @snapshot)} />
          <.code :if={@tab == "flows"} lines={Lower.source(@bp)} hit={hit(@selected, @snapshot)} />
          <div :if={@tab == "data"}>
            <p class="sub">
              The canonical data value. An edit changes this value, and the DSL lowers to it.
            </p>
            <pre class="code">{Blueprint.to_json(@bp)}</pre>
            <h3>Derived view data</h3>
            <p class="sub">
              The Blueprint stores positions only. <code>Jido.Blueprint.Layout</code>
              derives the belts, zones, queue directions, and rails.
            </p>
            <pre class="code">{Jason.encode!(Blueprint.Layout.build(@bp), pretty: true)}</pre>
          </div>
          <.inspect_panel
            :if={@tab == "inspect"}
            selected={@selected}
            snapshot={@snapshot}
            bp={@bp}
            demo={@demo}
            notice={@notice}
            info={@info}
          />
        </div>
      </aside>
    </main>
    """
  end

  attr :lines, :list, required: true
  attr :hit, :any, default: nil

  defp code(assigns) do
    ~H"""
    <pre class="code"><%= for line <- @lines do %><span class={[line.id && line.id == @hit && "hit", String.starts_with?(String.trim_leading(line.text), "#") && "cm"]}>{if line.text == "", do: " ", else: line.text}</span>{"\n"}<% end %></pre>
    """
  end

  attr :selected, :any, required: true
  attr :demo, :boolean, default: true
  attr :notice, :any, default: nil
  attr :info, :map, default: %{}
  attr :snapshot, :map, required: true
  attr :bp, :map, required: true

  defp inspect_panel(%{selected: {:item, id}} = assigns) do
    assigns = assign(assigns, item: Factory.item(factory(), id), id: id)

    ~H"""
    <div :if={is_nil(@item)}>
      <h2>{@id}</h2>
      <p class="sub">This item is not on the floor now. It ended, or it changed to another item.</p>
      <.records id={@id} />
    </div>
    <div :if={@item}>
      <h2>{type_name(@item.type)} {@item.id}</h2>
      <p>{@item.title}</p>
      <p class="sub">{state_text(@item, @bp)}</p>
      <dl>
        <dt>Label</dt>
        <dd>{@item.label || "None"}</dd>
        <dt>Jido</dt>
        <dd>{jido_text(@item, @bp)}</dd>
        <dt :if={@item.rev}>Revision</dt>
        <dd :if={@item.rev}>
          <span class={@item.rev >= 4 && "rev"}>Blueprint revision {@item.rev}</span>
          (recorded at admission)
        </dd>
        <dt :if={@item.data[:origin]}>Origin</dt>
        <dd :if={@item.data[:origin]}>{@item.data.origin}</dd>
        <dt :if={@item.data[:run]}>Run</dt>
        <dd :if={@item.data[:run]}>
          {@item.data.run}{if @item.data[:cand], do: ", candidate #{@item.data.cand}"}
        </dd>
        <dt :if={@item.data[:targets]}>Targets</dt>
        <dd :if={@item.data[:targets]}>
          <div :for={t <- @item.data.targets}>
            <span class="tag">{t.repo}@{t.ref}</span>
            <span class={target_class(t.state)}>{t.state}</span>
            <span :if={t[:sha]} class="sub">commit {t.sha}</span>
          </div>
        </dd>
        <dt :if={@item.data[:repo]}>Repository</dt>
        <dd :if={@item.data[:repo]}>{@item.data.repo}</dd>
        <dt :if={@item.data[:evidence]}>Evidence</dt>
        <dd :if={@item.data[:evidence]}>{@item.data.evidence}</dd>
        <dt :if={@item.data[:signals]}>Signals</dt>
        <dd :if={@item.data[:signals]}>
          <div :for={s <- @item.data.signals}><span class="tag">{s.id}</span>{s.text}</div>
        </dd>
      </dl>
      <div :if={@item.phase == :waiting} class="box gate">
        <b>Durable wait, open</b>
        <dl>
          <dt>Event</dt>
          <dd><code>{@item.gate.event}</code></dd>
          <dt>Execution</dt>
          <dd><code>{@item.gate.ref.id}</code></dd>
        </dl>
        <button
          :for={outcome <- @item.gate.outcomes}
          phx-click="decide"
          phx-value-id={@item.id}
          phx-value-decision={outcome}
        >{String.capitalize(outcome)}</button>
        <p :if={@snapshot.gates == :auto} class="sub" style="margin-top:6px">
          Gates are automatic. A mock person decides in a few seconds.
        </p>
      </div>
      <div :if={@item.stop} class="box stop">
        <b>WorkStop, open</b>
        <dl>
          <dt>Scope</dt>
          <dd>{@item.stop.scope}</dd>
          <dt>Reason</dt>
          <dd>{@item.stop.reason}</dd>
          <dt>Owner</dt>
          <dd>{@item.stop.owner}</dd>
          <dt>Release when</dt>
          <dd>{@item.stop.release}</dd>
          <dt>Open for</dt>
          <dd>{clock(@snapshot.t - @item.stop.since)}</dd>
        </dl>
        <button phx-click="release" phx-value-id={@item.id}>Release the stop</button>
      </div>
      <div :if={@item.stops != []}>
        <h3>Released stops (kept for Learning)</h3>
        <p :for={stop <- @item.stops} class="sub">
          {stop.scope}: {stop.reason}. Open {clock(stop.released - stop.since)}.
        </p>
      </div>
      <.plan_tree
        :if={@item.data[:tickets]}
        title={@item.title}
        data={@item.data}
        id={@item.id}
        me={nil}
      />
      <.records id={@item.data[:plan_id]} me={@item.data[:ticket_id]} />
      <.records id={@item.data[:case_id]} />
      <div :if={@item.data[:patch]}>
        <h3>Patch (git diff of the candidate)</h3>
        <pre class="code">{@item.data.patch}</pre>
      </div>
      <div :if={!@demo}>
        <h3>Data</h3>
        <dl>
          <%= for {key, value} <- Enum.sort(Map.drop(@item.data, [:patch])) do %>
            <dt>{key}</dt>
            <dd><code>{value_text(value)}</code></dd>
          <% end %>
        </dl>
        <button class="act" phx-click="discard" phx-value-id={@item.id}>Discard this item</button>
      </div>
      <h3>Journal for this item</h3>
      <.journal entries={@item.log} />
    </div>
    """
  end

  defp inspect_panel(%{selected: {:node, id}} = assigns) do
    step = Blueprint.step(assigns.bp, id)

    assigns =
      assign(assigns,
        step: step,
        here: Enum.filter(assigns.snapshot.items, &(&1.node == id and &1.phase != :done)),
        align: align(step, assigns.bp)
      )

    ~H"""
    <h2>{@step.name}</h2>
    <p class="sub">
      {zone_name(@bp, @step.zone)} · {kind_name(@step)}{if @step[:since],
        do: " · added in revision #{@step.since}"}
    </p>
    <p>{@step[:doc]}</p>
    <dl>
      <dt>Records</dt>
      <dd>{@step[:records]}</dd>
      <dt :if={@step[:by]}>Operator</dt>
      <dd :if={@step[:by]}>{@step[:operator] || String.capitalize(to_string(@step.by))}</dd>
      <dt :if={@step.kind in [:station, :gate]}>Slots</dt>
      <dd :if={@step.kind in [:station, :gate]}>
        {length(@here)} of {Blueprint.slots(@step)} in use
      </dd>
      <dt :if={@step.kind == :sink}>Count</dt>
      <dd :if={@step.kind == :sink}>{Map.get(@snapshot.counters, @step.id, 0)}</dd>
    </dl>
    <div :if={@step.kind in [:station, :gate]}>
      <h3>Edit</h3>
      <dl>
        <dt>Slots</dt>
        <dd><.stepper key="slots" id={@step.id} value={Blueprint.slots(@step)} /></dd>
        <dt>Mock work time</dt>
        <dd>
          <.stepper key="time" id={@step.id} value={"#{Map.get(@snapshot.timing, @step.id, 3.0)} s"} />
        </dd>
      </dl>
      <p class="sub" style="margin-top:6px">
        A change applies at once to the running Factory and to the code tabs. Work time is in the simulation profile, not in the Blueprint.
      </p>
    </div>
    <.alignment
      align={@align}
      line={Render.part(Map.drop(@step, [:flow, :zone, :doc, :records, :operator, :outcomes]))}
    />
    <h3>Items here</h3>
    <p :for={item <- @here}>
      <span class="tag">{item.id}</span><span class="sub">{state_text(item, @bp)}</span>
    </p>
    <p :if={@here == []} class="sub">None.</p>
    """
  end

  defp inspect_panel(%{selected: {:part, id}} = assigns) do
    part = Blueprint.part(assigns.bp, id)
    rows = if part.kind == :store, do: Stores.list(assigns.bp.types[part.type].resource), else: []
    assigns = assign(assigns, part: part, align: align(part, assigns.bp), rows: rows)

    ~H"""
    <h2>{@part.name}</h2>
    <p class="sub">{zone_name(@bp, @part.zone)} · {String.capitalize(to_string(@part.kind))}</p>
    <div :if={@part.kind == :agent}>
      <h3>Committed state of the Agent</h3>
      <dl>
        <%= for {key, value} <- agent_state(@part.id) do %>
          <dt>{key}</dt>
          <dd><code>{inspect(value)}</code></dd>
        <% end %>
        <dt>Owns</dt>
        <dd>{owned(@bp, @part.id)}</dd>
      </dl>
      <div :if={@part[:limit]}>
        <h3>Edit</h3>
        <dl>
          <dt>WIP limit</dt>
          <dd><.stepper key="limit" id={@part.id} value={@part.limit} /></dd>
        </dl>
      </div>
    </div>
    <div :if={@part.kind == :source}>
      <dl>
        <dt>Emits</dt>
        <dd>:{@part.emits}</dd>
        <dt>Fields</dt>
        <dd><code>{inspect(@bp.types[@part.emits][:fields])}</code></dd>
      </dl>
    </div>
    <div :if={@part.kind == :branch}>
      <h3>Commits</h3>
      <p :for={commit <- Enum.reverse(Map.get(@snapshot.branches, @part.repo, []))}>
        <span class="tag">{commit.sha}</span><span class="sub">{commit[:label] || "outside"} · {commit.state}</span>
      </p>
    </div>
    <.alignment align={@align} line={Render.part(Map.drop(@part, [:zone]))} />
    <div :if={@part.kind == :store}>
      <h3>Records ({length(@rows)})</h3>
      <p :for={row <- Enum.take(@rows, 12)}>
        <span class="tag">{row.id}</span>{row.title}<br /><span class="sub">{row.state}</span>
      </p>
      <p :if={@rows == []} class="sub">None.</p>
    </div>
    """
  end

  defp inspect_panel(%{selected: {:commit, sha}} = assigns) do
    commit =
      assigns.snapshot.branches |> Map.values() |> List.flatten() |> Enum.find(&(&1.sha == sha))

    assigns =
      assign(assigns,
        commit: commit,
        sha: sha,
        item: commit && commit[:item_id] && Factory.item(factory(), commit.item_id)
      )

    ~H"""
    <h2>Commit {@sha}</h2>
    <p :if={is_nil(@commit)} class="sub">This commit is not on the rail now.</p>
    <div :if={@commit}>
      <p>{@commit.msg}</p>
      <dl>
        <dt>Branch</dt>
        <dd>{@commit.repo}@{@commit.branch}</dd>
        <dt>Parent</dt>
        <dd>{@commit[:parent] || "Not shown"}</dd>
        <dt>State</dt>
        <dd class={@commit.state in ["verified", "accepted"] && "good"}>{@commit.state}</dd>
        <dt>Source</dt>
        <dd>
          {if @commit.outside,
            do: "Outside the factory",
            else: "Work order #{@commit.item_id} (#{@commit.label})"}
        </dd>
        <dt :if={!@commit.outside}>Receipt</dt>
        <dd :if={!@commit.outside}>Effect key {@commit.item_id}/{@commit.repo}/commit</dd>
      </dl>
      <div :if={@item}>
        <h3>Journal for the order</h3>
        <.journal entries={@item.log} />
      </div>
    </div>
    """
  end

  defp inspect_panel(%{demo: false} = assigns) do
    stores =
      for %{kind: :store} = part <- Blueprint.parts(assigns.bp),
          do: {part, Stores.list(assigns.bp.types[part.type].resource)}

    assigns = assign(assigns, stores: stores)

    ~H"""
    <h2>Submit work</h2>
    <p class="sub">
      Each item is one Signal to the Factory Agent. The stations then run their Actions on the text.
    </p>
    <form id="submit-work" phx-submit="submit" class="work">
      <input
        type="text"
        name="title"
        placeholder={if @info[:path_field], do: "Requested result", else: "Title (optional)"}
        autocomplete="off"
      />
      <input
        :if={@info[:path_field]}
        type="text"
        name="path"
        placeholder="File path in the repository, for example notes/idea.md"
        autocomplete="off"
      />
      <textarea
        name="text"
        rows="4"
        placeholder={if @info[:path_field], do: "File content", else: "Text to process"}
      ></textarea>
      <div>
        <button type="submit" class="act">Submit</button>
        <button type="button" class="act" phx-click="samples">Submit samples</button>
      </div>
    </form>
    <p :if={@notice} class="sub sim">{@notice}</p>
    <div :for={{part, rows} <- @stores}>
      <h3>{part.name} (Ash store, {length(rows)})</h3>
      <div :for={row <- Enum.take(rows, 8)} class="box">
        <span class="tag">{row.id}</span>{row.title}<br /><span class="sub">{row.state}</span>
        <dl :if={row.state in ["Complete", "Delivered"]}>
          <%= for {key, value} <- Enum.sort(Map.drop(row.data, [:text, :state, :patch, :repository, :checkout, :plan, :tree])) do %>
            <dt>{key}</dt>
            <dd><code>{value_text(value)}</code></dd>
          <% end %>
        </dl>
      </div>
      <p :if={rows == []} class="sub">None.</p>
    </div>
    <h3>Floor journal</h3>
    <.journal entries={@snapshot.journal} />
    """
  end

  defp inspect_panel(assigns) do
    cases = Stores.list(Stores.Case)
    assigns = assign(assigns, plans: Enum.take(Stores.list(Stores.Plan), 3), cases: cases)

    ~H"""
    <h2>Floor</h2>
    <p class="sub">
      Click an item, a station, a queue, a store, an agent, or a commit to see its records.
    </p>
    <h3>Plans (Ash store)</h3>
    <p :for={plan <- @plans}>
      <span class="tag">{plan.id}</span>{plan.title}<br /><span class="sub">{plan.state}</span>
    </p>
    <p :if={@plans == []} class="sub">None.</p>
    <h3>Maintenance cases (Ash store)</h3>
    <p class="sub">
      {count_state(@cases, "Open")} wait for triage · {count_state(@cases, "Repair")} in the factory · {count_state(
        @cases,
        "Closed. Verified"
      )} closed by verification · {Enum.count(@cases, &String.ends_with?(&1.state || "", "No order."))} with no order
    </p>
    <h3>Branches</h3>
    <p :for={{repo, commits} <- @snapshot.branches}>
      <span class="tag">{repo}@main</span><span class="sub">HEAD {List.last(commits).sha}</span>
    </p>
    <h3>Floor journal</h3>
    <.journal entries={@snapshot.journal} />
    """
  end

  # ------------------------------------------------------------ components

  attr :key, :string, required: true
  attr :id, :atom, required: true
  attr :value, :any, required: true

  defp stepper(assigns) do
    ~H"""
    <button class="ed" phx-click="edit" phx-value-key={@key} phx-value-id={@id} phx-value-d="-1">−</button><b class="edv">{@value}</b><button
      class="ed"
      phx-click="edit"
      phx-value-key={@key}
      phx-value-id={@id}
      phx-value-d="1"
    >+</button>
    """
  end

  attr :align, :any, required: true
  attr :line, :string, required: true

  defp alignment(assigns) do
    ~H"""
    <h3>Jido alignment</h3>
    <dl>
      <dt>Primitive</dt>
      <dd>{elem(@align, 0)}</dd>
      <dt>Reference</dt>
      <dd><code>{elem(@align, 1)}</code></dd>
      <dt>Blueprint</dt>
      <dd><code>{@line}</code></dd>
    </dl>
    <p class="sub" style="margin-top:6px">{elem(@align, 2)}</p>
    """
  end

  attr :entries, :list, required: true

  defp journal(assigns) do
    ~H"""
    <ol class="j">
      <li :for={entry <- @entries}>
        <time>{clock(entry.t)}</time><span class={to_string(entry.kind)}>{entry.text}</span>
      </li>
    </ol>
    """
  end

  attr :id, :any, default: nil
  attr :me, :any, default: nil

  # The stored record that an item came from: a plan or a maintenance case.
  defp records(%{id: "PLAN-" <> _} = assigns) do
    assigns = assign(assigns, plan: Stores.fetch(Stores.Plan, assigns.id))

    ~H"""
    <.plan_tree :if={@plan} title={@plan.title} data={@plan.data} id={@plan.id} me={@me} />
    """
  end

  defp records(%{id: "MC-" <> _} = assigns) do
    assigns = assign(assigns, record: Stores.fetch(Stores.Case, assigns.id))

    ~H"""
    <div :if={@record}>
      <h3>Maintenance case (Ash store)</h3>
      <dl>
        <dt>Case</dt>
        <dd>{@record.id} · {@record.title}</dd>
        <dt>State</dt>
        <dd>{@record.state}</dd>
        <dt>Evidence</dt>
        <dd>{@record.data[:evidence]}</dd>
        <dt>Signals</dt>
        <dd>
          <div :for={s <- @record.data[:signals] || []}><span class="tag">{s.id}</span>{s.text}</div>
        </dd>
      </dl>
    </div>
    """
  end

  defp records(assigns), do: ~H""

  attr :id, :string, required: true
  attr :title, :string, required: true
  attr :data, :map, required: true
  attr :me, :any, default: nil

  defp plan_tree(assigns) do
    ~H"""
    <h3>Plan hierarchy (Ash store)</h3>
    <ul class="tree">
      <li>
        {@id}{if @data[:rev], do: " · PlanRevision #{@data.rev}"}
        <span class="st">{@data[:source]}: {@data[:text]}</span>
        <ul>
          <li>
            Epic: {@title}
            <ul>
              <li :for={ticket <- @data[:tickets] || []} class={ticket.id == @me && "me"}>
                <span class="tag">{ticket.id}</span>{ticket.title}<span class="st">{ticket.state}</span>
              </li>
            </ul>
          </li>
        </ul>
      </li>
    </ul>
    """
  end

  # --------------------------------------------------------------- helpers

  defp value_text(value) when is_binary(value),
    do: if(String.length(value) > 240, do: String.slice(value, 0, 240) <> "…", else: value)

  defp value_text(value), do: inspect(value)

  defp count(snapshot, node), do: Enum.count(snapshot.items, &(&1.node == node))
  defp stops(snapshot), do: Enum.count(snapshot.items, & &1.stopped)

  defp count_state(records, prefix),
    do: Enum.count(records, &String.starts_with?(&1.state || "", prefix))

  defp clock(t) do
    s = max(trunc(t), 0)
    "#{div(s, 60)}:#{String.pad_leading(to_string(rem(s, 60)), 2, "0")}"
  end

  defp seconds(nil, _key), do: "measuring"
  defp seconds(measure, key), do: "#{round(measure[key])} s"
  defp rate(%{rate: rate}) when is_number(rate), do: "#{Float.round(rate * 1.0, 1)} / min"
  defp rate(_), do: "measuring"
  defp was(nil, _key), do: ""

  defp was(%{rate: rate}, :rate) when is_number(rate),
    do: " (before the edit: #{Float.round(rate * 1.0, 1)})"

  defp was(_baseline, :rate), do: ""
  defp was(baseline, key), do: " (before the edit: #{round(baseline[key])} s)"

  defp hit({kind, id}, _snapshot) when kind in [:node, :part], do: id
  defp hit({:item, id}, snapshot), do: Enum.find_value(snapshot.items, &(&1.id == id && &1.node))
  defp hit(_selected, _snapshot), do: nil

  defp type_name(type),
    do:
      %{idea: "Idea", plan: "Plan", signal: "Signal", case: "MaintenanceCase", order: "WorkOrder"}[
        type
      ] || to_string(type)

  defp zone_name(bp, id), do: Enum.find(bp.zones, &(&1.id == id)).name
  defp kind_name(%{effect: true}), do: "Delivery station"

  defp kind_name(%{kind: kind}),
    do: %{queue: "Queue", station: "Station", gate: "Decision gate", sink: "Output"}[kind]

  defp target_class("stopped"), do: "bad"
  defp target_class("pending"), do: ""
  defp target_class(_), do: "good"

  defp state_text(item, bp) do
    name = Blueprint.step(bp, item.node).name
    wait = if item[:wait], do: ". Waits for #{item.wait}", else: ""

    case item.phase do
      :done ->
        name

      :stopped ->
        "Stopped at #{name} (andon)"

      :waiting ->
        "Waits for a decision at #{name}"

      :moving ->
        "Moves to #{name}"

      :work ->
        "In work at #{name}"

      :ready ->
        if(Blueprint.step(bp, item.node).kind == :queue,
          do: "Waits in #{name}#{wait}",
          else: "Complete at #{name}#{wait}"
        )
    end
  end

  defp jido_text(%{phase: :waiting} = item, _bp),
    do: "A Durable execution waits for the Signal #{item.gate.event}"

  defp jido_text(%{phase: :work} = item, bp),
    do:
      "Jido.Exec runs #{inspect(Blueprint.step(bp, item.node)[:action])} when the work time ends"

  defp jido_text(item, _bp), do: "An item in flow :#{item.flow}"

  defp agent_state(id) do
    case Factory.agent_state(factory(), id) do
      {:ok, state} -> state
      _ -> %{}
    end
  end

  defp owned(bp, id),
    do:
      bp
      |> Blueprint.steps()
      |> Enum.filter(&(&1[:owner] == id))
      |> Enum.map_join(", ", & &1.name)

  defp align(%{kind: :station} = p, _bp),
    do:
      {"Jido.Action", inspect(p.action),
       "One Flow step. The Factory runs it through Jido.Exec when the work time ends."}

  defp align(%{kind: :gate} = p, _bp),
    do:
      {"Jido.Flow await", inspect(p.await),
       "A Jido.Durable wait with no process. A Signal of this type closes it." <>
         if(p[:then], do: " Then Jido.Exec runs #{inspect(p.then)}.", else: "")}

  defp align(%{kind: :queue} = p, _bp),
    do:
      {"Agent state", inspect(p[:owner]),
       "The owner Agent holds the queue. A flow with admit: asks its Agent before an item leaves the first queue."}

  defp align(%{kind: :sink} = p, _bp),
    do: {"Flow output", inspect(p.flow), "The item ends here. A place in the limit is released."}

  defp align(%{kind: :source} = p, _bp),
    do:
      {"Jido.Signal", inspect(p.signal),
       if(p[:connect],
         do: "Observed through #{inspect(p.connect)}. The demo uses a mock source.",
         else: "Sent by a person or a chat client. The demo uses a mock source."
       )}

  defp align(%{kind: :store} = p, bp),
    do:
      {"Ash.Resource", inspect(bp.types[p.type].resource),
       "Holds the records of the :#{p.type} item type. The Factory writes one record for each item change."}

  defp align(%{kind: :agent} = p, _bp),
    do:
      {"Jido.Agent", inspect(p.module),
       "A running AgentServer. Routes: #{Enum.join(p.routes, ", ")}."}

  defp align(%{kind: :branch} = p, _bp),
    do:
      {"Jido.Connect", inspect(p.connect),
       "An outside system. The demo holds mock commits and does not call Git."}
end
