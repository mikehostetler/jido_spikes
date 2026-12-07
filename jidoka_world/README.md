# Jidoka world

A prototype. It shows one Jidoka install as one world in a game-like view.
It is an exploration: it reads no Jidoka data, changes no Jidoka source, and
calls no model.

## Goal

A person opens one view and sees all of one Jidoka install: its Agents, the
Flow of each Agent, the Chat Rooms, the Realms, the Schedules, and the work
that moves between them. The Agents show as avatars that walk, so that a
person learns how the Agents work.

The view is a projection. Each change on the screen comes from one event. An
avatar walk is an animation between two events, and no work waits for a walk.

## Run

```bash
python3 -m http.server 4050 --bind 127.0.0.1
```

Open `http://localhost:4050`. Drag to move. Use the wheel to zoom. Click a
part to inspect it. Zoom in on a home to open it and see its Flow.

## World and Jidoka

| World | Jidoka | Notes |
| --- | --- | --- |
| World | One install | |
| Home | Agent Definition | The label shows the name and the revision. |
| Machines in a home | The steps of the Agent's Flow | The step names come from `Jidoka.Agents.Operator.Reasoning`. |
| Lamp on a home | State of the Agent Instance | Off: passivated. Grey: active, idle. Green: in a Turn. |
| Avatar | Agent Instance | It is inside the home when the instance is passivated. |
| Mailbox | Inbox | The number is the count of Inbox Items that wait. |
| Item | Inbox Item (one Turn) | It travels from its source to the mailbox. |
| Plaza | Chat Room | A message shows above the plaza. |
| Person | A user | Shows at a plaza when they post. |
| Work site | Realm | An avatar stands there when a tool uses the Realm. |
| Clock tower | Schedules | It pulses when a Schedule is due. |
| Gate | Operation Surfaces: MCP, A2A | Work from a machine client comes in here. |
| Path | Room membership or Realm binding | A link in the definitions, not an event. |

## What an avatar does

| Event | Avatar |
| --- | --- |
| `jido.agent_server.turn.start` | Takes the item from the mailbox and carries it for the full Turn |
| The source of the Turn is a Room | Walks to that plaza |
| `jido.ai.model.start` | Stands. Three dots turn above its head. |
| `jido.ai.model.stop` | The bar on the avatar grows: the tokens of this Turn |
| `jido.ai.tool.start` with a place | Walks to the Realm, the Room, or the gate. A cross turns at its side. |
| A tool review is requested, or a limit is exceeded | A red ring and a red mark. The lamp of the home is red. |
| `jido.agent_server.turn.settled` | A "done" or "blocked" mark, and it walks home |
| `jido.agent_server.lifecycle.stop` | Goes inside. The lamp goes off. |

## How to read the world

- **One accent color.** Amber is work in progress: an item, the active step,
  a lamp, a new file, a warm path. Red is blocked. All other parts are quiet.
- **Products.** A write to a Realm adds one amber sheet to its stack, and the
  label counts the files. The last message of a Room stays on its plaza.
- **Cost.** The bar on an avatar is the tokens of the Turn against a budget
  of 6000. The inspector shows tokens and cost for the Turn and for all Turns.
  The prices are mock.
- **Time.** An avatar leaves a trail of its last 40 seconds. A path and a
  plaza are bright after recent traffic. The bar at the bottom moves the
  world to a past time: the client starts from zero and applies the events up
  to that time. "Live" goes back to the newest time.
- **Layout.** A district is one Realm with the Agents that use it most.
  Agents with no Realm are in the Core district. A Room is in the district of
  its most active members. The layout comes from the links and the traffic
  of the script, and it does not move while the world runs.
- **Three levels.** World: homes, lamps, Inbox counts, traffic. District:
  avatars with their state, items, messages. Home: the Flow floor of the
  nearest home, and the other avatars are dim.
- **The Flow floor.** Three steps go in, the reasoning loop is a ring with
  the model call and the tool bench, and one step goes out. The item goes
  around the ring one time for each model call, and each lap leaves a mark.
- **Follow.** The camera stays on the selected Agent.

## Events

`sim.js` is the one source of events. A later adapter can replace it with the
stream of a real install, and the client does not change.

Real telemetry names (they exist in Jido or Jidoka today):

- `jido.agent_server.lifecycle.start`, `jido.agent_server.lifecycle.stop`
- `jido.agent_server.turn.start`, `jido.agent_server.turn.settled`
- `jido.action.start`
- `jido.ai.model.start`, `jido.ai.model.stop`
- `jido.ai.tool.start`, `jido.ai.tool.stop`
- `jido.ai.limit.exceeded`
- `jidoka.link.write.result`

Proposed names (made for this spike):

| Name | Real source to use |
| --- | --- |
| `jidoka.chat.message` | `JidokaLink.Signals.ChatChanged` |
| `jidoka.inbox.accepted` | The receipt of an Inbox Item |
| `jidoka.schedule.due` | The lease of one due occurrence |
| `jidoka.link.request` | A published operation call through MCP or A2A |
| `jido.ai.tool.review.requested`, `.decided` | The tool review of `Jido.AI.Reasoning.ReAct` |

The event fields `step` and `place` are assumptions. The real events must
carry, or let the adapter derive, the Flow step of an Action and the Room or
Realm that a tool call uses.

## Data

`world.json` is the world document. Only the Agent `operator`, its Flow, its
Actions, and the Plugin names come from the Jidoka source. The other Agents,
the Rooms, the Realms, and the Schedules are examples in the same shape.

## Not in this prototype

- No connection to a Jidoka install.
- No authoring. The view is read-only.
- No workflow object. Jidoka has none: two Agents are linked only through a
  Room.
- One avatar for each Agent. Many instances of one Agent have no design yet.
- The traffic for the layout comes from the mock script, not from a window
  of real events.
- The floor of a home is drawn for the reasoning Flow only. A different Flow
  needs a generated floor.
