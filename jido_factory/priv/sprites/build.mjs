// Builds the Jido floor sprites from small voxel models.
//
//   node priv/sprites/build.mjs
//
// Each model is a function that fills a voxel grid with colors. This script
// renders each grid in the 2:1 isometric view of the floor, adds a dark
// outline, and packs all sprites into one atlas:
//
//   priv/static/assets/sprites/atlas.png
//   priv/static/assets/sprites/atlas.json   (Phaser JSON hash, with an anchor for each frame)
//
// To add a sprite: add a model to MODELS, run this script, and add the frame
// name to a SPRITES entry in game.js. No art tool is necessary.
import { writeFileSync, mkdirSync } from 'node:fs';
import { deflateSync } from 'node:zlib';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const U = 2;                       // screen pixels for one voxel, on the x axis of the screen
const OUT = join(dirname(fileURLToPath(import.meta.url)), '../static/assets/sprites');

// ---------- a voxel grid ----------
class Grid {
  constructor(w, d, h) { this.w = w; this.d = d; this.h = h; this.v = new Uint32Array(w * d * h); }
  set(x, y, z, c) { if (x >= 0 && y >= 0 && z >= 0 && x < this.w && y < this.d && z < this.h) this.v[x + y * this.w + z * this.w * this.d] = c; }
  get(x, y, z) { return x >= 0 && y >= 0 && z >= 0 && x < this.w && y < this.d && z < this.h ? this.v[x + y * this.w + z * this.w * this.d] : 0; }
  // A filled box. The upper bounds are exclusive.
  box(x0, y0, z0, x1, y1, z1, c) { for (let z = z0; z < z1; z++) for (let y = y0; y < y1; y++) for (let x = x0; x < x1; x++) this.set(x, y, z, c); return this; }
  // A filled cylinder on the z axis.
  cyl(cx, cy, r, z0, z1, c) { for (let z = z0; z < z1; z++) for (let y = 0; y < this.d; y++) for (let x = 0; x < this.w; x++) if ((x + 0.5 - cx) ** 2 + (y + 0.5 - cy) ** 2 <= r * r) this.set(x, y, z, c); return this; }
  ball(cx, cy, cz, r, c) { for (let z = 0; z < this.h; z++) for (let y = 0; y < this.d; y++) for (let x = 0; x < this.w; x++) if ((x + 0.5 - cx) ** 2 + (y + 0.5 - cy) ** 2 + (z + 0.5 - cz) ** 2 <= r * r) this.set(x, y, z, c); return this; }
}

// ---------- the palette of the Jido floor ----------
const C = {
  ink: 0x12161d, steel: 0x4a5568, steelD: 0x343d4d, steelL: 0x7b8799, plate: 0x262d3a,
  teal: 0x2f8f83, tealL: 0x5fd0c2, violet: 0x7b61c9, violetL: 0xb9a8f0, orange: 0xc9772f, orangeL: 0xffb066,
  green: 0x4cc38a, greenD: 0x2f7d62, red: 0xe5484d, redD: 0xa83338, amber: 0xf0b23e, amberD: 0xc9922e,
  blue: 0x4da3ff, blueD: 0x2f6fbf, sky: 0x9dbdf0, pink: 0xff7eb6, white: 0xf3f6fb, paper: 0xdde3ee,
  yellow: 0xe8c547, lilac: 0xc9a0ff, wood: 0xd8894a, sand: 0xe0b064, glass: 0x8fd3ff, skin: 0xf1c9a5, black: 0x0d1016,
  gh: 0x24292f, ghL: 0x57606a
};

