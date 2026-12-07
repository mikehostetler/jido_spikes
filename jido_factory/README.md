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

`/game` shows a factory as a game, drawn with Phaser 3. The view is
isometric or top-down: the `V` key or the view button changes it. You walk an
avatar on the floor. To decide at a gate, to release a stop, or to submit
work at a source, you must stand at that part.

- **Pointer.** A click on a part or an item selects it and shows its records
  in the inspect panel. The avatar walks to it. A button in the panel walks
  the avatar to the part first, then sends the action. A designed factory
  takes submitted work at its source. The demo driver sends the items of the
  demo factory.
- **View.** The physics of the avatar stays in the flat grid. One projection
  function draws each part, item, and avatar in the selected view.

- **Players.** `Phoenix.Presence` holds the players of each floor. A player
  is a person in a browser or a Jido agent.
- **Channel.** `JidoFactoryWeb.FloorChannel` sends the Blueprint and its
  layout on join, then the floor state. A move is a broadcast.
- **Jido agent players.** `JidoFactory.Game.AgentPlayer` is the body: it has
  a presence record, it walks, and it obeys the same reach rule. A floor has
  two of them. The Reviewer decides at a gate, and its decision comes from
  one Signal to a `JidoFactory.Game.Reviewer` Agent. The Fixer releases a
  stop, and its answer comes from one Signal to a `JidoFactory.Game.Fixer`
  Agent. Each answer is a fixed rule, not a model. In the demo factory, a
  reject and a stop come again each sixth order, so the players always have
  work.
- **Sprites and palette.** `SPRITES` in `game.js` is the registry: one entry
  for each kind of signal, item, part, player, state, and boundary. The floor
  and the palette draw from it. A click on a palette row marks each thing of
  that kind on the floor and shows its details. To add a sprite, add an entry
  and return its key from `itemKind`, `nodeKind`, or `partKind`.
- **Rules.** `JidoFactory.Game` checks the position of the player, then sends
  the same Signal to the Factory Agent that the floor page sends.

The game sets the gates of its factory to manual. The agent player waits five
seconds before it walks to a gate, so that a person can act first.

Phaser is one vendored file: `priv/static/assets/vendor/phaser.min.js`,
version 3.80.1, from the jsDelivr npm mirror. The avatars and parts are
generated shapes. The game has no art files.

## The Hozen floor

`JidoFactory.Hozen` is Hozen's case loop as a Blueprint. It is a separate
factory, with its own game at `/game/<id>`. The stages and names come from
the Hozen source.

Hozen triages cases. It does not start an agent: it writes a prompt, and a
coding agent session takes the prompt through MCP. The work is done at the
repository. Then Hozen reads GitHub again, and only that evidence changes
the case. Most cases get no next step and stay open.

| Step on the floor | Hozen |
| --- | --- |
| Repository building | One `Portfolio.Repository`, `maintained` or `monitored` |
| Deliveries | `GitHubEvents.Receipt` with outcome `refresh` |
| Repository sync | `Portfolio.Sync` with `GitHub.Reader`, one repository at a time |
| Case reconciler | `Maintenance.CaseReconciler` opens a `Maintenance.Case` |
| Case triage | `Maintenance.CaseView` next step: a prompt, a typed action, or none |
| Next steps | `list_item_next_steps` (MCP) and the Daily review |
| Hand off | `read_item_next_step` by an agent session, or `CaseApproval` by the owner |
| Source binding | The head SHA of the prompt, `Maintenance.Authorization` |
| Work at repository | A coding agent session, or `Maintenance.Executor` |
| Evidence refresh | The GitHub webhook and `Portfolio.Sync` |
| Verify | `CaseReconciler.prove` writes a `CaseOutcome` with a proof code |
| Open, no next step | A `Maintenance.Case` that stays open |

- **Next steps.** A prompt goes to an agent session: repair a pull request
  with a failed check, or resolve an issue that needs a decision. A typed
  action goes to the owner: merge a green Dependabot pull request, or rerun
  the failed jobs of a workflow run. A security case, an issue within
  policy, and a monitored repository get no next step.
