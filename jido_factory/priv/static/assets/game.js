// The factory floor as a top-down game, drawn with Phaser 3.
// The server owns the Blueprint, the layout, the items, and the players.
// This file draws them, moves the avatar, and sends moves and actions.
(() => {
  'use strict';
  const T = 48;                                  // one grid tile in pixels
  const WX = gx => (gx + 1) * T, WY = gy => (gy + 1.5) * T;
  const GX = wx => wx / T - 1, GY = wy => wy / T - 1.5;
  const WORLD_W = 21.5 * T, WORLD_H = 15 * T;
  const C = { station: 0x2f8f83, gate: 0x7b61c9, bay: 0xc9772f, belt: 0x2a323f, handoff: 0x4a2b40, floorA: 0x1a202a, floorB: 0x1c232e };
  const ITEM = { idea: 0xe8c547, plan: 0x5b8def, signal: 0x8fb85a, case: 0xd8894a, order_plan: 0x9dbdf0, order: 0xe0b064 };
  const SIG = { issue: 0x8fb85a, dep: 0x5b8def, sec: 0xe5686c };
  const COMMIT = { outside: 0x6f7a8c, delivered: 0x4da3ff, verified: 0x4cc38a, accepted: 0x4cc38a };
  const $ = s => document.querySelector(s);
  const esc = s => String(s).replace(/[&<>"]/g, m => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' }[m]));

  const factory = document.body.dataset.factory;
  let channel, presence, me, reach = 1.8, BP, LAYOUT, ST = null, scene = null;
  const tables = { nodes: [], N: {}, paths: {}, lanes: [], parts: {} };
  const others = new Map();      // player id -> { sprite, label, tx, ty, meta }
  const items = new Map();       // item id -> { box, label, x, y, route, node }
  const text = (s, x, y, str, size = 10, color = '#dde3ee') => s.add.text(x, y, str, { fontFamily: 'system-ui, sans-serif', fontSize: size + 'px', color, fontStyle: 'bold' }).setOrigin(0.5).setResolution(2);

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

  // ---------- the scene ----------
  class Floor extends Phaser.Scene {
    constructor() { super('floor'); }

    create() {
      scene = this;
      this.physics.world.setBounds(0, 0, WORLD_W, WORLD_H);
      this.cameras.main.setBounds(0, 0, WORLD_W, WORLD_H).setZoom(1.25).setBackgroundColor('#12161d');
      this.solids = this.physics.add.staticGroup();
      this.drawFloor();
      this.drawParts();
      this.overlay = this.add.graphics().setDepth(5);

      // The avatar: a generated texture, so the spike needs no art files.
      this.makeAvatar('human', 0x4da3ff); this.makeAvatar('me', 0xffffff); this.makeAvatar('agent', 0xf0b23e);
      this.me = this.physics.add.sprite(WX(me.x), WY(me.y), 'me').setDepth(20).setCircle(11, 3, 3).setCollideWorldBounds(true);
      this.meLabel = text(this, 0, 0, me.name + ' (you)', 10, '#ffffff').setDepth(21);
      this.physics.add.collider(this.me, this.solids);
      this.cameras.main.startFollow(this.me, true, 0.12, 0.12);
      this.keys = this.input.keyboard.addKeys('W,A,S,D,UP,DOWN,LEFT,RIGHT,ONE,TWO,THREE,F,M,Q,E');
      this.input.keyboard.on('keydown-ONE', () => act(0));
      this.input.keyboard.on('keydown-TWO', () => act(1));
      this.input.keyboard.on('keydown-THREE', () => act(2));
      this.input.keyboard.on('keydown-F', () => releaseStop());
      this.input.keyboard.on('keydown-M', () => channel.push('gates', { mode: ST && ST.gates === 'manual' ? 'auto' : 'manual' }));
      this.input.keyboard.on('keydown-Q', () => this.cameras.main.setZoom(Math.max(0.6, this.cameras.main.zoom - 0.15)));
      this.input.keyboard.on('keydown-E', () => this.cameras.main.setZoom(Math.min(2.2, this.cameras.main.zoom + 0.15)));
      this.sent = { x: me.x, y: me.y, at: 0 };
      this.scale.on('resize', size => this.cameras.main.setSize(size.width, size.height));
    }

    makeAvatar(key, color) {
      const g = this.make.graphics({ x: 0, y: 0, add: false });
      g.fillStyle(0x0d1016, 0.6).fillCircle(14, 16, 11);
      g.fillStyle(color, 1).fillCircle(14, 14, 11);
      g.fillStyle(0x0d1016, 1);
      if (key === 'agent') { g.fillRect(8, 10, 12, 8); g.fillStyle(color, 1).fillRect(10, 12, 3, 3).fillRect(15, 12, 3, 3); }
      else g.fillCircle(10, 12, 2).fillCircle(18, 12, 2);
      g.generateTexture(key, 28, 30); g.destroy();
    }

    drawFloor() {
      const g = this.add.graphics().setDepth(0);
      for (let gy = -1; gy < 14; gy++) for (let gx = -1; gx < 21; gx++) g.fillStyle((gx + gy) % 2 ? C.floorA : C.floorB, 1).fillRect(WX(gx - 0.5), WY(gy - 0.5), T, T);
      for (const z of BP.zones) {
        const L = LAYOUT.zones[z.id], [x0, y0, x1, y1] = L.rect, rgb = L.rgb.split(',').map(Number), col = (rgb[0] << 16) | (rgb[1] << 8) | rgb[2];
        g.fillStyle(col, L.soft ? 0.03 : 0.08).fillRect(WX(x0), WY(y0), (x1 - x0) * T, (y1 - y0) * T);
        g.lineStyle(1, col, L.soft ? 0.2 : 0.4).strokeRect(WX(x0), WY(y0), (x1 - x0) * T, (y1 - y0) * T);
        text(this, WX(L.title[0]), WY(L.title[1]) - 5, z.name.toUpperCase(), 10, `rgba(${L.rgb},.85)`).setOrigin(0, 0.5).setDepth(1);
      }
      const belt = (pts, color) => { g.lineStyle(0.4 * T, color, 1); for (let i = 0; i < pts.length - 1; i++) g.lineBetween(WX(pts[i][0]), WY(pts[i][1]), WX(pts[i + 1][0]), WY(pts[i + 1][1])); };
      for (const id of Object.keys(LAYOUT.belts)) { belt(LAYOUT.belts[id].handoff, C.handoff); belt(LAYOUT.belts[id].flow, C.belt); }
      if (LAYOUT.rework) { g.lineStyle(2, 0xf0b23e, 0.7); const p = LAYOUT.rework.path; for (let i = 0; i < p.length - 1; i++) g.lineBetween(WX(p[i][0]), WY(p[i][1]), WX(p[i + 1][0]), WY(p[i + 1][1])); }
      const R = LAYOUT.rails;
      if (R) {
        g.lineStyle(4, 0x35513f, 1);
        for (const repo of Object.keys(R.y)) { g.lineBetween(WX(R.x0), WY(R.y[repo]), WX(R.x1), WY(R.y[repo])); text(this, WX(R.x0 - 0.2), WY(R.y[repo]), repo + ' · main', 9, '#9fe0bf').setOrigin(1, 0.5).setDepth(1); }
        if (R.drop && pos(R.drop)) { const d = pos(R.drop); g.lineBetween(WX(d[0]), WY(d[1] + 0.46), WX(d[0]), WY(Math.max(...Object.values(R.y)))); }
      }
    }

    // A station, gate, dock, store, or agent is solid: the avatar walks around it.
    solid(x, y, w, h, color, alpha = 1) {
      const r = this.add.rectangle(WX(x), WY(y), w * T, h * T, color, alpha).setDepth(3).setStrokeStyle(1, 0x0d1016, 0.6);
      this.solids.add(r); return r;
    }

    drawParts() {
      this.nodeView = {};
      for (const n of tables.nodes) {
        const v = { n };
        if (n.kind === 'queue') {
          const ex = n.x + n.dir[0] * 4 * n.sp, ey = n.y + n.dir[1] * 4 * n.sp;
          this.add.rectangle(WX((n.x + ex) / 2), WY((n.y + ey) / 2), (Math.abs(ex - n.x) + 0.5) * T, (Math.abs(ey - n.y) + 0.6) * T, 0x8ca0be, 0.16).setStrokeStyle(1, 0x8ca0be, 0.5).setDepth(2);
          v.label = text(this, WX(n.dir[0] ? n.x + n.dir[0] * 2 * n.sp : n.x + 1.3), WY(n.dir[0] ? n.y + 0.56 : n.y + n.dir[1] * 2 * n.sp), n.name).setDepth(6);
        } else if (n.kind === 'sink') {
          this.add.rectangle(WX(n.x + (n.main ? 0.54 : 0)), WY(n.y), (n.main ? 1.6 : 0.8) * T, (n.main ? 0.6 : 0.8) * T, n.main ? 0x4cc38a : 0x8b96a8, 0.16).setStrokeStyle(1, n.main ? 0x4cc38a : 0x8b96a8, 0.5).setDepth(2);
          v.label = text(this, WX(n.x + (n.main ? 0.54 : 0)), WY(n.y + (n.main ? -0.55 : 0.62)), n.name, 10, n.main ? '#4cc38a' : '#aab3c2').setDepth(6);
        } else {
          v.box = this.solid(n.x, n.y, 0.92, 0.92, nodeColor(n), 0.55);
          v.lamp = this.add.circle(WX(n.x - 0.3), WY(n.y - 0.3), 5, 0x566378).setDepth(6);
          v.label = text(this, WX(n.x), WY(n.y - 0.68), n.name).setDepth(6);
        }
        this.nodeView[n.id] = v;
      }
      for (const p of Object.values(tables.parts)) {
        if (p.kind === 'source') { this.solid(p.x - 0.05, p.y, 0.7, 0.72, Phaser.Display.Color.HexStringToColor(LAYOUT.colors[p.id] || '#8892a4').color); text(this, WX(p.x - 0.05), WY(p.y), p.name, 9, '#0d1016').setDepth(6); }
        else if (p.kind === 'store') { this.solid(p.x, p.y, 0.6, 0.4, 0x2f7d62); text(this, WX(p.x), WY(p.y - 0.45), p.name, 9, '#9fe0bf').setDepth(6); }
        else if (p.kind === 'agent') { this.solid(p.x, p.y, 0.3, 0.3, 0xc9922e); this.agentLabel = this.agentLabel || {}; this.agentLabel[p.id] = text(this, WX(p.x), WY(p.y + 0.42), p.name, 9, '#ffd77a').setDepth(6); }
      }
    }

    update(time, delta) {
      const dt = delta / 1000, k = this.keys, speed = 4.2 * T;
      const vx = (k.D.isDown || k.RIGHT.isDown ? 1 : 0) - (k.A.isDown || k.LEFT.isDown ? 1 : 0);
      const vy = (k.S.isDown || k.DOWN.isDown ? 1 : 0) - (k.W.isDown || k.UP.isDown ? 1 : 0);
      const len = Math.hypot(vx, vy) || 1;
      this.me.setVelocity(vx / len * speed, vy / len * speed);
      this.meLabel.setPosition(this.me.x, this.me.y - 22);
      me.x = GX(this.me.x); me.y = GY(this.me.y);
      if (time - this.sent.at > 100 && (Math.abs(me.x - this.sent.x) > 0.01 || Math.abs(me.y - this.sent.y) > 0.01)) {
        channel.push('move', { x: me.x, y: me.y }); this.sent = { x: me.x, y: me.y, at: time };
      }
      for (const o of others.values()) {
        o.sprite.x += (WX(o.tx) - o.sprite.x) * Math.min(1, dt * 10); o.sprite.y += (WY(o.ty) - o.sprite.y) * Math.min(1, dt * 10);
        o.label.setPosition(o.sprite.x, o.sprite.y - 22);
      }
      if (ST) { this.moveItems(dt); this.drawOverlay(time); updatePrompt(); }
    }

    moveItems(dt) {
      const live = new Set(), step = 2.6 * dt * Math.max(ST.paused ? 0 : ST.speed, 1);
      for (const c of ST.items) {
        const n = tables.N[c.node]; if (!n) continue;
        live.add(c.id);
        let v = items.get(c.id);
        if (!v) {
          const p = pos(c.prev) || pos(c.node), color = c.type === 'order' ? (c.data && c.data.src === 'plan' ? ITEM.order_plan : ITEM.order) : c.type === 'signal' ? (SIG[c.data && c.data.sig_type] || ITEM.signal) : (ITEM[c.type] || ITEM.order);
          const small = c.type === 'idea' || c.type === 'signal';
          v = { x: p[0], y: p[1], node: null, route: [], box: this.add.rectangle(0, 0, small ? 9 : 14, small ? 9 : 14, color).setDepth(10).setStrokeStyle(1, 0x0d1016, 0.8), label: text(this, 0, 0, c.label || '', 8).setDepth(11) };
          items.set(c.id, v);
        }
        if (v.node !== c.node) { v.route = route(v.node || c.prev, c.node); v.node = c.node; }
        const move = tgt => { const dx = tgt[0] - v.x, dy = tgt[1] - v.y, d = Math.hypot(dx, dy); if (d <= step) { v.x = tgt[0]; v.y = tgt[1]; return true; } v.x += dx / d * step; v.y += dy / d * step; return false; };
        if (!(c.delay > 0)) { if (v.route.length) { if (move(v.route[0])) v.route.shift(); } else move(home(c)); }
        const q = n.kind === 'queue' ? at(n.id).sort((a, b) => a.qseq - b.qseq).indexOf(c) : 0;
        const show = !(c.delay > 0) && q <= 4 && !(n.kind === 'sink' && !n.main && c.phase === 'done');
        v.box.setVisible(show).setPosition(WX(v.x), WY(v.y)).setStrokeStyle(c.stopped || c.phase === 'waiting' ? 2 : 1, c.stopped ? 0xe5484d : c.phase === 'waiting' ? 0xa48bf0 : 0x0d1016, 1);
        v.label.setVisible(show).setPosition(WX(v.x), WY(v.y) - 13);
      }
      for (const [id, v] of items) if (!live.has(id)) { v.box.destroy(); v.label.destroy(); items.delete(id); }
    }

    drawOverlay(time) {
      const g = this.overlay.clear(), blink = Math.sin(time / 140) > 0;
      for (const n of tables.nodes) {
        const v = this.nodeView[n.id], here = at(n.id).filter(c => c.phase !== 'done');
        if (n.kind === 'queue') v.label.setText(n.name + ' ' + here.length);
        else if (n.kind === 'sink') v.label.setText(n.name + ' ' + (ST.counters[n.id] || 0));
        else {
          const show = visible(n); v.box.setVisible(show); v.lamp.setVisible(show); v.label.setVisible(show); v.box.body.enable = show;
          const stop = here.some(c => c.stopped), wait = here.some(c => c.phase === 'waiting'), work = here.some(c => c.phase === 'work');
          v.lamp.setFillStyle(stop ? (blink ? 0xff5a5f : 0x7a2327) : wait ? 0xa48bf0 : work ? 0x4cc38a : here.length ? 0xf0b23e : 0x566378);
          v.box.setFillStyle(stop ? 0xe5484d : nodeColor(n), stop ? 0.5 : 0.55);
          v.label.setText(n.name + ' ' + here.length + '/' + slots(n));
        }
      }
      if (ST.pool && this.agentLabel && this.agentLabel[ST.pool]) this.agentLabel[ST.pool].setText(tables.parts[ST.pool].name + ' · WIP ' + ST.wip + '/' + ST.limit).setColor(ST.wip >= ST.limit ? '#ff8a8e' : '#4cc38a');
      const R = LAYOUT.rails;
      if (R) for (const repo of Object.keys(ST.branches)) ST.branches[repo].forEach((c, j) => {
        if (R.y[repo] == null) return;
        g.fillStyle(COMMIT[c.state] || 0x6f7a8c, 1).fillCircle(WX(R.x0 + 0.8 + j * 0.8), WY(R.y[repo]), c.outside ? 4 : 6);
      });
      // The reach of the avatar: a part inside this circle can take an action.
      g.lineStyle(1, 0xffffff, 0.12).strokeCircle(this.me.x, this.me.y, reach * T);
    }
  }

  // ---------- what the avatar can do here ----------
  // The nearest gate with a waiting item, or the nearest station with a stopped item, inside the reach.
  function nearby() {
    if (!ST) return null;
    let best = null;
    for (const c of ST.items) {
      if (c.phase !== 'waiting' && !c.stopped) continue;
      const n = tables.N[c.node], d = Math.hypot(n.x - me.x, n.y - me.y);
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
        o = { tx: p.x, ty: p.y, sprite: scene.add.image(WX(p.x), WY(p.y), p.kind === 'agent' ? 'agent' : 'human').setDepth(19), label: text(scene, 0, 0, p.name + (p.kind === 'agent' ? ' (Jido agent)' : ''), 10, p.kind === 'agent' ? '#ffd77a' : '#9dc6ff').setDepth(21) };
        others.set(p.id, o);
      }
    }
    for (const [id, o] of others) if (!live.has(id)) { o.sprite.destroy(); o.label.destroy(); others.delete(id); }
    $('#players').innerHTML = list.sort((a, b) => a.name.localeCompare(b.name)).map(p => `<li class="${p.kind}"><i></i>${esc(p.name)}${p.id === me.id ? ' (you)' : ''}<span>${p.kind === 'agent' ? 'Jido agent' : 'person'}</span></li>`).join('');
  }

  // ---------- start ----------
  window.addEventListener('DOMContentLoaded', () => {
    let name = '';
    try { name = localStorage.getItem('floor-name') || ''; } catch (_) { /* storage can be off */ }
    const socket = new window.Phoenix.Socket('/socket', {});
    socket.connect();
    channel = socket.channel('floor:' + factory, { name });
    presence = new window.Phoenix.Presence(channel);
    presence.onSync(syncPlayers);
    channel.on('moved', ({ id, x, y }) => { const o = others.get(id); if (o) { o.tx = x; o.ty = y; } });
    channel.on('state', state => {
      ST = state;
      $('#stats').textContent = `T+${Math.floor(state.t / 60)}:${String(Math.floor(state.t % 60)).padStart(2, '0')} · gates ${state.gates} · ${state.items.filter(i => i.phase === 'waiting').length} open gates · ${state.items.filter(i => i.stopped).length} stops`;
    });
    channel.on('event', ({ text: msg, kind }) => event(msg, kind));
    channel.join().receive('ok', reply => {
      me = reply.you; reach = reply.reach; BP = reply.blueprint; LAYOUT = reply.layout; compile();
      const game = new Phaser.Game({ type: Phaser.AUTO, parent: 'game', backgroundColor: '#12161d', scale: { mode: Phaser.Scale.RESIZE, width: window.innerWidth, height: window.innerHeight }, physics: { default: 'arcade' }, scene: Floor });
      window.__game = { game, get me() { return me; }, get state() { return ST; }, tables, nearby, act, releaseStop, others,
        teleport(x, y) { scene.me.setPosition(WX(x), WY(y)); } };
      event('You are on the floor. Walk to a gate to decide.', '');
    }).receive('error', r => { $('#help').textContent = 'The floor did not open: ' + (r.reason || 'error'); });
  });
})();
