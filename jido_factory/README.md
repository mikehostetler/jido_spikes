# Jido Factory

A spike. One `Jido.Blueprint` runs as a `Jido.Factory`, and a Phoenix LiveView
page shows the factory floor. A Factory is a Jido Agent. You can watch, inspect, edit, and operate the
Factory on that page.

The stations are mock Actions. No station calls a model, GitHub, or Git.

## Run

```sh
mix setup
mix phx.server
```

Open [the demo floor](http://localhost:4040), or [design a factory](http://localhost:4040/design).
Set `PORT` to use another port.

```sh
mix test
```

## Parts

| Path | Content |
| --- | --- |
| `lib/jido/blueprint.ex` | The Blueprint value: validation, queries, edits, JSON |
| `lib/jido/blueprint/dsl.ex` | The module DSL: `use Jido.Blueprint` |
| `lib/jido/blueprint/layout.ex` | Derives the view data: belts, zones, queue directions, and rails |
| `lib/jido/blueprint/lower.ex` | Lowers a flow to `Jido.Flow` and a gate to a one-await Flow |
| `lib/jido/blueprint/render.ex` | Renders a Blueprint value as DSL source text |
| `lib/jido/factory.ex` | `use Jido.Factory`: a Jido Agent that runs one Blueprint, and its API |
| `lib/jido/factory/plugin.ex` | The Plugin that holds the profile, supervises the runtime, and admits commands |
| `lib/jido/factory/runtime.ex` | The supervised runtime: items, queues, slots, and time |
| `lib/jido/factory/agent.ex` | The base Factory Agent, for a Blueprint value that a person designs |
| `lib/jido/factory/driver.ex` | The default driver: people submit the work |
| `lib/jido_factory/factory.ex` | The demo Factory Agent |
| `lib/jido_factory/catalog.ex` | The `Jido.Catalog` of work stations |
| `lib/jido_factory/work.ex` | Work stations that do real work on text |
| `lib/jido_factory/workbench.ex` | The designer model: a draft becomes a Blueprint value |
| `lib/jido_factory_web/design_live.ex` | The design page |
| `lib/jido_factory/blueprints/software_factory.ex` | The demo Blueprint |
| `lib/jido_factory/stations.ex` | The mock station Actions |
| `lib/jido_factory/demo.ex` | The driver: mock sources, mock people, scenario triggers |
| `lib/jido_factory/stores.ex` | The stores: three Ash Resources on ETS |
| `lib/jido_factory/floor.ex` | The simulation profile: mock work times |
| `lib/jido_factory_web/floor_live.ex` | The page |
| `priv/static/assets/app.js` | The canvas client |

`lib/jido/` has no dependency on the demo. It is the part to extract.

## Layout

A Blueprint can hold a layout. It stores positions only:

```elixir
layout do
  place :ready, at: {10, 3}
  place :prepare, at: {12, 3}
end
```

- The section is optional, and it can be partial. An unplaced part gets an
  automatic position.
- `Jido.Blueprint.Layout.build/1` derives all other view data from the
  positions and the structure: belts with square corners, hand-off belts,
  queue directions, zone rectangles, the rework lane, and the branch rails.
- A `place` for an unknown part is a validation error.
- Layout is not behavior. `Jido.Blueprint.place/3` does not change the
  revision, and `Jido.Blueprint.same_behavior?/2` ignores layout.

## Design a factory

On the design page you add stations from the catalog, a review gate, and
buffer queues. The floor preview, the Blueprint DSL, and the lowered Flow
follow each change. **Start this factory** does three things:

1. `JidoFactory.Workbench.blueprint/1` makes a `Jido.Blueprint` value.
2. `Jido.Factory.define/2` makes a Jido Agent definition, as data. The
   Blueprint is in the plugin data as JSON, and the limit Agent is a topology
   member.
3. `Jido.Factory.start/3` starts that definition as an Agent.

On the floor of the new factory you submit text. Each station runs its Action
on that text: normalize, validate, redact, count, find keywords, and
checksum. The results are in an Ash store.

## BeamWeaver work orders

The app also starts BeamWeaver's work-order flow as a Blueprint. Open the
**BeamWeaver work orders** link in the page header.

The flow is the coding path of `BeamWeaver.Flows.WorkOrder`: open a checkout,
plan, implement, check, review, and deliver. The Foreman admits one order at a
time. Each station runs real `git` commands in a repository under
`tmp/beam_weaver/`:

| Station | Git work |
| --- | --- |
| Open checkout | `git status --porcelain`, `git rev-parse HEAD`, `git worktree add --detach` |
| Implement | Writes the file that the order names into the checkout |
| Check | `git add -A`, `git diff --cached --check`, `git commit` |
| Review | A person reads the patch. The Durable wait uses `beam_weaver.review.decided`. |
| Deliver | Checks the base revision, then `git merge --ff-only` |

The harness steps are local file work. BeamWeaver calls Claude Code or Codex
there. This app calls no model. The code is in `lib/jido_factory/beam_weaver.ex`
and `lib/jido_factory/beam_weaver/`.

## The floor game

`/game` shows a factory as a top-down game, drawn with Phaser 3. You walk an
avatar on the floor. To decide at a gate, or to release a stop, you must
stand at that part.

- **Players.** `Phoenix.Presence` holds the players of each floor. A player
  is a person in a browser or a Jido agent.
- **Channel.** `JidoFactoryWeb.FloorChannel` sends the Blueprint and its
  layout on join, then the floor state. A move is a broadcast.
- **Jido agent player.** `JidoFactory.Game.AgentPlayer` is the body: it has a
  presence record, it walks, and it obeys the same reach rule. Its decision
  comes from one Signal to a `JidoFactory.Game.Reviewer` Agent. The decision
  is a fixed rule, not a model.
- **Rules.** `JidoFactory.Game` checks the position of the player, then sends
  the same Signal to the Factory Agent that the floor page sends.

The game sets the gates of its factory to manual. The agent player waits five
seconds before it walks to a gate, so that a person can act first.

Phaser is one vendored file: `priv/static/assets/vendor/phaser.min.js`,
version 3.80.1, from the jsDelivr npm mirror. The avatars and parts are
generated shapes. The game has no art files.

## How a floor piece maps to Jido

| Floor piece | Jido |
| --- | --- |
| The Factory | A `Jido.Agent` with `Jido.Factory.Plugin`, started with `Jido.start_agent/3` |
| Operator command | A `factory.*` Signal to the Factory Agent, committed as one Turn |
| Blueprint `agent` part | A topology member of the Factory Agent |
| Station | `Jido.Action`, run through `Jido.Exec.run/3` |
| Gate | A one-await `Jido.Flow`, held by `Jido.Durable` until a Signal closes it |
| Limit and admission | A Signal to a topology member |
| Store | `Ash.Resource` |
| Flow | `Jido.Blueprint.Lower.flow/2` gives one `Jido.Flow` |

`Jido.Factory` follows the Holon pattern of `jido_praxis`: a specialized Agent
is a normal Agent definition with one Plugin that adds its profile. The
runtime is the supervised process of that Plugin.

The runtime runs one station at a time for each item, so that queues and
slots stay visible and editable. It does not run the lowered whole-line Flow.

## Dependencies

- `jido` is the local checkout at `../../jido_core/jido`.
- `jidoka` is the local checkout at `../../jidoka`. It is a full application
  that needs PostgreSQL at start, so this app loads its code with
  `runtime: false` and does not start it. This app does not call Jidoka yet.
- `config/config.exs` imports the Jidoka configuration, because Jidoka reads
  compile-time settings.
- There is no asset pipeline. `mix assets.copy` copies the prebuilt Phoenix
  client files from `deps/`.

## Limits

- All state is in memory. A restart clears the floor, the stores, and the
  Durable waits.
- Split, merge, rework, and the side exit of a gate are Factory rules. They
  have no form in the lowered `Jido.Flow` yet.
- An edit of a running factory applies at once. Only `slots`, `limit`, and the
  mock work time are editable there. The design page edits a draft before start.
- A designed factory has one flow and one item type. Its step IDs are new
  atoms, with a limit of 14 steps for each draft.
- All designed factories write to one Document store. Start one at a time.
- Sources and branches are mock data in `JidoFactory.Demo` and in the Factory.