- **Security cases.** Hozen has no prompt for a security case, and these are
  most of the open cases. The catalog has a Security fix prompt station. The
  Planner proposes it when six cases have no next step.
- **Repositories.** Each repository is one source. Its signals come from its
  building. An approved action names that building in `data.at`, and a
  player must stand there to do the action. The Operator agent walks to the
  building. A monitored repository gets no recommendation and no write.
- **Sensors.** A repository building is a sensor into the Jido world. It
  reads data outside Jido and emits it into the flow as Signals. A beam joins
  the building and Repository sync while its data is read.
- **Portfolio.** `JidoFactory.Hozen.Portfolio` has 25 repositories in five
  districts. Each district is one zone with one color. The districts and the
  pipeline are composed into one Blueprint, and the map size follows the
  layout.
- **Enclosed factory.** The `enclosed` key of the factory info names one
  zone. Below zoom 0.62 that zone is one closed building with its counts and
  a status lamp, and its inner parts are not shown. A click on the building
  zooms in and opens it.
- **Many players.** The `agents` key of the factory info sets the agent
  players. The Hozen floor has one Reviewer, one Operator, three Coding agents,
  and one Fixer. The Coding agents divide the prompts by item ID. The agents are fixed
  rules; they use no model.
- **Mock data.** The deliveries are a fixed script in `JidoFactory.Hozen`.
  The floor calls no GitHub API and no model.

## The shared draft

Two or more players work on one Blueprint in the game. The floor of Hozen has
a draft; a floor gets one when its factory info has a `catalog`.

- **Revision rule.** `Jido.Factory.revise/2` publishes a Blueprint with new
  steps as the next revision. A new step gets `since:`. An item in work keeps
  the path of its revision and does not enter the new step. A revision cannot
  remove a step.
- **Draft.** `JidoFactory.Draft` holds the draft of one floor. Each edit is
  one operation on the channel: add, move, set, remove, hold, approve, note.
- **Build mode.** Press B. Pick a part from the catalog and click the floor.
  The part is a ghost: a proposal with the name of its owner. The line
  continues on the current revision. With a ghost selected, a click on the
  floor moves it.
- **Presence.** Each player sees what the other players have selected, and
  where a builder points. A selected ghost is held: another player cannot
  change it.
- **Review.** A second person approves a ghost. The approval publishes the
  next revision, and the floor of each player changes in place. A record
  keeps the proposer, the approver, the reason, and the last evidence.
- **Notes.** A player adds a note to a part or a ghost in the inspect panel.
  A part with a note has a yellow dot.
- **Variant.** "Start variant" runs the draft as a second factory with
  automatic gates. It gets the same script of Signals from the start, and its
  own store. It shows as a blue building beside the Hozen factory.
- **Evidence.** "Compare with current" runs the current Blueprint and the
  draft for 150 simulated seconds, each on a manual clock with the same
  Signals. The table shows the outputs, the stops for each station, and the
  items with a different result.
- **Planner.** `JidoFactory.Game.Planner` is a Jido Agent with a fixed rule
  and no model. After a stop at Authorize it adds a Source-state check ghost
  with its reason. It cannot publish: a person approves.
- **Save.** `saves/hozen.json` holds the published Blueprint, the ghosts, the
  notes, and the records. The floor starts from it. Delete the file to start
  from revision 1.

- **Recovery.** `JidoFactory.Boot` starts the factories. Each 3 seconds it
  starts a factory again if it is not alive. An open game then goes to the
  new factory, and the Hozen floor continues from its save. Errors also go to
  `log/error.log`.

Limits: a draft adds steps to the main flow only. It does not remove or
reorder steps. Signals do not go between the current factory and the variant.
The evidence run uses automatic gates, so a stop stays until the run ends.

## Sprites

`priv/sprites/build.mjs` makes the sprites from small voxel models and packs
them into `priv/static/assets/sprites/atlas.png`. Run it with
`node priv/sprites/build.mjs`. It needs no package and no art tool. To add a
sprite, add a model there, then name its frame in `ART` in `game.js`. The
isometric view shows the sprites. The top-down view shows flat shapes.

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
