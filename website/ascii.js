/* NightSky home page motion graphics.
 *
 * Every picture on the page is a lattice of tiny monospace characters drawn
 * on a <canvas>, like the "Orbit study" reference: denser characters read as
 * darker ink. Scenes:
 *   word    3D extruded "NightSky", ray-marched per character, orbiting
 *   globe   the real star catalog on a sphere you can drag
 *   cam     photo -> scan -> survey image loop (Camera mode)
 *   pan     a panning sky panorama with a compass (Sky View)
 *   luna    tonight's real moon phase
 *   orrery  Mercury..Saturn on mean orbits, with a speed control
 * Plus: cursor glyph trail, text scramble, counters, clock, ticker, rail.
 *
 * Data comes from sky-data.js (window.SKY), built from the app's assets.
 */
(() => {
  'use strict';

  const SKY = window.SKY;
  const REDUCED = matchMedia('(prefers-reduced-motion: reduce)').matches;
  const INK = [63, 79, 67];      // darkest tone, matches --ink
  const PALE = [192, 198, 190];  // lightest visible tone
  const TONES = 14;
  // Light -> dark character ramp (the classic ASCII density ramp, reversed).
  const RAMP = " .'`^\",:;Il!i><~+_-?][}{1)(|\\/tfjrxnuvczXYUJCLQ0OZmwqpdbkhao*#MW&8%B@$";
  const RAMP_CODES = Array.from(RAMP, c => c.charCodeAt(0));
  const TAU = Math.PI * 2;
  const clamp = (v, a, b) => v < a ? a : v > b ? b : v;
  const code = c => c.charCodeAt(0);

  /** Cheap stable hash -> [0,1). Used for flicker and grain without Math.random churn. */
  function hash(n) {
    n = (n ^ 61) ^ (n >>> 16); n = Math.imul(n, 9); n ^= n >>> 4;
    n = Math.imul(n, 0x27d4eb2d); n ^= n >>> 15;
    return (n >>> 0) / 4294967296;
  }

  /** Pick a ramp character for a density value v in [0,1], nudged by noise. */
  function rampCode(v, noise = 0) {
    const i = clamp(Math.round((v + noise) * (RAMP_CODES.length - 1)), 1, RAMP_CODES.length - 1);
    return RAMP_CODES[i];
  }

  /** Edge character that follows a 2D direction (nx, ny): | - / \ */
  function edgeCode(nx, ny) {
    const a = Math.atan2(ny, nx);           // -PI..PI
    const k = ((Math.round(a / (Math.PI / 4)) % 4) + 4) % 4;
    // k: 0 normal sideways -> '|', 2 normal up/down -> '-', 1 normal down-right -> '/', 3 -> '\'
    return code('|/-\\'.charAt(k));
  }

  /** Strip accents and anything outside printable ASCII (the atlas only has 32..126). */
  const ascii = s => s.normalize('NFD').replace(/[^\x20-\x7e]/g, '');

  // ------------------------------------------------------------------
  // Glyph atlas: each printable ASCII char pre-drawn in TONES ink shades,
  // so drawing a frame is only drawImage() copies.
  // ------------------------------------------------------------------
  const atlasCache = new Map();
  function getAtlas(cw, ch, fontPx) {
    const key = cw + 'x' + ch + '@' + fontPx;
    if (atlasCache.has(key)) return atlasCache.get(key);
    const c = document.createElement('canvas');
    c.width = 95 * cw; c.height = TONES * ch;
    const x = c.getContext('2d');
    x.font = `600 ${fontPx}px ui-monospace, "Cascadia Mono", Consolas, "DejaVu Sans Mono", monospace`;
    x.textAlign = 'center'; x.textBaseline = 'middle';
    for (let t = 0; t < TONES; t++) {
      const f = t / (TONES - 1);
      const rgb = PALE.map((p, i) => Math.round(p + (INK[i] - p) * f));
      x.fillStyle = `rgb(${rgb})`;
      for (let g = 0; g < 95; g++) x.fillText(String.fromCharCode(32 + g), g * cw + cw / 2, t * ch + ch / 2 + 0.5);
    }
    atlasCache.set(key, c);
    return c;
  }

  /**
   * Grid: a canvas treated as cols x rows character cells.
   * val[i] in [0,1] is the ink tone, chr[i] the char code. set() keeps the
   * darker of the old and new value so layers can be drawn in any order.
   */
  class Grid {
    constructor(canvas, fontPx) {
      this.c = canvas;
      this.ctx = canvas.getContext('2d');
      this.fontPx = fontPx;   // number or () => number (for responsive sizes)
      this.resize();
    }
    resize() {
      const dpr = Math.min(2, window.devicePixelRatio || 1);
      const r = this.c.getBoundingClientRect();
      const fp = typeof this.fontPx === 'function' ? this.fontPx() : this.fontPx;
      this.dpr = dpr;
      this.w = Math.max(1, r.width); this.h = Math.max(1, r.height);
      this.cw = Math.max(2, Math.round(fp * 0.6 * dpr));
      this.ch = Math.max(3, Math.round(fp * 0.92 * dpr));
      this.c.width = Math.round(this.w * dpr); this.c.height = Math.round(this.h * dpr);
      this.cols = Math.max(1, Math.floor(this.c.width / this.cw));
      this.rows = Math.max(1, Math.floor(this.c.height / this.ch));
      this.ox = Math.floor((this.c.width - this.cols * this.cw) / 2);
      this.oy = Math.floor((this.c.height - this.rows * this.ch) / 2);
      this.cwc = this.cw / dpr; this.chc = this.ch / dpr; // cell size in CSS px
      const n = this.cols * this.rows;
      this.val = new Float32Array(n);
      this.chr = new Uint8Array(n);
      this.atlas = getAtlas(this.cw, this.ch, Math.round(fp * dpr));
    }
    clear() { this.val.fill(0); }
    set(x, y, v, c) {
      x |= 0; y |= 0;
      if (x < 0 || y < 0 || x >= this.cols || y >= this.rows) return;
      const i = y * this.cols + x;
      if (v > this.val[i]) { this.val[i] = v; this.chr[i] = c; }
    }
    put(x, y, v, c) {
      x |= 0; y |= 0;
      if (x < 0 || y < 0 || x >= this.cols || y >= this.rows) return;
      const i = y * this.cols + x; this.val[i] = v; this.chr[i] = c;
    }
    text(x, y, s, v) { s = ascii(s); for (let k = 0; k < s.length; k++) this.put(x + k, y, v, s.charCodeAt(k)); }
    /** CSS-px position -> cell column/row. */
    cx(px) { return (px * this.dpr - this.ox) / this.cw; }
    cy(py) { return (py * this.dpr - this.oy) / this.ch; }
    draw() {
      const { ctx, val, chr, cols, rows, cw, ch, ox, oy, atlas } = this;
      ctx.clearRect(0, 0, this.c.width, this.c.height);
      for (let y = 0, i = 0; y < rows; y++) {
        for (let x = 0; x < cols; x++, i++) {
          const v = val[i];
          if (v < 0.02) continue;
          const g = chr[i] - 32;
          if (g <= 0 || g > 94) continue;
          const t = Math.min(TONES - 1, (v * TONES) | 0);
          ctx.drawImage(atlas, g * cw, t * ch, cw, ch, ox + x * cw, oy + y * ch, cw, ch);
        }
      }
    }
  }

  const small = () => innerWidth < 640;

  // ------------------------------------------------------------------
  // Scene 1: the orbiting 3D wordmark.
  // The word is drawn once into a mask, treated as a slab D units deep,
  // and each character cell casts an orthographic ray through it.
  // ------------------------------------------------------------------
  function wordScene(canvas) {
    const g = new Grid(canvas, () => small() ? 4.5 : innerWidth < 1100 ? 7 : 8);
    const MW = 960, MH = 300, D = 74;
    const mask = new Uint8Array(MW * MH);
    (() => {
      const c = document.createElement('canvas'); c.width = MW; c.height = MH;
      const x = c.getContext('2d');
      let fs = 200;
      x.font = `700 ${fs}px Verdana, "DejaVu Sans", sans-serif`;
      fs = Math.min(fs * (MW * 0.94) / x.measureText('NightSky').width, MH * 0.8);
      x.font = `700 ${fs}px Verdana, "DejaVu Sans", sans-serif`;
      const m = x.measureText('NightSky');
      const asc = m.actualBoundingBoxAscent || fs * 0.75, desc = m.actualBoundingBoxDescent || fs * 0.2;
      x.textAlign = 'center'; x.textBaseline = 'alphabetic';
      x.fillText('NightSky', MW / 2, MH / 2 + (asc - desc) / 2);
      const d = x.getImageData(0, 0, MW, MH).data;
      for (let i = 0; i < MW * MH; i++) mask[i] = d[i * 4 + 3] > 120 ? 1 : 0;
    })();
    const M = (x, y) => (x < 0 || y < 0 || x >= MW || y >= MH) ? 0 : mask[(y | 0) * MW + (x | 0)];

    let mx = 0, my = 0, tmx = 0, tmy = 0;      // smoothed pointer, -1..1
    const ripples = [];                        // {x, y, t0} in cell units
    window.addEventListener('pointermove', e => {
      const r = canvas.getBoundingClientRect();
      tmx = clamp((e.clientX - r.left) / r.width * 2 - 1, -1.5, 1.5);
      tmy = clamp((e.clientY - r.top) / r.height * 2 - 1, -1.5, 1.5);
    }, { passive: true });
    canvas.addEventListener('pointerdown', e => {
      const r = canvas.getBoundingClientRect();
      ripples.push({ x: g.cx(e.clientX - r.left), y: g.cy(e.clientY - r.top), t0: performance.now() / 1000 });
      if (ripples.length > 6) ripples.shift();
    });

    function frame(t) {
      g.clear();
      mx += (tmx - mx) * 0.06; my += (tmy - my) * 0.06;
      // The orbit: slow yaw/pitch sway plus a pull towards the pointer.
      const yaw = 0.42 * Math.sin(t * 0.5) + mx * 0.32;
      const pitch = 0.16 * Math.sin(t * 0.37 + 1.2) + my * 0.18;
      const cy = Math.cos(yaw), sy = Math.sin(yaw), cp = Math.cos(pitch), sp = Math.sin(pitch);
      // R = Rx(pitch) * Ry(yaw): object -> view. Rows below.
      const r00 = cy, r01 = 0, r02 = sy;
      const r10 = sp * sy, r11 = cp, r12 = -sp * cy;
      const r20 = -cp * sy, r21 = sp, r22 = cp * cy;
      // Ray direction (view +z) in object space = 3rd row of R.
      const dx = r20, dy = r21, dz = r22;
      // Light from the upper left, swung by the pointer. Unit vector towards light.
      let lx = -0.55 + mx * 0.9, ly = -0.6 + my * 0.7, lz = -1;
      const ll = Math.hypot(lx, ly, lz); lx /= ll; ly /= ll; lz /= ll;
      const s = Math.max(MW / (g.w * 0.98), MH / (g.h * 0.95)); // object units per CSS px
      const tick = (t * 7) | 0;
      const sweep = ((t * 0.22) % 1.6 - 0.3) * MW;            // moving shine band
      const cols = g.cols, rows = g.rows;
      for (let y = 0; y < rows; y++) {
        const vy = ((y + 0.5) * g.chc + g.oy / g.dpr - g.h / 2) * s;
        for (let x = 0; x < cols; x++) {
          const vx = ((x + 0.5) * g.cwc + g.ox / g.dpr - g.w / 2) * s;
          // Ray origin in object space (R^T * (vx, vy, 0)).
          const ox = r00 * vx + r10 * vy, oy = r01 * vx + r11 * vy, oz = r02 * vx + r12 * vy;
          let t0 = (-D / 2 - oz) / dz, t1 = (D / 2 - oz) / dz;
          if (t0 > t1) { const k = t0; t0 = t1; t1 = k; }
          let px = ox + dx * t0 + MW / 2, py = oy + dy * t0 + MH / 2;
          let nx, ny, nz, side = false;
          if (M(px, py)) { nx = 0; ny = 0; nz = dz > 0 ? -1 : 1; }
          else {
            let hit = false;
            for (let tt = t0 + 3; tt <= t1; tt += 3) {
              px = ox + dx * tt + MW / 2; py = oy + dy * tt + MH / 2;
              if (M(px, py)) { hit = true; break; }
            }
            if (!hit) continue;
            const gx = M(px + 3, py) - M(px - 3, py), gy = M(px, py + 3) - M(px, py - 3);
            nx = -gx; ny = -gy; nz = 0;
            if (!nx && !ny) { nx = -dx; ny = -dy; }
            const nl = Math.hypot(nx, ny); nx /= nl; ny /= nl; side = true;
          }
          // Normal to view space, then simple diffuse light.
          const vnx = r00 * nx + r01 * ny + r02 * nz;
          const vny = r10 * nx + r11 * ny + r12 * nz;
          const vnz = r20 * nx + r21 * ny + r22 * nz;
          const dif = Math.max(0, vnx * lx + vny * ly + vnz * lz);
          const i = y * cols + x;
          const n = hash(i * 131 + tick * 7919) - 0.5;
          if (!side) {
            const band = Math.exp(-(((px * 0.8 + py) - sweep) ** 2) / 9000);
            const v = clamp(0.42 + 0.5 * dif + band * 0.25, 0, 1);
            g.put(x, y, v, rampCode(v, n * 0.12));
          } else {
            const v = clamp(0.18 + 0.55 * dif, 0, 1);
            g.put(x, y, v, Math.abs(n) > 0.42 ? rampCode(v * 0.8) : edgeCode(vnx, vny));
          }
        }
      }
      orbits(t, s, yaw);
      rippleLayer(t);
      g.draw();
    }

    /** Two dotted orbit rings with a small moon each; behind the word they hide. */
    function orbits(t, s, yaw) {
      const rings = [
        { a: MW * 0.52, inc: 1.22, rot: -0.18, sp: 0.35, moon: '@' },
        { a: MW * 0.44, inc: 1.36, rot: 0.32, sp: -0.5, moon: 'o' },
      ];
      for (const R of rings) {
        const ca = Math.cos(R.rot + yaw * 0.3), sa = Math.sin(R.rot + yaw * 0.3);
        const ci = Math.cos(R.inc), si = Math.sin(R.inc);
        const steps = 220, moonA = t * R.sp;
        for (let k = 0; k < steps; k++) {
          const th = k / steps * TAU;
          let x = R.a * Math.cos(th), y = R.a * Math.sin(th) * ci, z = R.a * Math.sin(th) * si;
          const X = x * ca - y * sa, Y = x * sa + y * ca;
          const cx = g.cx(X / s + g.w / 2), cy = g.cy(Y / s + g.h / 2);
          // Distance behind the moon along the ring -> brighter trail.
          const lag = ((moonA - th) % TAU + TAU) % TAU;
          const trail = lag < 1.4 ? (1 - lag / 1.4) : 0;
          const v = 0.16 + trail * 0.5;
          const c = trail > 0.5 ? code(':') : code('.');
          if (z < 0) g.set(cx, cy, v, c);                    // in front
          else if (g.val[(cy | 0) * g.cols + (cx | 0)] < 0.02) g.set(cx, cy, v * 0.7, c); // behind
        }
        let x = R.a * Math.cos(moonA), y = R.a * Math.sin(moonA) * ci, z = R.a * Math.sin(moonA) * si;
        const X = x * ca - y * sa, Y = x * sa + y * ca;
        const cx = g.cx(X / s + g.w / 2), cy = g.cy(Y / s + g.h / 2);
        const behind = z > 0 && g.val[(cy | 0) * g.cols + (cx | 0)] > 0.02;
        if (!behind) { g.put(cx, cy, 1, code(R.moon)); g.put(cx - 1, cy, 0.5, code('(')); g.put(cx + 1, cy, 0.5, code(')')); }
      }
    }

    /** Click ripples: an expanding ring that scrambles glyphs it passes over. */
    function rippleLayer(t) {
      for (let k = ripples.length - 1; k >= 0; k--) {
        const R = ripples[k], age = t - R.t0;
        if (age > 2.4) { ripples.splice(k, 1); continue; }
        const rad = age * 46, fade = 1 - age / 2.4;
        const aspect = g.chc / g.cwc;
        for (let a = 0; a < TAU; a += 1.2 / Math.max(rad, 1)) {
          const x = R.x + Math.cos(a) * rad, y = R.y + Math.sin(a) * rad / aspect;
          const xi = x | 0, yi = y | 0;
          if (xi < 0 || yi < 0 || xi >= g.cols || yi >= g.rows) continue;
          const i = yi * g.cols + xi;
          if (g.val[i] > 0.02) g.put(xi, yi, Math.min(1, g.val[i] + 0.3 * fade), rampCode(0.97));
          else g.put(xi, yi, 0.35 * fade, code(age < 0.8 ? '*' : '.'));
        }
      }
    }
    return { g, frame };
  }

  // Unit vectors of the catalog stars brighter than `lim`, with magnitude.
  function catalogVectors(lim) {
    const out = [];
    const S = SKY.stars;
    for (let i = 0; i < S.length; i += 4) {
      const mag = S[i + 2] / 100;
      if (mag > lim) continue;
      const ra = S[i] / 10 * Math.PI / 180, dec = S[i + 1] / 10 * Math.PI / 180;
      out.push([Math.cos(dec) * Math.cos(ra), Math.cos(dec) * Math.sin(ra), Math.sin(dec), mag, S[i] / 10, S[i + 1] / 10]);
    }
    return out;
  }
  const starCode = mag => code(mag < 0.5 ? '@' : mag < 1.5 ? '*' : mag < 2.5 ? '+' : mag < 3.6 ? ':' : '.');
  const starVal = mag => clamp(0.3 + 0.7 * (5.4 - mag) / 5.4, 0.3, 1);

  // ------------------------------------------------------------------
  // Scene 2: the draggable celestial sphere of real stars.
  // ------------------------------------------------------------------
  function globeScene(canvas, readout) {
    const g = new Grid(canvas, () => small() ? 7 : 9);
    const stars = catalogVectors(6.5); // the whole catalog
    const named = SKY.named.map(([name, bayer, con, ra, dec, mag]) => {
      const r = ra * Math.PI / 180, d = dec * Math.PI / 180;
      return { name, bayer, mag, v: [Math.cos(d) * Math.cos(r), Math.cos(d) * Math.sin(r), Math.sin(d)], sx: 0, sy: 0, on: false };
    });
    // Graticule: parallels every 30 deg and meridians every 30 deg, as dots.
    const grat = [];
    for (let lat = -60; lat <= 60; lat += 30) for (let lon = 0; lon < 360; lon += 2.5) grat.push([lat, lon, lat === 0 ? 1 : 0]);
    for (let lon = 0; lon < 360; lon += 30) for (let lat = -84; lat <= 84; lat += 3) grat.push([lat, lon, 2]);
    const gv = grat.map(([la, lo, kind]) => {
      const a = lo * Math.PI / 180, b = la * Math.PI / 180;
      return [Math.cos(b) * Math.cos(a), Math.cos(b) * Math.sin(a), Math.sin(b), kind];
    });

    let lon = 0.6, tilt = 0.42, vel = 0.07, drag = null;
    canvas.addEventListener('pointerdown', e => { drag = { x: e.clientX, y: e.clientY, lon, tilt }; canvas.setPointerCapture(e.pointerId); });
    canvas.addEventListener('pointerup', () => { drag = null; });
    canvas.addEventListener('pointercancel', () => { drag = null; });
    let hover = null;
    canvas.addEventListener('pointermove', e => {
      const r = canvas.getBoundingClientRect();
      const px = e.clientX - r.left, py = e.clientY - r.top;
      if (drag) {
        const nl = drag.lon + (e.clientX - drag.x) * 0.008;
        vel = (nl - lon) * 6; lon = nl;
        tilt = clamp(drag.tilt + (e.clientY - drag.y) * 0.006, -1.3, 1.3);
      }
      hover = { px, py };
    });
    canvas.addEventListener('pointerleave', () => { hover = null; });

    let last = 0;
    function frame(t) {
      const dt = Math.min(0.05, t - last || 0.016); last = t;
      if (!drag) { lon += vel * dt; vel += (0.07 - vel) * 0.02; }
      g.clear();
      const cl = Math.cos(lon), sl = Math.sin(lon), ct = Math.cos(tilt), st = Math.sin(tilt);
      const R = Math.min(g.w, g.h) * 0.45, CX = g.w / 2, CY = g.h / 2;
      // Rotate about the pole, tilt about x, project: screen x = X, screen y = -Z, depth = Y.
      const proj = v => {
        const x = v[0] * cl - v[1] * sl, y = v[0] * sl + v[1] * cl, z = v[2];
        const Y = y * ct - z * st, Z = y * st + z * ct;
        return [CX + x * R, CY - Z * R, Y];
      };
      // Limb outline with direction-following edge glyphs.
      const steps = Math.round(R * 0.5);
      for (let k = 0; k < steps; k++) {
        const a = k / steps * TAU;
        g.set(g.cx(CX + Math.cos(a) * R), g.cy(CY + Math.sin(a) * R), 0.42, edgeCode(Math.cos(a), Math.sin(a)));
      }
      for (const v of gv) {
        const [sx, sy, d] = proj(v);
        if (d < 0) continue;
        g.set(g.cx(sx), g.cy(sy), (v[3] === 1 ? 0.22 : 0.09) * (0.4 + 0.6 * d), code(v[3] === 2 ? ':' : v[3] === 1 ? '-' : '.'));
      }
      for (let k = 0; k < stars.length; k++) {
        const s = stars[k];
        const [sx, sy, d] = proj(s);
        if (d < 0) continue;
        const tw = 0.82 + 0.18 * Math.sin(t * 3.1 + k * 1.7);
        g.set(g.cx(sx), g.cy(sy), starVal(s[3]) * (0.65 + 0.35 * d) * tw, starCode(s[3]));
      }
      // Label the brightest named stars right on the grid, and find the hovered one.
      let best = null, bd = 18;
      for (const n of named) {
        const [sx, sy, d] = proj(n.v);
        n.on = d > 0.15; n.sx = sx; n.sy = sy;
        if (!n.on) continue;
        if (n.mag < 0.9 && d > 0.3) g.text(Math.round(g.cx(sx)) + 2, Math.round(g.cy(sy)), n.name.toLowerCase(), 0.55 * d);
        if (hover) {
          const dd = Math.hypot(hover.px - sx, hover.py - sy);
          if (dd < bd) { bd = dd; best = n; }
        }
      }
      if (best) {
        const x = Math.round(g.cx(best.sx)), y = Math.round(g.cy(best.sy));
        g.put(x - 2, y, 1, code('[')); g.put(x + 2, y, 1, code(']'));
        g.text(x + 4, y, best.name, 1);
        const txt = `${best.name} \u00b7 ${best.bayer} \u00b7 mag ${best.mag.toFixed(2)}`;
        if (readout.textContent !== txt) readout.textContent = txt;
      }
      g.draw();
    }
    return { g, frame };
  }

  // ------------------------------------------------------------------
  // Scene 3: Camera mode loop. Grainy photo -> scan bar -> clean survey.
  // ------------------------------------------------------------------
  function camScene(canvas) {
    const g = new Grid(canvas, () => small() ? 6 : 7.5);
    // Each target: a density field over u,v in about [-1.6,1.6]x[-1,1].
    const targets = [
      { id: 'M51', name: 'Whirlpool Galaxy', ra: '13h 29m 53s', dec: "+47 11'", f: (u, v, t) => {
        const r = Math.hypot(u, v) + 1e-3, th = Math.atan2(v, u);
        const arm = 0.5 + 0.5 * Math.cos(2 * th - 4.4 * Math.log(r) + t * 0.15);
        return Math.exp(-r * r * 30) * 1.1 + Math.exp(-r * 2.4) * arm ** 3 * 0.95 + Math.exp(-((u - 0.62) ** 2 + (v + 0.28) ** 2) * 60) * 0.8;
      } },
      { id: 'M42', name: 'Orion Nebula', ra: '05h 35m 17s', dec: "-05 23'", f: (u, v, t) => {
        const r2 = u * u * 0.7 + v * v;
        const wisp = 0.5 + 0.5 * Math.sin(u * 4.2 + Math.sin(v * 3.1 + t * 0.2) * 1.6) * Math.cos(v * 3.4 - u * 1.8);
        const core = [[0.02, -0.05], [0.07, -0.02], [-0.03, 0.01], [0.04, 0.04]].reduce((a, [x, y]) => a + Math.exp(-((u - x) ** 2 + (v - y) ** 2) * 900), 0);
        return Math.exp(-r2 * 2.2) * (0.25 + 0.75 * wisp) + core;
      } },
      { id: 'M45', name: 'Pleiades', ra: '03h 47m 24s', dec: "+24 07'", f: (u, v) => {
        const p = [[-0.5, -0.2, 1], [-0.1, -0.35, 0.9], [0.25, -0.1, 1], [0.05, 0.15, 0.8], [0.45, 0.25, 0.85], [-0.35, 0.3, 0.7], [0.7, -0.3, 0.7]];
        let s = 0;
        for (const [x, y, b] of p) { const d2 = (u - x) ** 2 + (v - y) ** 2; s += b * (Math.exp(-d2 * 700) + Math.exp(-d2 * 30) * 0.18); }
        return s + Math.exp(-(u * u + v * v) * 1.6) * 0.1 * (0.6 + 0.4 * Math.sin(u * 9 + v * 5));
      } },
    ];
    const CYCLE = 7.5;
    function frame(t) {
      g.clear();
      const k = Math.floor(t / CYCLE) % targets.length, T = targets[k];
      const p = (t % CYCLE) / CYCLE;                 // 0..1 through this target
      const scan = clamp((p - 0.18) / 0.4, 0, 1);    // bar position 0..1
      const barX = Math.round(scan * (g.cols + 4)) - 2;
      const aspect = g.w / g.h, tick = (t * 12) | 0;
      for (let y = 0; y < g.rows; y++) {
        const v = (y / (g.rows - 1)) * 2 - 1;
        for (let x = 0; x < g.cols; x++) {
          const u = ((x / (g.cols - 1)) * 2 - 1) * aspect;
          const i = y * g.cols + x;
          const f = clamp(T.f(u * 0.85, v * 0.85, t), 0, 1.2);
          if (x < barX) {
            // Survey side: clean and dense.
            const bg = hash(i * 7 + k * 99) > 0.985 ? 0.5 : 0;   // field stars
            const val = Math.max(f, bg);
            if (val > 0.05) g.put(x, y, clamp(0.15 + val * 0.85, 0, 1), bg > f ? code('.') : rampCode(clamp(val, 0, 1), (hash(i + tick) - 0.5) * 0.05));
          } else {
            // Phone photo side: faint object buried in sensor grain.
            const n = hash(i * 13 + tick * 31);
            const val = f * 0.28 + (n > 0.9 ? n * 0.22 : 0);
            if (val > 0.06) g.put(x, y, val, n > 0.97 ? code(',') : rampCode(val * 0.8));
          }
        }
      }
      // Scan bar.
      if (scan > 0 && scan < 1) for (let y = 0; y < g.rows; y++) { g.put(barX, y, 1, code('|')); g.put(barX + 1, y, 0.4, code(':')); }
      // HUD lines.
      const hud = 0.85;
      if (scan === 0) {
        g.text(2, 1, 'CAPTURE  f/1.8  ISO 3200  4s', hud);
        if ((t * 2 | 0) % 2) g.text(g.cols - 5, 1, 'REC', hud);
      } else if (scan < 1) {
        g.text(2, 1, `MATCH  ${String(Math.round(scan * 34)).padStart(2, '0')} stars`, hud);
      } else {
        const typed = Math.round(clamp((p - 0.6) / 0.15, 0, 1) * 40);
        g.text(2, 1, ('DSS2 / ' + T.id + ' ' + T.name).slice(0, typed), hud);
        g.text(2, g.rows - 2, ('RA ' + T.ra + '   DEC ' + T.dec).slice(0, typed), 0.7);
        // Corner brackets close in on the target.
        const c = clamp((p - 0.6) / 0.1, 0, 1);
        const bw = Math.round(g.cols * (0.42 - 0.16 * c)), bh = Math.round(g.rows * (0.42 - 0.16 * c));
        const mx = g.cols >> 1, my = g.rows >> 1;
        for (const [sx, sy] of [[-1, -1], [1, -1], [-1, 1], [1, 1]]) {
          const x = mx + sx * bw, y = my + sy * bh;
          g.put(x, y, 1, code('+'));
          g.put(x - sx, y, 0.8, code('-')); g.put(x - 2 * sx, y, 0.8, code('-'));
          g.put(x, y - sy, 0.8, code('|'));
        }
      }
      g.draw();
    }
    return { g, frame };
  }

  // ------------------------------------------------------------------
  // Scene 4: Sky View. A sky strip that pans with a "phone" heading.
  // RA stands in for azimuth here; the stars and their brightness are real.
  // ------------------------------------------------------------------
  function panScene(canvas) {
    const g = new Grid(canvas, () => small() ? 6 : 7.5);
    const stars = catalogVectors(4.6).filter(s => s[5] > -20);
    const dirs = ['N', 'NE', 'E', 'SE', 'S', 'SW', 'W', 'NW'];
    function frame(t) {
      g.clear();
      const hdg = ((200 + 80 * Math.sin(t * 0.21) + 22 * Math.sin(t * 0.57)) % 360 + 360) % 360;
      const pitch = 6 * Math.sin(t * 0.33);
      const FOV = 100, hz = Math.round(g.rows * 0.7 + pitch * 0.4), altSpan = 75;
      for (let k = 0; k < stars.length; k++) {
        const s = stars[k];
        const d = ((s[4] - hdg + 540) % 360) - 180;
        if (Math.abs(d) > FOV / 2 + 2) continue;
        const alt = s[5] * 0.85 + 14;
        if (alt < 1) continue;
        const x = (d / FOV + 0.5) * g.cols, y = hz - alt / altSpan * hz;
        g.set(x, y, starVal(s[3]) * (0.85 + 0.15 * Math.sin(t * 2.7 + k)), starCode(s[3]));
      }
      // Horizon with low hills, ground hatching below it.
      for (let x = 0; x < g.cols; x++) {
        const az = hdg + (x / g.cols - 0.5) * FOV;
        const hill = Math.round(1.6 * Math.sin(az * 0.09) + 1.1 * Math.sin(az * 0.23 + 1) + 0.6 * Math.sin(az * 0.61));
        const top = hz - Math.max(0, hill);
        g.put(x, top, 0.75, code(hill > 0 ? '^' : '_'));
        for (let y = top + 1; y < g.rows - 3; y++) {
          const h = hash(Math.round(az * 3) * 977 + y * 31);
          g.put(x, y, 0.3 + (y - top) * 0.02, code(h > 0.75 ? ',' : h > 0.45 ? '.' : ' '));
        }
      }
      // Compass strip.
      const cy = g.rows - 2;
      for (let x = 0; x < g.cols; x++) {
        const az = hdg + (x / g.cols - 0.5) * FOV;
        const a = ((az % 360) + 360) % 360, prev = (((hdg + ((x - 1) / g.cols - 0.5) * FOV) % 360) + 360) % 360;
        const crossed = (m) => Math.floor(a / m) !== Math.floor(prev / m) || x === 0 && a % m < 0.5;
        if (crossed(45)) { const lab = dirs[Math.round(a / 45) % 8]; g.text(x - (lab.length >> 1), cy, lab, 1); g.put(x, cy - 1, 0.9, code('|')); }
        else if (crossed(15)) g.put(x, cy - 1, 0.55, code('\''));
        else g.put(x, cy - 1, 0.2, code('.'));
      }
      // Reticle and readout.
      const mx = g.cols >> 1, my = Math.round(hz * 0.45);
      g.put(mx, my, 1, code('+')); g.put(mx - 2, my, 0.7, code('-')); g.put(mx + 2, my, 0.7, code('-'));
      g.put(mx, my - 1, 0.7, code('|')); g.put(mx, my + 1, 0.7, code('|'));
      g.text(2, 1, `HDG ${String(Math.round(hdg)).padStart(3, '0')}`, 0.85);
      g.text(2, 2, `PITCH ${pitch >= 0 ? '+' : '-'}${Math.abs(pitch).toFixed(1)}`, 0.6);
      g.text(g.cols - 13, 1, 'OFFLINE  8K', 0.85);
      g.draw();
    }
    return { g, frame };
  }

  // ------------------------------------------------------------------
  // Moon phase maths (mean synodic month from a known new moon).
  // ------------------------------------------------------------------
  const SYNODIC = 29.530588853;
  const jdNow = (ms = Date.now()) => ms / 86400000 + 2440587.5;
  function moonState(ms = Date.now()) {
    const age = (((jdNow(ms) - 2451550.1) % SYNODIC) + SYNODIC) % SYNODIC;
    const phi = age / SYNODIC * TAU;
    const lit = (1 - Math.cos(phi)) / 2;
    const names = [[1.84, 'New moon'], [5.53, 'Waxing crescent'], [9.22, 'First quarter'], [12.91, 'Waxing gibbous'],
      [16.61, 'Full moon'], [20.3, 'Waning gibbous'], [23.99, 'Last quarter'], [27.68, 'Waning crescent'], [99, 'New moon']];
    const name = names.find(([a]) => age < a)[1];
    const toFull = ((SYNODIC / 2 - age) + SYNODIC) % SYNODIC;
    return { age, phi, lit, name, nextFull: new Date(ms + toFull * 86400000) };
  }

  // ------------------------------------------------------------------
  // Scene 5: the moon disc, lit for tonight's phase.
  // ------------------------------------------------------------------
  function lunaScene(canvas) {
    const g = new Grid(canvas, () => small() ? 6 : 8);
    // Rough dark maria as [lon, lat, radius] in degrees on the near side.
    const maria = [[-15, 33, 17], [17, 28, 10], [30, 8, 13], [58, 17, 8], [-45, 10, 26], [-20, -22, 13], [5, -12, 8], [33, -15, 10], [-38, -25, 9]];
    const m = moonState();
    function albedo(lo, la) {
      let a = 1;
      for (const [x, y, r] of maria) { const d = Math.hypot(lo - x, la - y); if (d < r) a -= 0.35 * (1 - d / r); }
      return clamp(a, 0.4, 1);
    }
    function frame(t) {
      g.clear();
      const R = Math.min(g.w * 0.3, g.h * 0.44), CX = g.w * 0.56, CY = g.h * 0.5;
      const lib = 0.08 * Math.sin(t * 0.3);                       // slow libration wobble
      const Lx = Math.sin(m.phi), Lz = -Math.cos(m.phi);          // light: behind at new, front at full
      const x0 = Math.floor(g.cx(CX - R)) - 1, x1 = Math.ceil(g.cx(CX + R)) + 1;
      const y0 = Math.floor(g.cy(CY - R)) - 1, y1 = Math.ceil(g.cy(CY + R)) + 1;
      const tick = (t * 5) | 0;
      for (let y = y0; y <= y1; y++) {
        for (let x = x0; x <= x1; x++) {
          const px = (x + 0.5) * g.cwc + g.ox / g.dpr, py = (y + 0.5) * g.chc + g.oy / g.dpr;
          const nx = (px - CX) / R, ny = (py - CY) / R, r2 = nx * nx + ny * ny;
          if (r2 > 1) continue;
          const nz = Math.sqrt(1 - r2);                           // towards viewer is -z
          const lo = Math.atan2(nx, nz) * 180 / Math.PI + lib * 57, la = -Math.asin(ny) * 180 / Math.PI;
          const sh = nx * Lx + (-nz) * Lz;
          const i = y * g.cols + x, n = hash(i * 17 + tick) - 0.5;
          if (sh > 0) {
            const v = clamp(0.3 + 0.7 * Math.pow(sh, 0.6) * albedo(lo, la), 0, 1);
            g.put(x, y, v, sh < 0.08 ? code(n > 0 ? '/' : ':') : rampCode(v, n * 0.06));
          } else {
            g.put(x, y, 0.08, code(hash(i * 5) > 0.6 ? '.' : ' '));  // earthshine
          }
        }
      }
      // Halo ring and a label line drawn in characters.
      const steps = Math.round(R * 0.8);
      for (let k = 0; k < steps; k++) {
        const a = k / steps * TAU + t * 0.05, rr = R * 1.18;
        if (k % 3) g.set(g.cx(CX + Math.cos(a) * rr), g.cy(CY + Math.sin(a) * rr), 0.2, code('.'));
      }
      // Label sits low on the left of the disc so it never runs off the canvas.
      const ly = Math.round(g.cy(CY + R * 0.82)), lx = Math.max(1, Math.round(g.cx(CX - R * 1.25)) - 10);
      g.text(lx, ly, `${Math.round(m.lit * 100)}% lit`, 0.8);
      g.text(lx, ly + 1, `age ${m.age.toFixed(1)} d`, 0.55);
      g.draw();
    }
    return { g, frame, m };
  }

  // ------------------------------------------------------------------
  // Scene 6: orrery. Mean longitude L = L0 + 360/P * days since J2000.
  // ------------------------------------------------------------------
  function orreryScene(canvas, ui) {
    const g = new Grid(canvas, () => small() ? 6 : 8);
    const P = [ // name, glyph, a (AU), L0 (deg at J2000), period (days)
      ['Mercury', '.', 0.387, 252.25, 87.969], ['Venus', 'o', 0.723, 181.98, 224.701],
      ['Earth', '@', 1.0, 100.46, 365.256], ['Mars', 'o', 1.524, 355.45, 686.98],
      ['Jupiter', 'O', 5.203, 34.4, 4332.59], ['Saturn', '0', 9.537, 49.94, 10759.22],
    ];
    let simMs = Date.now(), rate = 12, last = 0;
    ui.speed.addEventListener('input', () => { rate = +ui.speed.value; ui.rate.textContent = `${rate} d/s`; });
    ui.now.addEventListener('click', () => { simMs = Date.now(); });
    const fmt = d => d.toISOString().slice(0, 10);
    function frame(t) {
      const dt = Math.min(0.05, t - last || 0); last = t;
      simMs += rate * dt * 86400000;
      // Keep the date inside the app's 1950-2050 range.
      simMs = clamp(simMs, Date.UTC(1950, 0, 1), Date.UTC(2050, 11, 31));
      const days = jdNow(simMs) - 2451545.0;
      g.clear();
      const CX = g.w * 0.5, CY = g.h * 0.52, RX = g.w * 0.46, RY = g.h * 0.44;
      const squash = Math.min(0.5, RY / RX * 1.0);
      // The Sun: a small radiating star.
      const sx = Math.round(g.cx(CX)), sy = Math.round(g.cy(CY));
      g.put(sx, sy, 1, code('*'));
      const rays = '-\\|/-\\|/';
      for (let k = 0; k < 8; k++) {
        const a = k / 8 * TAU, pulse = 1.6 + 0.5 * Math.sin(t * 2 + k);
        g.put(Math.round(sx + Math.cos(a) * pulse * 1.6), Math.round(sy + Math.sin(a) * pulse * 0.8), 0.7, code(rays[k]));
      }
      for (const [name, glyph, a, L0, per] of P) {
        const rr = (0.12 + 0.88 * Math.sqrt(a / 9.537)) * RX;
        const steps = Math.round(rr * 0.9);
        for (let k = 0; k < steps; k++) {
          const th = k / steps * TAU;
          g.set(g.cx(CX + Math.cos(th) * rr), g.cy(CY + Math.sin(th) * rr * squash), 0.3, code('.'));
        }
        const L = (L0 + 360 / per * days) * Math.PI / 180;
        // Short fading trail behind the planet.
        for (let k = 1; k <= 14; k++) {
          const th = -(L - k * 0.035 * Math.sign(rate || 1));
          g.set(g.cx(CX + Math.cos(th) * rr), g.cy(CY + Math.sin(th) * rr * squash), 0.6 - k * 0.035, code(k < 5 ? '-' : '.'));
        }
        const px = Math.round(g.cx(CX + Math.cos(-L) * rr)), py = Math.round(g.cy(CY + Math.sin(-L) * rr * squash));
        g.put(px, py, 1, code(glyph));
        const ring = name === 'Saturn' ? '--' : name === 'Earth' ? '[]' : '()';
        g.put(px - 1, py, 0.85, code(ring[0])); g.put(px + 1, py, 0.85, code(ring[1]));
        g.text(px + 3, py - 1, name.toLowerCase(), 0.9);
      }
      const ds = fmt(new Date(simMs));
      if (ui.date.textContent !== ds) ui.date.textContent = ds;
      g.draw();
    }
    return { g, frame };
  }

  // ------------------------------------------------------------------
  // Cursor trail: small glyphs drop off the pointer and drift away.
  // ------------------------------------------------------------------
  function trail(canvas) {
    const ctx = canvas.getContext('2d');
    const parts = [];
    const glyphs = '.+*:\'`';
    let lastX = 0, lastY = 0;
    const size = () => {
      const dpr = Math.min(2, devicePixelRatio || 1);
      canvas.width = innerWidth * dpr; canvas.height = innerHeight * dpr;
      ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
    };
    size(); addEventListener('resize', size);
    addEventListener('pointermove', e => {
      if (e.pointerType !== 'mouse') return;
      const d = Math.hypot(e.clientX - lastX, e.clientY - lastY);
      if (d < 9) return;
      lastX = e.clientX; lastY = e.clientY;
      parts.push({ x: e.clientX, y: e.clientY, vx: (Math.random() - 0.5) * 30, vy: 10 + Math.random() * 25, t0: performance.now(), g: glyphs[(Math.random() * glyphs.length) | 0] });
      if (parts.length > 60) parts.shift();
    }, { passive: true });
    return function frame() {
      ctx.clearRect(0, 0, innerWidth, innerHeight);
      const now = performance.now();
      ctx.font = '11px ui-monospace, Consolas, monospace';
      for (let k = parts.length - 1; k >= 0; k--) {
        const p = parts[k], age = (now - p.t0) / 1000;
        if (age > 0.9) { parts.splice(k, 1); continue; }
        ctx.fillStyle = `rgba(63,79,67,${(1 - age / 0.9) * 0.7})`;
        ctx.fillText(p.g, p.x + p.vx * age + 8, p.y + p.vy * age + 14);
      }
    };
  }

  // ------------------------------------------------------------------
  // Text effects: scramble on reveal / hover, count-up numbers.
  // ------------------------------------------------------------------
  const NOISE = '#%&*+=-/\\<>[]01';
  function scramble(el, ms = 700) {
    if (REDUCED) return;
    const final = el.dataset.final || (el.dataset.final = el.textContent);
    const t0 = performance.now();
    cancelAnimationFrame(el._raf);
    const step = now => {
      const p = clamp((now - t0) / ms, 0, 1);
      const solved = Math.floor(p * final.length);
      let out = final.slice(0, solved);
      for (let k = solved; k < final.length; k++) out += final[k] === ' ' ? ' ' : NOISE[(Math.random() * NOISE.length) | 0];
      el.textContent = out;
      if (p < 1) el._raf = requestAnimationFrame(step); else el.textContent = final;
    };
    el._raf = requestAnimationFrame(step);
  }
  function countUp(el) {
    const target = +el.dataset.count;
    if (REDUCED) return;
    const t0 = performance.now(), ms = 1400;
    const step = now => {
      const p = clamp((now - t0) / ms, 0, 1), e = 1 - Math.pow(1 - p, 3);
      el.textContent = Math.round(target * e).toLocaleString('en-US');
      if (p < 1) requestAnimationFrame(step);
    };
    requestAnimationFrame(step);
  }

  // ------------------------------------------------------------------
  // Small DOM bits: clock, ticker, RA rail, moon facts.
  // ------------------------------------------------------------------
  function clock() {
    const u = document.getElementById('utc'), m = document.getElementById('gmst');
    const pad = n => String(n).padStart(2, '0');
    const hms = h => { h = ((h % 24) + 24) % 24; const s = Math.floor(h * 3600); return `${pad(s / 3600 | 0)}:${pad((s % 3600) / 60 | 0)}:${pad(s % 60)}`; };
    const tickFn = () => {
      const now = new Date();
      u.textContent = now.toISOString().slice(11, 19);
      // Greenwich mean sidereal time in hours.
      m.textContent = hms(18.697374558 + 24.06570982441908 * (jdNow(now.getTime()) - 2451545.0));
    };
    tickFn(); setInterval(tickFn, 1000);
  }
  function ticker() {
    const el = document.getElementById('ticker');
    const pick = SKY.names.filter(n => n[3] < 2.6).slice(0, 48);
    const html = pick.map(([name, bayer, , mag]) => `<span><b>${name}</b>${bayer} &middot; ${mag.toFixed(2)}</span>`).join('');
    el.innerHTML = html + html;  // doubled so the -50% loop is seamless
  }
  function rail() {
    const el = document.getElementById('rail');
    for (let h = 0; h < 24; h += 2) { const li = document.createElement('li'); li.textContent = `${String(h).padStart(2, '0')}h`; el.appendChild(li); }
    const items = [...el.children];
    const upd = () => {
      const p = clamp(scrollY / Math.max(1, document.body.scrollHeight - innerHeight), 0, 1);
      const on = Math.round(p * (items.length - 1));
      items.forEach((li, k) => li.classList.toggle('on', k === on));
    };
    addEventListener('scroll', upd, { passive: true }); upd();
  }
  function moonFacts(m) {
    document.getElementById('moon-phase').textContent = m.name;
    document.getElementById('moon-lit').textContent = `${Math.round(m.lit * 100)}%`;
    document.getElementById('moon-age').textContent = `${m.age.toFixed(1)} days`;
    document.getElementById('moon-full').textContent = m.nextFull.toISOString().slice(0, 10);
  }

  // ------------------------------------------------------------------
  // Boot: build scenes, run only the ones on screen, handle resize.
  // ------------------------------------------------------------------
  function boot() {
    const $ = id => document.getElementById(id);
    const scenes = [
      wordScene($('word')),
      globeScene($('globe'), $('globe-read')),
      camScene($('cam')),
      panScene($('pan')),
      lunaScene($('luna')),
      orreryScene($('orrery'), { speed: $('orbit-speed'), rate: $('orbit-rate'), now: $('orbit-now'), date: $('orbit-date') }),
    ];
    moonFacts(scenes[4].m);
    clock(); ticker(); rail();

    const visible = new Set();
    const io = new IntersectionObserver(es => es.forEach(e => {
      const s = scenes.find(s => s.g.c === e.target);
      if (e.isIntersecting) visible.add(s); else visible.delete(s);
    }), { rootMargin: '80px' });
    scenes.forEach(s => io.observe(s.g.c));

    // Reveal scrambles and counters once, when they scroll into view.
    const rio = new IntersectionObserver(es => es.forEach(e => {
      if (!e.isIntersecting) return;
      rio.unobserve(e.target);
      if (e.target.dataset.count) countUp(e.target); else scramble(e.target);
    }), { threshold: 0.4 });
    document.querySelectorAll('[data-scramble], [data-count]').forEach(el => rio.observe(el));
    document.querySelectorAll('[data-hover]').forEach(el => el.closest('li').addEventListener('mouseenter', () => scramble(el, 380)));

    let rt;
    addEventListener('resize', () => {
      clearTimeout(rt);
      rt = setTimeout(() => { scenes.forEach(s => s.g.resize()); if (REDUCED) scenes.forEach(s => s.frame(4)); }, 120);
    });

    if (REDUCED) { scenes.forEach(s => s.frame(4)); return; }
    const trailFrame = matchMedia('(pointer: fine)').matches ? trail($('trail')) : null;
    const t0 = performance.now();
    const loop = now => {
      const t = (now - t0) / 1000;
      if (!document.hidden) {
        visible.forEach(s => s.frame(t));
        if (trailFrame) trailFrame();
      }
      requestAnimationFrame(loop);
    };
    requestAnimationFrame(loop);
  }

  if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', boot); else boot();
})();
