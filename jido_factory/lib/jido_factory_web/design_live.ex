defmodule JidoFactoryWeb.DesignLive do
  @moduledoc """
  The factory designer. A person builds a draft from the catalog, sees the
  floor and the generated Blueprint while they edit, and starts the draft as
  a running Factory Agent.
  """
  use Phoenix.LiveView

  alias Jido.Blueprint
  alias Jido.Blueprint.{Lower, Render}
  alias JidoFactory.{Catalog, Factories, Workbench}

  @impl true
  def mount(_params, _session, socket) do
    socket =
      socket
      |> assign(
        draft: Workbench.new(),
        selected: nil,
        tab: "design",
        bp: nil,
        issues: [],
        error: nil,
        stations: Catalog.stations()
      )
      |> build()

    {:ok, socket}
  end

  # Makes the Blueprint value from the draft and sends it to the canvas.
  defp build(socket) do
    case Workbench.blueprint(socket.assigns.draft) do
      {:ok, blueprint} -> socket |> assign(bp: blueprint, issues: []) |> preview()
      {:error, issues} -> assign(socket, issues: issues)
    end
  end

  defp preview(%{assigns: %{bp: blueprint, draft: draft}} = socket) do
    if connected?(socket) do
      state = %{
        t: 0,
        revision: blueprint.revision,
        paused: true,
        speed: 1,
        wip: 0,
        limit: draft.limit || 0,
        pool: draft.limit && :lead,
        slots: Map.new(Blueprint.steps(blueprint), &{&1.id, Blueprint.slots(&1)}),
        counters: %{},
        sunk: %{},
        items: [],
        branches: %{}
      }

      socket
      |> push_event("floor:init", %{
        blueprint: Blueprint.to_map(blueprint),
        layout: Blueprint.Layout.build(blueprint)
      })
      |> push_event("floor:state", state)
    else
      socket
    end
  end

  defp change(socket, fun),
    do: {:noreply, socket |> assign(draft: fun.(socket.assigns.draft), error: nil) |> build()}

  @impl true
  def handle_event("ready", _params, socket), do: {:noreply, preview(socket)}

  def handle_event("rename", %{"name" => name}, socket),
    do: change(socket, &%{&1 | name: String.slice(name, 0, 40)})

  def handle_event("limit", %{"d" => d}, socket) do
    change(socket, fn draft ->
      case {draft.limit, String.to_integer(d)} do
        {nil, 1} -> %{draft | limit: 1}
        {1, -1} -> %{draft | limit: nil}
        {limit, d} when is_integer(limit) -> %{draft | limit: min(12, limit + d)}
        _ -> draft
      end
    end)
  end

  def handle_event("add", %{"kind" => kind} = params, socket) do
    what =
      case kind do
        "station" -> {:station, params["catalog"]}
        "queue" -> :queue
        "gate" -> :gate
      end

    case Workbench.add(socket.assigns.draft, what) do
      {:ok, draft} ->
        added = draft.steps |> Enum.at(-2) |> Map.fetch!(:id)

        {:noreply,
         socket
         |> assign(draft: draft, selected: added, error: nil)
         |> build()
         |> push_event("floor:select", %{type: "node", id: added})}

      {:error, reason} ->
        {:noreply, assign(socket, error: to_string(reason))}
    end
  end

  def handle_event("remove", %{"id" => id}, socket),
    do: change(socket, &Workbench.remove(&1, step_id(socket, id)))

  def handle_event("move", %{"id" => id, "d" => d}, socket),
    do: change(socket, &Workbench.move(&1, step_id(socket, id), String.to_integer(d)))

  def handle_event("slots", %{"id" => id, "d" => d}, socket) do
    change(
      socket,
      &Workbench.update(&1, step_id(socket, id), fn step ->
        %{step | slots: min(4, max(1, step.slots + String.to_integer(d)))}
      end)
    )
  end

  def handle_event("reject", %{"step" => id, "target" => target}, socket) do
    change(socket, fn draft ->
      Workbench.update(draft, step_id(socket, id), fn step ->
        case Enum.find(Workbench.rework_targets(draft, step.id), &(to_string(&1.id) == target)) do
          nil -> Map.delete(step, :on_reject)
          station -> Map.put(step, :on_reject, station.id)
        end
      end)
    end)
  end

  def handle_event("select", %{"type" => "node", "id" => id}, socket),
    do: {:noreply, assign(socket, selected: step_id(socket, id), tab: "design")}

  def handle_event("select", _params, socket), do: {:noreply, assign(socket, selected: nil)}

  def handle_event("pick", %{"id" => id}, socket) do
    {:noreply,
     socket
     |> assign(selected: step_id(socket, id))
     |> push_event("floor:select", %{type: "node", id: id})}
  end

  def handle_event("tab", %{"tab" => tab}, socket) when tab in ~w(design dsl flows data),
    do: {:noreply, assign(socket, tab: tab)}

  def handle_event("start", _params, socket) do
    with {:ok, blueprint} <- Workbench.blueprint(socket.assigns.draft),
         {:ok, id} <- Factories.start(blueprint, socket.assigns.draft.name) do
      {:noreply, push_navigate(socket, to: "/f/" <> id)}
    else
      {:error, reason} ->
        {:noreply,
         assign(socket,
           error: "The factory did not start: " <> String.slice(inspect(reason), 0, 200)
         )}
    end
  end

  # An ID from the browser is valid only if it is the ID of a step in the draft.
  defp step_id(socket, id),
    do: Enum.find_value(socket.assigns.draft.steps, &(to_string(&1.id) == id && &1.id))

  # ---------------------------------------------------------------- render

  @impl true
  def render(assigns) do
    ~H"""
    <header>
      <div>
        <h1>Design a factory</h1>
        <p class="note">
          <a href="/">Demo factory</a> · <a href="/design">Design a factory</a>
          <span :for={{id, info} <- Factories.list()} :if={!info.demo}> · <a href={"/f/" <> id}>{info.title}</a></span>
        </p>
        <p class="sub">
          Add parts from the catalog. The floor and the Blueprint follow each change. Then start the factory and submit work to it.
        </p>
      </div>
      <div class="controls">
        <div class="group" id="viewctl" phx-update="ignore">
          <span>View</span><button data-view="1">Isometric</button><button data-view="0" class="on">Top-down</button>
          <span>Lens</span><button data-lens="0" class="on">Factory</button><button data-lens="1">Jido</button>
        </div>
        <button class="primary" phx-click="start" disabled={@issues != [] or length(@draft.steps) < 3}>Start this factory</button>
      </div>
    </header>
    <main class="design">
      <section>
        <div id="floor" phx-hook="Floor" phx-update="ignore" data-ready="1">
          <canvas id="floor-canvas" aria-label="Factory floor preview"></canvas>
        </div>
        <div :if={@issues != []} class="issues" style="margin-top:8px">
          <b>The draft is not a valid Blueprint.</b>
          <div :for={issue <- @issues}>{issue}</div>
        </div>
        <p :if={@error} class="issues" style="margin-top:8px">{@error}</p>
        <p class="sub" style="margin-top:8px">
          Preview. Click a part on the floor to select it. Each station is an Action from a <code>Jido.Catalog</code>.
        </p>
      </section>
      <aside>
        <div class="group tabs">
          <button
            :for={
              {id, label} <- [
                {"design", "Design"},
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
        <div :if={@tab == "design"}>
          <h3>Factory</h3>
          <form id="factory-name" phx-change="rename" phx-submit="rename">
            <input type="text" name="name" value={@draft.name} autocomplete="off" phx-debounce="300" />
          </form>
          <dl>
            <dt>WIP limit</dt>
            <dd>
              <button class="ed" phx-click="limit" phx-value-d="-1">−</button><b class="edv">{@draft.limit ||
                "none"}</b><button class="ed" phx-click="limit" phx-value-d="1">+</button>
            </dd>
          </dl>
          <p class="sub" style="margin-top:6px">
            {if @draft.limit,
              do:
                "A Foreman Agent admits #{@draft.limit} #{if @draft.limit == 1, do: "item", else: "items"} at a time.",
              else: "No limit. The flow has no admission Agent."}
          </p>

          <h3>Steps</h3>
          <ol class="steps">
            <li
              :for={step <- @draft.steps}
              class={@selected == step.id && "sel"}
              phx-click="pick"
              phx-value-id={step.id}
            >
              <span><span class={"k #{step.kind}"}>{step.kind}</span>{step.name}{if step.kind in [
                                                                                      :station,
                                                                                      :gate
                                                                                    ] and
                                                                                      step.slots > 1,
                                                                                    do:
                                                                                      " ×#{step.slots}"}</span>
              <span :if={!step[:fixed]} class="tools">
                <button phx-click="move" phx-value-id={step.id} phx-value-d="-1" title="Move up">↑</button>
                <button phx-click="move" phx-value-id={step.id} phx-value-d="1" title="Move down">↓</button>
                <button phx-click="remove" phx-value-id={step.id} title="Remove">✕</button>
              </span>
            </li>
          </ol>

          <.step_options
            :if={@selected}
            step={Enum.find(@draft.steps, &(&1.id == @selected))}
            draft={@draft}
            bp={@bp}
          />

          <h3>Catalog: stations</h3>
          <div class="palette">
            <button
              :for={entry <- @stations}
              phx-click="add"
              phx-value-kind="station"
              phx-value-catalog={entry.id}
            >
              + {entry.name}<small>{entry.description}</small>
            </button>
          </div>
          <h3>Catalog: flow parts</h3>
          <div class="palette">
            <button phx-click="add" phx-value-kind="gate">+ Review gate<small>A person decides. A Durable wait holds the item.</small></button>
            <button phx-click="add" phx-value-kind="queue">+ Buffer queue<small>Items wait here for the next step.</small></button>
          </div>
        </div>
        <.code :if={@tab == "dsl" and @bp} lines={Render.dsl(@bp)} hit={@selected} />
        <.code :if={@tab == "flows" and @bp} lines={Lower.source(@bp)} hit={@selected} />
        <pre :if={@tab == "data" and @bp} class="code">{Blueprint.to_json(@bp)}</pre>
      </aside>
    </main>
    """
  end

  attr :step, :any, required: true
  attr :draft, :map, required: true
  attr :bp, :any, required: true

  defp step_options(%{step: nil} = assigns), do: ~H""

  defp step_options(assigns) do
    assigns =
      assign(assigns,
        targets: Workbench.rework_targets(assigns.draft, assigns.step.id),
        line: assigns.bp && Blueprint.step(assigns.bp, assigns.step.id)
      )

    ~H"""
    <h3>Selected: {@step.name}</h3>
    <dl>
      <dt :if={@step.kind in [:station, :gate]}>Slots</dt>
      <dd :if={@step.kind in [:station, :gate]}>
        <button class="ed" phx-click="slots" phx-value-id={@step.id} phx-value-d="-1">−</button><b class="edv">{@step.slots}</b><button
          class="ed"
          phx-click="slots"
          phx-value-id={@step.id}
          phx-value-d="1"
        >+</button>
      </dd>
      <dt :if={@step.kind == :station}>Jido.Action</dt>
      <dd :if={@step.kind == :station}>
        <code>{inspect(@step.action)}</code><br /><span class="sub">Catalog reference {@step.catalog}, version 1</span>
      </dd>
      <dt :if={@step.kind == :gate}>Durable wait</dt>
      <dd :if={@step.kind == :gate}><code>{@step.await}</code></dd>
      <dt :if={@step.kind == :gate}>On reject</dt>
      <dd :if={@step.kind == :gate}>
        <form id="reject-target" phx-change="reject">
          <input type="hidden" name="step" value={@step.id} />
          <select name="target">
            <option value="">Continue to the next step</option>
            <option
              :for={target <- @targets}
              value={target.id}
              selected={@step[:on_reject] == target.id}
            >
              Send back to {target.name}
            </option>
          </select>
        </form>
      </dd>
      <dt :if={@line}>Blueprint</dt>
      <dd :if={@line}><code>{Render.part(Map.drop(@line, [:flow, :zone]))}</code></dd>
    </dl>
    """
  end

  attr :lines, :list, required: true
  attr :hit, :any, default: nil

  defp code(assigns) do
    ~H"""
    <pre class="code"><%= for line <- @lines do %><span class={[line.id && line.id == @hit && "hit", String.starts_with?(String.trim_leading(line.text), "#") && "cm"]}>{if line.text == "", do: " ", else: line.text}</span>{"\n"}<% end %></pre>
    """
  end
end
