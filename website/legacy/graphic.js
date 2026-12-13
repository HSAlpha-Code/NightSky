// NightSky hero graphic: the whole catalog drawn outward from the app's two modes.
// Canvas only. Data comes from sky-data.js (window.SKY), generated from app/assets/sky.
(() => {
"use strict";
const SKY = window.SKY;
const W = 840, H = 540, CX = 420, CY = 272;
const RX = 305, RY = 212;                       // tree footprint (u = 1 on this ellipse)
const C = {
  inside: "#080c1c",       // the dark blob the tree sits in
  outside: "#0f1534",      // the settled sky around it
  dot: "#1b2249",          // dot-matrix grid
  line: "#2c3560",         // tree traces
  tile: "#4c5788", tileFill: "#26305f",
  ink: "#e9edff",          // glyph tiles and badges
  accent: "#8fb0ff",       // hover, flashes, packets
  front: "#5b7cff",        // leading edge of the sky wave
  deep: "#17204a",         // body of the sky wave
  ripple: "#1b2452",       // rings the blob sends out
  milky: ["#141c42", "#18214b", "#1d2755"],
};
const reduced = matchMedia("(prefers-reduced-motion: reduce)").matches;

// Intro timeline in seconds, copied from the original piece and kept as is.
const T = {
  camera: 0.05, skyview: 0.45,
  zoomFrom: 3.3, zoomStart: 0.5, zoomEnd: 4.2,
  inStart: 0.6, inEnd: 1.2,          // Sun, Moon and planets
  conStart: 0.9, conEnd: 2.1,        // constellations
  dsoStart: 1.8, dsoEnd: 4.0,        // deep-sky objects, inner rings first
  srcStart: 4.0, srcEnd: 4.4,        // data sources
  floodStart: 4.7, floodEnd: 6.9,
  edgeLine: 7.7, clearStart: 7.9, clearEnd: 9.6, end: 10.2,
};
const FLASH = 0.45;

// Seeded PRNG (mulberry32): the same layout on every load.
function rng(seed) {
  return () => {
    seed = (seed + 0x6D2B79F5) | 0;
    let t = Math.imul(seed ^ (seed >>> 15), 1 | seed);
    t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t;
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
}
const rand = rng(23);
const jit = (s) => (rand() * 2 - 1) * s;
const clamp = (v, a = 0, b = 1) => Math.min(b, Math.max(a, v));
const ease = (x) => { x = clamp(x); return x < 0.5 ? 4 * x * x * x : 1 - Math.pow(-2 * x + 2, 3) / 2; };
const backOut = (x) => { x = clamp(x); const c = 1.9; return 1 + (c + 1) * (x - 1) ** 3 + c * (x - 1) ** 2; };
const pos = (a, u) => [CX + Math.cos(a) * u * RX, CY + Math.sin(a) * u * RY];

/* ===================== Graph model ===================== */
const BADGES = [
  { id: 0, x: CX - 25.5, y: CY, kind: "badge", name: "Camera mode", born: T.camera, u: 0 },
  { id: 1, x: CX + 25.5, y: CY, kind: "badge", name: "Sky View", born: T.skyview, u: 0 },
];
const nodes = [...BADGES];
const add = (n) => { n.id = nodes.length; nodes.push(n); return n; };

// Inner ring: the bodies the offline ephemeris tracks. They belong to Sky View.
const BODIES = [["\u2609", "Sun"], ["\u263D", "Moon"], ["\u263F", "Mercury"], ["\u2640", "Venus"], ["\u2642", "Mars"],
  ["\u2643", "Jupiter"], ["\u2644", "Saturn"], ["\u2645", "Uranus"], ["\u2646", "Neptune"]];
BODIES.forEach(([sym, name], i) => {
  const a = (i / BODIES.length) * Math.PI * 2 - Math.PI / 2 + 0.2;
  const [x, y] = pos(a, 0.22);
  add({ x, y, a, u: 0.22, kind: "body", sym, name, parent: 1,
    born: T.inStart + (i / BODIES.length) * (T.inEnd - T.inStart) });
});

// Middle ring: every constellation that holds a deep-sky object, in RA order so
// sky neighbours stay neighbours. Its objects fan out behind it in rays of up to 4.
const byCon = new Map();
for (const [label, name, type, con, mag, ra] of SKY.dso) {
  if (!byCon.has(con)) byCon.set(con, []);
  byCon.get(con).push({ label, name, type, con, mag, ra });
}
const cons = [...byCon.entries()].map(([con, list]) => ({
  con, list: list.sort((a, b) => (a.mag ?? 99) - (b.mag ?? 99)),
  ra: list.reduce((s, o) => s + o.ra, 0) / list.length,
})).sort((a, b) => a.ra - b.ra);
const rayCount = (c) => Math.ceil(c.list.length / 4);
// Named stars per constellation, brightest first.
const starsByCon = new Map();
for (const [name, bayer, con, mag] of SKY.names) {
  if (!starsByCon.has(con)) starsByCon.set(con, []);
  starsByCon.get(con).push({ name, bayer, mag });
}
for (const list of starsByCon.values()) list.sort((a, b) => a.mag - b.mag);
const totalRays = cons.reduce((s, c) => s + rayCount(c), 0);

let slot = 0;
cons.forEach((c, i) => {
  const rays = rayCount(c);
  // Each constellation gets an angular share proportional to its number of rays.
  const a = ((slot + rays / 2) / totalRays) * Math.PI * 2 + 0.05;
  slot += rays;
  const u = (i % 2 ? 0.46 : 0.36) + jit(0.02);
  const [x, y] = pos(a, u);
  const side = Math.cos(a) < 0 ? 0 : 1;
  const conNode = add({ x, y, a, u, kind: "con", con: c.con, name: SKY.cons[c.con] || c.con,
    count: c.list.length, parent: side,
    born: T.conStart + rand() * (T.conEnd - T.conStart) });
  const span = (rays / totalRays) * Math.PI * 2;
  // Rays are topped up to 4 tiles with the constellation's brightest named stars.
  // Items are dealt round-robin, so deep-sky objects sit on the inner end of every ray.
  const items = [...c.list.map((o) => ({ kind: "dso", ...o })),
    ...(starsByCon.get(c.con) || []).map((s) => ({ kind: "star", ...s }))].slice(0, rays * 4);
  for (let r = 0; r < rays; r++) {
    const ra = a + (rays > 1 ? (r / (rays - 1) - 0.5) * span * 0.8 : 0);
    let parent = conNode;
    for (let k = 0; k * rays + r < items.length; k++) {
      const o = items[k * rays + r];
      const cu = 0.58 + k * 0.125 + jit(0.012);
      const ca = ra + (rays > 1 ? 0 : (k % 2 ? 0.012 : -0.012));
      const [tx, ty] = pos(ca, cu);
      parent = add({ ...o, x: tx, y: ty, a: ca, u: cu, parent: parent.id, con: c.con,
        filled: o.kind === "dso" && /Galaxy|nebula|Nebula|remnant/.test(o.type),
        born: T.dsoStart + ((cu - 0.55) / 0.5) * (T.dsoEnd - T.dsoStart) + jit(0.12) });
    }
  }
});
const dsoNodes = nodes.filter((n) => n.kind === "dso" || n.kind === "star");

// Rim: where the data comes from. Each hooks onto the nearest outer object for tracing.
[["NASA", -113, "NASA Deep Star Maps 2020 panorama"], ["Gaia", -67, "ESA Gaia DR2, inside the NASA map"],
 ["HIP", -22, "Hipparcos astrometry for 8,874 stars"], ["IAU", 22, "IAU star names and 88 constellations"],
 ["NGC", 67, "OpenNGC deep-sky catalog"], ["JWST", 113, "Webb close-ups via ESASky and MAST"],
 ["HST", 158, "Hubble close-ups via ESASky and MAST"], ["DSS2", 202, "DSS2 colour survey cutouts"]]
  .forEach(([label, deg, name], i) => {
    const a = (deg * Math.PI) / 180;
    const [x, y] = pos(a, 1.1);
    let best = dsoNodes[0], bd = Infinity;
    for (const t of dsoNodes) { const d = Math.hypot(t.x - x, t.y - y); if (d < bd) { bd = d; best = t; } }
    add({ x, y, a, u: 1.1, kind: "src", label, name, parent: best.id,
      born: T.srcStart + (i / 8) * (T.srcEnd - T.srcStart) });
  });

// Lanes from a badge out to the last object of each ray; light "packets" travel them.
const hasChild = new Set(dsoNodes.map((n) => n.parent));
const lanes = dsoNodes.filter((n) => !hasChild.has(n.id)).map((leaf) => {
  const pts = [];
  for (let n = leaf; n; n = n.kind === "badge" ? null : nodes[n.parent]) pts.unshift(n);
  const segs = [];
  let total = 0;
  for (let i = 1; i < pts.length; i++) {
    const len = Math.hypot(pts[i].x - pts[i - 1].x, pts[i].y - pts[i - 1].y);
    segs.push({ a: pts[i - 1], b: pts[i], start: total, len });
    total += len;
  }
  return { segs, total, leaf };
});
const prand = rng(99);
function spawnPacket(p, scatter) {
  p.lane = lanes[Math.floor(prand() * lanes.length)];
  p.speed = 38 + prand() * 42;
  p.dist = scatter ? prand() * p.lane.total : 20;
}
const packets = Array.from({ length: 22 }, () => { const p = {}; spawnPacket(p, true); return p; });
function stepPackets(dt) {
  for (const p of packets) { p.dist += p.speed * dt; if (p.dist >= p.lane.total) spawnPacket(p, false); }
}
function packetXY(p) {
  const s = p.lane.segs.find((g) => p.dist < g.start + g.len) || p.lane.segs[p.lane.segs.length - 1];
  const k = clamp((p.dist - s.start) / s.len);
  return [s.a.x + (s.b.x - s.a.x) * k, s.a.y + (s.b.y - s.a.y) * k, p.dist / p.lane.total];
}
/* ===================== Blob, sky field and stars ===================== */
const BCX = 428, BCY = 270, BRX = 374, BRY = 242;
// Radius of the dark blob at angle t: an ellipse with a few slow wobbles.
function blobR(t) {
  const e = (BRX * BRY) / Math.hypot(BRY * Math.cos(t), BRX * Math.sin(t));
  return e * (1 + 0.04 * Math.sin(3 * t + 0.9) + 0.028 * Math.sin(5 * t + 2.2) + 0.016 * Math.sin(9 * t + 0.4));
}
const blobDist = (x, y) => Math.hypot(x - BCX, y - BCY) - blobR(Math.atan2(y - BCY, x - BCX));

// Smooth 2D value noise in [0,1], for the bright patches inside the wave.
const PERM = Array.from({ length: 512 }, () => rand());
const hash = (i, j) => PERM[(((i * 73 + j * 151) % 512) + 512) % 512];
function vnoise(x, y) {
  const i = Math.floor(x), j = Math.floor(y), fx = x - i, fy = y - j;
  const sx = fx * fx * (3 - 2 * fx), sy = fy * fy * (3 - 2 * fy);
  const a = hash(i, j), b = hash(i + 1, j), c = hash(i, j + 1), d = hash(i + 1, j + 1);
  return a + (b - a) * sx + (c - a) * sy + (a - b - c + d) * sx * sy;
}

// The whole sky is laid out as an equirectangular map behind the tree:
// RA runs right to left (as on a star chart), Dec top to bottom.
const skyXY = (ra, dec) => [(1 - ra / 360) * W, (0.5 - dec / 180) * H];
// Galactic latitude in degrees for a J2000 position (north galactic pole at 192.859, 27.128).
function galLat(ra, dec) {
  const r = Math.PI / 180, dG = 27.128 * r, aG = 192.859 * r;
  return Math.asin(Math.sin(dec * r) * Math.sin(dG) + Math.cos(dec * r) * Math.cos(dG) * Math.cos(ra * r - aG)) / r;
}

const abgr = (hex, a = 255) => {
  const n = parseInt(hex.slice(1), 16);
  return ((a << 24) | ((n & 255) << 16) | (n & 0xff00) | (n >> 16)) >>> 0;
};
const C_FRONT = abgr(C.front), C_DEEP = abgr(C.deep), C_RIPPLE = abgr(C.ripple);
const FADE = Array.from({ length: 23 }, (_, k) => abgr(C.outside, Math.round((255 * k) / 22)));
const MILKY_C = C.milky.map((c) => abgr(c));

// The field is a 3px grid (280 x 180 cells) painted into a small bitmap and scaled up crisp.
const CELL = 3, GW = W / CELL, GH = H / CELL, NC = GW * GH;
const D = new Float32Array(NC), N = new Float32Array(NC), R = new Float32Array(NC), MILKY = new Uint32Array(NC);
for (let gy = 0, i = 0; gy < GH; gy++) {
  for (let gx = 0; gx < GW; gx++, i++) {
    const x = gx * CELL + 1.5, y = gy * CELL + 1.5;
    D[i] = blobDist(x, y);
    N[i] = vnoise(x / 95, y / 70) * 0.65 + vnoise(x / 34 + 9, y / 30) * 0.35;
    R[i] = rand();
    if (D[i] < 5) continue;
    // A dithered Milky Way haze along the real galactic plane.
    const b = galLat((1 - x / W) * 360, (0.5 - y / H) * 180);
    const dens = Math.exp(-((b / 9) ** 2)) * (0.45 + 0.7 * N[i]);
    if (rand() < dens * 0.9 - 0.22) MILKY[i] = MILKY_C[Math.floor(rand() * MILKY_C.length)];
  }
}

// Star colour from B-V: hot blue-white through to cool orange.
function bvColor(bv) {
  if (bv < 0) return "#b4c8ff";
  if (bv < 0.4) return "#e4eaff";
  if (bv < 0.8) return "#fff3dc";
  if (bv < 1.3) return "#ffdcae";
  return "#ffc08a";
}
// Every catalog star outside the blob, sized and dimmed by magnitude.
const stars = [];
for (let i = 0; i < SKY.stars.length; i += 4) {
  const ra = SKY.stars[i] / 10, dec = SKY.stars[i + 1] / 10, mag = SKY.stars[i + 2] / 100, bv = SKY.stars[i + 3] / 100;
  const [x, y] = skyXY(ra, dec);
  const d = blobDist(x, y);
  if (d < 3) continue;
  stars.push({ x, y, d, s: clamp(2.7 - 0.3 * mag, 1, 2.7), a: clamp(1.2 - mag * 0.11, 0.45, 1), c: bvColor(bv) });
}
// The brightest named stars become big dots that twinkle out a ring now and then.
const named = [];
for (const [name, bayer, con, ra, dec, mag] of SKY.named) {
  const [x, y] = skyXY(ra, dec);
  const d = blobDist(x, y);
  if (d < 10 || x < 8 || y < 8 || x > W - 8 || y > H - 8) continue;
  named.push({ x, y, d, name, bayer, con, mag, r: clamp(4.6 - mag * 0.9, 2.6, 5.4), ph: rand(), per: 2.6 + rand() * 2.8 });
}

const field = document.createElement("canvas");
field.width = GW; field.height = GH;
const fctx = field.getContext("2d");
const img = fctx.createImageData(GW, GH);
const px = new Uint32Array(img.data.buffer);
const MAXD = 560, BAND = 20;

// Rings the blob keeps sending out once the intro has settled: its own outline, pushed outward.
const RIPPLE_PERIOD = 5.2, RIPPLE_COUNT = 2, RIPPLE_REACH = 340, RIPPLE_HALF = 3.2;
function rippleOffsets(t) {
  const out = [];
  if (t < T.clearEnd - 0.3) return out;
  const wt = t - (T.clearEnd - 0.3);
  for (let k = 0; k < RIPPLE_COUNT; k++) {
    if (k > 0 && wt < (k / RIPPLE_COUNT) * RIPPLE_PERIOD) continue;
    const ph = (wt / RIPPLE_PERIOD + k / RIPPLE_COUNT) % 1;
    out.push({ off: 6 + Math.pow(ph, 0.85) * RIPPLE_REACH, fade: 1 - ph });
  }
  return out;
}

// Paint the field for time t: the sky wave rolls out, pulls back, and leaves the settled sky.
function paintField(t) {
  const F = ease((t - T.floodStart) / (T.floodEnd - T.floodStart)) * MAXD;
  const G = t < T.clearStart ? -1 : ease((t - T.clearStart) / (T.clearEnd - T.clearStart)) * (MAXD + BAND);
  const rip = rippleOffsets(t);
  for (let i = 0; i < NC; i++) {
    const d = D[i];
    let c = 0;
    if (d <= 0) c = 0;
    else if (G > 0 && d < G - BAND) {
      c = MILKY[i] || FADE[Math.min(22, d | 0)];
      for (const r of rip) {
        // Pixelated band: solid in the middle, dithered at the edges, sparser as it fades.
        const e = Math.abs(d - r.off);
        if (e < RIPPLE_HALF + 1.5 && R[i] < r.fade * 1.15 * (e < RIPPLE_HALF ? 1 : 0.4)) { c = C_RIPPLE; break; }
      }
    } else if (G > 0 && d < G) {
      c = R[i] < (G - d) / BAND + 0.35 ? C_FRONT : C_DEEP;
    } else if (d < F) {
      const lead = F - d;
      if (lead < 36) c = R[i] < 1.1 - lead / 36 ? C_FRONT : C_DEEP;
      else c = N[i] + (R[i] - 0.5) * 0.12 > 0.6 ? C_FRONT : C_DEEP;
    }
    px[i] = c;
  }
  fctx.putImageData(img, 0, 0);
  return { F, G };
}
/* ===================== Canvas setup ===================== */
const cv = document.getElementById("sky-graphic");
if (!cv) return;
const plot = cv.parentElement;
const info = document.getElementById("sky-info");
const ctx = cv.getContext("2d");
const dpr = Math.min(window.devicePixelRatio || 1, 2);
cv.width = W * dpr; cv.height = H * dpr;

// Static 1px dot matrix, outside the blob only.
const dotLayer = document.createElement("canvas");
dotLayer.width = W * dpr; dotLayer.height = H * dpr;
{
  const d = dotLayer.getContext("2d");
  d.scale(dpr, dpr); d.fillStyle = C.dot;
  for (let i = 0; i < NC; i++) if (D[i] > 0) d.fillRect((i % GW) * CELL + 1, Math.floor(i / GW) * CELL + 1, 1, 1);
}
function blobPath(c) {
  c.beginPath();
  for (let k = 0; k <= 360; k++) {
    const t = (k / 360) * Math.PI * 2, r = blobR(t);
    const x = BCX + Math.cos(t) * r, y = BCY + Math.sin(t) * r;
    k ? c.lineTo(x, y) : c.moveTo(x, y);
  }
  c.closePath();
}

/* ===================== Tree drawing ===================== */
const MONO = "ui-monospace, 'JetBrains Mono', Consolas, monospace";
const SYMBOL_FONT = "'Segoe UI Symbol', 'Noto Sans Symbols 2', 'Apple Symbols', 'DejaVu Sans', serif";

// Camera mode badge icon: a camera body with a lens.
function cameraIcon(color) {
  ctx.strokeStyle = color; ctx.lineWidth = 1.6;
  ctx.beginPath(); ctx.roundRect(-10, -6, 20, 14, 2.5); ctx.stroke();
  ctx.beginPath(); ctx.moveTo(-4, -6); ctx.lineTo(-2.5, -9); ctx.lineTo(2.5, -9); ctx.lineTo(4, -6); ctx.stroke();
  ctx.beginPath(); ctx.arc(0, 1, 4, 0, 7); ctx.stroke();
  ctx.fillStyle = color; ctx.fillRect(6, -3.5, 1.8, 1.8);
}
// Sky View badge icon: a sky sphere with an equator and a meridian.
function sphereIcon(color) {
  ctx.strokeStyle = color; ctx.lineWidth = 1.6;
  ctx.beginPath(); ctx.arc(0, 0, 9.5, 0, 7); ctx.stroke();
  ctx.lineWidth = 1.1;
  ctx.beginPath(); ctx.ellipse(0, 0, 9.5, 3.4, 0, 0, 7); ctx.stroke();
  ctx.beginPath(); ctx.ellipse(0, 0, 3.8, 9.5, 0, 0, 7); ctx.stroke();
  ctx.fillStyle = color; ctx.beginPath(); ctx.arc(5.5, -5.5, 1.3, 0, 7); ctx.fill();
}

let hotSet = new Set(), hovered = -1, hoveredStar = null;

function drawTree(t, s) {
  ctx.save();
  ctx.translate(CX, CY); ctx.scale(s, s); ctx.translate(-CX, -CY);
  const lw = 0.85 / Math.pow(s, 0.6);

  // Edges grow from parent to child just before the child appears. Hot edges draw last.
  for (const pass of [0, 1]) {
    for (const n of nodes) {
      if (n.kind === "badge" || n.kind === "src") continue;
      const hot = hotSet.has(n.id);
      if ((pass === 1) !== hot) continue;
      const k = clamp((t - n.born + 0.22) / 0.22);
      if (k <= 0) continue;
      const p = nodes[n.parent];
      ctx.beginPath(); ctx.moveTo(p.x, p.y);
      ctx.lineTo(p.x + (n.x - p.x) * k, p.y + (n.y - p.y) * k);
      ctx.strokeStyle = hot ? C.accent : C.line; ctx.lineWidth = hot ? 1.6 / Math.pow(s, 0.6) : lw;
      ctx.stroke();
    }
  }
  for (const n of nodes) {
    if (n.kind !== "src" || !hotSet.has(n.id)) continue;
    const p = nodes[n.parent];
    ctx.setLineDash([3, 3]); ctx.strokeStyle = C.accent; ctx.lineWidth = 1.4;
    ctx.beginPath(); ctx.moveTo(p.x, p.y); ctx.lineTo(n.x, n.y); ctx.stroke(); ctx.setLineDash([]);
  }

  // Light packets riding out along the lanes.
  ctx.fillStyle = "#dfe8ff";
  for (const p of packets) {
    if (t < p.lane.leaf.born + 0.3) continue;
    const [x, y, f] = packetXY(p);
    ctx.globalAlpha = 0.95 * clamp((1 - f) / 0.12) * clamp(f / 0.05);
    ctx.fillRect(x - 1.3, y - 1.3, 2.6, 2.6);
  }
  ctx.globalAlpha = 1;

  for (const n of nodes) {
    const age = t - n.born;
    if (age < 0 || n.kind === "badge") continue;
    const pop = backOut(age / 0.3), hot = hotSet.has(n.id), flash = age < FLASH;
    if (n.kind === "star") {
      // Named star: a small outlined diamond.
      const r = (n.id === hovered ? 6 : hot ? 5.4 : flash ? 4.8 : 4.2) * pop;
      ctx.beginPath(); ctx.moveTo(n.x, n.y - r); ctx.lineTo(n.x + r, n.y); ctx.lineTo(n.x, n.y + r); ctx.lineTo(n.x - r, n.y); ctx.closePath();
      ctx.fillStyle = hot || flash ? C.accent : C.inside; ctx.fill();
      ctx.strokeStyle = hot || flash ? C.accent : "#7f8cc4"; ctx.lineWidth = 0.9; ctx.stroke();
    } else if (n.kind === "dso") {
      const sz = (n.id === hovered ? 10 : hot ? 9 : flash ? 8 : 7) * pop;
      ctx.fillStyle = hot || flash ? C.accent : n.filled ? C.tileFill : C.inside;
      ctx.strokeStyle = hot || flash ? C.accent : n.filled ? "#3b4783" : C.tile;
      ctx.lineWidth = 0.9;
      ctx.fillRect(n.x - sz / 2, n.y - sz / 2, sz, sz); ctx.strokeRect(n.x - sz / 2, n.y - sz / 2, sz, sz);
    } else if (n.kind === "con" || n.kind === "body") {
      const w = (n.kind === "con" ? 21 : 14) * pop * (hot ? 1.12 : 1), h = 14 * pop * (hot ? 1.12 : 1);
      ctx.fillStyle = C.inside; ctx.fillRect(n.x - w / 2, n.y - h / 2, w, h);
      ctx.strokeStyle = hot || flash ? C.accent : C.ink; ctx.lineWidth = hot ? 1.7 : 1.15;
      ctx.strokeRect(n.x - w / 2, n.y - h / 2, w, h);
      if (pop > 0.6) {
        ctx.fillStyle = hot ? C.accent : C.ink; ctx.textAlign = "center"; ctx.textBaseline = "middle";
        if (n.kind === "con") { ctx.font = `600 7px ${MONO}`; ctx.fillText(n.con, n.x, n.y + 0.5); }
        else { ctx.font = `10px ${SYMBOL_FONT}`; ctx.fillText(n.sym + "\uFE0E", n.x, n.y + 0.5); }
      }
    } else if (n.kind === "src") {
      ctx.save(); ctx.translate(n.x, n.y); ctx.scale(pop, pop);
      ctx.font = `500 8.5px ${MONO}`;
      const w = ctx.measureText(n.label).width + 10;
      ctx.fillStyle = C.inside; ctx.fillRect(-w / 2, -9, w, 18);
      ctx.strokeStyle = C.accent; ctx.lineWidth = hot ? 1.8 : 1; ctx.strokeRect(-w / 2, -9, w, 18);
      ctx.fillStyle = C.accent; ctx.textAlign = "center"; ctx.textBaseline = "middle"; ctx.fillText(n.label, 0, 0.5);
      ctx.restore();
    }
  }

  for (const B of BADGES) {
    const age = t - B.born;
    if (age < 0) continue;
    const pop = backOut(age / 0.35), hot = hotSet.has(B.id) || (age < FLASH && B.id === 1);
    ctx.save(); ctx.translate(B.x, B.y); ctx.scale(pop, pop);
    ctx.fillStyle = C.inside; ctx.fillRect(-20, -20, 40, 40);
    ctx.strokeStyle = hot ? C.accent : C.ink; ctx.lineWidth = hot ? 2 : 1.6; ctx.strokeRect(-20, -20, 40, 40);
    B.id === 0 ? cameraIcon(C.ink) : sphereIcon(C.ink);
    ctx.restore();
  }
  ctx.restore();
}
/* ===================== Stars and the eyepiece lens ===================== */
const mouse = { x: -999, y: -999, in: false };
const LENS = 95, MAG = 1.7;
let lensK = 0;
// Fisheye map: a point at normalised distance x from the cursor is drawn at g(x); g(1) = 1.
const fishG = (x) => (x * (1 + MAG)) / (1 + MAG * x);
const fishScale = (x) => (1 + MAG) / (1 + MAG * x);
const cssCache = new Map();
function cssOf(c) {
  let s = cssCache.get(c);
  if (!s) { s = `rgba(${c & 255},${(c >>> 8) & 255},${(c >>> 16) & 255},${((c >>> 24) & 255) / 255})`; cssCache.set(c, s); }
  return s;
}
// How far the retreating wave has uncovered a point at blob distance d (0..1).
const uncovered = (G, d) => (G > 0 ? clamp((G - BAND - d) / 30) : 0);

// One bright named star: a soft halo, a core, and now and then a twinkle ring.
const TWINKLE = 1.4;
function drawBright(x, y, z, a, n, t) {
  ctx.globalAlpha = a;
  ctx.beginPath(); ctx.arc(x, y, n.r * 2.3 * z, 0, 7); ctx.fillStyle = "rgba(143,176,255,.10)"; ctx.fill();
  const age = ((((t / n.per + n.ph) % 1) + 1) % 1) * n.per;
  if (age < TWINKLE) {
    const k = age / TWINKLE, grow = 1 - Math.pow(1 - k, 3);
    ctx.beginPath(); ctx.arc(x, y, (n.r + 9 * grow) * z, 0, 7);
    ctx.strokeStyle = `rgba(143,176,255,${0.55 * (1 - k)})`; ctx.lineWidth = 1.1; ctx.stroke();
  }
  ctx.beginPath(); ctx.arc(x, y, n.r * z, 0, 7); ctx.fillStyle = n === hoveredStar ? C.accent : "#f3f6ff"; ctx.fill();
  ctx.globalAlpha = 1;
}

// Eyepiece: redraws the field, grid and stars under the cursor through the fisheye map.
function drawLens(dotAlpha, G, t) {
  const R = LENS * lensK;
  if (R < 4) return;
  const mx = mouse.x, my = mouse.y;
  ctx.save();
  ctx.beginPath(); ctx.arc(mx, my, R, 0, 7); ctx.clip();
  ctx.fillStyle = C.inside; ctx.fill();
  const warp = (x0, y0) => {
    const dx = x0 - mx, dy = y0 - my, x = Math.hypot(dx, dy) / R;
    if (x >= 1) return null;
    const k = x > 1e-4 ? fishG(x) / x : 1 + MAG;
    return [mx + dx * k, my + dy * k, fishScale(x)];
  };
  const g0x = Math.max(0, Math.floor((mx - R) / CELL)), g1x = Math.min(GW - 1, Math.ceil((mx + R) / CELL));
  const g0y = Math.max(0, Math.floor((my - R) / CELL)), g1y = Math.min(GH - 1, Math.ceil((my + R) / CELL));
  const pts = [];
  for (let gy = g0y; gy <= g1y; gy++) {
    for (let gx = g0x; gx <= g1x; gx++) {
      const i = gy * GW + gx, w = warp(gx * CELL + 1.5, gy * CELL + 1.5);
      if (!w) continue;
      if (px[i] >>> 24) {
        const s = CELL * w[2] + 0.4;
        ctx.fillStyle = cssOf(px[i]); ctx.fillRect(w[0] - s / 2, w[1] - s / 2, s, s);
      }
      if (D[i] > 0 && dotAlpha > 0) pts.push(w);
    }
  }
  ctx.fillStyle = C.dot; ctx.globalAlpha = dotAlpha;
  for (const w of pts) { const s = Math.max(1, w[2] * 1.05); ctx.fillRect(w[0] - s / 2, w[1] - s / 2, s, s); }
  for (const st of stars) {
    const a = uncovered(G, st.d) * st.a;
    if (!a || Math.abs(st.x - mx) > R || Math.abs(st.y - my) > R) continue;
    const w = warp(st.x, st.y);
    if (!w) continue;
    const s = st.s * w[2];
    ctx.globalAlpha = a; ctx.fillStyle = st.c; ctx.fillRect(w[0] - s / 2, w[1] - s / 2, s, s);
  }
  ctx.globalAlpha = 1;
  for (const n of named) {
    const a = uncovered(G, n.d);
    const w = a && warp(n.x, n.y);
    if (w) drawBright(w[0], w[1], w[2], a, n, t);
  }
  ctx.restore();
  ctx.beginPath(); ctx.arc(mx, my, R, 0, 7);
  ctx.strokeStyle = "rgba(143,176,255,.35)"; ctx.lineWidth = 1; ctx.stroke();
}

/* ===================== Frame ===================== */
let t0 = performance.now(), raf = 0, lastT = -1, fieldState = { F: 0, G: -1 };
function frame(t) {
  ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
  ctx.fillStyle = C.inside; ctx.fillRect(0, 0, W, H);
  if (t !== lastT) { fieldState = paintField(t); lastT = t; }
  const { F, G } = fieldState;
  ctx.imageSmoothingEnabled = false;
  ctx.drawImage(field, 0, 0, W, H);
  ctx.imageSmoothingEnabled = true;
  const dotAlpha = F > 0 ? (G > 0 ? 0.9 : 0.3) : 0;
  if (dotAlpha) { ctx.globalAlpha = dotAlpha; ctx.drawImage(dotLayer, 0, 0, W, H); ctx.globalAlpha = 1; }

  if (t > T.edgeLine && t < T.clearStart + 0.5) {
    blobPath(ctx); ctx.strokeStyle = C.front; ctx.lineWidth = 2; ctx.stroke();
  }
  // Every naked-eye star outside the blob, uncovered as the wave pulls back.
  if (G > 0) {
    for (const st of stars) {
      const a = uncovered(G, st.d) * st.a;
      if (!a) continue;
      ctx.globalAlpha = a; ctx.fillStyle = st.c; ctx.fillRect(st.x - st.s / 2, st.y - st.s / 2, st.s, st.s);
    }
    ctx.globalAlpha = 1;
    for (const n of named) { const a = uncovered(G, n.d); if (a) drawBright(n.x, n.y, 1, a, n, t); }
  }
  drawLens(dotAlpha, G, t);

  const s = T.zoomFrom + (1 - T.zoomFrom) * ease((t - T.zoomStart) / (T.zoomEnd - T.zoomStart));
  drawTree(t, s);
  return s;
}

/* ===================== Hover ===================== */
let curT = 0, curS = 1;
function describe(n) {
  if (n.kind === "dso") return `${n.label}${n.name ? " \u00b7 " + n.name : ""} \u2014 ${n.type.toLowerCase()} in ${SKY.cons[n.con] || n.con}`;
  if (n.kind === "star") return `${n.name} (${n.bayer}) \u2014 named star in ${SKY.cons[n.con] || n.con}, magnitude ${n.mag.toFixed(2)}`;
  if (n.kind === "con") return `${n.name}: ${n.count} deep-sky object${n.count > 1 ? "s" : ""} in the catalog`;
  if (n.kind === "body") return `${n.name}, placed live by the offline ephemeris`;
  if (n.kind === "src") return n.name;
  return "";
}
// Find what is under the cursor: a tile (in tree space) or a bright star, then its path home.
function pick() {
  hotSet = new Set(); hovered = -1; hoveredStar = null;
  let text = "";
  if (mouse.in) {
    const wx = CX + (mouse.x - CX) / curS, wy = CY + (mouse.y - CY) / curS;
    let best = -1, bd = Infinity;
    for (const n of nodes) {
      if (n.kind === "badge" || curT < n.born) continue;
      const reach = (n.kind === "dso" || n.kind === "star" ? 7 : n.kind === "src" ? 16 : 11) / curS;
      const d = Math.max(Math.abs(n.x - wx), Math.abs(n.y - wy));
      if (d < reach && d < bd) { bd = d; best = n.id; }
    }
    if (best >= 0) {
      hovered = best;
      for (let n = nodes[best]; n; n = n.kind === "badge" ? null : nodes[n.parent]) hotSet.add(n.id);
      text = describe(nodes[best]);
    } else if (fieldState.G > 0) {
      for (const n of named) {
        if (Math.hypot(n.x - mouse.x, n.y - mouse.y) < 10 && uncovered(fieldState.G, n.d) > 0.5) {
          hoveredStar = n;
          text = `${n.name} (${n.bayer}) \u00b7 magnitude ${n.mag.toFixed(2)}`;
          break;
        }
      }
    }
    plot.classList.toggle("on-tile", best >= 0 || !!hoveredStar);
  }
  if (info && info.textContent !== text) info.textContent = text;
}
cv.addEventListener("pointermove", (e) => {
  const r = cv.getBoundingClientRect();
  mouse.x = ((e.clientX - r.left) / r.width) * W;
  mouse.y = ((e.clientY - r.top) / r.height) * H;
  mouse.in = true;
});
cv.addEventListener("pointerleave", () => { mouse.in = false; });

/* ===================== Play / replay ===================== */
// The loop keeps running after the intro: packets flow, rings ripple, stars twinkle.
let lastNow = 0, visible = true;
function tick(now) {
  const dt = Math.min(0.05, (now - (lastNow || now)) / 1000);
  lastNow = now;
  curT = reduced ? T.end : (now - t0) / 1000;
  if (!reduced) stepPackets(dt);
  const want = mouse.in && fieldState.F > 0 && blobDist(mouse.x, mouse.y) > -25 ? 1 : 0;
  lensK += (want - lensK) * (reduced ? 1 : Math.min(1, dt * 10));
  pick();
  curS = frame(curT);
  raf = visible ? requestAnimationFrame(tick) : 0;
}
function play() {
  cancelAnimationFrame(raf);
  lastNow = 0; t0 = performance.now(); lastT = -1;
  raf = requestAnimationFrame(tick);
}
const replay = document.getElementById("sky-replay");
if (replay) replay.addEventListener("click", play);

// Test hook: ?t=5.2&mx=700&my=500 freezes one moment (used for screenshot checks).
const qs = new URLSearchParams(location.search);
if (qs.has("t")) {
  curT = +qs.get("t"); curS = frame(curT);
  if (qs.has("mx")) { mouse.x = +qs.get("mx"); mouse.y = +qs.get("my"); mouse.in = true; lensK = 1; pick(); frame(curT); }
  return;
}
// Start when the card scrolls into view; pause the loop while it is off screen.
let started = false;
new IntersectionObserver((es) => {
  visible = es.some((e) => e.isIntersecting);
  if (visible && !started) { started = true; play(); }
  else if (visible && !raf) { lastNow = 0; raf = requestAnimationFrame(tick); }
}, { threshold: 0.2 }).observe(plot);
frame(0);
})();
