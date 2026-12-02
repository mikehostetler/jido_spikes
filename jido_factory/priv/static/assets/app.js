// The factory floor canvas. The server owns the Blueprint and the item states.
// This file draws them and animates each item between the positions it gets.
(() => {
  'use strict';
  const W = 1080, H = 720, S = 50, TW = 64, TH = 32, ZH = 30;
  const ACCENT = { station: '#2f8f83', gate: '#7b61c9', bay: '#c9772f' };
  const REVC = r => (r >= 4 ? '#ff6fb1' : '#4da3ff');
  const SIGC = { issue: '#8fb85a', dep: '#5b8def', sec: '#e5686c' };
  const COMMITC = { outside: '#6f7a8c', delivered: '#4da3ff', verified: '#4cc38a', accepted: '#4cc38a' };
  const PRIM = { Action: '#3fb5a5', await: '#a48bf0', Agent: '#f0b23e', 'Agent state': '#f0b23e', Signal: '#ff7eb6', Flow: '#5b9dff', 'Flow output': '#5b9dff', 'Ash Resource': '#62d08f', Connect: '#9aa7ba' };
  const PRIM_OF = { station: 'Action', gate: 'await', queue: 'Agent state', sink: 'Flow output' };

  let cv, ctx, hook, BP = null, LAYOUT = null, ST = null, T = null;   // T: tables compiled from BP + LAYOUT
  let k = 0, kTarget = 0, lens = false, selected = null, hits = [], clock = 0;
  const anim = new Map(), canim = new Map();

  // ---------- compile: blueprint + layout -> tables ----------
  function compile() {
    const t = { nodes: [], N: {}, paths: {}, docks: [], stores: [], agents: [], flows: [], belts: [], lanes: [], parts: {}, pool: null };
    for (const z of BP.zones) for (const p of z.parts) {
      if (p.kind === 'flow') {
        t.flows.push(p);
        const side = new Set(p.steps.map(s => s.otherwise).filter(Boolean));
        t.paths[p.id] = p.steps.filter(s => !side.has(s.id)).map(s => s.id);
        for (const s of p.steps) {
          const [x, y] = LAYOUT.at[s.id];
          const n = { ...s, ...(LAYOUT.queues[s.id] || {}), x, y, flow: p.id, part: s.kind, kind: s.effect ? 'bay' : s.kind === 'sink' ? 'out' : s.kind,
            main: t.paths[p.id].includes(s.id), prim: PRIM_OF[s.kind] };
          t.nodes.push(n); t.N[s.id] = n;
        }
        const b = LAYOUT.belts[p.id]; t.belts.push(b); t.lanes.push(b.flow.concat(b.handoff.slice(1)));
        if (p.admit) t.pool = { agent: p.admit, queue: t.paths[p.id][0], next: t.paths[p.id][1] };
      } else {
        const at = LAYOUT.at[p.id] || [0, 0], q = { ...p, x: at[0], y: at[1], zone: z.id, color: LAYOUT.colors[p.id] };
        t.parts[p.id] = q;
        ({ source: t.docks, store: t.stores, agent: t.agents }[p.kind] || []).push(q);
      }
    }
    for (const d of t.docks) { const f = t.flows.find(f => f.accepts === d.emits && BP.zones.find(z => z.id === d.zone).parts.includes(f)); d.start = f ? LAYOUT.belts[f.id].flow[0] : [d.x, d.y]; }
    T = t;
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
  function route(fromId, toId) {
    const rw = LAYOUT.rework;
    if (rw && rw.from === fromId && rw.to === toId) return rw.path.slice(1, -1).map(p => p.slice());
    const a = pos(fromId), b = pos(toId);
    if (!a || !b) return [];
    if (T.parts[fromId] && T.parts[fromId].start) return [T.parts[fromId].start.slice()];
    for (const L of T.lanes) {
      const sa = sOf(L, a[0], a[1]), sb = sOf(L, b[0], b[1]);
      if (sa < 0 || sb < 0 || sb <= sa) continue;
      const r = []; let cum = 0;
      for (let i = 1; i < L.length - 1; i++) { cum += Math.abs(L[i][0] - L[i - 1][0]) + Math.abs(L[i][1] - L[i - 1][1]); if (cum > sa + 1e-6 && cum < sb - 1e-6) r.push(L[i].slice()); }
      return r;
    }
    return [];
  }
  const pos = id => (T.N[id] ? [T.N[id].x, T.N[id].y] : T.parts[id] ? [T.parts[id].x, T.parts[id].y] : null);
  const slots = n => (ST && ST.slots[n.id]) || n.slots || 1;
  const at = id => ST.items.filter(c => c.node === id && !(c.delay > 0));
  const queueOf = id => at(id).sort((a, b) => a.qseq - b.qseq);

  function home(c) {
    const n = T.N[c.node];
    if (n.kind === 'queue') { const i = Math.min(queueOf(n.id).indexOf(c), 4); return [n.x + n.dir[0] * Math.max(i, 0) * n.sp, n.y + n.dir[1] * Math.max(i, 0) * n.sp]; }
    if (n.kind === 'out') { const list = (ST.sunk[n.id] || []).slice().reverse(), i = Math.max(0, list.indexOf(c.id)); return [n.x + (n.main ? i * 0.36 : 0), n.y]; }
    const o = slots(n) === 1 && !c.slot ? [[0.12, 0.12]] : [[0.27, -0.05], [-0.05, 0.27], [0.27, 0.27], [0, 0]];
    return [n.x + o[c.slot % o.length][0], n.y + o[c.slot % o.length][1]];
  }
  function moveTo(o, tgt, step) {
    const dx = tgt[0] - o.x, dy = tgt[1] - o.y, d = Math.hypot(dx, dy);
    if (d <= step) { o.x = tgt[0]; o.y = tgt[1]; return true; }
    o.x += dx / d * step; o.y += dy / d * step; return false;
  }
  function animate(dt) {
    if (!ST) return;
    const speed = ST.paused ? 0 : ST.speed, live = new Set();
    for (const c of ST.items) {
      live.add(c.id);
      let a = anim.get(c.id);
      if (!a) { const p = pos(c.prev) || pos(c.node); a = { x: p[0], y: p[1], node: null, route: [] }; anim.set(c.id, a); }
      if (c.delay > 0) continue;
      if (a.node !== c.node) { a.route = route(a.node || c.prev, c.node); a.node = c.node; }
      if (a.route.length) { if (moveTo(a, a.route[0], 2.6 * dt * Math.max(speed, 1))) a.route.shift(); }
      else { const h = home(c); if (Math.hypot(h[0] - a.x, h[1] - a.y) > 0.9) moveTo(a, h, 2.6 * dt * Math.max(speed, 1)); else { const e = Math.min(1, dt * 7); a.x += (h[0] - a.x) * e; a.y += (h[1] - a.y) * e; } }
    }
    for (const id of anim.keys()) if (!live.has(id)) anim.delete(id);
    const seen = new Set(), R = LAYOUT.rails, drop = R && R.drop && pos(R.drop);
    if (R) for (const repo of Object.keys(ST.branches)) ST.branches[repo].forEach((c, j) => {
      seen.add(c.sha);
      let a = canim.get(c.sha);
      if (!a) { a = c.outside || !canim.size || !drop ? { x: R.x1 + 0.6, y: R.y[repo], wps: [] } : { x: drop[0], y: drop[1], wps: [[R.x0, R.y[repo]]] }; canim.set(c.sha, a); }
      const h = [R.x0 + 0.8 + j * 0.8, R.y[repo]];
      if (a.wps.length) { if (moveTo(a, a.wps[0], 3.2 * dt)) a.wps.shift(); }
      else { const e = Math.min(1, dt * 6); a.x += (h[0] - a.x) * e; a.y += (h[1] - a.y) * e; }
    });
    for (const id of canim.keys()) if (!seen.has(id)) canim.delete(id);
  }

  // ---------- projection and drawing primitives ----------
  function P(gx, gy, gz = 0) {
    const tx = 40 + (gx + 0.5) * S, ty = 38 + (gy + 0.5) * S;
    const ix = 428 + (gx - gy) * TW / 2, iy = 112 + (gx + gy + 1) * TH / 2 - gz * ZH;
    return [tx + (ix - tx) * k, ty + (iy - ty) * k];
  }
  function mix(a, b, t) {
    const p = h => [1, 3, 5].map(i => parseInt(h.slice(i, i + 2), 16)), x = p(a), y = p(b);
    return '#' + x.map((v, i) => Math.round(v + (y[i] - v) * t).toString(16).padStart(2, '0')).join('');
  }
  const shades = c => [c, mix(c, '#000000', 0.28), mix(c, '#000000', 0.42)];
  function poly(pts, fill, stroke, lw) {
    ctx.beginPath(); pts.forEach((p, i) => i ? ctx.lineTo(p[0], p[1]) : ctx.moveTo(p[0], p[1])); ctx.closePath();
    if (fill) { ctx.fillStyle = fill; ctx.fill(); }
    if (stroke) { ctx.strokeStyle = stroke; ctx.lineWidth = lw || 1; ctx.stroke(); }
  }
  function prism(x0, y0, x1, y1, z0, z1, c) {
    if (k > 0.03) {
      poly([P(x0, y1, z1), P(x1, y1, z1), P(x1, y1, z0), P(x0, y1, z0)], c[1]);
      poly([P(x1, y0, z1), P(x1, y1, z1), P(x1, y1, z0), P(x1, y0, z0)], c[2]);
    }
    poly([P(x0, y0, z1), P(x1, y0, z1), P(x1, y1, z1), P(x0, y1, z1)], c[0], 'rgba(0,0,0,.3)');
  }
  const rect = (x0, y0, x1, y1, z = 0) => [P(x0, y0, z), P(x1, y0, z), P(x1, y1, z), P(x0, y1, z)];
  function ring(x, y, r, color, lw) {
    ctx.beginPath();
    for (let i = 0; i <= 24; i++) { const a = i / 24 * Math.PI * 2, p = P(x + Math.cos(a) * r, y + Math.sin(a) * r, 0.02); i ? ctx.lineTo(p[0], p[1]) : ctx.moveTo(p[0], p[1]); }
    ctx.strokeStyle = color; ctx.lineWidth = lw || 2; ctx.stroke();
  }
  function dot(p, r, color, glow) {
    if (glow) { ctx.beginPath(); ctx.arc(p[0], p[1], r * 2.4, 0, 7); ctx.fillStyle = glow; ctx.fill(); }
    ctx.beginPath(); ctx.arc(p[0], p[1], r, 0, 7); ctx.fillStyle = color; ctx.fill();
  }
  function text(p, s, o = {}) {
    ctx.font = (o.weight || 600) + ' ' + (o.size || 9) + 'px system-ui, sans-serif'; ctx.textAlign = o.align || 'center'; ctx.textBaseline = 'alphabetic';
    if (o.halo !== false) { ctx.lineWidth = 2.5; ctx.strokeStyle = 'rgba(13,16,22,.85)'; ctx.strokeText(s, p[0], p[1]); }
    ctx.fillStyle = o.color || '#dde3ee'; ctx.fillText(s, p[0], p[1]);
  }
  function pill(p, str, o = {}) {
    ctx.font = (o.bold === false ? '500 ' : '650 ') + (o.size || 11) + 'px system-ui, sans-serif';
    const pips = o.pips, icon = o.icon ? 14 : 0;
    const tw = ctx.measureText(str).width, w = tw + 12 + icon + (pips ? pips[1] * 9 + 4 : 0), h = (o.size || 11) + 7;
    const x = p[0] - w / 2, y = p[1] - h / 2;
    ctx.beginPath(); ctx.roundRect(x, y, w, h, 5); ctx.fillStyle = o.bg || 'rgba(13,16,22,.82)'; ctx.fill();
    if (o.border) { ctx.strokeStyle = o.border; ctx.lineWidth = 1; ctx.stroke(); }
    let cx = x + 6;
    if (o.icon === 'person') {
      ctx.fillStyle = '#b9a8f0'; ctx.beginPath(); ctx.arc(cx + 4, y + h / 2 - 3, 2.6, 0, 7); ctx.fill();
      ctx.beginPath(); ctx.arc(cx + 4, y + h / 2 + 6, 4.6, Math.PI, 0); ctx.fill();
    } else if (o.icon === 'agent') {
      ctx.fillStyle = '#7fd1c6'; ctx.beginPath(); ctx.roundRect(cx, y + h / 2 - 4, 8.5, 8, 2); ctx.fill();
      ctx.fillStyle = '#0d1016'; ctx.fillRect(cx + 1.8, y + h / 2 - 1.5, 1.6, 2); ctx.fillRect(cx + 5.2, y + h / 2 - 1.5, 1.6, 2);
    }
    cx += icon;
    ctx.fillStyle = o.color || '#dde3ee'; ctx.textBaseline = 'middle'; ctx.textAlign = 'left'; ctx.fillText(str, cx, y + h / 2 + 0.5);
    if (pips) for (let i = 0; i < pips[1]; i++) {
      ctx.beginPath(); ctx.arc(cx + tw + 8 + i * 9, y + h / 2, 3, 0, 7);
      if (i < pips[0]) { ctx.fillStyle = o.pipColor || '#dde3ee'; ctx.fill(); } else { ctx.strokeStyle = '#8b96a8'; ctx.lineWidth = 1.2; ctx.stroke(); }
    }
  }
  const badge = (p, prim) => pill(p, prim, { size: 9, color: PRIM[prim.split(' ')[0]] || PRIM[prim], border: PRIM[prim.split(' ')[0]] || PRIM[prim], bg: 'rgba(13,16,22,.9)' });
  const isSel = (type, id) => selected && selected.type === type && selected.id === id;
  const boxOf = (pts, up = 0) => { const xs = pts.map(p => p[0]), ys = pts.map(p => p[1]); return [Math.min(...xs), Math.min(...ys) - up, Math.max(...xs), Math.max(...ys)]; };
  function partHit(part, pts) { if (isSel('part', part.id)) poly(pts, null, '#fff', 1.5); hits.push({ box: boxOf(pts, 4), ref: { type: 'part', id: part.id } }); }

  function drawBelt(a, b, moving, hw = 0.2, fill = '#2a323f') {
    poly(rect(Math.min(a[0], b[0]) - hw, Math.min(a[1], b[1]) - hw, Math.max(a[0], b[0]) + hw, Math.max(a[1], b[1]) + hw), fill, '#3a4556');
    if (!moving) return;
    const len = Math.abs(b[0] - a[0]) + Math.abs(b[1] - a[1]), ux = Math.sign(b[0] - a[0]), uy = Math.sign(b[1] - a[1]);
    ctx.strokeStyle = '#55627a'; ctx.lineWidth = 1.5;
    for (let d = (clock * 0.8) % 0.5; d < len; d += 0.5) {
      const px = a[0] + ux * d, py = a[1] + uy * d, tip = P(px + ux * 0.07, py + uy * 0.07);
      const l = P(px - uy * 0.11, py - ux * 0.11), r = P(px + uy * 0.11, py + ux * 0.11);
      ctx.beginPath(); ctx.moveTo(l[0], l[1]); ctx.lineTo(tip[0], tip[1]); ctx.lineTo(r[0], r[1]); ctx.stroke();
    }
  }
  function padOf(n) {
    if (n.kind === 'queue') { const ex = n.x + n.dir[0] * 4 * n.sp, ey = n.y + n.dir[1] * 4 * n.sp, wx = n.dir[0] ? 0.22 : 0.3, wy = n.dir[0] ? 0.3 : 0.22; return [Math.min(n.x, ex) - wx, Math.min(n.y, ey) - wy, Math.max(n.x, ex) + wx, Math.max(n.y, ey) + wy]; }
    if (n.main) return [n.x - 0.22, n.y - 0.3, n.x + 3 * 0.36 + 0.22, n.y + 0.3];
    return [n.x - 0.4, n.y - 0.4, n.x + 0.4, n.y + 0.4];
  }
  function lamp(n) {
    const here = at(n.id);
    if (here.some(c => c.stopped)) return 'stop';
    if (here.some(c => c.phase === 'waiting')) return 'await';
    if (here.some(c => c.phase === 'work')) return 'work';
    if (here.some(c => c.phase === 'ready')) return 'wait';
    return 'idle';
  }
  const visible = n => !(n.since && ST.revision < n.since);

  function drawItem(c) {
    if (c.delay > 0) return;
    const a = anim.get(c.id); if (!a) return;
    const n = T.N[c.node];
    if (n.kind === 'queue' && queueOf(n.id).indexOf(c) > 4) return;
    if (n.kind === 'out' && !n.main && c.phase === 'done') return;
    const x = a.x, y = a.y, d = c.data || {};
    if (isSel('item', c.id)) ring(x, y, 0.36, '#ffffff', 1.5);
    if (c.type === 'idea' || c.type === 'signal') {
      const p = P(x, y, 0.2), col = c.type === 'idea' ? (d.chat ? '#c9a0ff' : '#e8c547') : SIGC[d.sig_type], r = c.type === 'idea' ? 6.5 : 4.8;
      dot(p, r, col, col + '44');
      if (c.type === 'idea') text([p[0], p[1] - 10], c.label || '');
      hits.push({ x: p[0], y: p[1], r: 13, ref: { type: 'item', id: c.id } });
      return;
    }
    if (c.type === 'plan' || c.type === 'case') {
      const col = c.type === 'plan' ? '#5b8def' : '#d8894a', waits = c.phase === 'waiting';
      if (waits) ring(x, y, 0.3, 'rgba(164,139,240,' + (0.5 + 0.4 * Math.sin(clock * 5)) + ')', 2);
      prism(x - 0.17, y - 0.13, x + 0.17, y + 0.13, 0.09, 0.2, shades(col));
      if (c.type === 'case') poly(rect(x - 0.17, y - 0.13, x - 0.07, y + 0.13, 0.2), SIGC[d.sig_type]);
      const top = P(x, y, 0.2), n2 = c.type === 'plan' ? (d.tickets || []).length : (d.signals || []).length;
      text([top[0], top[1] - 8], (c.label || '') + (n2 > 1 ? ' ×' + n2 : ''));
      hits.push({ x: top[0], y: top[1] + 2, r: 15, ref: { type: 'item', id: c.id } });
      return;
    }
    const z0 = 0.09, z1 = 0.34, hw = 0.14, targets = d.targets || [];
    const body = shades(d.src === 'plan' ? '#9dbdf0' : '#e0b064'), red = ['#ee5d62', '#c23d42', '#a83338'];
    const blink = Math.sin(clock * 7) > 0;
    if (c.stopped) ring(x, y, 0.3 + (blink ? 0.03 : 0), 'rgba(229,72,77,' + (blink ? 0.95 : 0.45) + ')', 2.5);
    else if (c.phase === 'waiting') ring(x, y, 0.3, 'rgba(164,139,240,' + (0.5 + 0.4 * Math.sin(clock * 5)) + ')', 2);
    if (targets.length === 2) {
      targets.forEach((t, i) => {
        const xa = i ? x + 0.012 : x - hw, xb = i ? x + hw : x - 0.012;
        prism(xa, y - hw, xb, y + hw, z0, z1, t.state === 'stopped' ? red : body);
        if (t.state === 'delivered' || t.state === 'verified') dot(P((xa + xb) / 2, y + 0.07, z1), 2.4, '#1f7a4f');
      });
    } else {
      prism(x - hw, y - hw, x + hw, y + hw, z0, z1, c.stopped ? red : body);
      if (targets[0] && (targets[0].state === 'delivered' || targets[0].state === 'verified')) dot(P(x, y + 0.07, z1), 2.4, '#1f7a4f');
    }
    if (c.rev != null) poly(rect(x - hw, y - 0.1, x + hw, y - 0.03, z1), REVC(c.rev));
    const top = P(x, y, z1);
    if (c.phase === 'ready' && c.wait && n.kind !== 'queue') dot([top[0] + 10, top[1] - 9], 2.6, '#f0b23e', 'rgba(240,178,62,.25)');
    text([top[0], top[1] - 8], c.label || c.id);
    hits.push({ x: top[0], y: top[1] + 2, r: 15, ref: { type: 'item', id: c.id } });
  }

  function draw() {
    ctx.clearRect(0, 0, W, H); hits = [];
    if (!T || !ST) { text([W / 2, H / 2], 'Waiting for the factory…', { size: 14, color: '#8b96a8' }); return; }
    const moving = !ST.paused;
    for (let gy = 0; gy < 13; gy++) for (let gx = 0; gx < 20; gx++)
      poly(rect(gx - 0.5, gy - 0.5, gx + 0.5, gy + 0.5), (gx + gy) % 2 ? '#1a202a' : '#1c232e', 'rgba(255,255,255,.03)');
    for (const z of BP.zones) { const L = LAYOUT.zones[z.id]; poly(rect(...L.rect), `rgba(${L.rgb},${L.soft ? 0.028 : 0.07})`, `rgba(${L.rgb},${L.soft ? 0.16 : 0.3})`); }
    for (const d of T.docks) { drawBelt([d.x, d.y], [d.x, d.start[1]], false); drawBelt([d.x, d.start[1]], d.start, false); }
    for (const b of T.belts) {
      for (let i = 0; i < b.handoff.length - 1; i++) drawBelt(b.handoff[i], b.handoff[i + 1], moving, 0.2, lens ? '#4a2b40' : '#2a323f');
      for (let i = 0; i < b.flow.length - 1; i++) drawBelt(b.flow[i], b.flow[i + 1], moving, 0.2, lens ? '#24385a' : '#2a323f');
    }
    const R = LAYOUT.rails;
    if (R && R.drop) { const drop = pos(R.drop), ys = Object.values(R.y); drawBelt([drop[0], drop[1] + 0.46], [drop[0], Math.max(...ys)], false, 0.05, '#35513f'); }
    if (R) for (const repo of Object.keys(R.y)) drawBelt([R.x0, R.y[repo]], [R.x1, R.y[repo]], false, 0.05, '#35513f');
    if (LAYOUT.rework) {
      ctx.save(); ctx.setLineDash([6, 5]); ctx.lineDashOffset = -clock * 22; ctx.strokeStyle = 'rgba(240,178,62,.75)'; ctx.lineWidth = 2.5;
      ctx.beginPath(); LAYOUT.rework.path.forEach((p, i) => { const q = P(p[0], p[1], 0.01); i ? ctx.lineTo(q[0], q[1]) : ctx.moveTo(q[0], q[1]); }); ctx.stroke(); ctx.restore();
    }
    // pads and platforms
    for (const n of T.nodes) {
      if (n.kind === 'queue' || n.kind === 'out') {
        const b = rect(...padOf(n)), g = n.kind === 'out' && n.main, r = n.kind === 'out' && !n.main, sel = isSel('node', n.id);
        poly(b, g ? 'rgba(76,195,138,.14)' : r ? 'rgba(139,150,168,.12)' : 'rgba(140,160,190,.14)', sel ? '#fff' : g ? 'rgba(76,195,138,.45)' : 'rgba(140,160,190,.4)', sel ? 1.5 : 1);
        hits.unshift({ box: boxOf(b), ref: { type: 'node', id: n.id } });
        continue;
      }
      if (!visible(n)) continue;
      const st = lamp(n) === 'stop', base = st ? mix('#e5484d', '#1a202a', 0.55) : mix(ACCENT[n.kind], '#1a202a', 0.62);
      prism(n.x - 0.46, n.y - 0.46, n.x + 0.46, n.y + 0.46, 0, 0.08, [base, mix(base, '#000000', 0.3), mix(base, '#000000', 0.45)]);
      const b = rect(n.x - 0.46, n.y - 0.46, n.x + 0.46, n.y + 0.46, 0.08);
      if (isSel('node', n.id)) poly(b, null, '#fff', 1.5);
      hits.unshift({ box: boxOf(b, 26 * k), ref: { type: 'node', id: n.id } });
    }
    // verification evidence lines
    for (const c of ST.items) {
      const n = T.N[c.node];
      if (c.type !== 'order' || c.phase !== 'work' || !n.action || !n.action.endsWith('Verify')) continue;
      const a = anim.get(c.id); if (!a) continue;
      for (const t of c.data.targets || []) { const m = t.sha && canim.get(t.sha); if (!m) continue;
        const p = P(a.x, a.y, 0.34), q = P(m.x, m.y, 0.06);
        ctx.save(); ctx.setLineDash([3, 4]); ctx.lineDashOffset = clock * 18; ctx.strokeStyle = 'rgba(76,195,138,.9)'; ctx.lineWidth = 1.5;
        ctx.beginPath(); ctx.moveTo(p[0], p[1]); ctx.lineTo(q[0], q[1]); ctx.stroke(); ctx.restore(); }
    }
    // commits
    const repos = R ? Object.keys(ST.branches) : [];
    for (const repo of repos) {
      const list = ST.branches[repo];
      list.forEach((c, j) => {
        const a = canim.get(c.sha); if (!a) return;
        const p = P(a.x, a.y, 0.06), head = j === list.length - 1 && !a.wps.length;
        if (isSel('commit', c.sha)) { ctx.beginPath(); ctx.arc(p[0], p[1], 10, 0, 7); ctx.strokeStyle = '#fff'; ctx.lineWidth = 1.5; ctx.stroke(); }
        dot(p, c.outside ? 4.2 : 5.5, COMMITC[c.state] || '#6f7a8c', c.outside ? null : (COMMITC[c.state] || '#6f7a8c') + '33');
        if (c.state === 'accepted') { ctx.beginPath(); ctx.arc(p[0], p[1], 7.5, 0, 7); ctx.strokeStyle = '#4cc38a'; ctx.lineWidth = 1.3; ctx.stroke(); }
        if (c.label) text([p[0], p[1] + (repo === repos[0] ? -10 : 17)], c.label, { size: 8.5, color: '#b8c2d3' });
        if (head) text([p[0] + 12, p[1] + 3], 'HEAD ' + c.sha, { size: 8, color: '#8b96a8', weight: 500, align: 'left' });
        hits.push({ x: p[0], y: p[1], r: 9, ref: { type: 'commit', id: c.sha } });
      });
    }
    // sorted objects
    const items = [], full = ST.wip >= ST.limit, gc = full ? '#e5484d' : '#4cc38a';
    for (const d of T.docks) items.push({ key: d.x + d.y - 0.2, f: () => { prism(d.x - 0.4, d.y - 0.36, d.x + 0.3, d.y + 0.36, 0, 0.5, shades(d.color || '#8892a4')); partHit(d, rect(d.x - 0.4, d.y - 0.36, d.x + 0.3, d.y + 0.36, 0.5)); } });
    for (const s of T.stores) items.push({ key: s.x + s.y, f: () => { prism(s.x - 0.3, s.y - 0.2, s.x + 0.3, s.y + 0.2, 0, 0.42, shades('#2f7d62')); poly(rect(s.x - 0.3, s.y - 0.07, s.x + 0.3, s.y - 0.03, 0.42), '#8fe0bd'); partHit(s, rect(s.x - 0.3, s.y - 0.2, s.x + 0.3, s.y + 0.2, 0.42)); } });
    for (const a of T.agents) items.push({ key: a.x + a.y, f: () => { prism(a.x - 0.15, a.y - 0.15, a.x + 0.15, a.y + 0.15, 0, 0.5, shades('#c9922e')); dot(P(a.x, a.y, 0.62), 3, '#ffd77a', 'rgba(240,178,62,.25)'); partHit(a, rect(a.x - 0.15, a.y - 0.15, a.x + 0.15, a.y + 0.15, 0.5)); } });
    if (T.pool) { const q = T.N[T.pool.queue], nx = T.N[T.pool.next], gx = (q.x + nx.x) / 2; items.push({ key: gx + q.y, f: () => prism(gx - 0.05, q.y - 0.32, gx + 0.05, q.y + 0.32, 0, full ? 0.4 : 0.06, shades(gc)) }); }
    for (const n of T.nodes) {
      if (n.part !== 'station' && n.part !== 'gate') continue;
      if (!visible(n)) continue;
      items.push({ key: n.x + n.y - 0.6, f: () => {
        prism(n.x - 0.46, n.y - 0.46, n.x - 0.14, n.y - 0.14, 0.08, 0.88, [ACCENT[n.kind], '#2b3340', '#222935']);
        const l = lamp(n), p = P(n.x - 0.3, n.y - 0.3, 0.9), on = Math.sin(clock * 7) > 0;
        if (l === 'stop') dot(p, 4.5, on ? '#ff5a5f' : '#7a2327', on ? 'rgba(229,72,77,.35)' : null);
        else if (l === 'await') dot(p, 4, '#a48bf0', 'rgba(164,139,240,' + (0.15 + 0.2 * Math.abs(Math.sin(clock * 3))) + ')');
        else if (l === 'work') dot(p, 3.5, '#4cc38a', 'rgba(76,195,138,.22)');
        else if (l === 'wait') dot(p, 3.5, '#f0b23e', 'rgba(240,178,62,.22)');
        else dot(p, 3, '#566378');
      } });
    }
    for (const c of ST.items) { const a = anim.get(c.id); if (a) items.push({ key: a.x + a.y, f: () => drawItem(c) }); }
    items.sort((a, b) => a.key - b.key).forEach(i => i.f());
    // labels
    for (const z of BP.zones) { const L = LAYOUT.zones[z.id]; text(P(L.title[0], L.title[1]), z.name.toUpperCase(), { size: 10, color: `rgba(${L.rgb},.85)`, weight: 700, halo: false, align: 'left' }); }
    for (const d of T.docks) pill(P(d.x + (lens ? 0.25 : -0.05), d.y, 0.78), lens ? d.name + ' · ' + (d.connect ? 'Connect → Signal' : 'Signal') : d.name, { size: 9, bold: false, bg: 'rgba(13,16,22,.8)', color: lens ? PRIM.Signal : null });
    for (const s of T.stores) { pill(P(s.x, s.y - 0.5 * (1 - k) - 0.1 * k, 0.75 * k), s.name, { size: 9.5, color: '#9fe0bf' }); if (lens) badge(P(s.x, s.y + 0.5, 0), 'Ash Resource'); }
    for (const a of T.agents) if (!T.pool || a.id !== T.pool.agent) pill(P(a.x, a.y + 0.45, 0), lens ? 'Agent · ' + a.name : a.name, { size: 9.5, color: '#ffd77a', border: lens ? PRIM.Agent : null });
    if (lens) {
      for (const b of T.belts) if (b.handoff.length > 1) { const m = b.handoff[1], e = b.handoff[2] || m; badge(P(m[0], (m[1] + e[1]) / 2, 0), 'Signal'); }
      for (const f of T.flows) { const p = T.paths[f.id], a = T.N[p[1]], c = T.N[p[2]] || a; badge(P((a.x + c.x) / 2, a.y, 0.02), 'Flow :' + f.id); }
    }
    for (const n of T.nodes) {
      if (n.kind === 'queue') {
        const q = at(n.id).length;
        const up = !n.dir[0], lx = up ? n.x + 1.25 : n.x + n.dir[0] * 2 * n.sp, ly = up ? n.y + n.dir[1] * 2 * n.sp : n.y + 0.56;
        pill(P(lx, ly, 0), n.name + ' ' + q, { size: 10.5 });
        if (lens) badge(P(up ? lx : lx, up ? ly + 0.45 : n.y - 0.52, 0), 'Agent state');
        if (q > 5) pill(P(n.x + n.dir[0] * 4.9 * n.sp, n.y + n.dir[1] * 4.9 * n.sp - 0.02, 0.3), '+' + (q - 5), { size: 9, bg: 'rgba(60,72,92,.95)' });
      } else if (n.kind === 'out') {
        const cnt = (ST.counters[n.id] || 0);
        if (n.main) pill(P(n.x + 0.55, n.y - 0.56 * (1 - k) - 0.45 * k, 0.55 * k), n.name + ' ' + cnt, { size: 10.5, color: '#4cc38a' });
        else pill(P(n.x, n.y + 0.62, 0), n.name + ' ' + cnt, { size: 10, color: '#aab3c2' });
        if (lens) badge(P(n.main ? n.x + 0.55 : n.x, n.y + (n.main ? 0.56 : -0.56), 0), 'Flow output');
      } else if (visible(n)) {
        const l = lamp(n);
        pill(P(n.x - 0.3 * k, n.y - 0.3 * k - 0.68 * (1 - k), 1.26), n.name, {
          icon: n.by === 'person' ? 'person' : 'agent', pips: [at(n.id).length, slots(n)], pipColor: l === 'stop' ? '#ff5a5f' : '#dde3ee',
          border: l === 'stop' ? '#e5484d' : l === 'await' ? '#a48bf0' : n.since ? '#ff6fb1' : null
        });
        if (lens) badge(P(n.x, n.y + 0.66, 0), n.prim);
      }
    }
    if (T.pool) { const a = T.parts[T.pool.agent]; pill(P(a.x, a.y + 0.42, 0), (lens ? 'Agent · ' : '') + a.name + ' · WIP ' + ST.wip + '/' + ST.limit, { size: 10, color: full ? '#ff8a8e' : '#4cc38a', border: full ? '#e5484d' : null }); }
    if (LAYOUT.rework) { const pth = LAYOUT.rework.path, m = pth[Math.floor(pth.length / 2)], q = P(m[0] - 1.4, m[1], 0); pill([q[0], q[1] - 11], lens ? 'rework · Flow iterate' : 'rework', { size: 9, bold: false, color: '#f0b23e', bg: 'rgba(13,16,22,.7)' }); }
    if (R) for (const repo of Object.keys(R.y)) pill(P(R.x0 - (lens ? 1.25 : 0.95), R.y[repo] + (R.x0 < 8 ? 0.55 : 0), 0), repo + ' · main' + (lens ? ' · Connect' : ''), { size: 9.5, color: lens ? PRIM.Connect : '#9fe0bf' });
  }

  // ---------- LiveView hook ----------
  const Floor = {
    mounted() {
      hook = this; cv = this.el.querySelector('canvas'); ctx = cv.getContext('2d');
      const fit = () => { const d = window.devicePixelRatio || 1; cv.width = W * d; cv.height = H * d; ctx.setTransform(d, 0, 0, d, 0, 0); };
      fit(); window.addEventListener('resize', fit);
      this.handleEvent('floor:init', ({ blueprint, layout }) => { BP = blueprint; LAYOUT = layout; compile(); });
      this.handleEvent('floor:state', state => { ST = state; });
      this.handleEvent('floor:select', ref => { selected = ref && ref.type ? ref : null; });
      cv.addEventListener('click', e => {
        const r = cv.getBoundingClientRect(), x = (e.clientX - r.left) * W / r.width, y = (e.clientY - r.top) * H / r.height;
        let found = null;
        for (let i = hits.length - 1; i >= 0 && !found; i--) { const h = hits[i]; if (h.r ? Math.hypot(x - h.x, y - h.y) <= h.r : (x >= h.box[0] && x <= h.box[2] && y >= h.box[1] && y <= h.box[3])) found = h.ref; }
        selected = found; this.pushEvent('select', found || { type: 'none', id: '' });
      });
      document.querySelectorAll('[data-view]').forEach(b => b.onclick = () => { kTarget = +b.dataset.view; document.querySelectorAll('[data-view]').forEach(o => o.classList.toggle('on', o === b)); });
      document.querySelectorAll('[data-lens]').forEach(b => b.onclick = () => {
        lens = b.dataset.lens === '1'; document.querySelectorAll('[data-lens]').forEach(o => o.classList.toggle('on', o === b));
        const lg = document.getElementById('lens-legend'); if (lg) lg.hidden = !lens;
      });
      let last = performance.now();
      const frame = now => {
        const dt = Math.min(0.1, (now - last) / 1000); last = now; clock += dt;
        k += (kTarget - k) * Math.min(1, dt * 7); if (Math.abs(kTarget - k) < 0.002) k = kTarget;
        if (T && ST) animate(dt);
        draw(); requestAnimationFrame(frame);
      };
      requestAnimationFrame(frame);
      window.__floor = { get state() { return ST; }, get tables() { return T; }, get hits() { return hits; } };
    }
  };

  window.addEventListener('DOMContentLoaded', () => {
    const csrf = document.querySelector("meta[name='csrf-token']").getAttribute('content');
    const socket = new window.LiveView.LiveSocket('/live', window.Phoenix.Socket, { hooks: { Floor }, params: { _csrf_token: csrf } });
    socket.connect(); window.liveSocket = socket;
  });
})();