// ---------- the models ----------
// A machine on a plate: the body of a station. The accent color is the kind.
const machine = (body, light, extra) => () => {
  const g = new Grid(16, 16, 22);
  g.box(0, 0, 0, 16, 16, 2, C.plate).box(1, 1, 2, 15, 15, 3, C.steelD);
  g.box(3, 3, 3, 13, 13, 11, body).box(3, 3, 11, 13, 13, 12, C.steelD);
  g.box(13, 5, 4, 14, 11, 9, C.steelD).box(13, 6, 5, 14, 10, 8, C.glass);        // a window on the right face
  g.box(5, 13, 4, 11, 14, 7, C.ink).box(6, 13, 5, 10, 14, 6, light);            // a panel on the left face
  g.box(4, 4, 12, 7, 7, 18, C.steel).box(4, 4, 18, 7, 7, 19, light);            // a stack with a light
  if (extra) extra(g);
  return g;
};
const MODELS = {
  // Floor parts
  station: machine(C.teal, C.tealL),
  delivery: machine(C.orange, C.orangeL, g => { g.box(9, 9, 12, 12, 12, 13, C.steel).cyl(10.5, 10.5, 2.6, 13, 14, C.orangeL).box(10, 10, 14, 11, 11, 17, C.steelL); }),
  // A decision gate: two posts and a beam. An item waits under the beam.
  gate: () => {
    const g = new Grid(16, 16, 22);
    g.box(0, 0, 0, 16, 16, 2, C.plate).box(1, 1, 2, 15, 15, 3, C.steelD);
    // The posts stand on the other diagonal, so the view shows both, and the lane under the beam stays open.
    g.box(1, 12, 3, 4, 15, 15, C.violet).box(12, 1, 3, 15, 4, 15, C.violet);
    for (let i = 1; i < 15; i++) g.box(i, 15 - i - 1, 15, i + 1, 15 - i + 1, 17, i % 4 < 2 ? C.violetL : C.violet);
    g.box(7, 7, 17, 9, 9, 20, C.steel).box(7, 7, 20, 9, 9, 22, C.violetL);
    return g;
  },
  // A source: the gateway where signals of an outside system come in.
  source: () => {
    const g = new Grid(16, 16, 20);
    g.box(1, 1, 0, 15, 15, 2, C.plate).box(3, 3, 2, 13, 13, 8, C.gh).box(3, 3, 8, 13, 13, 9, C.ghL);
    g.box(13, 5, 3, 14, 11, 7, C.white);                                        // a bright port, where the signal leaves
    g.box(7, 7, 9, 9, 9, 15, C.steelL).cyl(8, 8, 3.2, 15, 16, C.white).box(7, 7, 16, 9, 9, 18, C.pink);
    return g;
  },
  // A store: a cabinet of records.
  store: () => {
    const g = new Grid(14, 10, 14);
    g.box(0, 0, 0, 14, 10, 1, C.plate).box(1, 1, 1, 13, 9, 11, C.greenD).box(1, 1, 11, 13, 9, 12, C.green);
    for (let z = 2; z < 10; z += 3) g.box(2, 9, z, 12, 10, z + 2, C.green).box(6, 9, z + 1, 8, 10, z + 2, C.white);
    return g;
  },
  // An agent post: the place of an Agent that holds state, for example a limit.
  post: () => {
    const g = new Grid(8, 8, 16);
    g.box(1, 1, 0, 7, 7, 2, C.plate).box(3, 3, 2, 5, 5, 10, C.amberD).box(2, 2, 10, 6, 6, 13, C.amber).box(3, 3, 13, 5, 5, 15, C.white);
    return g;
  },
  // A repository: a building. The floor tints the roof band with the color of the repository.
  repo: () => {
    const g = new Grid(18, 18, 22);
    g.box(0, 0, 0, 18, 18, 2, C.plate).box(2, 2, 2, 16, 16, 14, C.paper).box(2, 2, 14, 16, 16, 16, C.white);
    for (let z = 4; z < 13; z += 4) for (let i = 4; i < 15; i += 4) { g.box(16 - 1, i, z, 16, i + 2, z + 2, C.blueD); g.box(i, 16 - 1, z, i + 2, 16, z + 2, C.blueD); }
    g.box(7, 15, 2, 11, 16, 7, C.ink);                                           // the door
    g.box(12, 12, 16, 14, 14, 19, C.steelL).cyl(13, 13, 3.4, 19, 20, C.steelL).cyl(13, 13, 2.2, 20, 21, C.white).box(12, 12, 21, 14, 14, 22, C.pink);   // the sensor dish
    return g;
  },

  // Incoming signals and work items
  // An issue: a card with a round mark.
  issue: () => { const g = new Grid(8, 8, 6); g.box(0, 1, 0, 8, 7, 2, C.white).box(0, 1, 2, 8, 7, 3, C.green); g.cyl(4, 4, 1.6, 3, 4, C.white); return g; },
  // A pull request: a card with a branch mark.
  pr: () => { const g = new Grid(8, 8, 7); g.box(0, 1, 0, 8, 7, 2, C.white).box(0, 1, 2, 8, 7, 3, C.violet); g.box(2, 2, 3, 3, 6, 4, C.white).box(5, 2, 3, 6, 4, 4, C.white).box(3, 4, 3, 6, 5, 4, C.white); return g; },
  // A Dependabot pull request: a small robot head.
  dependabot: () => { const g = new Grid(8, 8, 9); g.box(1, 1, 0, 7, 7, 5, C.blue).box(1, 1, 5, 7, 7, 6, C.blueD); g.box(2, 7, 2, 3, 8, 4, C.white).box(5, 7, 2, 6, 8, 4, C.white).box(7, 2, 2, 8, 3, 4, C.white).box(7, 5, 2, 8, 6, 4, C.white); g.box(2, 2, 6, 3, 3, 9, C.steelL).box(5, 5, 6, 6, 6, 9, C.steelL); return g; },
  // A security advisory: a red warning block.
  security: () => { const g = new Grid(8, 8, 9); for (let z = 0; z < 7; z++) { const r = 4 - z * 0.5; g.box(Math.round(4 - r), Math.round(4 - r), z, Math.round(4 + r), Math.round(4 + r), z + 1, z % 3 === 1 ? C.white : C.red); } g.box(3, 3, 7, 5, 5, 9, C.redD); return g; },
  // A failed workflow run on the default branch: a block with a red cross.
  ci: () => { const g = new Grid(8, 8, 8); g.box(0, 0, 0, 8, 8, 6, C.steel).box(0, 0, 6, 8, 8, 7, C.steelL); for (let i = 1; i < 7; i++) { g.box(i, i, 7, i + 1, i + 1, 8, C.red); g.box(i, 7 - i, 7, i + 1, 8 - i, 8, C.red); } return g; },
  // A release: a tag.
  release: () => { const g = new Grid(8, 8, 6); g.box(0, 2, 0, 8, 6, 3, C.amber).box(0, 2, 3, 8, 6, 4, C.yellow).box(1, 3, 4, 3, 5, 5, C.ink); return g; },
  // An idea: a light.
  idea: () => { const g = new Grid(8, 8, 10); g.box(3, 3, 0, 5, 5, 3, C.steelL); g.ball(4, 4, 6, 3.2, C.yellow); return g; },
  chat: () => { const g = new Grid(8, 8, 9); g.box(0, 1, 2, 8, 7, 7, C.lilac).box(1, 1, 0, 3, 3, 2, C.lilac).box(1, 7, 4, 7, 8, 5, C.white); return g; },
  // A plan: a sheet.
  plan: () => { const g = new Grid(10, 8, 3); g.box(0, 0, 0, 10, 8, 1, C.blueD).box(0, 0, 1, 10, 8, 2, C.blue); for (let y = 1; y < 7; y += 2) g.box(2, y, 2, 8, y + 1, 3, C.white); return g; },
  // A maintenance case: a folder. The floor tints the band.
  case: () => { const g = new Grid(8, 8, 8); g.box(0, 1, 0, 8, 7, 6, C.wood).box(0, 1, 6, 8, 7, 7, C.sand).box(0, 1, 3, 8, 2, 5, C.white).box(2, 7, 2, 6, 8, 4, C.white); return g; },
  // A work order: a crate.
  order: () => { const g = new Grid(8, 8, 8); g.box(0, 0, 0, 8, 8, 7, C.sand).box(0, 0, 7, 8, 8, 8, C.wood).box(0, 3, 0, 8, 5, 8, C.wood).box(3, 0, 0, 5, 8, 8, C.wood); return g; },
  order_plan: () => { const g = new Grid(8, 8, 8); g.box(0, 0, 0, 8, 8, 7, C.sky).box(0, 0, 7, 8, 8, 8, C.blue).box(0, 3, 0, 8, 5, 8, C.blue).box(3, 0, 0, 5, 8, 8, C.blue); return g; },
  item: () => { const g = new Grid(8, 8, 8); g.box(0, 0, 0, 8, 8, 7, C.steelL).box(0, 0, 7, 8, 8, 8, C.paper); return g; },
  // A commit on a branch.
  commit: () => { const g = new Grid(6, 6, 6); g.ball(3, 3, 3, 2.8, C.white); return g; },

  // Players
  person: () => {
    const g = new Grid(8, 8, 18);
    g.box(2, 2, 0, 4, 4, 6, C.blueD).box(4, 4, 0, 6, 6, 6, C.blueD).box(1, 1, 6, 7, 7, 12, C.white).box(1, 1, 6, 7, 7, 7, C.blue);
    g.box(2, 2, 12, 6, 6, 17, C.skin).box(2, 2, 16, 6, 6, 18, C.ink).box(6, 3, 14, 7, 4, 15, C.ink).box(3, 6, 14, 4, 7, 15, C.ink);
    return g;
  },
  // A Jido agent as a robot. The floor tints it by role.
  robot: () => {
    const g = new Grid(8, 8, 18);
    g.box(1, 1, 0, 7, 7, 2, C.steelD).box(2, 2, 2, 6, 6, 4, C.steel).box(1, 1, 4, 7, 7, 11, C.white).box(1, 1, 4, 7, 7, 5, C.steelL);
    g.box(2, 2, 11, 6, 6, 16, C.white).box(6, 2, 12, 7, 6, 15, C.ink).box(2, 6, 12, 6, 7, 15, C.ink).box(6, 3, 13, 7, 4, 14, C.glass).box(3, 6, 13, 4, 7, 14, C.glass).box(5, 6, 13, 6, 7, 14, C.glass);
    g.box(4, 4, 16, 5, 5, 18, C.steelL).box(7, 3, 6, 8, 5, 9, C.steel).box(3, 7, 6, 5, 8, 9, C.steel);
    return g;
  }
};

