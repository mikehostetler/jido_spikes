// The factory floor as a game, drawn with Phaser 3. The view is isometric or top-down.
// The server owns the Blueprint, the layout, the items, and the players.
// This file draws them, moves the avatar, and sends moves and actions.
(() => {
  'use strict';
  const T = 48;                                  // one grid tile in pixels
  const WX = gx => (gx + 1) * T, WY = gy => (gy + 1.5) * T;
  const GX = wx => wx / T - 1, GY = wy => wy / T - 1.5;
  const TW = 76, TH = 38, ZH = 34, OY = 90;                // the isometric tile, and the top of the world
  let GW = 21, GH = 14, WORLD_W = 21.5 * T, WORLD_H = 15 * T, OX = 660;   // the grid size follows the layout
  function sizeWorld() {
    const at = Object.values(LAYOUT.at);
    GW = Math.max(21, Math.ceil(Math.max(...at.map(p => p[0]))) + 3); GH = Math.max(14, Math.ceil(Math.max(...at.map(p => p[1]))) + 3);
    WORLD_W = (GW + 0.5) * T; WORLD_H = (GH + 1) * T; OX = (GH + 1) * TW / 2 + 60;
  }
  const C = { station: 0x2f8f83, gate: 0x7b61c9, bay: 0xc9772f, belt: 0x2a323f, handoff: 0x4a2b40, floorA: 0x1a202a, floorB: 0x1c232e };
  const ITEM = { idea: 0xe8c547, plan: 0x5b8def, signal: 0x8fb85a, case: 0xd8894a, order_plan: 0x9dbdf0, order: 0xe0b064 };
  const SIG = { issue: 0x8fb85a, dep: 0x5b8def, sec: 0xe5686c };
  const COMMIT = { outside: 0x6f7a8c, delivered: 0x4da3ff, verified: 0x4cc38a, accepted: 0x4cc38a };
  const $ = s => document.querySelector(s);
  const esc = s => String(s).replace(/[&<>"]/g, m => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' }[m]));

  const factory = document.body.dataset.factory;
  let channel, presence, me, reach = 1.8, BP, LAYOUT, ST = null, scene = null, INFO = {};
  let k = 1, kTarget = 1, hits = [], selected = null, pending = null;   // k: 0 is top-down, 1 is isometric
  // The shared draft of the floor, the build mode of this player, and what the other players point at.
  let DRAFT = { ghosts: [], notes: {}, records: [], evidence: null, variant: null, revision: 1 }, build = false, armed = null, busy = false;
  const peers = {};              // player id -> { ref, px, py, at }
  const typing = () => /INPUT|TEXTAREA/.test((document.activeElement || {}).tagName || '');
  const tables = { nodes: [], N: {}, paths: {}, lanes: [], parts: {} };
  const others = new Map();      // player id -> { sprite, label, tx, ty, meta }
  const items = new Map();       // item id -> { box, label, x, y, route, node }
  const text = (s, x, y, str, size = 10, color = '#dde3ee') => s.add.text(x, y, str, { fontFamily: 'system-ui, sans-serif', fontSize: size + 'px', color, fontStyle: 'bold', stroke: '#0d1016', strokeThickness: 3 }).setOrigin(0.5).setResolution(2);

  // ---------- the sprite registry ----------
  // One entry for each kind of thing on the floor. The floor and the palette both draw from this list.
  // To add a sprite: add an entry here, and return its key from itemKind, nodeKind, or partKind.
  const SPRITES = [
    { key: 'signal_issue', group: 'Incoming signals', name: 'Issue signal', shape: 'circle', color: 0x8fb85a, jido: 'Jido.Signal', doc: 'An observed issue. It enters at a source and goes to the signal inbox.' },
    { key: 'signal_dep', group: 'Incoming signals', name: 'Dependency signal', shape: 'diamond', color: 0x5b8def, jido: 'Jido.Signal', doc: 'An observed dependency update. It enters at a source and goes to the signal inbox.' },
    { key: 'signal_sec', group: 'Incoming signals', name: 'Security signal', shape: 'triangle', color: 0xe5686c, jido: 'Jido.Signal', doc: 'An observed security case. It enters at a source and goes to the signal inbox.' },
    { key: 'gh_dependabot', group: 'GitHub signals', name: 'Dependabot pull request', shape: 'cube', color: 0x4da3ff, jido: 'Jido.Signal, then a maintenance case', doc: 'A pull request from Dependabot. With green checks and a patch or minor update, the Advisor recommends a merge.' },
    { key: 'gh_pr', group: 'GitHub signals', name: 'Pull request', shape: 'sheet', color: 0x7b61c9, jido: 'Jido.Signal, then a maintenance case', doc: 'A pull request from a person. It needs a review, so no typed action is recommended.' },
    { key: 'gh_issue', group: 'GitHub signals', name: 'Issue', shape: 'sheet', color: 0x4cc38a, jido: 'Jido.Signal, then a maintenance case', doc: 'An open issue. Hozen has no typed action for an issue, so the case is watched.' },
    { key: 'gh_alert', group: 'GitHub signals', name: 'Dependabot alert', shape: 'triangle', color: 0xe5484d, jido: 'Jido.Signal, then a maintenance case', doc: 'A security alert. The recommended action creates a security issue.' },
    { key: 'gh_ci', group: 'GitHub signals', name: 'Failed default-branch CI', shape: 'cube', color: 0x7b8799, jido: 'Jido.Signal, then a maintenance case', doc: 'A failed workflow run on the default branch. The recommended action starts the failed jobs again.' },
    { key: 'idea', group: 'Incoming signals', name: 'Idea', shape: 'star', color: 0xe8c547, jido: 'Jido.Signal', doc: 'An idea from a person. It enters at a source and goes to planning.' },
    { key: 'idea_chat', group: 'Incoming signals', name: 'Chat prompt', shape: 'star', color: 0xc9a0ff, jido: 'Jido.Signal', doc: 'A chat prompt from a person. It enters at a source and goes to planning.' },
    { key: 'plan', group: 'Work items', name: 'Plan', shape: 'sheet', color: 0x5b8def, jido: 'Item in a Flow, stored as an Ash record', doc: 'A draft plan with its tickets. An approved plan becomes one order for each ticket.' },
    { key: 'case', group: 'Work items', name: 'Maintenance case', shape: 'cube', color: 0xd8894a, jido: 'Item in a Flow, stored as an Ash record', doc: 'Signals collected into one case. The band shows the signal type. Triage makes an order, or closes the case.' },
    { key: 'order_plan', group: 'Work items', name: 'Order from a plan', shape: 'cube', color: 0x9dbdf0, jido: 'Item in a Flow, stored as an Ash record', doc: 'A work order from a plan ticket.' },
    { key: 'order_case', group: 'Work items', name: 'Order from a case', shape: 'cube', color: 0xe0b064, jido: 'Item in a Flow, stored as an Ash record', doc: 'A work order from a maintenance case.' },
    { key: 'item', group: 'Work items', name: 'Item', shape: 'cube', color: 0xb8c2d3, jido: 'Item in a Flow', doc: 'An item of this factory.' },
    { key: 'waiting', group: 'Item states', name: 'Waits for a decision', shape: 'ring', color: 0xa48bf0, jido: 'Jido.Durable wait', doc: 'The item is at a gate. A player at the gate decides.' },
    { key: 'stopped', group: 'Item states', name: 'WorkStop', shape: 'ring', color: 0xe5484d, jido: 'Stop record on the item', doc: 'The station stopped the item. A player at the station releases the stop.' },
    { key: 'repo', group: 'Floor parts', name: 'Repository sensor', shape: 'cube', color: 0xdde3ee, jido: 'A sensor: a Jido.Connect source that emits Jido.Signal', doc: 'One GitHub repository. It is a sensor into the Jido world: it reads data outside Jido and emits it as Signals. An approved action is done at this building. The color is its district. A grey building is monitored and takes no writes.' },
    { key: 'source', group: 'Floor parts', name: 'Source', shape: 'cube', color: 0x8892a4, jido: 'Jido.Signal source', doc: 'Signals enter the factory here. The mark on top shows the last signal kind, and a ring shows a new signal.' },
    { key: 'queue', group: 'Floor parts', name: 'Queue', shape: 'pad', color: 0x8ca0be, jido: 'Agent state', doc: 'Items wait here. The owner Agent holds the queue.' },
    { key: 'station', group: 'Floor parts', name: 'Station', shape: 'tower', color: 0x2f8f83, jido: 'Jido.Action', doc: 'One Flow step. It runs an Action on the item.' },
    { key: 'gate', group: 'Floor parts', name: 'Decision gate', shape: 'tower', color: 0x7b61c9, jido: 'Jido.Flow await', doc: 'A durable wait. A decision Signal closes it.' },
    { key: 'delivery', group: 'Floor parts', name: 'Delivery station', shape: 'tower', color: 0xc9772f, jido: 'Jido.Action with an effect', doc: 'A station that changes an outside system.' },
    { key: 'output', group: 'Floor parts', name: 'Output', shape: 'pad', color: 0x4cc38a, jido: 'Flow output', doc: 'The item ends here.' },
    { key: 'store', group: 'Floor parts', name: 'Store', shape: 'sheet', color: 0x2f7d62, jido: 'Ash.Resource', doc: 'Holds the records of one item type.' },
    { key: 'agent', group: 'Floor parts', name: 'Agent post', shape: 'tower', color: 0xc9922e, jido: 'Jido.Agent', doc: 'A running Agent of the factory, for example the owner of a limit.' },
    { key: 'person', group: 'Players', name: 'Person', shape: 'avatar', color: 0x4da3ff, jido: 'Phoenix.Presence record', doc: 'A person in a browser.' },
    { key: 'reviewer', group: 'Players', name: 'Reviewer agent', shape: 'robot', color: 0xf0b23e, jido: 'Jido.Agent (fixed rule, no model)', doc: 'Walks to a gate and decides, after a person had time to act.' },
    { key: 'operator', group: 'Players', name: 'Operator agent', shape: 'robot', color: 0x5fd0c2, jido: 'Jido.Agent (fixed rule, no model)', doc: 'Walks to the repository that an approved action names, and does the action there.' },
    { key: 'coder', group: 'Players', name: 'Coding agent', shape: 'robot', color: 0x8be28b, jido: 'Jido.Agent (fixed rule, no model)', doc: 'An agent session. It takes a prompt at Hand off, walks to the repository, and does the work there. In Hozen this is a local coding agent that reads its work through MCP.' },
    { key: 'planner', group: 'Players', name: 'Planner agent', shape: 'robot', color: 0x7fd4ff, jido: 'Jido.Agent (fixed rule, no model)', doc: 'Watches the floor. After a stop at a station, it adds a ghost to the draft with its reason. A person must approve the ghost.' },
    { key: 'ghost', group: 'Draft', name: 'Ghost: proposed part', shape: 'outline', color: 0x7fd4ff, jido: 'A step of the next Blueprint revision', doc: 'A part that a player proposed. The line continues on the current revision. A second person approves the ghost, and the approval publishes the next revision.' },
    { key: 'fixer', group: 'Players', name: 'Fixer agent', shape: 'robot', color: 0xff8a5c, jido: 'Jido.Agent (fixed rule, no model)', doc: 'Walks to a stopped station and releases the stop, after a person had time to act.' },
    { key: 'zone', group: 'Boundaries', name: 'Zone', shape: 'outline', color: 0x9db8f5, jido: 'Blueprint zone', doc: 'A group of flows, stores, and agents. The outline is the zone boundary.' },
    { key: 'handoff', group: 'Boundaries', name: 'Signal boundary', shape: 'line', color: 0xff7eb6, jido: 'Jido.Signal between flows', doc: 'A belt between two flows. The item crosses as a Signal.' }
  ];
  // The art of each sprite: a frame of the voxel atlas, its footprint in tiles, and a tint.
  // priv/sprites/build.mjs makes the atlas. A kind with no art keeps its drawn shape.
  const ART = { signal_issue: ['issue', 0.3], signal_dep: ['dependabot', 0.3], signal_sec: ['security', 0.3], idea: ['idea', 0.28], idea_chat: ['chat', 0.3], plan: ['plan', 0.42], case: ['case', 0.3], order_plan: ['order_plan', 0.3], order_case: ['order', 0.3], item: ['item', 0.3],
    gh_dependabot: ['dependabot', 0.3], gh_pr: ['pr', 0.3], gh_issue: ['issue', 0.3], gh_alert: ['security', 0.3], gh_ci: ['ci', 0.3], repo: ['repo', 1.1], operator: ['robot', 0.34, 0x8fe8dc],
    source: ['source', 0.8], station: ['station', 0.95], gate: ['gate', 0.95], delivery: ['delivery', 0.95], store: ['store', 0.62], agent: ['post', 0.36], person: ['person', 0.34], reviewer: ['robot', 0.34, 0xffd27a], fixer: ['robot', 0.34, 0xff9d73], planner: ['robot', 0.34, 0x7fd4ff], coder: ['robot', 0.34, 0x8be28b] };
  for (const sp of SPRITES) { const a = ART[sp.key]; if (a) { sp.frame = a[0]; sp.size = a[1]; sp.tint = a[2]; } }
  let ATLAS = null;   // the frames of the atlas, for the palette pictures
  const SPR = Object.fromEntries(SPRITES.map(sp => [sp.key, sp]));
  const DEPENDABOT = ['dependabot[bot]', 'dependabot', 'app/dependabot'];
  const repoOf = id => (INFO.repos || {})[id];
  const tintOf = hexColor => Phaser.Display.Color.HexStringToColor(hexColor).color;
  // The part where a player must stand to act on an item: its own part, or the place that the item names.
  const spot = c => (c.data && c.data.at && tables.parts[c.data.at]) || tables.N[c.node];
  const itemKind = c => {
    const d = c.data || {};
    if (c.type === 'case' && d.kind) return { pull_request: DEPENDABOT.includes(d.author) ? 'gh_dependabot' : 'gh_pr', issue: 'gh_issue', dependabot_alert: 'gh_alert', dependency_vulnerability: 'gh_alert', default_branch_ci: 'gh_ci' }[d.kind] || 'item';
    if (c.type === 'signal') return SPR['signal_' + d.sig_type] ? 'signal_' + d.sig_type : 'item';
    if (c.type === 'idea') return d.chat ? 'idea_chat' : 'idea';
    if (c.type === 'order') return d.src === 'plan' ? 'order_plan' : 'order_case';
    return c.type === 'plan' || c.type === 'case' ? c.type : 'item';
  };
  const nodeKind = n => (n.kind === 'queue' ? 'queue' : n.kind === 'sink' ? 'output' : n.kind === 'gate' ? 'gate' : n.effect ? 'delivery' : 'station');
  const partKind = p => (p.kind === 'source' && repoOf(p.id) ? 'repo' : p.kind);
  const playerKind = p => (p.kind === 'agent' ? (SPR[p.role] ? p.role : 'reviewer') : 'person');
  const hex = c => '#' + c.toString(16).padStart(6, '0');
  const lit = kind => selected && selected.type === 'kind' && selected.id === kind;
  // A flat mark in screen space: the shape of a signal.
  function glyph(g, shape, p, r, color) {
    const star = []; for (let i = 0; i < 10; i++) { const a = -Math.PI / 2 + i * Math.PI / 5, q = i % 2 ? r * 0.5 : r * 1.25; star.push({ x: p[0] + Math.cos(a) * q, y: p[1] + Math.sin(a) * q }); }
    const list = { diamond: [{ x: p[0], y: p[1] - r * 1.25 }, { x: p[0] + r * 1.1, y: p[1] }, { x: p[0], y: p[1] + r * 1.25 }, { x: p[0] - r * 1.1, y: p[1] }], triangle: [{ x: p[0], y: p[1] - r * 1.2 }, { x: p[0] + r * 1.15, y: p[1] + r * 0.85 }, { x: p[0] - r * 1.15, y: p[1] + r * 0.85 }], star }[shape];
    g.fillStyle(color, 1).lineStyle(1.5, 0x0d1016, 1);
    if (list) { g.fillPoints(list, true); g.strokePoints(list, true, true); } else { g.fillCircle(p[0], p[1], r); g.strokeCircle(p[0], p[1], r); }
  }
  // The same sprite as a small picture, for the palette.
  function icon(sp) {
    const f = ATLAS && sp.frame && !sp.tint && ATLAS.frames[sp.frame];
    if (f) return `<svg viewBox="${f.frame.x} ${f.frame.y} ${f.frame.w} ${f.frame.h}" width="22" height="22" aria-hidden="true"><image href="/assets/sprites/atlas.png" width="${ATLAS.meta.size.w}" height="${ATLAS.meta.size.h}" style="image-rendering:pixelated"/></svg>`;
    const c = hex(sp.color), d1 = hex(dark(sp.color, 0.28)), d2 = hex(dark(sp.color, 0.42)), o = 'stroke="#0d1016" stroke-width="1"';
    const body = {
      circle: `<circle cx="10" cy="10" r="6" fill="${c}" ${o}/>`,
      diamond: `<path d="M10 2 17 10 10 18 3 10Z" fill="${c}" ${o}/>`,
      triangle: `<path d="M10 2.5 17.5 16 2.5 16Z" fill="${c}" ${o}/>`,
      star: `<path d="M10 1.5 12.2 7.2 18 7.4 13.4 11.2 15 17 10 13.6 5 17 6.6 11.2 2 7.4 7.8 7.2Z" fill="${c}" ${o}/>`,
      sheet: `<path d="M10 7 18 11 10 15 2 11Z" fill="${c}" ${o}/><path d="M2 11 10 15 10 17 2 13Z" fill="${d1}"/><path d="M18 11 10 15 10 17 18 13Z" fill="${d2}"/>`,
      cube: `<path d="M10 3 17 6.5 10 10 3 6.5Z" fill="${c}" ${o}/><path d="M3 6.5 10 10 10 17.5 3 14Z" fill="${d1}"/><path d="M17 6.5 10 10 10 17.5 17 14Z" fill="${d2}"/>`,
      tower: `<path d="M10 12 18 15.5 10 19 2 15.5Z" fill="${d2}"/><path d="M10 1.5 14 3.5 10 5.5 6 3.5Z" fill="${c}" ${o}/><path d="M6 3.5 10 5.5 10 15.5 6 13.5Z" fill="${d1}"/><path d="M14 3.5 10 5.5 10 15.5 14 13.5Z" fill="${d2}"/>`,
      pad: `<path d="M10 5 19 10 10 15 1 10Z" fill="${c}" fill-opacity=".25" stroke="${c}"/>`,
      ring: `<ellipse cx="10" cy="10" rx="8" ry="4.5" fill="none" stroke="${c}" stroke-width="2"/>`,
      outline: `<path d="M10 4 19 10 10 16 1 10Z" fill="${c}" fill-opacity=".08" stroke="${c}" stroke-width="1.5"/>`,
      line: `<path d="M2 14 18 6" stroke="${c}" stroke-width="3"/>`,
      avatar: `<circle cx="10" cy="10" r="7" fill="#fff" stroke="${c}" stroke-width="2"/><circle cx="7.5" cy="9" r="1.3" fill="#0d1016"/><circle cx="12.5" cy="9" r="1.3" fill="#0d1016"/>`,
      robot: `<circle cx="10" cy="10" r="7.5" fill="${c}" ${o}/><rect x="5.5" y="7" width="9" height="5" fill="#0d1016"/><rect x="7" y="8.5" width="2" height="2" fill="${c}"/><rect x="11" y="8.5" width="2" height="2" fill="${c}"/>`
    }[sp.shape];
    return `<svg viewBox="0 0 20 20" width="20" height="20" aria-hidden="true">${body}</svg>`;
  }
  const wasAt = {}, doneAt = {};       // item id -> the place it waited for, and when an action was done at a place
  const emitKind = {}, emitAt = {};   // source id -> the last signal kind, and when it came

  // ---------- tables from the Blueprint and its layout ----------
  function compile() {
    for (const z of BP.zones) for (const p of z.parts) {
      if (p.kind === 'flow') {
        const side = new Set(p.steps.map(s => s.otherwise).filter(Boolean));
        tables.paths[p.id] = p.steps.filter(s => !side.has(s.id)).map(s => s.id);
        for (const s of p.steps) {
          const [x, y] = LAYOUT.at[s.id];
          const n = { ...s, ...(LAYOUT.queues[s.id] || {}), x, y, flow: p.id, part: s.kind, main: tables.paths[p.id].includes(s.id) };
          tables.nodes.push(n); tables.N[s.id] = n;
        }
        const b = LAYOUT.belts[p.id]; tables.lanes.push(b.flow.concat(b.handoff.slice(1)));
      } else {
        const at = LAYOUT.at[p.id] || [0, 0];
        tables.parts[p.id] = { ...p, x: at[0], y: at[1] };
      }
    }
  }
  const between = (v, a, b) => v >= Math.min(a, b) - 1e-6 && v <= Math.max(a, b) + 1e-6;
  function sOf(L, x, y) {
    let cum = 0;
    for (let i = 0; i < L.length - 1; i++) {
      const a = L[i], b = L[i + 1];
      if (a[1] === b[1] && y === a[1] && between(x, a[0], b[0])) return cum + Math.abs(x - a[0]);
      if (a[0] === b[0] && x === a[0] && between(y, a[1], b[1])) return cum + Math.abs(y - a[1]);
      cum += Math.abs(b[0] - a[0]) + Math.abs(b[1] - a[1]);
    }
    return -1;
  }
  const pos = id => (tables.N[id] ? [tables.N[id].x, tables.N[id].y] : tables.parts[id] ? [tables.parts[id].x, tables.parts[id].y] : null);
  function route(fromId, toId) {
    const rw = LAYOUT.rework;
    if (rw && rw.from === fromId && rw.to === toId) return rw.path.slice(1, -1).map(p => p.slice());
    const a = pos(fromId), b = pos(toId);
    if (!a || !b) return [];
    for (const L of tables.lanes) {
      const sa = sOf(L, a[0], a[1]), sb = sOf(L, b[0], b[1]);
      if (sa < 0 || sb < 0 || sb <= sa) continue;
      const r = []; let cum = 0;
      for (let i = 1; i < L.length - 1; i++) { cum += Math.abs(L[i][0] - L[i - 1][0]) + Math.abs(L[i][1] - L[i - 1][1]); if (cum > sa + 1e-6 && cum < sb - 1e-6) r.push(L[i].slice()); }
      return r;
    }
    return [];
  }
  const at = id => ST.items.filter(c => c.node === id && !(c.delay > 0));
  const slots = n => (ST && ST.slots[n.id]) || n.slots || 1;
  function home(c) {
    const n = tables.N[c.node];
    if (n.kind === 'queue') { const i = Math.max(0, Math.min(at(n.id).sort((a, b) => a.qseq - b.qseq).indexOf(c), 4)); return [n.x + n.dir[0] * i * n.sp, n.y + n.dir[1] * i * n.sp]; }
    if (n.kind === 'sink') { const list = (ST.sunk[n.id] || []).slice().reverse(), i = Math.max(0, list.indexOf(c.id)); return [n.x + (n.main ? i * 0.36 : 0), n.y]; }
    const o = slots(n) === 1 && !c.slot ? [[0.14, 0.14]] : [[0.27, -0.05], [-0.05, 0.27], [0.27, 0.27], [0, 0]];
    return [n.x + o[c.slot % o.length][0], n.y + o[c.slot % o.length][1]];
  }
  const visible = n => !(n.since && ST && ST.revision < n.since);
  const nodeColor = n => (n.effect ? C.bay : n.kind === 'gate' ? C.gate : C.station);

  // ---------- projection: top-down (k = 0) to isometric (k = 1) ----------
  function P(gx, gy, gz = 0) {
    const tx = WX(gx), ty = WY(gy), ix = OX + (gx - gy) * TW / 2, iy = OY + (gx + gy) * TH / 2 - gz * ZH;
    return [tx + (ix - tx) * k, ty + (iy - ty) * k];
  }
  // The grid point under a world point, on the ground.
  function ground(wx, wy) {
    if (k < 0.5) return [GX(wx), GY(wy)];
    const a = (wx - OX) / (TW / 2), b = (wy - OY) / (TH / 2);
    return [(a + b) / 2, (b - a) / 2];
  }
  const dark = (c, t) => (Math.round(((c >> 16) & 255) * (1 - t)) << 16) | (Math.round(((c >> 8) & 255) * (1 - t)) << 8) | Math.round((c & 255) * (1 - t));
  const pts = list => list.map(p => ({ x: p[0], y: p[1] }));
  const quad = (x0, y0, x1, y1, z = 0) => [P(x0, y0, z), P(x1, y0, z), P(x1, y1, z), P(x0, y1, z)];
  function poly(g, list, color, alpha = 1, line = null, lineAlpha = 1, lw = 1) {
    if (color != null) g.fillStyle(color, alpha).fillPoints(pts(list), true);
    if (line != null) g.lineStyle(lw, line, lineAlpha).strokePoints(pts(list), true, true);
  }
  function prism(g, x0, y0, x1, y1, z0, z1, color, alpha = 1) {
    if (k > 0.03) {
      poly(g, [P(x0, y1, z1), P(x1, y1, z1), P(x1, y1, z0), P(x0, y1, z0)], dark(color, 0.28), alpha);
      poly(g, [P(x1, y0, z1), P(x1, y1, z1), P(x1, y1, z0), P(x1, y0, z0)], dark(color, 0.42), alpha);
    }
    poly(g, quad(x0, y0, x1, y1, z1), color, alpha, 0x0d1016, 0.5);
  }
  function ring(g, x, y, r, color, alpha = 1, lw = 2, fill = null) {
    const list = []; for (let i = 0; i < 24; i++) { const a = i / 24 * Math.PI * 2; list.push(P(x + Math.cos(a) * r, y + Math.sin(a) * r, 0.02)); }
    poly(g, list, fill, alpha, fill == null ? color : null, alpha, lw);
  }
  const isSel = (type, id) => selected && selected.type === type && selected.id === String(id);

  // ---------- the scene ----------
  class Floor extends Phaser.Scene {
    constructor() { super('floor'); }

    preload() { this.load.atlas('sprites', '/assets/sprites/atlas.png', '/assets/sprites/atlas.json'); }

    // Shows one voxel sprite at a grid point. The scene keeps one image for each ID, and hides an image that a frame did not use.
    sprite(id, kind, gx, gy, tint, gz = 0) {
      const sp = SPR[kind]; let im = this.imgs.get(id);
      if (!im) { im = this.add.image(0, 0, 'sprites', sp.frame); this.imgs.set(id, im); }
      if (im.frame.name !== sp.frame) im.setFrame(sp.frame);
      const a = im.frame.customData.anchor, p = P(gx, gy, gz), t = tint == null ? sp.tint : tint;
      im.setOrigin(a.x, a.y).setPosition(p[0], p[1]).setScale(sp.size * TW / im.frame.width).setDepth(5.2 + (gx + gy) * 0.01).setVisible(true);
      if (t == null) im.clearTint(); else im.setTint(t);
      im.seen = this.frameNo; return im;
    }

    create() {
      scene = this;
      this.physics.world.setBounds(0, 0, WORLD_W, WORLD_H);
      this.cameras.main.setBounds(-40, -80, Math.max(OX + (GW + 2) * TW / 2, WORLD_W) + 80, Math.max(OY + (GW + GH + 2) * TH / 2, WORLD_H) + 160).setZoom(GW > 21 ? 0.8 : 1.15).setBackgroundColor('#12161d');
      this.solids = this.physics.add.staticGroup();
      this.floor = this.add.graphics().setDepth(0);
      this.overlay = this.add.graphics().setDepth(5);
      this.top = this.add.graphics().setDepth(5.8);
      this.textures.get('sprites').setFilter(Phaser.Textures.FilterMode.NEAREST);
      this.imgs = new Map(); this.frameNo = 0;
      this.makeParts();

      // The physics body of the avatar stays in the flat grid. The view draws it through the projection.
      this.me = this.physics.add.image(WX(me.x), WY(me.y), '__DEFAULT').setVisible(false).setCircle(11, 5, 5).setCollideWorldBounds(true);
      this.meLabel = text(this, 0, 0, me.name + ' (you)', 10, '#ffffff').setDepth(21);
      this.physics.add.collider(this.me, this.solids);
      this.eye = this.add.zone(0, 0, 1, 1);
      this.cameras.main.startFollow(this.eye, true, 0.12, 0.12);
      this.keys = this.input.keyboard.addKeys('W,A,S,D,UP,DOWN,LEFT,RIGHT,ONE,TWO,THREE,F,M,Q,E,V', false);
      this.input.keyboard.on('keydown-ONE', () => typing() || act(0));
      this.input.keyboard.on('keydown-TWO', () => typing() || act(1));
      this.input.keyboard.on('keydown-THREE', () => typing() || act(2));
      this.input.keyboard.on('keydown-F', () => typing() || releaseStop());
      this.input.keyboard.on('keydown-M', () => typing() || channel.push('gates', { mode: ST && ST.gates === 'manual' ? 'auto' : 'manual' }));
      this.input.keyboard.on('keydown-B', () => typing() || setBuild(!build));
      this.input.keyboard.on('keydown-V', () => typing() || setView(kTarget ? 0 : 1));
      const zoom = d => this.cameras.main.setZoom(Phaser.Math.Clamp(this.cameras.main.zoom + d, 0.3, 2.2));
      this.input.keyboard.on('keydown-Q', () => typing() || zoom(-0.15));
      this.input.keyboard.on('keydown-E', () => typing() || zoom(0.15));
      this.input.on('wheel', (_p, _o, _dx, dy) => zoom(dy > 0 ? -0.1 : 0.1));
      this.input.on('pointerdown', p => this.click(p.worldX, p.worldY));
      this.sent = { x: me.x, y: me.y, at: 0 };
      this.walk = null; this.drawnK = -1;
      this.scale.on('resize', size => this.cameras.main.setSize(size.width, size.height));
    }

    // The floor, the zones, the belts, and the rails. Drawn again only when the view changes.
    drawFloor() {
      const g = this.floor.clear();
      for (let gy = -1; gy < GH; gy++) for (let gx = -1; gx < GW; gx++) poly(g, quad(gx - 0.5, gy - 0.5, gx + 0.5, gy + 0.5), (gx + gy) % 2 ? C.floorA : C.floorB);
      for (const z of BP.zones) {
        const L = LAYOUT.zones[z.id], rgb = L.rgb.split(',').map(Number), col = (rgb[0] << 16) | (rgb[1] << 8) | rgb[2];
        const zl = lit('zone');
        poly(g, quad(...L.rect), col, L.soft ? 0.03 : 0.08, zl ? 0xffffff : col, zl ? 1 : L.soft ? 0.45 : 0.8, zl ? 2.5 : 2);
        const p = P(L.title[0], L.title[1]); this.zoneLabel[z.id].setPosition(p[0], p[1] - 5);
      }
      const belt = (list, color) => { for (let i = 0; i < list.length - 1; i++) { const a = list[i], b = list[i + 1]; poly(g, quad(Math.min(a[0], b[0]) - 0.2, Math.min(a[1], b[1]) - 0.2, Math.max(a[0], b[0]) + 0.2, Math.max(a[1], b[1]) + 0.2), color, 1, 0x3a4556, 0.6); } };
      for (const id of Object.keys(LAYOUT.belts)) { belt(LAYOUT.belts[id].handoff, C.handoff); belt(LAYOUT.belts[id].flow, C.belt); }
      const line = (a, b) => { const p = P(a[0], a[1], 0.01), q = P(b[0], b[1], 0.01); g.lineBetween(p[0], p[1], q[0], q[1]); };
      // The signal boundary: an item on a handoff belt crosses to another flow as a Signal.
      g.lineStyle(lit('handoff') ? 4 : 2, 0xff7eb6, lit('handoff') ? 1 : 0.75);
      for (const id of Object.keys(LAYOUT.belts)) { const h = LAYOUT.belts[id].handoff; for (let i = 0; i < h.length - 1; i++) line(h[i], h[i + 1]); }
      if (LAYOUT.rework) { g.lineStyle(2, 0xf0b23e, 0.7); const p = LAYOUT.rework.path; for (let i = 0; i < p.length - 1; i++) line(p[i], p[i + 1]); }
      const R = LAYOUT.rails;
      if (R) {
        g.lineStyle(4, 0x35513f, 1);
        for (const repo of Object.keys(R.y)) { line([R.x0, R.y[repo]], [R.x1, R.y[repo]]); const p = P(R.x0 - 0.2, R.y[repo]); this.railLabel[repo].setPosition(p[0], p[1]); }
        if (R.drop && pos(R.drop)) { const d = pos(R.drop); line([d[0], d[1] + 0.46], [d[0], Math.max(...Object.values(R.y))]); }
      }
    }

    // A station, gate, dock, store, or agent is solid: the avatar walks around it.
    solid(x, y, w, h) {
      const r = this.add.rectangle(WX(x), WY(y), w * T, h * T, 0, 0).setVisible(false);
      this.solids.add(r); return r;
    }

    // A new revision came: make the labels and the solid bodies again.
    remake() {
      Object.values(this.nodeView).forEach(v => v.label.destroy());
      for (const m of [this.partLabel, this.zoneLabel, this.railLabel]) Object.values(m).forEach(l => l.destroy());
      this.solids.clear(true, true); this.makeParts(); this.drawnK = -1;
    }

    // The labels and the solid bodies. The shapes are drawn each frame in drawOverlay.
    makeParts() {
      this.nodeView = {}; this.partLabel = {}; this.zoneLabel = {}; this.railLabel = {};
      for (const z of BP.zones) this.zoneLabel[z.id] = text(this, 0, 0, z.name.toUpperCase(), 10, `rgba(${LAYOUT.zones[z.id].rgb},.85)`).setOrigin(0, 0.5).setDepth(1);
      if (LAYOUT.rails) for (const repo of Object.keys(LAYOUT.rails.y)) this.railLabel[repo] = text(this, 0, 0, repo + ' · main', 9, '#9fe0bf').setOrigin(1, 0.5).setDepth(1);
      for (const n of tables.nodes) {
        const v = { n, label: text(this, 0, 0, n.name, 10, n.kind === 'sink' ? (n.main ? '#4cc38a' : '#aab3c2') : '#dde3ee').setDepth(6) };
        if (n.kind !== 'queue' && n.kind !== 'sink') v.box = this.solid(n.x, n.y, 0.92, 0.92);
        this.nodeView[n.id] = v;
      }
      for (const p of Object.values(tables.parts)) {
        if (p.kind === 'source') this.solid(p.x - 0.05, p.y, repoOf(p.id) ? 1.0 : 0.7, repoOf(p.id) ? 1.0 : 0.72);
        else if (p.kind === 'store') this.solid(p.x, p.y, 0.6, 0.4);
        else if (p.kind === 'agent') this.solid(p.x, p.y, 0.3, 0.3);
        else continue;
        this.partLabel[p.id] = text(this, 0, 0, p.name, 9, { source: '#dde3ee', store: '#9fe0bf', agent: '#ffd77a' }[p.kind]).setDepth(6);
      }
    }

    // A click selects the part or the item under the pointer, and the avatar walks there.
    click(wx, wy) {
      // A click on the closed factory opens it: the camera zooms in, and the avatar walks in.
      if (this.shut) { const [gx, gy] = ground(wx, wy), r = this.shut; if (gx >= r[0] && gx <= r[2] && gy >= r[1] && gy <= r[3]) { this.cameras.main.zoomTo(1, 500); this.walkTo((r[0] + r[2]) / 2, (r[1] + r[3]) / 2, 0); return; } }
      const [bx, by] = ground(wx, wy), V = this.variantRect;
      // A click on the variant building opens the floor of the variant.
      if (V && bx >= V[0] && bx <= V[2] && by >= V[1] && by <= V[3]) { window.open('/game/' + DRAFT.variant.id, '_blank', 'noopener'); return; }
      // Build mode: a click with a catalog part in hand places a ghost.
      if (build && armed) { channel.push('draft', { op: 'add', entry: armed, x: bx, y: by }).receive('error', refuse); armed = null; renderDraft(); return; }
      let found = null;
      for (let i = hits.length - 1; i >= 0 && !found; i--) if (Math.hypot(wx - hits[i].x, wy - hits[i].y) <= hits[i].r) found = hits[i];
      pending = null;
      // Build mode: with a ghost selected, a click on the floor moves the ghost.
      if (!found && build && selected && selected.type === 'ghost') { channel.push('draft', { op: 'move', id: selected.id, x: bx, y: by }).receive('error', refuse); return; }
      if (!found) { select(null); const [gx, gy] = ground(wx, wy); this.walkTo(gx, gy, 0); return; }
      select(found.ref);
      this.walkTo(found.gx, found.gy, 1.1);
    }

    // Walks in a straight line to a grid point, and stops at `gap` from it.
    walkTo(gx, gy, gap) {
      const d = Math.hypot(gx - me.x, gy - me.y);
      if (d <= gap + 0.05) { this.walk = null; return; }
      this.walk = { x: gx + (me.x - gx) / d * gap, y: gy + (me.y - gy) / d * gap, best: Infinity, since: 0 };
    }

    update(time, delta) {
      const dt = delta / 1000, key = this.keys, speed = 4.2 * T;
      if (k !== kTarget) { k += (kTarget - k) * Math.min(1, dt * 7); if (Math.abs(kTarget - k) < 0.002) k = kTarget; }
      if (k !== this.drawnK) { this.drawFloor(); this.drawnK = k; }
      const sx = typing() ? 0 : (key.D.isDown || key.RIGHT.isDown ? 1 : 0) - (key.A.isDown || key.LEFT.isDown ? 1 : 0);
      const sy = typing() ? 0 : (key.S.isDown || key.DOWN.isDown ? 1 : 0) - (key.W.isDown || key.UP.isDown ? 1 : 0);
      // In the isometric view, a key moves the avatar in the direction that the screen shows.
      let vx = kTarget ? sx + sy : sx, vy = kTarget ? sy - sx : sy;
      if (sx || sy) { this.walk = null; pending = null; }
      else if (this.walk) {
        const w = this.walk, d = Math.hypot(w.x - me.x, w.y - me.y);
        if (d < w.best - 0.02) { w.best = d; w.since = time; }
        if (d < 0.1 || time - w.since > 500) this.walk = null; else { vx = w.x - me.x; vy = w.y - me.y; }
      }
      const len = Math.hypot(vx, vy) || 1;
      this.me.setVelocity(vx / len * speed, vy / len * speed);
      me.x = GX(this.me.x); me.y = GY(this.me.y);
      const eye = P(me.x, me.y, 0.3); this.eye.setPosition(eye[0], eye[1]);
      this.meLabel.setPosition(eye[0], eye[1] - 24 - 10 * k);
      if (time - this.sent.at > 100 && (Math.abs(me.x - this.sent.x) > 0.01 || Math.abs(me.y - this.sent.y) > 0.01)) {
        channel.push('move', { x: me.x, y: me.y }); this.sent = { x: me.x, y: me.y, at: time };
      }
      for (const o of others.values()) {
        o.x += (o.tx - o.x) * Math.min(1, dt * 10); o.y += (o.ty - o.y) * Math.min(1, dt * 10);
        const p = P(o.x, o.y, 0.3); o.label.setPosition(p[0], p[1] - 24 - 10 * k);
      }
      // In build mode the other players see where this player points.
      if (build && time - (this.ptrAt || 0) > 150) {
        const ptr = this.input.activePointer, [px, py] = ground(ptr.worldX, ptr.worldY); this.ptrAt = time;
        if (Math.abs(px - (this.ptrX == null ? 1e9 : this.ptrX)) + Math.abs(py - (this.ptrY == null ? 1e9 : this.ptrY)) > 0.2) { channel.push('pointer', { x: px, y: py }); this.ptrX = px; this.ptrY = py; }
      }
      if (pending && Math.hypot(pending.gx - me.x, pending.gy - me.y) <= reach - 0.15) { const run = pending.run; pending = null; channel.push('move', { x: me.x, y: me.y }); run(); }
      if (ST) { this.moveItems(dt); this.drawOverlay(time); updatePrompt(); }
    }

    moveItems(dt) {
      const live = new Set(), step = 2.6 * dt * Math.max(ST.paused ? 0 : ST.speed, 1);
      for (const c of ST.items) {
        const n = tables.N[c.node]; if (!n) continue;
        live.add(c.id);
        let v = items.get(c.id);
        if (!v) {
          const p = pos(c.prev) || pos(c.node);
          v = { x: p[0], y: p[1], node: null, route: [], label: text(this, 0, 0, c.label || '', 8).setDepth(11) };
          if (tables.parts[c.prev] && tables.parts[c.prev].kind === 'source') { emitKind[c.prev] = itemKind(c); emitAt[c.prev] = this.time.now; }
          items.set(c.id, v);
        }
        if (v.node !== c.node) { v.route = route(v.node || c.prev, c.node); v.node = c.node; }
        const move = tgt => { const dx = tgt[0] - v.x, dy = tgt[1] - v.y, d = Math.hypot(dx, dy); if (d <= step) { v.x = tgt[0]; v.y = tgt[1]; return true; } v.x += dx / d * step; v.y += dy / d * step; return false; };
        if (!(c.delay > 0)) { if (v.route.length) { if (move(v.route[0])) v.route.shift(); } else move(home(c)); }
        const q = n.kind === 'queue' ? at(n.id).sort((a, b) => a.qseq - b.qseq).indexOf(c) : 0;
        v.show = !(c.delay > 0) && q <= 4 && !(n.kind === 'sink' && !n.main && c.phase === 'done');
        const p = P(v.x, v.y, 0.3); v.label.setVisible(v.show).setPosition(p[0], p[1] - 11);
      }
      for (const [id, v] of items) if (!live.has(id)) { v.label.destroy(); items.delete(id); }
    }

    avatar(g, id, x, y, kind, you) {
      const agent = kind !== 'person', color = you ? 0xffffff : SPR[kind].color;
      ring(g, x, y, 0.2, 0, 0.35, 1, 0x000000);
      if (you) ring(g, x, y, 0.26, 0x4da3ff, 1, 2);
      if (k > 0.5) { this.sprite('a:' + id, kind, x, y); return; }
      const p = P(x, y, 0.3);
      g.fillStyle(color, 1).fillCircle(p[0], p[1], 11);
      if (you) g.lineStyle(2, 0x4da3ff, 1).strokeCircle(p[0], p[1], 11);
      g.fillStyle(0x0d1016, 1);
      if (agent) { g.fillRect(p[0] - 7, p[1] - 5, 14, 8); g.fillStyle(color, 1).fillRect(p[0] - 5, p[1] - 3, 3, 3).fillRect(p[0] + 2, p[1] - 3, 3, 3); }
      else g.fillCircle(p[0] - 4, p[1] - 2, 2).fillCircle(p[0] + 4, p[1] - 2, 2);
    }

    drawOverlay(time) {
      const g = this.overlay.clear(), top = this.top.clear(), blink = Math.sin(time / 140) > 0, draws = [];
      const iso = k > 0.5;   // the isometric view shows the voxel sprites, and the top-down view shows flat shapes
      this.frameNo++;
      hits = [];
      // An enclosed zone is one factory. Below a zoom limit it is one closed building, and its inner parts are not shown.
      const EZ = INFO.enclosed && LAYOUT.zones[INFO.enclosed], er = EZ && EZ.rect;
      this.shut = EZ && this.cameras.main.zoom < 0.62 ? er : null;
      const inE = (x, y) => !!this.shut && x >= er[0] && x <= er[2] && y >= er[1] && y <= er[3];
      if (EZ) {
        if (!this.factoryLabel) this.factoryLabel = text(this, 0, 0, '', 20, '#ffffff').setDepth(7);
        this.factoryLabel.setVisible(!!this.shut); this.zoneLabel[INFO.enclosed].setVisible(!this.shut);
      }
      if (this.shut) {
        const live = ST.items.filter(c => c.phase !== 'done'), stops = live.filter(c => c.stopped).length, waits = live.filter(c => c.phase === 'waiting').length;
        const rgb = EZ.rgb.split(',').map(Number), col = (rgb[0] << 16) | (rgb[1] << 8) | rgb[2], cx = (er[0] + er[2]) / 2, cy = (er[1] + er[3]) / 2;
        const lamp = stops ? (blink ? 0xff5a5f : 0x7a2327) : waits ? 0xa48bf0 : live.length ? 0x4cc38a : 0x566378;
        draws.push({ key: -1e9, f: () => {
          prism(g, er[0], er[1], er[2], er[3], 0, 1.1, dark(col, 0.5));
          poly(g, quad(er[0], er[1], er[2], er[3], 1.1), null, 1, col, 1, 3);
          prism(g, er[0] + 1, er[1] + 1, er[0] + 3, er[1] + 2.5, 1.1, 1.7, dark(col, 0.7));
          prism(g, er[2] - 2.2, er[1] + 1, er[2] - 1.2, er[1] + 2, 1.1, 2.3, dark(col, 0.35));
          const q = P(er[2] - 1.7, er[1] + 1.5, 2.3); g.fillStyle(0x0d1016, 1).fillCircle(q[0], q[1], 13); g.fillStyle(lamp, 1).fillCircle(q[0], q[1], 10);
        } });
        const name = BP.zones.find(z => z.id === INFO.enclosed).name.toUpperCase(), lp = P(cx, cy, 1.1);
        this.factoryLabel.setText(`${name}\n${live.length} in work · ${waits} wait · ${stops} stops`).setPosition(lp[0], lp[1]);
      }
      const hit = (type, id, gx, gy, gz, r) => { const p = P(gx, gy, gz); hits.push({ x: p[0], y: p[1], r, gx, gy, ref: { type, id: String(id) } }); };
      // Pads of queues and outputs, flat on the floor.
      for (const n of tables.nodes) {
        const v = this.nodeView[n.id], here = at(n.id).filter(c => c.phase !== 'done'), sel = isSel('node', n.id) || lit(nodeKind(n));
        if (inE(n.x, n.y)) { v.label.setVisible(false); if (v.box) v.box.body.enable = false; continue; }
        v.label.setVisible(true);
        if (n.kind === 'queue') {
          const ex = n.x + n.dir[0] * 4 * n.sp, ey = n.y + n.dir[1] * 4 * n.sp, wx = n.dir[0] ? 0.25 : 0.3, wy = n.dir[0] ? 0.3 : 0.25;
          poly(g, quad(Math.min(n.x, ex) - wx, Math.min(n.y, ey) - wy, Math.max(n.x, ex) + wx, Math.max(n.y, ey) + wy), 0x8ca0be, 0.16, sel ? 0xffffff : 0x8ca0be, sel ? 1 : 0.5);
          const lp = P(n.dir[0] ? n.x + n.dir[0] * 2 * n.sp : n.x + 1.3, n.dir[0] ? n.y + 0.56 : n.y + n.dir[1] * 2 * n.sp);
          v.label.setText(n.name + ' ' + here.length).setPosition(lp[0], lp[1]);
          hit('node', n.id, (n.x + ex) / 2, (n.y + ey) / 2, 0, 26);
        } else if (n.kind === 'sink') {
          const col = n.main ? 0x4cc38a : 0x8b96a8;
          poly(g, n.main ? quad(n.x - 0.26, n.y - 0.3, n.x + 1.34, n.y + 0.3) : quad(n.x - 0.4, n.y - 0.4, n.x + 0.4, n.y + 0.4), col, 0.16, sel ? 0xffffff : col, sel ? 1 : 0.5);
          const lp = P(n.x + (n.main ? 0.54 : 0), n.y + (n.main ? -0.55 : 0.62));
          v.label.setText(n.name + ' ' + (ST.counters[n.id] || 0)).setPosition(lp[0], lp[1]);
          hit('node', n.id, n.x + (n.main ? 0.54 : 0), n.y, 0, 22);
        } else {
          const show = visible(n); v.label.setVisible(show); v.box.body.enable = show;
          if (!show) continue;
          const stop = here.some(c => c.stopped), wait = here.some(c => c.phase === 'waiting'), work = here.some(c => c.phase === 'work');
          const lamp = stop ? (blink ? 0xff5a5f : 0x7a2327) : wait ? 0xa48bf0 : work ? 0x4cc38a : here.length ? 0xf0b23e : 0x566378;
          const base = stop ? 0x6b2a30 : dark(nodeColor(n), 0.55);
          if (!iso) prism(g, n.x - 0.46, n.y - 0.46, n.x + 0.46, n.y + 0.46, 0, 0.08, base);
          if (sel && iso) ring(g, n.x, n.y, 0.72, 0xffffff, 1, 2);
          if (sel && !iso) poly(g, quad(n.x - 0.46, n.y - 0.46, n.x + 0.46, n.y + 0.46, 0.08), null, 1, 0xffffff, 1, 2);
          draws.push({ key: n.x + n.y - 0.6, f: () => {
            if (iso) { const kind = nodeKind(n), q = kind === 'gate' ? P(n.x, n.y) : P(n.x - 0.17, n.y - 0.17), h = kind === 'gate' ? 51 : 44; this.sprite('n:' + n.id, kind, n.x, n.y, stop ? 0xff8a8a : null); top.fillStyle(0x0d1016, 1).fillCircle(q[0], q[1] - h, 5.5); top.fillStyle(lamp, 1).fillCircle(q[0], q[1] - h, 4); return; }
            prism(g, n.x - 0.46, n.y - 0.46, n.x - 0.14, n.y - 0.14, 0.08, 0.88, nodeColor(n)); const p = P(n.x - 0.3, n.y - 0.3, 0.9); g.fillStyle(lamp, 1).fillCircle(p[0], p[1], 5); } });
          const lp = P(n.x - 0.3 * k, n.y - 0.3 * k - 0.68 * (1 - k), 1.75);
          v.label.setText(n.name + ' ' + here.length + '/' + slots(n)).setPosition(lp[0], lp[1]);
          hit('node', n.id, n.x, n.y, 0.2, 26);
        }
      }
      for (const p of Object.values(tables.parts)) {
        const label = this.partLabel[p.id]; if (!label) continue;
        if (inE(p.x, p.y)) { label.setVisible(false); continue; }
        label.setVisible(true);
        const sel = isSel('part', p.id) || lit(partKind(p)), mark = (x0, y0, x1, y1, z) => { if (sel) poly(g, quad(x0, y0, x1, y1, z), null, 1, 0xffffff, 1, 2); };
        if (p.kind === 'source') {
          const repo = repoOf(p.id), col = tintOf(repo ? repo.color : LAYOUT.colors[p.id] || '#8892a4');
          if (repo) {
            // A repository: the building, its mode, its open cases, and a ring when an action is done here.
            const open = ST.items.filter(c => c.phase !== 'done' && c.data && c.data.source === p.id).length, target = ST.items.some(c => c.data && c.data.at === p.id);
            label.setText(p.name + (open ? ' · ' + open : '')).setColor(repo.mode === 'monitored' ? '#aab3c2' : repo.color);
            // The sensor reads: a beam joins the building and the station that fetches its data.
            const fetch = INFO.fetch_at && tables.N[INFO.fetch_at] && ST.items.some(c => c.node === INFO.fetch_at && c.phase === 'work' && c.data && c.data.source === p.id);
            if (fetch) { const a = P(p.x, p.y, 1.3), b = inE(tables.N[INFO.fetch_at].x, tables.N[INFO.fetch_at].y) ? P((er[0] + er[2]) / 2, (er[1] + er[3]) / 2, 1.1) : P(tables.N[INFO.fetch_at].x, tables.N[INFO.fetch_at].y, 0.6); top.lineStyle(2, col, 0.5 + 0.4 * Math.sin(time / 90)).lineBetween(a[0], a[1], b[0], b[1]); }
            const done = (time - (doneAt[p.id] || -1e9)) / 1000;
            if (done < 1.6) ring(g, p.x, p.y, 0.6 + done * 0.7, 0x4cc38a, 1 - done / 1.6, 3);
            if (target) ring(g, p.x, p.y, 0.85, 0xa48bf0, 0.5 + 0.4 * Math.sin(time / 200), 2);
          }
          draws.push({ key: p.x + p.y - 0.2, f: () => {
            const age = (time - (emitAt[p.id] || -1e9)) / 1000, sp = SPR[emitKind[p.id]];
            if (age < 1.2) ring(g, p.x - 0.05, p.y, 0.45 + age * 0.5, sp ? sp.color : 0xffffff, 1 - age / 1.2, 2);
            if (iso && repo) { this.sprite('p:' + p.id, 'repo', p.x, p.y, col).setAlpha(repo.mode === 'monitored' ? 0.75 : 1); if (sel) ring(g, p.x, p.y, 0.8, 0xffffff, 1, 2); return; }
            if (iso) { this.sprite('p:' + p.id, 'source', p.x - 0.05, p.y, col); if (sel) ring(g, p.x - 0.05, p.y, 0.62, 0xffffff, 1, 2); return; }
            prism(g, p.x - 0.4, p.y - 0.36, p.x + 0.3, p.y + 0.36, 0, 0.5, col); mark(p.x - 0.4, p.y - 0.36, p.x + 0.3, p.y + 0.36, 0.5);
            if (sp) glyph(g, sp.shape, P(p.x - 0.05, p.y, 0.5), 6, sp.color);
          } });
          const lp = P(p.x - 0.05, p.y - 0.62 * (1 - k), repo ? 1.75 : 0.8); label.setPosition(lp[0], lp[1]);
        } else if (p.kind === 'store') {
          draws.push({ key: p.x + p.y, f: () => { if (iso) { this.sprite('p:' + p.id, 'store', p.x, p.y); if (sel) ring(g, p.x, p.y, 0.5, 0xffffff, 1, 2); return; } prism(g, p.x - 0.3, p.y - 0.2, p.x + 0.3, p.y + 0.2, 0, 0.42, 0x2f7d62); poly(g, quad(p.x - 0.3, p.y - 0.07, p.x + 0.3, p.y - 0.03, 0.42), 0x8fe0bd); mark(p.x - 0.3, p.y - 0.2, p.x + 0.3, p.y + 0.2, 0.42); } });
          const lp = P(p.x, p.y - 0.45 * (1 - k), 0.72); label.setPosition(lp[0], lp[1]);
        } else {
          draws.push({ key: p.x + p.y, f: () => { if (iso) { this.sprite('p:' + p.id, 'agent', p.x, p.y); if (sel) ring(g, p.x, p.y, 0.34, 0xffffff, 1, 2); return; } prism(g, p.x - 0.15, p.y - 0.15, p.x + 0.15, p.y + 0.15, 0, 0.5, 0xc9922e); const q = P(p.x, p.y, 0.62); g.fillStyle(0xffd77a, 1).fillCircle(q[0], q[1], 3); mark(p.x - 0.15, p.y - 0.15, p.x + 0.15, p.y + 0.15, 0.5); } });
          const lp = P(p.x, p.y + 0.42); label.setPosition(lp[0], lp[1]);
          if (ST.pool === p.id) label.setText(p.name + ' · WIP ' + ST.wip + '/' + ST.limit).setColor(ST.wip >= ST.limit ? '#ff8a8e' : '#4cc38a');
        }
        hit('part', p.id, p.x, p.y, 0.25, 20);
      }
      for (const c of ST.items) {
        const v = items.get(c.id); if (!v || !v.show) continue;
        if (inE(v.x, v.y)) { v.label.setVisible(false); continue; }
        draws.push({ key: v.x + v.y, f: () => {
          const kind = itemKind(c), sp = SPR[kind], d = c.data || {}, repo = repoOf(d.source);
          // The color of the repository, as a dot over the item, and a line to the place of its action.
          if (repo) { const q = P(v.x, v.y, 0.3); top.fillStyle(0x0d1016, 1).fillCircle(q[0] + 9, q[1] - 6, 4); top.fillStyle(tintOf(repo.color), 1).fillCircle(q[0] + 9, q[1] - 6, 3); }
          if (d.at && tables.parts[d.at]) { const a = P(v.x, v.y, 0.2), b = P(tables.parts[d.at].x, tables.parts[d.at].y, 0.2); top.lineStyle(2, 0xa48bf0, 0.35 + 0.3 * Math.sin(time / 200)).lineBetween(a[0], a[1], b[0], b[1]); wasAt[c.id] = d.at; }
          else if (wasAt[c.id]) { doneAt[wasAt[c.id]] = time; delete wasAt[c.id]; }
          const mark = c.stopped ? 0xe5484d : c.phase === 'waiting' ? 0xa48bf0 : null;
          if (mark != null) ring(g, v.x, v.y, 0.3, mark, c.stopped && !blink ? 0.45 : 0.95, 2);
          if (isSel('item', c.id) || lit(kind) || (c.stopped && lit('stopped')) || (c.phase === 'waiting' && lit('waiting'))) ring(g, v.x, v.y, 0.38, 0xffffff, 1, 1.5);
          if (iso && sp.frame) { this.sprite('i:' + c.id, kind, v.x, v.y, c.stopped ? 0xff8a8a : null, 0.09); return; }
          if (sp.shape === 'cube') {
            prism(g, v.x - 0.14, v.y - 0.14, v.x + 0.14, v.y + 0.14, 0.09, 0.3, c.stopped ? 0xee5d62 : sp.color);
            if (kind === 'case' && SIG[d.sig_type]) poly(g, quad(v.x - 0.14, v.y - 0.14, v.x - 0.05, v.y + 0.14, 0.3), SIG[d.sig_type]);
          } else if (sp.shape === 'sheet') prism(g, v.x - 0.18, v.y - 0.13, v.x + 0.18, v.y + 0.13, 0.09, 0.15, sp.color);
          else glyph(g, sp.shape, P(v.x, v.y, 0.2), 5.5, sp.color);
        } });
        hit('item', c.id, v.x, v.y, 0.2, 13);
      }
      // Ghosts: the proposed parts of the draft, each with its owner and its place on the line.
      this.ghostLabel = this.ghostLabel || {};
      for (const gh of DRAFT.ghosts) {
        const lab = this.ghostLabel[gh.id] || (this.ghostLabel[gh.id] = text(this, 0, 0, '', 10, '#7fd4ff').setDepth(6));
        if (inE(gh.x, gh.y)) { lab.setVisible(false); continue; }
        const sel = isSel('ghost', gh.id) || lit('ghost'), pulse = 0.5 + 0.2 * Math.sin(time / 300);
        top.lineStyle(2, 0x7fd4ff, 0.75);
        for (const q of [pos(gh.after), pos(gh.before)]) if (q) { const a = P(q[0], q[1], 0.1), b = P(gh.x, gh.y, 0.1); top.lineBetween(a[0], a[1], b[0], b[1]); }
        poly(g, quad(gh.x - 0.48, gh.y - 0.48, gh.x + 0.48, gh.y + 0.48), 0x7fd4ff, 0.1, sel ? 0xffffff : 0x7fd4ff, 1, 2);
        draws.push({ key: gh.x + gh.y - 0.6, f: () => {
          if (iso && gh.kind !== 'queue') this.sprite('g:' + gh.id, gh.kind === 'gate' ? 'gate' : 'station', gh.x, gh.y, 0x9fdcff).setAlpha(pulse);
          else prism(g, gh.x - 0.3, gh.y - 0.3, gh.x + 0.3, gh.y + 0.3, 0, gh.kind === 'queue' ? 0.12 : 0.5, 0x7fd4ff, pulse);
        } });
        const lp = P(gh.x, gh.y, 1.75);
        lab.setVisible(true).setText(gh.name + ' · by ' + gh.owner + (gh.hold && gh.hold.id !== me.id ? ' · held by ' + gh.hold.name : '')).setPosition(lp[0], lp[1]);
        hit('ghost', gh.id, gh.x, gh.y, 0.2, 26);
      }
      for (const id of Object.keys(this.ghostLabel)) if (!DRAFT.ghosts.some(gh => gh.id === id)) { this.ghostLabel[id].destroy(); delete this.ghostLabel[id]; }
      const ghostAt = id => { const gh = DRAFT.ghosts.find(x => x.id === id); return gh ? [gh.x, gh.y] : null; };
      // A note on a part shows as a yellow dot.
      for (const id of Object.keys(DRAFT.notes || {})) {
        const q = pos(id) || ghostAt(id); if (!q || inE(q[0], q[1])) continue;
        const p = P(q[0], q[1], 1.45); top.fillStyle(0x0d1016, 1).fillCircle(p[0] + 16, p[1], 6); top.fillStyle(0xffd24a, 1).fillCircle(p[0] + 16, p[1], 4.5);
      }
      // What each other player has selected, and where a builder points.
      for (const id of Object.keys(peers)) {
        const pr = peers[id], o = others.get(id); if (!o) { delete peers[id]; continue; }
        const iv = pr.ref && pr.ref.type === 'item' && items.get(pr.ref.id);
        const q = !pr.ref ? null : pr.ref.type === 'ghost' ? ghostAt(pr.ref.id) : pr.ref.type === 'item' ? (iv ? [iv.x, iv.y] : null) : pos(pr.ref.id);
        if (q && !inE(q[0], q[1])) { ring(g, q[0], q[1], 0.66, 0x9dc6ff, 0.95, 2); const a = P(o.x, o.y, 0.3), b = P(q[0], q[1], 0.1); top.lineStyle(1, 0x9dc6ff, 0.5).lineBetween(a[0], a[1], b[0], b[1]); }
        if (pr.px != null && time - pr.at < 3000) glyph(top, 'triangle', P(pr.px, pr.py, 0.05), 5, 0x9dc6ff);
      }
      // The variant: the draft as a second factory, beside the current one.
      this.variantRect = null;
      if (this.variantLabel) this.variantLabel.setVisible(false);
      if (DRAFT.variant && er) {
        const V = this.variantRect = [er[2] + 2, er[1] + 1.2, er[2] + 6, er[1] + 5.2], sm = DRAFT.variant.summary || {};
        const lamp = sm.stops ? (blink ? 0xff5a5f : 0x7a2327) : sm.in_work ? 0x4cc38a : 0x566378;
        draws.push({ key: V[0] + V[1], f: () => {
          prism(g, V[0], V[1], V[2], V[3], 0, 0.9, 0x234a6b); poly(g, quad(V[0], V[1], V[2], V[3], 0.9), null, 1, 0x7fd4ff, 1, 2);
          const q = P(V[2] - 0.6, V[1] + 0.6, 0.9); g.fillStyle(0x0d1016, 1).fillCircle(q[0], q[1], 9); g.fillStyle(lamp, 1).fillCircle(q[0], q[1], 7);
        } });
        if (!this.variantLabel) this.variantLabel = text(this, 0, 0, '', 12, '#bfe6ff').setDepth(7);
        const lp = P((V[0] + V[2]) / 2, (V[1] + V[3]) / 2, 0.9);
        this.variantLabel.setVisible(true).setText(`VARIANT · ${(DRAFT.variant.ghosts || []).join(', ') || 'no change'}\n${sm.in_work || 0} in work · ${sm.done || 0} done · ${sm.stops || 0} stops\nClick to open`).setPosition(lp[0], lp[1]);
      }
      for (const o of others.values()) { const hide = inE(o.x, o.y); o.label.setVisible(!hide); if (!hide) draws.push({ key: o.x + o.y, f: () => { if (lit(o.sprite)) ring(g, o.x, o.y, 0.36, 0xffffff, 1, 1.5); this.avatar(g, o.name, o.x, o.y, o.sprite, false); } }); }
      draws.push({ key: me.x + me.y, f: () => this.avatar(g, 'me', me.x, me.y, 'person', true) });
      draws.sort((a, b) => a.key - b.key).forEach(d => d.f());
      for (const [id, im] of this.imgs) if (im.seen !== this.frameNo) { im.destroy(); this.imgs.delete(id); }
      const R = LAYOUT.rails;
      if (R) for (const repo of Object.keys(ST.branches)) ST.branches[repo].forEach((c, j) => {
        if (R.y[repo] == null) return;
        const p = P(R.x0 + 0.8 + j * 0.8, R.y[repo], 0.06);
        g.fillStyle(COMMIT[c.state] || 0x6f7a8c, 1).fillCircle(p[0], p[1], c.outside ? 4 : 6);
      });
      // The reach of the avatar: a part inside this circle can take an action.
      ring(g, me.x, me.y, reach, 0xffffff, 0.14, 1);
      if (selected) renderInspect();
    }
  }

  // ---------- what the avatar can do here ----------
  // The nearest gate with a waiting item, or the nearest station with a stopped item, inside the reach.
  function nearby() {
    if (!ST) return null;
    let best = null;
    for (const c of ST.items) {
      if (c.phase !== 'waiting' && !c.stopped) continue;
      const n = spot(c), d = Math.hypot(n.x - me.x, n.y - me.y);
      if (d <= reach && (!best || d < best.d)) best = { d, item: c, node: n };
    }
    return best;
  }
  function act(i) {
    const near = nearby();
    if (!near || near.item.phase !== 'waiting') return;
    const decision = near.item.gate.outcomes[i];
    if (decision) channel.push('decide', { item: near.item.id, decision }).receive('error', r => event('Refused: ' + r.reason, 'bad'));
  }
  function releaseStop() {
    const near = nearby();
    if (near && near.item.stopped) channel.push('release', { item: near.item.id }).receive('error', r => event('Refused: ' + r.reason, 'bad'));
  }
  function updatePrompt() {
    const near = nearby(), el = $('#prompt');
    if (!near) { el.hidden = true; return; }
    const c = near.item;
    const keys = c.phase === 'waiting' ? c.gate.outcomes.map((o, i) => `<kbd>${i + 1}</kbd> ${esc(o)}`).join(' &nbsp; ') : '<kbd>F</kbd> release the stop';
    const html = `<b>${esc(near.node.name)}</b> · ${esc(c.id)} ${esc(c.title || '')}<br>${c.phase === 'waiting' ? 'Waits for a decision: ' : 'Stopped: '}${keys}`;
    if (el.dataset.html !== html) { el.innerHTML = html; el.dataset.html = html; }
    el.hidden = false;
  }
  // ---------- select, inspect, and operate with the pointer ----------
  function setView(v) {
    kTarget = v;
    const b = $('#view'); if (b) b.textContent = v ? 'View: isometric' : 'View: top-down';
  }
  function select(ref) {
    const was = selected;
    selected = ref;
    // The other players see the selection. A selected ghost is held by this player.
    if (channel && !(ref && was && ref.type === was.type && ref.id === was.id)) {
      channel.push('select', { ref: ref && ref.type !== 'kind' ? ref : null });
      if (ref && ref.type === 'ghost') channel.push('draft', { op: 'hold', id: ref.id });
      else if (was && was.type === 'ghost') channel.push('draft', { op: 'drop' });
    }
    if (scene) scene.drawnK = -1;
    const el = $('#inspect');
    if (!ref) { el.hidden = true; el.dataset.html = ''; } else renderInspect();
  }
  const refuse = r => event('Refused: ' + r.reason, 'bad');
  // An action needs the avatar at the part. The avatar walks there, then the action runs.
  function atPart(gx, gy, run) {
    if (Math.hypot(gx - me.x, gy - me.y) <= reach - 0.15) { channel.push('move', { x: me.x, y: me.y }); run(); }
    else { pending = { gx, gy, run }; scene.walkTo(gx, gy, 1.1); }
  }
  const PRIM = { station: ['Jido.Action', n => n.action], gate: ['Jido.Flow await', n => n.await], queue: ['Agent state', n => n.owner], sink: ['Flow output', n => n.flow] };
  const PART = { source: ['Jido.Signal', p => p.signal], store: ['Ash.Resource', p => p.type], agent: ['Jido.Agent', p => p.module], branch: ['Jido.Connect', p => p.connect] };
  const row = (a, b) => (b == null || b === '' ? '' : `<dt>${esc(a)}</dt><dd>${esc(b)}</dd>`);
  function phaseText(c) {
    const name = (tables.N[c.node] || {}).name || c.node;
    return { moving: 'Moves to ', work: 'In work at ', ready: 'Waits at ', waiting: 'Waits for a decision at ', stopped: 'Stopped at ', done: 'Complete at ' }[c.phase] + name;
  }
  function renderInspect() {
    const el = $('#inspect'), { type, id } = selected;
    let html = '';
    if (type === 'item') {
      const c = ST && ST.items.find(i => i.id === id);
      if (!c) html = `<h3>${esc(id)}</h3><p class="sub">This item is not on the floor now.</p>`;
      else {
        html = `<h3>${esc(c.type)} ${esc(c.id)}</h3><p>${esc(c.title || '')}</p><p class="sub">${esc(phaseText(c))}</p>`;
        if (c.phase === 'waiting' && c.gate) html += '<p>' + c.gate.outcomes.map(o => `<button data-decide="${esc(o)}">${esc(o)}</button>`).join(' ') + '</p>';
        if (c.stopped) html += `<p class="bad">${esc((c.stop && c.stop.reason) || 'WorkStop')}</p><p><button data-release="1">Release the stop</button></p>`;
      }
    } else if (type === 'node') {
      const n = tables.N[id], here = ST ? at(n.id).filter(c => c.phase !== 'done') : [], prim = PRIM[n.kind] || ['', () => null];
      html = `<h3>${esc(n.kind)}</h3><p><b>${esc(n.name)}</b></p><p class="sub">${esc(n.doc || '')}</p><dl>${row('Jido', prim[0])}${row('Reference', prim[1](n))}${n.kind === 'station' || n.kind === 'gate' ? row('Slots', here.length + ' of ' + slots(n)) : ''}</dl>`;
      html += here.slice(0, 6).map(c => `<p><a href="#" data-item="${esc(c.id)}">${esc(c.id)}</a> <span class="sub">${esc(c.phase)}</span></p>`).join('') || '<p class="sub">No items here.</p>';
    } else if (type === 'kind') {
      const sp = SPR[id], list = instances(id);
      html = `<h3>${esc(sp.group)}</h3><p>${icon(sp)} <b>${esc(sp.name)}</b></p><p class="sub">${esc(sp.doc)}</p><dl>${row('Jido', sp.jido)}${row('On the floor', list.length)}</dl>`;
      html += list.slice(0, 8).map(i => `<p><a href="#" data-pick="${esc(i.type)}:${esc(i.id)}">${esc(i.name)}</a> <span class="sub">${esc(i.note || '')}</span></p>`).join('');
    } else if (type === 'ghost') {
      const gh = DRAFT.ghosts.find(x => x.id === id);
      if (!gh) html = '<h3>Ghost</h3><p class="sub">This proposal is not in the draft now.</p>';
      else {
        const mine = gh.owner_id === me.id, held = gh.hold && gh.hold.id !== me.id;
        html = `<h3>Ghost · proposed ${esc(gh.kind)}</h3><p><b>${esc(gh.name)}</b></p><p class="sub">${esc(gh.doc || '')}</p><dl>${row('Proposed by', gh.owner + (gh.owner_kind === 'agent' ? ' (Jido agent)' : ''))}${row('Goes after', gh.after_name)}${row('Goes before', gh.before_name)}${row('Held by', held ? gh.hold.name : null)}</dl>`;
        if (gh.reason) html += `<p class="sub">Reason: ${esc(gh.reason)}</p>`;
        html += '<p>' + (mine ? '<span class="sub">Another person must approve your proposal.</span> ' : `<button data-approve="1"${held ? ' disabled' : ''}>Approve and publish</button> `) + `<button data-remove="1"${held ? ' disabled' : ''}>Remove</button></p>`;
        html += `<p class="sub">${build ? 'Click the floor to move this ghost.' : 'Press B for build mode to move this ghost.'}</p>`;
      }
    } else {
      const p = tables.parts[id], prim = PART[p.kind] || ['', () => null];
      html = `<h3>${esc(p.kind)}</h3><p><b>${esc(p.name)}</b></p><dl>${row('Jido', prim[0])}${row('Reference', prim[1](p))}${row('Emits', p.emits)}${row('Limit', p.limit)}</dl>`;
      if (p.kind === 'source' && INFO.submit) html += `<form id="submit"><input name="title" placeholder="Title" autocomplete="off">${INFO.path_field ? '<input name="path" placeholder="File path, for example notes/idea.md" autocomplete="off">' : ''}<textarea name="text" rows="3" placeholder="${INFO.path_field ? 'File content' : 'Text to process'}"></textarea><button>Submit at this source</button></form>`;
      else if (p.kind === 'source') html += '<p class="sub">The demo driver sends the items of this source.</p>';
    }
    if (hasDraft() && (type === 'node' || type === 'part' || type === 'ghost')) {
      const list = (DRAFT.notes || {})[id] || [];
      html += '<h4>Notes</h4>' + (list.map(n => `<p class="note"><b>${esc(n.by)}</b> ${esc(n.text)}</p>`).join('') || '<p class="sub">No notes on this part.</p>') + '<form id="note"><input name="text" maxlength="200" placeholder="Add a note for the other players" autocomplete="off"><button>Add note</button></form>';
    }
    // The panel is not made again while the player types in it.
    if (el.dataset.html !== html && !(typing() && el.contains(document.activeElement))) { el.innerHTML = html; el.dataset.html = html; }
    el.hidden = false;
  }
  const hasDraft = () => !!(INFO.catalog && INFO.catalog.length);
  // ---------- build mode: the shared draft ----------
  function setBuild(v) {
    build = v && hasDraft(); armed = null;
    const b = $('#build'); if (b) b.textContent = build ? 'Build: on' : 'Build: off';
    renderDraft();
  }
  function renderDraft() {
    const el = $('#draft'), b = $('#build'); if (!el || !b) return;
    b.hidden = !hasDraft(); el.hidden = !build; $('#palette').hidden = build;
    if (!build) return;
    const rev = DRAFT.revision || 1;
    let html = `<h3>Build · draft of revision ${rev + 1}</h3><p class="sub">${armed ? 'Click the floor to place the part.' : 'Pick a part, then click the floor. The line continues on revision ' + rev + '.'}</p><h4>Catalog</h4>`;
    html += INFO.catalog.map(c => `<a href="#" data-entry="${esc(c.id)}" class="${armed === c.id ? 'on' : ''}" title="${esc(c.doc)}"><span>${esc(c.name)}</span><b>${esc(c.kind)}</b></a>`).join('');
    html += '<h4>Proposals</h4>' + (DRAFT.ghosts.map(gh => `<a href="#" data-ghost="${esc(gh.id)}" class="${isSel('ghost', gh.id) ? 'on' : ''}"><span>${esc(gh.name)}</span><b>${esc(gh.owner)}</b></a>`).join('') || '<p class="sub">No proposals.</p>');
    html += `<h4>Evidence</h4><p><button data-run="evidence"${busy ? ' disabled' : ''}>${busy ? 'Running' : 'Compare with current'}</button> <button data-run="variant">Start variant</button></p>`;
    const ev = DRAFT.evidence;
    if (ev) html += `<table><tr><th>${ev.seconds} s, same Signals</th><th>Rev ${ev.base_revision}</th><th>Draft</th></tr>` + ev.rows.map(r => `<tr class="${r.current !== r.variant ? 'diff' : ''}"><td>${esc(r.metric)}</td><td>${r.current == null ? '-' : r.current}</td><td>${r.variant == null ? '-' : r.variant}</td></tr>`).join('') + '</table>' + ev.differs.slice(0, 4).map(d => `<p class="sub"><b>${esc(d.item)}</b>: ${esc(d.current)}, and in the draft: ${esc(d.variant)}</p>`).join('');
    if (DRAFT.variant) html += `<p><a class="plain" href="/game/${esc(DRAFT.variant.id)}" target="_blank" rel="noopener">Open the variant floor</a></p>`;
    html += '<h4>Records</h4>' + ((DRAFT.records || []).map(r => `<p class="sub"><b>Rev ${esc(r.revision)}</b> ${esc(r.part)} · proposed by ${esc(r.proposed_by)} · approved by ${esc(r.approved_by)}</p>`).join('') || '<p class="sub">No published changes.</p>');
    if (el.dataset.html !== html) { el.innerHTML = html; el.dataset.html = html; }
  }
  function wireDraft() {
    $('#build').addEventListener('click', () => setBuild(!build));
    $('#draft').addEventListener('click', e => {
      const a = e.target.closest('[data-entry],[data-ghost],[data-run]'); if (!a) return;
      e.preventDefault();
      if (a.dataset.entry) armed = armed === a.dataset.entry ? null : a.dataset.entry;
      else if (a.dataset.ghost) { const gh = DRAFT.ghosts.find(x => x.id === a.dataset.ghost); select({ type: 'ghost', id: a.dataset.ghost }); if (gh) scene.walkTo(gh.x, gh.y, 1.1); }
      else if (a.dataset.run === 'evidence') { busy = true; channel.push('draft', { op: 'evidence' }, 60000).receive('ok', () => { busy = false; renderDraft(); }).receive('error', r => { busy = false; refuse(r); renderDraft(); }).receive('timeout', () => { busy = false; renderDraft(); }); }
      else if (a.dataset.run === 'variant') channel.push('draft', { op: 'variant' }, 30000).receive('error', refuse);
      renderDraft();
    });
  }
  // A new revision: the tables, the labels, and the floor are made again from the new Blueprint.
  function rebuild(reply) {
    BP = reply.blueprint; LAYOUT = reply.layout;
    tables.nodes = []; tables.N = {}; tables.paths = {}; tables.lanes = []; tables.parts = {};
    compile(); if (scene) scene.remake();
  }
  function wireInspect() {
    const el = $('#inspect');
    el.addEventListener('click', e => {
      const t = e.target, c = selected && selected.type === 'item' && ST && ST.items.find(i => i.id === selected.id), n = c && spot(c);
      if (t.dataset.approve) channel.push('draft', { op: 'approve', id: selected.id }).receive('error', refuse);
      else if (t.dataset.remove) channel.push('draft', { op: 'remove', id: selected.id }).receive('error', refuse);
      else if (t.dataset.item) { e.preventDefault(); select({ type: 'item', id: t.dataset.item }); }
      else if (t.dataset.pick) {
        e.preventDefault();
        const [type, id] = t.dataset.pick.split(':'), at = type === 'item' ? items.get(id) : type === 'node' ? tables.N[id] : type === 'part' ? tables.parts[id] : null;
        if (type !== 'none') select({ type, id });
        if (at) scene.walkTo(at.x, at.y, 1.1);
      }
      else if (t.dataset.decide && n) atPart(n.x, n.y, () => channel.push('decide', { item: c.id, decision: t.dataset.decide }).receive('error', refuse));
      else if (t.dataset.release && n) atPart(n.x, n.y, () => channel.push('release', { item: c.id }).receive('error', refuse));
    });
    el.addEventListener('submit', e => {
      e.preventDefault();
      if (e.target.id === 'note') { const nf = e.target; channel.push('draft', { op: 'note', target: selected.id, text: nf.text.value }).receive('ok', () => { nf.reset(); nf.text.blur(); }).receive('error', refuse); return; }
      const f = e.target, p = tables.parts[selected.id], data = { source: p.id, title: f.title.value, text: f.text.value, path: f.path ? f.path.value : '' };
      atPart(p.x, p.y, () => channel.push('submit', data).receive('ok', () => { f.reset(); }).receive('error', refuse));
    });
    $('#view').addEventListener('click', () => setView(kTarget ? 0 : 1));
  }
  // ---------- the palette: each sprite kind of this floor ----------
  // The things of one kind that are on the floor now.
  function instances(kind) {
    const live = ST ? ST.items.filter(c => c.phase !== 'done' && !(c.delay > 0)) : [];
    const item = c => ({ type: 'item', id: c.id, name: c.label || c.id, note: phaseText(c) });
    if (kind === 'waiting') return live.filter(c => c.phase === 'waiting').map(item);
    if (kind === 'stopped') return live.filter(c => c.stopped).map(item);
    if (kind === 'zone') return BP.zones.map(z => ({ type: 'none', id: z.id, name: z.name }));
    if (kind === 'handoff') return Object.keys(LAYOUT.belts).filter(id => LAYOUT.belts[id].handoff.length > 1).map(id => ({ type: 'none', id, name: 'From flow :' + id }));
    if (kind === 'person') return [{ type: 'none', id: me.id, name: me.name + ' (you)' }].concat([...others.values()].filter(o => o.sprite === 'person').map(o => ({ type: 'none', id: o.name, name: o.name })));
    if (kind === 'ghost') return DRAFT.ghosts.map(gh => ({ type: 'ghost', id: gh.id, name: gh.name, note: 'by ' + gh.owner }));
    if (kind === 'reviewer' || kind === 'fixer' || kind === 'operator' || kind === 'planner' || kind === 'coder') return [...others.values()].filter(o => o.sprite === kind).map(o => ({ type: 'none', id: o.name, name: o.name }));
    return live.filter(c => itemKind(c) === kind).map(item)
      .concat(tables.nodes.filter(n => nodeKind(n) === kind && visible(n)).map(n => ({ type: 'node', id: n.id, name: n.name })))
      .concat(Object.values(tables.parts).filter(p => partKind(p) === kind).map(p => ({ type: 'part', id: p.id, name: p.name })));
  }
  // An item kind stays in the palette after its first item, and a part kind is there when the Blueprint has it.
  const known = new Set(['person', 'reviewer', 'operator', 'fixer', 'ghost', 'coder', 'zone', 'handoff', 'waiting', 'stopped']);
  function renderPalette() {
    if (!BP) return;
    let html = '', group = '';
    for (const sp of SPRITES) {
      const n = instances(sp.key).length;
      if (n) known.add(sp.key);
      if (!known.has(sp.key)) continue;
      if (sp.group !== group) { group = sp.group; html += `<h4>${esc(group)}</h4>`; }
      html += `<a href="#" data-kind="${sp.key}" class="${lit(sp.key) ? 'on' : ''}">${icon(sp)}<span>${esc(sp.name)}</span><b>${n}</b></a>`;
    }
    const el = $('#sprites'); if (el.dataset.html !== html) { el.innerHTML = html; el.dataset.html = html; }
  }
  function wirePalette() {
    $('#sprites').addEventListener('click', e => {
      const a = e.target.closest('[data-kind]'); if (!a) return;
      e.preventDefault(); select(lit(a.dataset.kind) ? null : { type: 'kind', id: a.dataset.kind }); renderPalette();
    });
    setInterval(renderPalette, 400);
  }
  function event(msg, kind) {
    const li = document.createElement('li'); li.textContent = msg; li.className = kind || '';
    const ol = $('#events'); ol.prepend(li); while (ol.children.length > 9) ol.lastChild.remove();
  }

  // ---------- players ----------
  function syncPlayers() {
    const list = presence.list((id, { metas }) => ({ id, ...metas[0] }));
    const live = new Set(list.map(p => p.id));
    for (const p of list) {
      if (p.id === me.id || !scene) continue;
      let o = others.get(p.id);
      if (!o) {
        o = { x: p.x, y: p.y, tx: p.x, ty: p.y, agent: p.kind === 'agent', sprite: playerKind(p), name: p.name, label: text(scene, 0, 0, p.name + (p.kind === 'agent' ? ' (Jido agent)' : ''), 10, p.kind === 'agent' ? '#ffd77a' : '#9dc6ff').setDepth(21) };
        others.set(p.id, o);
      }
    }
    for (const [id, o] of others) if (!live.has(id)) { o.label.destroy(); others.delete(id); }
    $('#players').innerHTML = list.sort((a, b) => a.name.localeCompare(b.name)).map(p => `<li class="${p.kind}"><i></i>${esc(p.name)}${p.id === me.id ? ' (you)' : ''}<span>${p.kind === 'agent' ? 'Jido agent' : 'person'}</span></li>`).join('');
  }

  // ---------- start ----------
  window.addEventListener('DOMContentLoaded', () => {
    let name = '';
    try { name = localStorage.getItem('floor-name') || ''; } catch (_) { /* storage can be off */ }
    fetch('/assets/sprites/atlas.json').then(r => r.json()).then(j => { ATLAS = j; }).catch(() => {});
    const socket = new window.Phoenix.Socket('/socket', {});
    socket.connect();
    channel = socket.channel('floor:' + factory, { name });
    presence = new window.Phoenix.Presence(channel);
    presence.onSync(syncPlayers);
    channel.on('moved', ({ id, x, y }) => { const o = others.get(id); if (o) { o.tx = x; o.ty = y; } });
    let stateAt = Date.now();
    // When the floor state stops, ask the server. If the factory is gone, go to the one that took its place.
    setInterval(() => { if (Date.now() - stateAt > 6000) channel.push('alive', {}).receive('error', r => { if (r.successor) window.location.replace('/game/' + r.successor); else $('#help').textContent = 'This factory stopped.'; }); }, 4000);
    channel.on('state', state => {
      ST = state; stateAt = Date.now();
      $('#stats').textContent = `T+${Math.floor(state.t / 60)}:${String(Math.floor(state.t % 60)).padStart(2, '0')} · gates ${state.gates} · ${state.items.filter(i => i.phase === 'waiting').length} open gates · ${state.items.filter(i => i.stopped).length} stops`;
    });
    channel.on('event', ({ text: msg, kind }) => event(msg, kind));
    channel.on('draft', d => { DRAFT = d; if (selected && selected.type === 'ghost' && !d.ghosts.some(gh => gh.id === selected.id)) select(null); renderDraft(); });
    channel.on('revised', reply => { rebuild(reply); event('Revision ' + reply.revision + ' is on the floor.', ''); });
    channel.on('selected', ({ id, ref }) => { peers[id] = Object.assign(peers[id] || {}, { ref }); });
    channel.on('pointer', ({ id, x, y }) => { peers[id] = Object.assign(peers[id] || {}, { px: x, py: y, at: scene ? scene.time.now : 0 }); });
    channel.join().receive('ok', reply => {
      me = reply.you; reach = reply.reach; BP = reply.blueprint; LAYOUT = reply.layout; INFO = reply; sizeWorld(); compile(); wireInspect(); wirePalette(); wireDraft(); setView(1); setBuild(false);
      const game = new Phaser.Game({ type: Phaser.AUTO, parent: 'game', backgroundColor: '#12161d', scale: { mode: Phaser.Scale.RESIZE, width: window.innerWidth, height: window.innerHeight }, physics: { default: 'arcade' }, scene: Floor });
      window.__game = { game, get me() { return me; }, get state() { return ST; }, get hits() { return hits; }, get selected() { return selected; }, get view() { return k; }, tables, nearby, act, releaseStop, others, setView, select, SPRITES, instances, peers, setBuild, get draft() { return DRAFT; }, arm(id) { armed = id; renderDraft(); }, clickAt(gx, gy) { const p = P(gx, gy); scene.click(p[0], p[1]); },
        teleport(x, y) { scene.me.setPosition(WX(x), WY(y)); } };
      event('You are on the floor. Click a part, or walk to a gate to decide.', '');
    }).receive('error', r => { if (r.successor) { window.location.replace('/game/' + r.successor); return; } channel.leave(); $('#help').textContent = 'The floor did not open: ' + (r.reason || 'error'); });
  });
})();
