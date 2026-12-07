// One Jidoka install as one world. The world is a projection of an event
// stream: each change on the screen comes from one event. An avatar walk is an
// animation between two events, and no work waits for a walk.
(async function () {
  const world = await (await fetch('world.json')).json();

  const TW = 64, TH = 32, ACCENT = 0xf2b84b, RED = 0xe5484d;
  const P = (x, y) => ({ x: (x - y) * TW / 2, y: (x + y) * TH / 2 });
  const iso = (dx, dy, dz = 0) => ({ x: (dx - dy) * TW / 2, y: (dx + dy) * TH / 2 - dz });
  const shade = (c, f) => {
    const ch = (s) => Math.min(255, Math.round(((c >> s) & 255) * f));
    return (ch(16) << 16) | (ch(8) << 8) | ch(0);
  };
  const esc = (s) => String(s).replace(/[&<>"]/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' }[c]));
  const key = (ref) => `${ref.kind}:${ref.id}`;

  // ---------------------------------------------------------------- layout
  // The layout comes from the links and the traffic, and it does not change
  // while the world runs. A district is one Realm with the Agents that use it
  // most. Agents with no Realm are in the Core district.
  const traffic = {};
  for (const ev of window.JidokaSim.script()) {
    const ref = ev.name === 'jido.agent_server.turn.start' ? ev.source : ev.name === 'jido.ai.tool.start' ? ev.place : null;
    if (ref && (ref.kind === 'room' || ref.kind === 'realm')) {
      traffic[ev.agent] = traffic[ev.agent] || {};
      traffic[ev.agent][key(ref)] = (traffic[ev.agent][key(ref)] || 0) + 1;
    }
  }
  const use = (agent, ref) => (traffic[agent] || {})[key(ref)] || 0;

  const districts = [{ id: 'core', name: 'Core', homes: [], rooms: [], realm: null },
    ...world.realms.map((r) => ({ id: r.id, name: `Realm ${r.name}`, homes: [], rooms: [], realm: r }))];
  const districtOf = {};
  world.agents.forEach((a) => {
    const best = [...a.realms].sort((x, y) => use(a.id, { kind: 'realm', id: y }) - use(a.id, { kind: 'realm', id: x }))[0];
    districtOf[a.id] = best || 'core';
  });
  const index = (id) => districts.findIndex((d) => d.id === id);
  world.rooms.forEach((r) => {
    const score = {};
    world.agents.filter((a) => a.rooms.includes(r.id)).forEach((a) => {
      score[districtOf[a.id]] = (score[districtOf[a.id]] || 0) + 1 + use(a.id, { kind: 'room', id: r.id });
    });
    const best = Object.keys(score).sort((x, y) => score[y] - score[x])[0] || 'core';
    districts[index(best)].rooms.push(r);
  });
  // In a district, a home is nearer to the side of the other districts that it uses.
  const pull = (a) => {
    const refs = [...a.rooms.map((id) => districts.find((d) => d.rooms.some((r) => r.id === id)).id), ...a.realms];
    return refs.reduce((s, id) => s + index(id), 0) / Math.max(1, refs.length);
  };
  world.agents.forEach((a) => districts[index(districtOf[a.id])].homes.push(a));
  districts.forEach((d) => d.homes.sort((x, y) => pull(x) - pull(y)));

  const rooms = {}, realms = {}, agents = {};
  let cursor = 6.5;
  districts.forEach((d) => {
    d.w = Math.max(d.homes.length * 7, d.rooms.length * 6.5, 9);
    d.x0 = cursor; d.x1 = cursor + d.w; cursor = d.x1 + 1.5;
    const spread = (n, i) => d.x0 + d.w * (i + 0.5) / n;
    d.homes.forEach((a, i) => { a.at = { x: spread(d.homes.length, i), y: 5 }; });
    d.rooms.forEach((r, i) => { rooms[r.id] = { ...r, x: spread(d.rooms.length, i), y: 12.5, messages: [] }; });
    if (d.realm) realms[d.realm.id] = { ...d.realm, x: (d.x0 + d.x1) / 2, y: 19.5, base: d.realm.files || 0, added: [] };
  });
  const BOUNDS = { w: cursor, h: 24 };
  const tower = { x: 3, y: 7 }, gate = { x: 3, y: 17 };

  world.agents.forEach((a, i) => {
    agents[a.id] = { def: a, color: Number(a.color), slot: i, home: a.at, total: { tokens: 0, cost: 0 }, turns: 0 };
  });
  const homeSpot = (a) => ({ x: a.home.x - 0.8, y: a.home.y + 3.1 });

  // The state that events change. A seek builds it again from zero.
  function reset() {
    Object.values(agents).forEach((a) => {
      const h = homeSpot(a);
      Object.assign(a, {
        active: a.def.active, inbox: [], step: null, stage: null, lap: 0, turn: null, trace: [], turns: 0,
        mode: null, blocked: null, carry: false, bubble: null, lastStatus: null,
        spend: { tokens: 0, cost: 0 }, total: { tokens: 0, cost: 0 },
        doing: a.def.active ? 'Idle at home' : 'Passivated',
        av: { x: h.x, y: h.y, tx: h.x, ty: h.y }, trail: [], token: null,
      });
    });
    Object.values(rooms).forEach((r) => { r.messages = []; });
    Object.values(realms).forEach((r) => { r.added = []; });
    Object.keys(heat).forEach((k) => delete heat[k]);
    history.length = 0;
  }

  const placeOf = (ref) => {
    if (!ref) return null;
    if (ref.kind === 'room') return rooms[ref.id];
    if (ref.kind === 'realm') return realms[ref.id];
    if (ref.kind === 'surface') return gate;
    if (ref.kind === 'schedule') return tower;
    return null;
  };
  const spot = (agent, ref) => {
    const p = placeOf(ref);
    if (!p || ref.kind === 'schedule') return homeSpot(agent);
    if (ref.kind === 'room') {
      const a = 0.9 + agent.slot * 1.57;
      return { x: p.x + Math.cos(a) * 1.7, y: p.y + Math.sin(a) * 1.7 };
    }
    return { x: p.x - 1.5 + agent.slot * 0.95, y: p.y + 2.2 };
  };

  // ----------------------------------------------------------------- state
  let speed = 1, selected = null, scene = null, follow = false;
  const labels = [], heat = {}, history = [];
  const logEl = document.getElementById('log');
  const inspect = document.getElementById('inspect');
  const sim = window.JidokaSim.Sim(apply, reset);
  reset();

  // Heat is recent traffic. It decays with the time of the events.
  const bump = (k, at) => { const h = heat[k] || { v: 0, t: at }; heat[k] = { v: h.v * Math.exp(-(at - h.t) / 30) + 1, t: at }; };
  const warm = (k) => (heat[k] ? heat[k].v * Math.exp(-(sim.now - heat[k].t) / 30) : 0);

  // ---------------------------------------------------------------- events
  function apply(ev, quiet) {
    const agent = agents[ev.agent];
    history.push(ev);
    if (agent && ev.item && ev.item === agent.turn) agent.trace.push(ev);
    const fx = scene && !quiet;

    switch (ev.name) {
      case 'jidoka.chat.message': {
        const room = rooms[ev.room];
        room.messages.unshift({ by: ev.kind === 'agent' ? agents[ev.by].def.name : ev.by, text: ev.text });
        room.messages.length = Math.min(room.messages.length, 6);
        bump(key({ kind: 'room', id: room.id }), ev.at);
        if (fx) scene.say(room, ev);
        break;
      }
      case 'jidoka.schedule.due': if (fx) scene.pulse('tower'); break;
      case 'jidoka.link.request': if (fx) scene.pulse('gate'); break;
      case 'jidoka.inbox.accepted':
        agent.inbox.push({ id: ev.item, source: ev.source });
        if (fx) scene.deliver(ev.source, agent);
        break;
      case 'jido.agent_server.lifecycle.start': agent.active = true; agent.doing = 'Restored from its checkpoint'; break;
      case 'jido.agent_server.lifecycle.stop': agent.active = false; agent.doing = 'Passivated'; agent.step = null; break;
      case 'jido.agent_server.turn.start': {
        agent.inbox = agent.inbox.filter((i) => i.id !== ev.item);
        Object.assign(agent, { turn: ev.item, trace: [ev], step: null, stage: null, lap: 0, carry: true, blocked: null, lastStatus: null, spend: { tokens: 0, cost: 0 } });
        const inRoom = ev.source.kind === 'room';
        go(agent, inRoom ? spot(agent, ev.source) : homeSpot(agent), inRoom ? ev.source : null, ev, quiet);
        agent.doing = inRoom ? `Turn ${ev.item}: goes to ${rooms[ev.source.id].name}` : `Turn ${ev.item}: starts at home`;
        break;
      }
      case 'jido.action.start': agent.step = ev.step; agent.stage = ev.step; agent.mode = null; break;
      case 'jido.ai.model.start':
        Object.assign(agent, { step: 'loop', stage: 'model', mode: 'think', lap: agent.lap + 1, bubble: ev.model });
        agent.doing = `Turn ${agent.turn}: model call ${agent.lap}`;
        break;
      case 'jido.ai.model.stop':
        agent.mode = null; agent.bubble = null;
        for (const s of [agent.spend, agent.total]) { s.tokens += ev.tokens; s.cost += ev.cost; }
        break;
      case 'jido.ai.limit.exceeded':
        agent.blocked = `Limit exceeded: ${ev.limit}`; agent.doing = `Turn ${agent.turn}: ${agent.blocked}`;
        break;
      case 'jido.ai.tool.review.requested':
        agent.stage = 'tool'; agent.blocked = `Review needed: ${ev.tool}`; agent.doing = `Turn ${agent.turn}: waits for a review of ${ev.tool}`;
        break;
      case 'jido.ai.tool.review.decided': agent.blocked = null; agent.doing = `Turn ${agent.turn}: ${ev.by} ${ev.decision} ${ev.tool}`; break;
      case 'jido.ai.tool.start': {
        Object.assign(agent, { step: 'loop', stage: 'tool', mode: 'tool', bubble: ev.tool });
        if (ev.place) go(agent, spot(agent, ev.place), ev.place, ev, quiet);
        const where = ev.place ? ` at ${ev.place.kind === 'surface' ? 'the gate' : placeOf(ev.place).name}` : '';
        agent.doing = `Turn ${agent.turn}: tool ${ev.tool}${where}`;
        break;
      }
      case 'jido.ai.tool.stop': agent.mode = null; agent.bubble = null; break;
      // A write to a Realm leaves a product: one file.
      case 'jidoka.link.write.result':
        if (ev.operation === 'realm.write_file') {
          const realm = realms[ev.place.id];
          realm.added.push(`${ev.path} (${agent.def.name})`);
          if (fx) { scene.realm(realm); scene.pulse('realm:' + realm.id); }
        }
        break;
      case 'jido.agent_server.turn.settled':
        Object.assign(agent, { turns: agent.turns + 1, step: null, stage: null, turn: null, carry: false, mode: null, bubble: null, lastStatus: ev.status });
        if (ev.status !== 'blocked') agent.blocked = null;
        agent.doing = ev.status === 'blocked' ? `Last Turn was blocked. ${agent.blocked}` : agent.inbox.length ? 'Goes home for the next item' : 'Idle at home';
        go(agent, homeSpot(agent), null, ev, quiet);
        if (fx) scene.result(agent, ev.status);
        break;
    }

    if (!quiet) {
      write(ev);
      if (scene) scene.refresh(agent);
      if (selected) render();
    }
  }

  function go(agent, to, ref, ev, quiet) {
    agent.av.tx = to.x; agent.av.ty = to.y;
    if (ref) { bump(key(ref), ev.at); bump(`${agent.def.id}|${key(ref)}`, ev.at); }
    if (quiet) agent.trail.push({ x: to.x, y: to.y, t: ev.at });
  }

  function line(ev) {
    const detail = ev.step || ev.tool || ev.model || ev.operation || ev.limit || ev.signal || ev.text || (ev.source && `${ev.source.kind} ${ev.source.id}`) || ev.status || '';
    return `<li class="${ev.real ? 'real' : 'proposed'}"><code>${esc(ev.name)}</code> <span>${esc([ev.agent, ev.item, detail].filter(Boolean).join(' · '))}</span></li>`;
  }
  function write(ev) {
    logEl.insertAdjacentHTML('afterbegin', line(ev));
    while (logEl.children.length > 60) logEl.lastChild.remove();
  }

  // ------------------------------------------------------------- inspector
  function select(sel) { selected = sel; inspect.hidden = !sel; if (sel) render(); if (!sel || sel.kind !== 'agent') setFollow(false); }
  const money = (n) => `$${n.toFixed(4)}`;

  function render() {
    const { kind, id } = selected;
    const rows = (pairs) => `<dl>${pairs.map(([k, v]) => `<dt>${esc(k)}</dt><dd>${v}</dd>`).join('')}</dl>`;
    const code = (s) => `<code>${esc(s)}</code>`;
    const list = (xs) => (xs.length ? xs.map(esc).join(', ') : '–');
    let html = '<button class="close">Close</button>';

    if (kind === 'agent') {
      const a = agents[id], d = a.def;
      html += `<h3>${esc(d.name)}</h3><div class="kind">Agent Definition and its Agent Instance · ${esc(d.role)}</div>`;
      html += rows([
        ['Now', `<b>${esc(a.doing)}</b>`],
        ['Instance', a.active ? 'Active' : 'Passivated'],
        ['Inbox', a.inbox.length ? a.inbox.map((i) => code(i.id)).join(' ') : 'Empty'],
        ['This Turn', a.turn ? `${a.lap} model calls · ${a.spend.tokens} tokens · ${money(a.spend.cost)}` : '–'],
        ['All Turns', `${a.turns} done · ${a.total.tokens} tokens · ${money(a.total.cost)}`],
        ['Agent ID', code(d.id)],
        ['Revision', esc(d.revision)],
        ['Model', code(d.model)],
        ['Flow', code(`${d.flow.id} v${d.flow.vsn}`)],
        ['Plugins', list(d.plugins)],
        ['Actions', d.actions.map(code).join(' ') || '–'],
        ['Rooms', list(d.rooms.map((r) => rooms[r].name))],
        ['Realms', list(d.realms)],
        ['Schedules', d.schedules.map((s) => `${code(s.cron)} → ${code(s.signal)}`).join('<br>') || '–'],
      ]);
      html += `<div class="steps">${d.steps.map((s) => `<span class="${s === a.step ? 'on' : ''}">${esc(s)}</span>`).join('')}</div>`;
      if (a.trace.length) {
        html += `<h2>Trace of the ${a.turn ? 'current' : 'last'} Turn</h2><ol>${a.trace.map((e) => `<li>${code(e.name)} ${esc(e.step || e.tool || e.model || e.operation || e.limit || e.status || '')}</li>`).join('')}</ol>`;
      }
    } else if (kind === 'room') {
      const r = rooms[id];
      const members = Object.values(agents).filter((a) => a.def.rooms.includes(id)).map((a) => a.def.name);
      html += `<h3>${esc(r.name)}</h3><div class="kind">Chat Room · ${esc(r.kind)}</div>`;
      html += rows([['Room ID', code(r.id)], ['People', list(r.people)], ['Agents', list(members)]]);
      html += `<h2 style="margin-top:8px">Last messages</h2><ol>${r.messages.map((m) => `<li><b>${esc(m.by)}:</b> ${esc(m.text)}</li>`).join('') || '<li>None</li>'}</ol>`;
    } else if (kind === 'realm') {
      const r = realms[id];
      const bound = Object.values(agents).filter((a) => a.def.realms.includes(id));
      const here = bound.filter((a) => Math.hypot(a.av.x - r.x, a.av.y - (r.y + 2.2)) < 2.4).map((a) => a.def.name);
      html += `<h3>${esc(r.name)}</h3><div class="kind">Realm · ${esc(r.doc)}</div>`;
      html += rows([['Realm ID', code(r.id)], ['Files', esc(r.base + r.added.length)], ['Bound Agents', list(bound.map((a) => a.def.name))], ['Here now', list(here)]]);
      html += `<h2 style="margin-top:8px">New files</h2><ol>${r.added.map((f) => `<li>${esc(f)}</li>`).join('') || '<li>None</li>'}</ol>`;
    } else if (kind === 'tower') {
      const all = Object.values(agents).flatMap((a) => a.def.schedules.map((s) => `${code(s.id)} ${code(s.cron)} → ${esc(a.def.name)} (${code(s.signal)})`));
      html += `<h3>Schedules</h3><div class="kind">Each Schedule is one durable delayed or recurring Signal for one Agent</div>${all.join('<br>')}`;
    } else if (kind === 'gate') {
      html += `<h3>Gate</h3><div class="kind">Operation Surfaces: ${world.surfaces.map((s) => esc(s.name)).join(', ')}</div><p>Work from a machine client comes in here. An Agent that uses a tool outside Jidoka stands here.</p>`;
    }
    inspect.innerHTML = html;
    inspect.querySelector('.close').onclick = () => select(null);
  }

  // The Flow floor of a home, in screen units: u is across, v is down.
  // The reasoning loop is a ring. The item goes around it once for each model call.
  const FLOOR = {
    start_request: { u: -3.5, v: 0, name: 'start_request', drop: 0.5 },
    input_guard: { u: -2.6, v: 0, name: 'input_guard', drop: 1.15 },
    initialize: { u: -1.7, v: 0, name: 'initialize', drop: 0.5 },
    model: { u: 0.5, v: -1.25, name: 'model call' },
    tool: { u: 0.5, v: 1.25, name: 'tool bench' },
    continuation: { u: 2.7, v: 0, name: 'continuation' },
  };
  const RING = { u: 0.5, v: 0, ru: 1.25, rv: 1.25 };
  const uv = (u, v, z = 0) => ({ x: u * 32, y: v * 16 - z });

  // ----------------------------------------------------------------- scene
  class World extends Phaser.Scene {
    create() {
      scene = this;
      this.hits = [];
      this.parts = {};
      this.ground();
      this.heatG = this.add.graphics().setDepth(-500);
      this.trailG = this.add.graphics().setDepth(-400);
      this.part('tower', tower, 'Schedules', (g) => {
        box(g, 0.55, 0.55, 78, 0x555b70);
        const f = iso(0, 0.55, 58);
        g.fillStyle(0xe7e9f0, 1).fillCircle(f.x, f.y, 8);
        g.lineStyle(2, 0x1d212c, 1).lineBetween(f.x, f.y, f.x + 4, f.y - 5);
      }, 92, { kind: 'tower' });
      this.part('gate', gate, 'MCP · A2A', (g) => {
        box(g, 0.25, 0.25, 46, 0x666d85, 0, -0.9, 0.9);
        box(g, 0.25, 0.25, 46, 0x666d85, 0, 0.9, -0.9);
        const a = iso(-0.9, 0.9, 46), b = iso(0.9, -0.9, 46);
        g.lineStyle(7, 0x868ea8, 1).lineBetween(a.x, a.y - 3, b.x, b.y - 3);
      }, 64, { kind: 'gate' });
      // A plaza is round. A home has a pitched roof. A Realm is a low store.
      Object.values(rooms).forEach((r) => {
        const c = this.part('room:' + r.id, r, r.name, (g) => {
          g.fillStyle(0x2b3145, 1).fillEllipse(0, 0, 176, 88);
          g.lineStyle(2, 0x4a5270, 1).strokeEllipse(0, 0, 176, 88).strokeEllipse(0, 0, 96, 48);
          for (let i = 0; i < 6; i++) g.fillStyle(0x5a6280, 1).fillEllipse(Math.cos(i * 1.047) * 68, Math.sin(i * 1.047) * 34, 12, 6);
        }, 34, { kind: 'room', id: r.id });
        r.board = this.add.text(0, 6, '', { fontFamily: '-apple-system, sans-serif', fontSize: '9px', color: '#c9cede', align: 'center', wordWrap: { width: 150 } }).setOrigin(0.5, 0).setResolution(3);
        c.add(r.board);
      });
      Object.values(realms).forEach((r) => {
        const c = this.part('realm:' + r.id, r, '', (g) => box(g, 1.9, 1.2, 14, 0x4a5550), 62, { kind: 'realm', id: r.id });
        r.title = c.list[1];
        r.stack = this.add.graphics();
        c.add(r.stack);
        this.realm(r);
      });
      Object.values(agents).forEach((a) => this.home(a));
      Object.values(agents).forEach((a) => this.avatar(a));

      const cam = this.cameras.main;
      this.fit();
      this.input.on('pointermove', (p) => {
        if (!p.isDown) return;
        if (Phaser.Math.Distance.Between(p.downX, p.downY, p.x, p.y) > 6) setFollow(false);
        cam.scrollX -= (p.x - p.prevPosition.x) / cam.zoom;
        cam.scrollY -= (p.y - p.prevPosition.y) / cam.zoom;
      });
      this.input.on('wheel', (p, _o, _dx, dy) => this.zoom(dy > 0 ? 0.88 : 1.14));
      this.input.on('pointerup', (p) => {
        if (Phaser.Math.Distance.Between(p.downX, p.downY, p.upX, p.upY) > 6) return;
        const w = cam.getWorldPoint(p.x, p.y);
        const r = 20 * Phaser.Math.Clamp(0.8 / cam.zoom, 1, 2.4);
        const avatars = Object.values(agents).map((a) => ({ x: a.node.x, y: a.node.y - 12, r, sel: { kind: 'agent', id: a.def.id } }));
        const hit = [...avatars, ...this.hits].find((h) => Math.hypot(h.x - w.x, h.y - w.y) < h.r);
        select(hit ? hit.sel : null);
      });
      this.scale.on('resize', () => this.fit());
    }

    fit() {
      const cam = this.cameras.main, c = P(BOUNDS.w / 2, BOUNDS.h / 2), span = (BOUNDS.w + BOUNDS.h) * 32;
      this.base = Math.min(this.scale.width / (span * 0.9), this.scale.height / (span * 0.52));
      cam.setZoom(this.base);
      cam.centerOn(c.x, c.y);
    }
    zoom(f) { const cam = this.cameras.main; cam.setZoom(Phaser.Math.Clamp(cam.zoom * f, 0.25, 2.8)); }
    focus(x, y, z) { const p = P(x, y); this.cameras.main.setZoom(z); this.cameras.main.centerOn(p.x, p.y); }

    ground() {
      const g = this.add.graphics().setDepth(-1000);
      const quad = (x0, y0, x1, y1) => [P(x0, y0), P(x1, y0), P(x1, y1), P(x0, y1)];
      g.fillStyle(0x171a23, 1).fillPoints(quad(0, 0, BOUNDS.w, BOUNDS.h), true);
      g.lineStyle(2, 0x2c3142, 1).strokePoints(quad(0, 0, BOUNDS.w, BOUNDS.h), true);
      districts.forEach((d, i) => {
        const q = quad(d.x0, 1, d.x1, BOUNDS.h - 1);
        g.fillStyle(i % 2 ? 0x1d2130 : 0x1b202b, 1).fillPoints(q, true);
        g.lineStyle(1, 0x333a50, 1).strokePoints(q, true);
        const p = P(d.x0 + 1.6, BOUNDS.h - 2.4);
        const t = this.add.text(p.x, p.y, d.name.toUpperCase(), { fontFamily: '-apple-system, sans-serif', fontSize: '11px', color: '#7b8198' }).setOrigin(0.5, 0).setResolution(2).setDepth(-900);
        labels.push(t);
      });
    }

    label(text, x, y, size = 13, color = '#e7e9f0') {
      const t = this.add.text(x, y, text, { fontFamily: '-apple-system, Inter, sans-serif', fontSize: size + 'px', color, stroke: '#12141b', strokeThickness: 4 }).setOrigin(0.5, 1).setResolution(2);
      labels.push(t);
      return t;
    }

    part(k, at, name, draw, top, sel) {
      const p = P(at.x, at.y);
      const c = this.add.container(p.x, p.y).setDepth(at.x + at.y);
      const g = this.add.graphics();
      draw(g);
      c.add([g, this.label(name, 0, -top)]);
      this.parts[k] = c;
      this.hits.push({ x: p.x, y: p.y - top / 3, r: 56, sel });
      return c;
    }

    // The files of a Realm. Each write adds one sheet.
    realm(r) {
      const n = r.base + r.added.length;
      r.title.setText(`Realm · ${r.name} · ${n} files`);
      r.stack.clear();
      for (let i = 0; i < Math.min(n, 30); i++) {
        const pile = i % 3, level = Math.floor(i / 3), fresh = i >= r.base;
        box(r.stack, 0.42, 0.3, 3, fresh ? ACCENT : 0xdcd8c4, 14 + level * 4, -1.1 + pile * 1.1, 0);
      }
    }

    home(a) {
      const A = 2.2, p = P(a.home.x, a.home.y);
      const c = this.add.container(p.x, p.y).setDepth(a.home.x + a.home.y);
      const roof = shade(a.color, 0.8);
      a.shell = this.add.graphics();
      box(a.shell, A, A, 34, 0x3a4054);
      const q = (dx, dy, dz) => iso(dx, dy, 34 + dz);
      a.shell.fillStyle(shade(roof, 0.6), 1).fillPoints([q(-A, -A, 0), q(A, -A, 0), q(A, 0, 26), q(-A, 0, 26)], true);
      a.shell.fillStyle(shade(0x3a4054, 0.7), 1).fillPoints([q(A, -A, 0), q(A, A, 0), q(A, 0, 26)], true);
      a.shell.fillStyle(roof, 1).fillPoints([q(-A, A, 0), q(A, A, 0), q(A, 0, 26), q(-A, 0, 26)], true);
      const d = iso(-0.8, A, 0);
      a.shell.fillStyle(0x1d212c, 1).fillRect(d.x - 8, d.y - 24, 16, 24);

      a.inside = this.add.container(0, 0);
      a.floor = this.add.graphics();
      const texts = Object.values(FLOOR).map((s) => {
        const at = uv(s.u, s.v + (s.v < 0 ? -2.0 : s.v > 0 ? 0.55 : s.drop || 0.5));
        return this.add.text(at.x, at.y, s.name, { fontFamily: 'ui-monospace, Menlo, monospace', fontSize: '6px', color: '#9aa1b8' }).setOrigin(0.5, 0).setResolution(4);
      });
      a.lapText = this.add.text(uv(RING.u + 1.9, 0).x, uv(0, -0.9).y, '', { fontFamily: '-apple-system, sans-serif', fontSize: '7px', color: '#f2b84b' }).setOrigin(0.5, 0.5).setResolution(4);
      a.inside.add([a.floor, ...texts, a.lapText]);

      a.lamp = this.add.graphics();
      a.title = this.label('', 0, -78);
      c.add([a.shell, a.inside, a.lamp, a.title]);

      const mp = P(a.home.x + 1.0, a.home.y + 3.1);
      const mc = this.add.container(mp.x, mp.y).setDepth(a.home.x + a.home.y + 4.2);
      const mg = this.add.graphics();
      box(mg, 0.28, 0.28, 12, 0xb9bdc9);
      a.count = this.add.text(0, -24, '', { fontFamily: '-apple-system, sans-serif', fontSize: '11px', color: '#12141b', backgroundColor: '#f2b84b', padding: { x: 4, y: 1 } }).setOrigin(0.5, 1).setResolution(2);
      labels.push(a.count);
      mc.add([mg, a.count]);
      a.mail = mp;
      this.hits.push({ x: p.x, y: p.y - 20, r: 70, sel: { kind: 'agent', id: a.def.id } });
      this.refresh(a);
    }

    avatar(a) {
      const p = P(a.av.x, a.av.y);
      a.node = this.add.container(p.x, p.y);
      a.body = this.add.graphics();
      a.body.fillStyle(0x000000, 0.3).fillEllipse(0, 1, 18, 8);
      a.body.fillStyle(shade(a.color, 0.75), 1).fillRoundedRect(-7, -18, 14, 16, 4);
      a.body.fillStyle(a.color, 1).fillCircle(0, -24, 7);
      a.body.fillStyle(0x12141b, 1).fillRect(-4, -26, 8, 3);
      a.fx = this.add.graphics();
      const font = { fontFamily: '-apple-system, sans-serif', fontSize: '10px', color: '#f2f3f7', stroke: '#12141b', strokeThickness: 3 };
      a.tag = this.add.text(0, -44, a.def.name, font).setOrigin(0.5, 1).setResolution(2);
      a.talk = this.add.text(0, -57, '', { fontFamily: 'ui-monospace, Menlo, monospace', fontSize: '9px', color: '#c9cede', stroke: '#12141b', strokeThickness: 3 }).setOrigin(0.5, 1).setResolution(2);
      a.node.add([a.body, a.fx, a.tag, a.talk]);
    }

    // Draws the parts of one home that follow the state of its Agent.
    refresh(a) {
      if (!a || !a.title) return;
      a.title.setText(`${a.def.name} · rev ${a.def.revision}`);
      const color = !a.active ? 0x3a3f4f : a.blocked ? RED : a.turn ? ACCENT : 0x8b90a0;
      const l = iso(0, 0, 70);
      a.lamp.clear().fillStyle(0x12141b, 1).fillCircle(l.x, l.y, 8).fillStyle(color, 1).fillCircle(l.x, l.y, 6);
      a.count.setText(a.inbox.length ? String(a.inbox.length) : '').setVisible(a.inbox.length > 0);
    }

    // The open home: the Flow as a floor, with the item of the current Turn.
    floor(a, dt) {
      const g = a.floor.clear(), on = (k) => a.stage === k;
      const d = [uv(-4.4, 0), uv(0, -4.4), uv(4.4, 0), uv(0, 4.4)];
      g.fillStyle(0x20253a, 1).fillPoints(d, true);
      g.lineStyle(1.5, 0x3d4563, 1).strokePoints(d, true);
      // The belt: three steps in, the ring, one step out.
      g.lineStyle(3, 0x39405a, 1).lineBetween(uv(-3.9, 0).x, 0, uv(RING.u - RING.ru, 0).x, 0).lineBetween(uv(RING.u + RING.ru, 0).x, 0, uv(3.5, 0).x, 0);
      g.lineStyle(3, a.stage === 'model' || a.stage === 'tool' ? shade(ACCENT, 0.7) : 0x39405a, 1).strokeEllipse(uv(RING.u, 0).x, 0, RING.ru * 64, RING.rv * 32);
      for (const [k, s] of Object.entries(FLOOR)) {
        const c = uv(s.u, s.v), big = k === 'model' || k === 'tool';
        const dx = (s.u + s.v) / 2, dy = (s.v - s.u) / 2;
        box(g, big ? 0.3 : 0.2, big ? 0.3 : 0.2, on(k) ? 15 : 10, on(k) ? ACCENT : k === 'tool' ? 0x6a7288 : 0x565d76, 0, dx, dy);
        if (k === 'model') g.fillStyle(0xe7e9f0, on(k) ? 1 : 0.5).fillCircle(c.x, c.y - (on(k) ? 20 : 15), 2.5);
      }
      // One mark on the ring for each lap of this Turn.
      for (let i = 0; i < a.lap; i++) {
        const t = -Math.PI / 2 + (i + 1) * 0.5;
        g.fillStyle(ACCENT, 1).fillCircle(uv(RING.u, 0).x + Math.cos(t) * RING.ru * 32 * 0.72, Math.sin(t) * RING.rv * 16 * 0.72, 1.8);
      }
      a.lapText.setText(a.turn ? `lap ${a.lap}` : '');
      const target = a.stage ? FLOOR[a.stage] : null;
      if (!target) { a.token = null; return; }
      a.token = a.token || { u: -3.9, v: 0 };
      const f = Math.min(1, dt * 6);
      a.token.u += (target.u - a.token.u) * f; a.token.v += (target.v - a.token.v) * f;
      const t = uv(a.token.u, a.token.v, 20);
      diamond(g, t.x, t.y, 5, a.blocked ? RED : ACCENT);
    }

    say(room, ev) {
      if (ev.kind === 'person') this.person(room);
      // At the world level a message shows only as heat on the plaza.
      if (this.level === 'world') return;
      const p = P(room.x, room.y);
      const who = ev.kind === 'agent' ? agents[ev.by].def.name : ev.by;
      const text = ev.text.length > 46 ? ev.text.slice(0, 45) + '…' : ev.text;
      const t = this.add.text(p.x, p.y - 50, `${who}: ${text}`, { fontFamily: '-apple-system, sans-serif', fontSize: '11px', color: '#12141b', backgroundColor: ev.kind === 'agent' ? '#dfe3ee' : '#ffe9b8', padding: { x: 6, y: 3 } }).setOrigin(0.5, 1).setResolution(2).setDepth(5000);
      labels.push(t);
      this.tweens.add({ targets: t, y: p.y - 84, alpha: { from: 1, to: 0 }, duration: 4200, ease: 'Cubic.easeIn', onComplete: () => { labels.splice(labels.indexOf(t), 1); t.destroy(); } });
    }

    person(room) {
      const p = P(room.x - 1.5, room.y + 0.9);
      const g = this.add.graphics({ x: p.x, y: p.y }).setDepth(room.x + room.y + 0.5);
      g.fillStyle(0x000000, 0.3).fillEllipse(0, 1, 16, 7);
      g.fillStyle(0xd7dae3, 1).fillTriangle(-7, 0, 7, 0, 0, -18).fillCircle(0, -22, 6);
      this.tweens.add({ targets: g, alpha: 0, delay: 4200, duration: 600, onComplete: () => g.destroy() });
    }

    pulse(k) { this.tweens.add({ targets: this.parts[k], scale: { from: 1.15, to: 1 }, duration: 500, ease: 'Back.easeOut' }); }

    // The end of a Turn shows as a mark above the avatar.
    result(a, status) {
      const ok = status !== 'blocked';
      const t = this.add.text(a.node.x, a.node.y - 50, ok ? '✓ done' : '✕ blocked', { fontFamily: '-apple-system, sans-serif', fontSize: '12px', color: ok ? '#7fd49a' : '#ff8589', stroke: '#12141b', strokeThickness: 4 }).setOrigin(0.5, 1).setResolution(2).setDepth(6000);
      labels.push(t);
      this.tweens.add({ targets: t, y: t.y - 26, alpha: 0, duration: 2200, onComplete: () => { labels.splice(labels.indexOf(t), 1); t.destroy(); } });
    }

    // An Inbox Item travels from its source to the mailbox.
    deliver(source, agent) {
      const src = placeOf(source);
      if (!src) return;
      const from = P(src.x, src.y);
      const g = this.add.graphics({ x: from.x, y: from.y - 14 }).setDepth(6000);
      diamond(g, 0, 0, 7, ACCENT);
      this.tweens.add({ targets: g, x: agent.mail.x, y: agent.mail.y - 14, duration: 1000, ease: 'Sine.easeInOut', onComplete: () => g.destroy() });
    }

    // After a seek: each part shows the state with no animation.
    snap() {
      Object.values(agents).forEach((a) => { a.av.x = a.av.tx; a.av.y = a.av.ty; a.token = null; this.refresh(a); a.node.setAlpha(a.active ? 1 : 0); });
      Object.values(realms).forEach((r) => this.realm(r));
      logEl.innerHTML = history.slice(-60).reverse().map(line).join('');
      if (selected) render();
    }

    update(_time, delta) {
      const dt = Math.min(delta, 100) / 1000 * speed, cam = this.cameras.main, zoom = cam.zoom, now = sim.now;
      this.tweens.timeScale = speed || 0.0001;
      if (speed) sim.advance(dt);
      // Three levels: the world, a district, a home.
      const level = zoom < this.base * 1.4 ? 'world' : zoom < this.base * 3.4 ? 'district' : 'home';
      this.level = level;
      const mid = cam.getWorldPoint(cam.width / 2, cam.height / 2);
      const near = Object.values(agents).reduce((b, a) => { const p = P(a.home.x, a.home.y), d = Math.hypot(p.x - mid.x, p.y - 20 - mid.y); return !b || d < b.d ? { a, d } : b; }, null).a;

      this.heatG.clear(); this.trailG.clear();
      Object.values(agents).forEach((a) => {
        const from = P(a.home.x, a.home.y);
        [...a.def.rooms.map((id) => ({ kind: 'room', id })), ...a.def.realms.map((id) => ({ kind: 'realm', id }))].forEach((ref) => {
          const to = P(placeOf(ref).x, placeOf(ref).y), h = warm(`${a.def.id}|${key(ref)}`);
          this.heatG.lineStyle(1.5 + Math.min(7, h * 2.4), h > 0.15 ? ACCENT : 0x4a5270, 0.14 + Math.min(0.5, h * 0.2)).lineBetween(from.x, from.y, to.x, to.y);
        });
      });
      [...Object.values(rooms).map((r) => [r, { kind: 'room', id: r.id }]), ...Object.values(realms).map((r) => [r, { kind: 'realm', id: r.id }])].forEach(([p, ref]) => {
        const h = warm(key(ref)), c = P(p.x, p.y);
        if (h > 0.05) this.heatG.fillStyle(ACCENT, Math.min(0.3, h * 0.09)).fillEllipse(c.x, c.y, 260, 130);
      });

      Object.values(agents).forEach((a) => {
        const v = a.av, dx = v.tx - v.x, dy = v.ty - v.y, dist = Math.hypot(dx, dy), moving = dist > 0.05;
        if (dist > 0.01) { const f = Math.min(1, 4.2 * dt / dist); v.x += dx * f; v.y += dy * f; }
        const last = a.trail[a.trail.length - 1];
        if (!last || Math.hypot(last.x - v.x, last.y - v.y) > 0.25) { a.trail.push({ x: v.x, y: v.y, t: now }); if (a.trail.length > 400) a.trail.shift(); }
        // The trail is the path of the last 40 seconds.
        for (let i = 1; i < a.trail.length; i++) {
          const p0 = a.trail[i - 1], p1 = a.trail[i], age = now - p1.t;
          if (age > 40 || age < 0) continue;
          const s0 = P(p0.x, p0.y), s1 = P(p1.x, p1.y);
          this.trailG.lineStyle(3, a.color, 0.6 * (1 - age / 40)).lineBetween(s0.x, s0.y, s1.x, s1.y);
        }

        const p = P(v.x, v.y), t = this.time.now / 1000;
        const state = !a.active ? 'off' : a.blocked ? 'blocked' : moving ? 'walk' : a.mode || 'idle';
        a.node.setPosition(p.x, p.y + (state === 'walk' ? Math.abs(Math.sin(t * 9)) * -3 : 0)).setDepth(v.x + v.y + 0.2);
        a.node.setScale(Phaser.Math.Clamp(0.8 / zoom, 1, 2.4));
        const dim = level === 'home' && a !== near ? 0.3 : state === 'idle' ? 0.75 : 1;
        a.node.setAlpha(Phaser.Math.Linear(a.node.alpha, a.active ? dim : 0, 0.12));

        // Five states that read with no text: idle, walk, think, tool, blocked.
        const fx = a.fx.clear();
        if (a.carry) diamond(fx, 11, -10, 5, a.blocked ? RED : ACCENT);
        if (state === 'think') for (let i = 0; i < 3; i++) fx.fillStyle(ACCENT, 1).fillCircle(Math.cos(t * 4 + i * 2.09) * 11, -38 + Math.sin(t * 4 + i * 2.09) * 4, 2.4);
        if (state === 'tool') { const r = t * 5; fx.lineStyle(2.5, 0xe7e9f0, 1); for (let i = 0; i < 4; i++) fx.lineBetween(-12, -12, -12 + Math.cos(r + i * 1.57) * 6, -12 + Math.sin(r + i * 1.57) * 6); }
        if (state === 'blocked') {
          fx.lineStyle(2.5, RED, 0.5 + 0.5 * Math.sin(t * 6)).strokeEllipse(0, 0, 30, 14);
          fx.fillStyle(RED, 1).fillRoundedRect(-2, -47, 4, 9, 1).fillCircle(0, -34.5, 2);
        }
        // The meter is the tokens of this Turn against a budget of 6000.
        if (a.turn && level !== 'world') {
          fx.fillStyle(0x12141b, 0.9).fillRect(-14, -34, 28, 4);
          fx.fillStyle(a.blocked ? RED : ACCENT, 1).fillRect(-13, -33, 26 * Math.min(1, a.spend.tokens / 6000), 2);
        }
        a.tag.setVisible(level !== 'world' || (selected && selected.id === a.def.id));
        a.talk.setText(a.blocked ? a.blocked : a.bubble ? `${state === 'think' ? 'thinks' : 'tool'} · ${a.bubble}` : '').setVisible(level !== 'world');

        const open = level === 'home';
        a.shell.setAlpha(open ? 0.07 : 1);
        a.inside.setVisible(open);
        if (open) this.floor(a, dt || 0.016);
      });

      Object.values(rooms).forEach((r) => {
        const m = r.messages[0];
        r.board.setText(m ? `${m.by}: ${m.text.length > 60 ? m.text.slice(0, 59) + '…' : m.text}` : '').setVisible(level !== 'world');
      });

      if (follow && selected && selected.kind === 'agent') {
        const n = agents[selected.id].node;
        cam.centerOn(Phaser.Math.Linear(mid.x, n.x, 0.08), Phaser.Math.Linear(mid.y, n.y - 10, 0.08));
      }
      const s = Phaser.Math.Clamp(0.85 / zoom, 0.6, 2.6);
      labels.forEach((t) => t.setScale(s));
      const stamp = (n) => `${Math.floor(n / 60)}:${String(Math.floor(n % 60)).padStart(2, '0')}`;
      document.getElementById('clock').textContent = `T+${stamp(now)}`;
      document.getElementById('level').textContent = level;
      if (!scrubbing) { scrub.max = sim.head; scrub.value = now; }
      document.getElementById('live').classList.toggle('on', sim.head - now < 0.5);
    }
  }

  // An isometric box. `a` and `b` are half sizes in tiles, `h` is pixels.
  function box(g, a, b, h, color, z = 0, ox = 0, oy = 0) {
    const q = (dx, dy, dz) => iso(ox + dx, oy + dy, z + dz);
    g.fillStyle(shade(color, 0.62), 1).fillPoints([q(a, -b, h), q(a, b, h), q(a, b, 0), q(a, -b, 0)], true);
    g.fillStyle(shade(color, 0.8), 1).fillPoints([q(-a, b, h), q(a, b, h), q(a, b, 0), q(-a, b, 0)], true);
    g.fillStyle(color, 1).fillPoints([q(-a, -b, h), q(a, -b, h), q(a, b, h), q(-a, b, h)], true);
  }
  function diamond(g, x, y, r, color) {
    const pts = [{ x, y: y - r }, { x: x + r * 1.3, y }, { x, y: y + r }, { x: x - r * 1.3, y }];
    g.fillStyle(color, 1).fillPoints(pts, true);
    g.lineStyle(1, 0x12141b, 1).strokePoints(pts, true);
  }

  // --------------------------------------------------------------- controls
  document.getElementById('title').textContent = `Jidoka world · ${world.install.name}`;
  document.querySelectorAll('[data-speed]').forEach((b) => {
    b.onclick = () => {
      speed = Number(b.dataset.speed);
      document.querySelectorAll('[data-speed]').forEach((o) => o.classList.toggle('on', o === b));
    };
  });
  const target = () => (selected && selected.kind === 'agent' ? agents[selected.id] : agents.operator);
  document.getElementById('zoom-in').onclick = () => scene.zoom(1.3);
  document.getElementById('zoom-out').onclick = () => scene.zoom(0.77);
  document.getElementById('zoom-fit').onclick = () => { setFollow(false); scene.fit(); };
  document.getElementById('zoom-district').onclick = () => { const a = target(); scene.focus(a.home.x, a.home.y + 6, scene.base * 2.1); };
  document.getElementById('zoom-home').onclick = () => { const a = target(); setFollow(false); scene.focus(a.home.x, a.home.y, scene.base * 4.6); };
  function setFollow(on) { follow = on; document.getElementById('follow').classList.toggle('on', on); }
  document.getElementById('follow').onclick = () => {
    if (!follow && !(selected && selected.kind === 'agent')) select({ kind: 'agent', id: 'operator' });
    setFollow(!follow);
    if (follow) scene.cameras.main.setZoom(scene.base * 2.4);
  };
  const toggle = (button, panel, shown) => {
    const b = document.getElementById(button), p = document.getElementById(panel);
    const set = (on) => { p.hidden = !on; b.classList.toggle('on', on); };
    set(shown);
    b.onclick = () => set(p.hidden);
  };
  toggle('toggle-legend', 'legend', window.innerWidth >= 1100);
  toggle('toggle-events', 'events', window.innerWidth >= 1100);

  // The scrub bar. The events are the truth, so each past time can be built again.
  const scrub = document.getElementById('scrub');
  let scrubbing = false;
  const seek = (t) => { sim.seek(t); scene.snap(); };
  scrub.oninput = () => { scrubbing = true; seek(Number(scrub.value)); };
  scrub.onchange = () => { scrubbing = false; };
  document.getElementById('live').onclick = () => seek(sim.head);

  new Phaser.Game({
    type: Phaser.AUTO, parent: 'stage', backgroundColor: '#12141b',
    scale: { mode: Phaser.Scale.RESIZE, width: window.innerWidth, height: window.innerHeight },
    scene: World,
  });

  // Helpers for a check in the browser console.
  window.__world = {
    agents, rooms, realms, districts, select, seek,
    focus: (id, k = 4.6) => scene.focus(agents[id].home.x, agents[id].home.y, scene.base * k),
    zoomTo: (z) => scene.cameras.main.setZoom(z),
    fit: () => scene.fit(),
    advance: (s) => sim.advance(s),
    speed: (n) => { speed = n; },
    now: () => sim.now,
  };
})();