// ---------- render one grid in the 2:1 isometric view ----------
// Screen x = (x - y) * U. Screen y = (x + y) * U / 2 - z * U. The camera looks along (-1, -1, -1).
function render(g) {
  const W = (g.w + g.d) * U + 2, H = Math.ceil((g.w + g.d) * U / 2 + g.h * U) + 2;
  const ox = g.d * U + 1, oy = g.h * U + 1, px = new Uint8Array(W * H * 4);
  const shade = (c, f) => [((c >> 16) & 255) * f, ((c >> 8) & 255) * f, (c & 255) * f].map(Math.round);
  for (let sy = 0; sy < H; sy++) for (let sx = 0; sx < W; sx++) {
    const s = (sx + 0.5 - ox) / U, w = 2 * (sy + 0.5 - oy) / U;       // s = x - y, w = x + y - 2z
    const x0 = (s + w) / 2, y0 = (w - s) / 2;                          // the ray point at z = 0
    let hit = null;
    for (let t = g.h + 0.5; t > -(g.w + g.d) && !hit; t -= 0.02) {
      const x = x0 + t, y = y0 + t, z = t, c = g.get(Math.floor(x), Math.floor(y), Math.floor(z));
      if (c) { const fx = x - Math.floor(x), fy = y - Math.floor(y), fz = z - Math.floor(z); hit = { c, face: fz >= fx && fz >= fy ? 1 : fy >= fx ? 0.8 : 0.62 }; }
    }
    if (hit) { const [r, gg, b] = shade(hit.c, hit.face), i = (sx + sy * W) * 4; px[i] = r; px[i + 1] = gg; px[i + 2] = b; px[i + 3] = 255; }
  }
  // A dark outline, one pixel wide, so that a sprite reads on any floor color.
  const out = px.slice();
  for (let y = 0; y < H; y++) for (let x = 0; x < W; x++) {
    const i = (x + y * W) * 4; if (px[i + 3]) continue;
    const near = [[1, 0], [-1, 0], [0, 1], [0, -1]].some(([dx, dy]) => { const X = x + dx, Y = y + dy; return X >= 0 && Y >= 0 && X < W && Y < H && px[(X + Y * W) * 4 + 3]; });
    if (near) { out[i] = 13; out[i + 1] = 16; out[i + 2] = 22; out[i + 3] = 255; }
  }
  // The anchor is the middle of the footprint on the ground.
  const ax = ox + (g.w - g.d) / 2 * U, ay = oy + (g.w + g.d) / 4 * U;
  return { W, H, px: out, anchor: { x: ax / W, y: ay / H } };
}

