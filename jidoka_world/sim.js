// The event script of the prototype. It is mock data.
//
// The world is a projection of an event stream. This file is the one source of
// events. A later adapter can replace it with the real stream of one Jidoka
// install, and the client does not change.
//
// Event names:
//   real      a telemetry event that exists in Jido or Jidoka today
//   proposed  a name that this spike made. `from` names the real source.
(function () {
  const REAL = new Set([
    'jido.agent_server.lifecycle.start', 'jido.agent_server.lifecycle.stop',
    'jido.agent_server.turn.start', 'jido.agent_server.turn.settled',
    'jido.action.start', 'jido.ai.model.start', 'jido.ai.model.stop',
    'jido.ai.tool.start', 'jido.ai.tool.stop', 'jido.ai.limit.exceeded',
    'jidoka.link.write.result',
  ]);
  // Mock prices for one million tokens.
  const PRICE = { 'claude-sonnet': 9, 'claude-haiku': 2.4 };

  // One Turn of a reasoning Flow, as events with a time offset in seconds.
  function turn(at, agent, item, source, work) {
    const out = [];
    let t = at;
    const push = (dt, name, data) => { t += dt; out.push({ t, name, agent, item, ...data }); };
    push(0, 'jido.agent_server.turn.start', { source });
    for (const step of ['start_request', 'input_guard', 'initialize']) push(0.5, 'jido.action.start', { step });
    let status = 'ok';
    for (const w of work) {
      if (w.think) {
        const tokens = w.tokens || 900;
        push(0.8, 'jido.ai.model.start', { model: w.think, step: 'loop' });
        push(w.for || 2.2, 'jido.ai.model.stop', { tokens, cost: tokens / 1e6 * PRICE[w.think] });
        // A limit of the request is exceeded. The Turn ends as blocked.
        if (w.limit) { push(0.4, 'jido.ai.limit.exceeded', { limit: w.limit }); status = 'blocked'; break; }
      } else {
        // A tool that needs a review waits for the decision of a person.
        if (w.review) {
          push(0.6, 'jido.ai.tool.review.requested', { tool: w.tool });
          push(w.review, 'jido.ai.tool.review.decided', { tool: w.tool, decision: 'approved', by: 'Owner' });
        }
        push(0.6, 'jido.ai.tool.start', { tool: w.tool, place: w.place || null });
        if (w.write) push((w.for || 2.6) - 0.3, 'jidoka.link.write.result', { operation: w.write, status: 'ok', path: w.path || null, place: w.place });
        if (w.say) push(w.write ? 0.1 : (w.for || 2.6) - 0.2, 'jidoka.chat.message', { room: w.place.id, by: agent, kind: 'agent', text: w.say });
        push(w.write || w.say ? 0.2 : (w.for || 2.6), 'jido.ai.tool.stop', { tool: w.tool });
      }
    }
    push(0.6, 'jido.action.start', { step: 'continuation' });
    push(0.6, 'jido.agent_server.turn.settled', { status });
    return out;
  }

  const room = (id) => ({ kind: 'room', id });
  const realm = (id) => ({ kind: 'realm', id });
  const edge = (id) => ({ kind: 'surface', id });

  function script() {
    const e = [];
    const add = (...lists) => lists.forEach((l) => e.push(...(Array.isArray(l) ? l : [l])));

    // 1. The owner sends a message to the Operator in the private chat.
    add({ t: 1, name: 'jidoka.chat.message', room: 'dm-owner', by: 'Owner', kind: 'person', text: 'Which cases need me today?' });
    add({ t: 1.6, name: 'jidoka.inbox.accepted', agent: 'operator', item: 'T-1', source: room('dm-owner') });
    add(turn(3, 'operator', 'T-1', room('dm-owner'), [
      { think: 'claude-sonnet' },
      { tool: 'recall_note', for: 1.4 },
      { tool: 'inspect_system', for: 1.6 },
      { think: 'claude-sonnet', for: 1.8 },
      { tool: 'post_message', place: room('dm-owner'), write: 'chat.post_message', say: 'Two cases need a decision. Triage has the list.' },
    ]));

    // 2. A Schedule sends a Signal to the Triage Agent. It reads a Realm and posts in a Room.
    add({ t: 6, name: 'jidoka.schedule.due', agent: 'triage', schedule: 'weekday-triage', signal: 'triage.cases.review' });
    add({ t: 6.5, name: 'jidoka.inbox.accepted', agent: 'triage', item: 'T-2', source: { kind: 'schedule', id: 'weekday-triage' } });
    add(turn(8, 'triage', 'T-2', { kind: 'schedule', id: 'weekday-triage' }, [
      { think: 'claude-sonnet' },
      { tool: 'list_files', place: realm('hozen'), for: 2.4 },
      { tool: 'read_file', place: realm('hozen'), for: 3.4 },
      { think: 'claude-sonnet', for: 2.0 },
      { tool: 'post_message', place: room('maintenance'), write: 'chat.post_message', say: 'jido#422 needs a decision. req_llm#407 has a failed check.' },
    ]));

    // 3. The message of Triage in the Room starts a Turn of the Operator. A Room links two Agents.
    add({ t: 27.5, name: 'jidoka.inbox.accepted', agent: 'operator', item: 'T-3', source: room('maintenance') });
    add(turn(28.5, 'operator', 'T-3', room('maintenance'), [
      { think: 'claude-sonnet', for: 1.8 },
      { tool: 'read_history', place: room('maintenance'), for: 1.6 },
      { tool: 'run_inventory_lua', review: 3.6, for: 1.6 },
      { tool: 'remember_note', for: 1.2 },
      { tool: 'post_message', place: room('maintenance'), write: 'chat.post_message', say: 'Noted. I will tell the owner.' },
    ]));

    // 4. A machine client calls through MCP. The Researcher goes outside, then writes to a Realm.
    add({ t: 12, name: 'jidoka.link.request', surface: 'mcp', agent: 'researcher', operation: 'agents.send_message' });
    add({ t: 12.6, name: 'jidoka.inbox.accepted', agent: 'researcher', item: 'T-4', source: edge('mcp') });
    add(turn(14.5, 'researcher', 'T-4', edge('mcp'), [
      { think: 'claude-haiku', for: 1.6 },
      { tool: 'open_page', place: edge('mcp'), for: 3.6 },
      { think: 'claude-haiku', for: 1.6 },
      { tool: 'write_file', place: realm('notes'), write: 'realm.write_file', path: 'scxml-parallel.md', for: 3.0 },
      { tool: 'post_message', place: room('research'), write: 'chat.post_message', say: 'Notes saved: SCXML parallel regions.' },
    ]));

    // 5. A passivated Agent is restored by its Schedule. Two Agents then work at one Realm.
    add({ t: 10, name: 'jidoka.schedule.due', agent: 'release-notes', schedule: 'weekly-notes', signal: 'release.notes.draft' });
    add({ t: 10.5, name: 'jidoka.inbox.accepted', agent: 'release-notes', item: 'T-5', source: { kind: 'schedule', id: 'weekly-notes' } });
    add({ t: 11.5, name: 'jido.agent_server.lifecycle.start', agent: 'release-notes' });
    add(turn(12.5, 'release-notes', 'T-5', { kind: 'schedule', id: 'weekly-notes' }, [
      { think: 'claude-haiku', for: 1.4 },
      { tool: 'read_file', place: realm('hozen'), for: 4.6 },
      { think: 'claude-haiku', for: 1.8 },
      { tool: 'write_file', place: realm('notes'), write: 'realm.write_file', path: 'release-notes-draft.md', for: 2.8 },
      { tool: 'post_message', place: room('research'), write: 'chat.post_message', say: 'Draft of the release notes is in the notes Realm.' },
    ]));
    add({ t: 38, name: 'jido.agent_server.lifecycle.stop', agent: 'release-notes' });

    // 6. Two messages arrive for one Agent. The second waits in the Inbox.
    add({ t: 40, name: 'jidoka.chat.message', room: 'research', by: 'Owner', kind: 'person', text: 'Compare Flow wait with a Durable await.' });
    add({ t: 40.5, name: 'jidoka.inbox.accepted', agent: 'researcher', item: 'T-6', source: room('research') });
    add({ t: 41.5, name: 'jidoka.chat.message', room: 'research', by: 'Owner', kind: 'person', text: 'Also list the open questions.' });
    add({ t: 42, name: 'jidoka.inbox.accepted', agent: 'researcher', item: 'T-7', source: room('research') });
    add(turn(42.5, 'researcher', 'T-6', room('research'), [
      { think: 'claude-haiku', for: 2.4 },
      { tool: 'post_message', place: room('research'), write: 'chat.post_message', say: 'A Flow wait matches a Signal. I did not find a deadline.' },
    ]));
    add(turn(52.5, 'researcher', 'T-7', room('research'), [
      { think: 'claude-haiku', for: 2.0, tokens: 2600 },
      { tool: 'read_file', place: realm('notes'), for: 2.2 },
      { think: 'claude-haiku', for: 2.4, tokens: 3900, limit: 'total_tokens' },
    ]));

    return e
      .map((ev) => ({ ...ev, real: REAL.has(ev.name) }))
      .sort((a, b) => a.t - b.t);
  }

  // A clock that the client advances. It emits the events that are due.
  // The event list is the truth, so `seek` can build the state of any time:
  // it starts again from zero and emits the events up to that time as quiet.
  function Sim(onEvent, onReset) {
    const events = script();
    const period = 72;
    let now = 0, index = 0, loop = 0, head = 0;
    const total = () => loop * period + now;
    function advance(seconds, quiet) {
      const target = total() + seconds;
      for (;;) {
        const end = (loop + 1) * period;
        const until = Math.min(target, end) - loop * period;
        while (index < events.length && events[index].t <= until) {
          const ev = events[index++];
          const tag = (id) => (id ? `${id}.${loop + 1}` : id);
          onEvent({ ...ev, item: tag(ev.item), at: ev.t + loop * period }, quiet);
        }
        if (target >= end) { loop += 1; index = 0; now = 0; } else { now = target - loop * period; break; }
      }
      head = Math.max(head, total());
    }
    return {
      period,
      get now() { return total(); },
      get head() { return head; },
      advance: (seconds) => advance(seconds, false),
      seek(time) { now = 0; index = 0; loop = 0; onReset(); advance(Math.max(0, time), true); },
    };
  }

  window.JidokaSim = { Sim, REAL, script };
})();