// ---------- PNG ----------
const crcTable = new Uint32Array(256).map((_, n) => { let c = n; for (let k = 0; k < 8; k++) c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1; return c >>> 0; });
const crc = buf => { let c = 0xffffffff; for (const b of buf) c = crcTable[(c ^ b) & 255] ^ (c >>> 8); return (c ^ 0xffffffff) >>> 0; };
function chunk(type, data) {
  const len = Buffer.alloc(4); len.writeUInt32BE(data.length);
  const body = Buffer.concat([Buffer.from(type), data]), sum = Buffer.alloc(4); sum.writeUInt32BE(crc(body));
  return Buffer.concat([len, body, sum]);
}
function png(W, H, px) {
  const head = Buffer.alloc(13); head.writeUInt32BE(W, 0); head.writeUInt32BE(H, 4); head[8] = 8; head[9] = 6;
  const raw = Buffer.alloc((W * 4 + 1) * H);
  for (let y = 0; y < H; y++) Buffer.from(px.buffer, y * W * 4, W * 4).copy(raw, y * (W * 4 + 1) + 1);
  return Buffer.concat([Buffer.from([137, 80, 78, 71, 13, 10, 26, 10]), chunk('IHDR', head), chunk('IDAT', deflateSync(raw)), chunk('IEND', Buffer.alloc(0))]);
}

// ---------- pack the atlas ----------
const sprites = Object.entries(MODELS).map(([name, model]) => ({ name, ...render(model()) }));
const AW = 512; let x = 1, y = 1, row = 0;
for (const s of sprites) { if (x + s.W + 1 > AW) { x = 1; y += row + 1; row = 0; } s.x = x; s.y = y; x += s.W + 1; row = Math.max(row, s.H); }
const AH = y + row + 1, atlas = new Uint8Array(AW * AH * 4), frames = {};
for (const s of sprites) {
  for (let r = 0; r < s.H; r++) atlas.set(s.px.subarray(r * s.W * 4, (r + 1) * s.W * 4), ((s.y + r) * AW + s.x) * 4);
  frames[s.name] = { frame: { x: s.x, y: s.y, w: s.W, h: s.H }, rotated: false, trimmed: false, spriteSourceSize: { x: 0, y: 0, w: s.W, h: s.H }, sourceSize: { w: s.W, h: s.H }, anchor: s.anchor };
}
mkdirSync(OUT, { recursive: true });
writeFileSync(join(OUT, 'atlas.png'), png(AW, AH, atlas));
writeFileSync(join(OUT, 'atlas.json'), JSON.stringify({ frames, meta: { image: 'atlas.png', size: { w: AW, h: AH }, scale: '1' } }, null, 1));
console.log(`${sprites.length} sprites, atlas ${AW}x${AH}`);
