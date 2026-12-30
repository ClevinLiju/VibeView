// MD trajectories (macOS 7638c55 MDActions / MDView): XTC, TRR, DCD, AMBER mdcrd and multi-frame GRO played over the
// structure (same atoms). The engine holds the coordinates (Methods+MD.swift) and serves frames in batches with
// molecules made whole and drift removed when asked; this module caches the batches and plays them in the 3D view.
//
//   Opening a trajectory (File ▸ Open, Files, the command line): the structure next to it (same name, or same atom
//     count: GRO, PDB, mmCIF) opens, then the frames are read onto it. A multi-frame GRO carries its own atoms.
//   Dropping a trajectory on a window whose structure has the same atoms plays it there (drop-router.js).
//   File ▸ Load MD Trajectory… plays one on the open structure.
//   Results ▸ MD tab: transport (first, previous, play, next, last, slider, loop, speed slider 1–240 frames/s, Max, V-Sync),
//     Keep molecules whole, Remove drift, the RMSD / radius-of-gyration chart (click to jump), Use This Frame, Close Trajectory.
//   Console: traj [load <file> | <frame> | first | last | play | stop | speed <fps>|max | vsync on|off | whole on|off |
//     align on|off | use | off]
//
// Playback (macOS ee0434b MDPlayback): up to 240 frames/s or Maximum. With V-Sync (default) the frame due at each display
// refresh is shown from the viewport's animation-frame callback (60, 120, 144 Hz…), so playback is evenly paced and frames
// are skipped when the rate is above the refresh rate; Maximum then shows a new frame every refresh. Without V-Sync a
// timer advances the frames at the requested rate independently of the display (Maximum: as fast as frames can be
// set, yielding to input between them); the viewport still draws at the display rate. Batches ahead of the playhead
// are prefetched in proportion to the rate (ring of cached batches), the cartoon follows at up to 20 Hz while playing
// (cartoon.js minSyncMs) and hydrogen bonds are found again at up to 10 Hz (interactions.js minDetectMs), and the MD
// tab updates at ~15 Hz instead of every frame. stats.rate is the measured rate of frames shown.
//   Bonds across the periodic box (molecules the file itself splits, rectangular or triclinic boxes; macOS a2142de)
//   come from the engine as info.addedBonds and are drawn while molecules are kept whole.
//
// Per document: d.md = controller (below). The frame stays on screen while other tabs are shown; edits that change
// the atoms close the trajectory. Defaults (whole, drift, speed, memory limit) come from Settings ▸ Results
// (result-defaults.js).
import { h, clear, segmented, decodeF32 } from './dom.js';
import { api, request, requestWithProgress } from './api.js';
import { sliderValueField } from './slider-value.js';
import { XYChart } from './chart.js';
import { cssColour } from './colour-palette.js';
import { ICONS } from './icons.js';
import { resultDefaults, setResultDefault, MD_MAX_RATE } from './result-defaults.js';

export const TRAJ_EXT = new Set(['xtc', 'trr', 'dcd', 'mdcrd']);
const ext = (p) => (/\.([^.\\/]+)$/.exec(p || '')?.[1] || '').toLowerCase();
const baseName = (p) => String(p || '').split(/[\\/]/).pop();
export const isTrajectoryPath = (p) => TRAJ_EXT.has(ext(p));

/** Bytes of frames kept in the renderer (batches beyond it are dropped, least recently used first). */
const CACHE_BYTES = 256 * 1024 * 1024;

function defaults(app) {
  let rd = {};
  try { rd = resultDefaults(app) || {}; } catch { rd = {}; }
  return { whole: rd.mdWhole ?? true, align: rd.mdAlign ?? false, speed: rd.mdSpeed ?? 15, budgetMB: rd.mdBudgetMB ?? 1024,
    vsync: rd.mdVSync ?? true, maxSpeed: rd.mdMaxSpeed ?? false };
}

const ORDINAL = { one: 'st', two: 'nd', few: 'rd', other: 'th' }, ordinals = new Intl.PluralRules('en', { type: 'ordinal' });
/** " (every 2nd frame of the file)", or '' when every frame was read. */
const strideText = (info, what = 'of the file') => (info.stride > 1 ? ` (every ${info.stride}${ORDINAL[ordinals.select(info.stride)]} frame ${what})` : '');

/** One document's trajectory: engine info, frame cache, what is shown, playback. */
class MDController {
  constructor(app, d, info) {
    this.app = app; this.d = d; this.info = info;
    const df = defaults(app);
    this.whole = df.whole && info.hasBox; this.align = df.align; this.fps = Math.min(MD_MAX_RATE, df.speed); this.loop = true; this.smooth = false;
    this.vsync = df.vsync; this.maxSpeed = df.maxSpeed;
    this.frame = 0;          // playhead (fractional while scrubbing / smooth playback)
    this.shown = true;       // false after Use This Frame: the document geometry is on screen
    this.playing = false;
    this.atoms = info.atoms;
    this.chunk = Math.max(1, Math.min(256, Math.floor(1_000_000 / (3 * this.atoms))));
    this.cache = new Map();  // chunk index -> Float32Array (LRU by insertion order)
    this.pending = new Map(); // chunk index -> Promise
    this.flat = new Float32Array(this.atoms * 3);
    this.listeners = new Set();
    this.raf = 0; this.lastT = 0; this.timer = 0; this.offFrame = null;
    this.anchor = null;      // {t, frame}: the frame shown at time t (ms); later frames follow from elapsed × fps
    this.lastShown = null; this.lastEmit = 0;
    this.rateN = 0; this.rateT = 0;
    this.version = 0;        // bumps when whole/align change (cached batches are stale)
    this.stats = { shown: 0, fetched: 0, waits: 0, rate: 0 };
  }
  get count() { return this.info.frames; }
  get name() { return this.info.fileName || 'trajectory'; }
  emit() { for (const f of this.listeners) f(); }
  on(fn) { this.listeners.add(fn); return () => this.listeners.delete(fn); }

  // ----- frames -----
  async batch(c) {
    if (this.cache.has(c)) { const v = this.cache.get(c); this.cache.delete(c); this.cache.set(c, v); return v; }
    if (this.pending.has(c)) return this.pending.get(c);
    const ver = this.version;
    const p = request('md.frames', { docId: this.d.docId, start: c * this.chunk, count: this.chunk, whole: this.whole, align: this.align }).then((r) => {
      this.pending.delete(c);
      const xyz = decodeF32(r.positionsB64);
      if (ver !== this.version) return null;
      this.cache.set(c, xyz); this.stats.fetched++;
      let bytes = 0; for (const v of this.cache.values()) bytes += v.byteLength;
      for (const k of this.cache.keys()) { if (bytes <= CACHE_BYTES || this.cache.size <= 2) break; bytes -= this.cache.get(k).byteLength; this.cache.delete(k); }
      return xyz;
    }, (e) => { this.pending.delete(c); throw e; });
    this.pending.set(c, p);
    return p;
  }
  /** Frame k's coordinates when cached (no fetch). */
  cached(k) {
    const c = Math.floor(k / this.chunk), v = this.cache.get(c);
    if (!v) return null;
    const o = (k - c * this.chunk) * 3 * this.atoms;
    return o + 3 * this.atoms <= v.length ? v.subarray(o, o + 3 * this.atoms) : null;
  }
  /** Fetches the batch of frame k and, while playing, enough batches ahead for ~1.5 s at the current rate (wrapping
   *  at the end when looping), within the cache budget. */
  prefetch(k) {
    const c = Math.floor(k / this.chunk), last = Math.floor((this.count - 1) / this.chunk);
    const rate = this.maxSpeed ? MD_MAX_RATE : this.fps;
    const budget = Math.max(1, Math.floor(CACHE_BYTES / 2 / (this.chunk * 3 * this.atoms * 4)));
    const ahead = this.playing ? Math.max(1, Math.min(8, budget, Math.ceil((rate * 1.5) / this.chunk))) : 1;
    for (let j = 0; j <= ahead; j++) {
      let n = c + j;
      if (n > last) { if (!this.loop) break; n -= last + 1; }
      if (!this.cache.has(n) && !this.pending.has(n)) this.batch(n).catch(() => {});
    }
  }
  invalidate() { this.version++; this.cache.clear(); this.pending.clear(); }

  // ----- display -----
  /** Bonds across the periodic box drawn now (only once molecules are whole). */
  get addedBonds() { return this.whole ? this.info.addedBonds || [] : []; }
  /** The molecule the viewport draws while frames play: the structure minus bonds that come apart in the run, plus
   *  bonds across the periodic box while molecules are kept whole. */
  displayMolecule() {
    const m = this.d.molecule, drop = this.info.droppedBonds || [], add = this.addedBonds;
    if (!drop.length && !add.length) return m;
    const key = (a, b) => (a < b ? a * 1e7 + b : b * 1e7 + a);
    const gone = new Set(drop.map(([a, b]) => key(a, b)));
    return { ...m, bonds: [...m.bonds.filter((b) => !gone.has(key(b.a, b.b))), ...add.map(([a, b]) => ({ a, b, order: 1 }))] };
  }
  get changesBonds() { return (this.info.droppedBonds || []).length > 0 || (this.info.addedBonds || []).length > 0; }
  /** Prepares the viewport (after setMolecule reset it to the document molecule). */
  attachView() {
    const vp = this.app.viewport;
    if (this.app.active !== this.d || !this.shown || vp.molecule?.atoms?.length !== this.atoms) return;
    if (this.changesBonds && vp.molecule === this.d.molecule) vp.setMolecule(this.displayMolecule(), { keepSelection: true });
    this.lastKey = null;
    this.render(true);
  }
  /** Shows the playhead (interpolating between two cached frames when Smooth is on). */
  render(force = false) {
    const vp = this.app.viewport;
    if (this.app.active !== this.d || !this.shown) return;
    const n = this.count;
    const t = Math.max(0, Math.min(n - 1, this.frame));
    const i = Math.min(n - 1, Math.floor(t + 1e-9)), f = t - i;
    const lerp = this.smooth && f > 1e-4 && i + 1 < n;
    const k = lerp ? i : Math.min(n - 1, this.playing || !this.smooth ? i : Math.round(t));
    const key = `${this.version}:${lerp ? t : k}`;
    if (!force && key === this.lastKey) return;
    const a = this.cached(k), b = lerp ? this.cached(k + 1) : null;
    if (!a || (lerp && !b)) {
      // Not here yet: fetch, then draw (playback holds on the frame on screen meanwhile).
      this.stats.waits++;
      const want = this.version;
      Promise.all([this.batch(Math.floor(k / this.chunk)), lerp ? this.batch(Math.floor((k + 1) / this.chunk)) : null])
        .then(() => { if (want === this.version) this.render(true); }, (e) => { this.pause(); this.app.status(`${this.name}: ${e.message}`); });
      return;
    }
    if (vp.molecule?.atoms?.length !== this.atoms) return;
    if (lerp) { const u = 1 - f; for (let j = 0; j < a.length; j++) this.flat[j] = a[j] * u + b[j] * f; } else this.flat.set(a);
    if (vp.setDisplayedPositionsFast ? vp.setDisplayedPositionsFast(this.flat, this.atoms) === false : !vp.setPositionsFast?.(this.flat)) return;
    this.lastKey = key; this.stats.shown++;
    this.d.mdFrame = k;
    this.prefetch(k);
  }
  /** Shows frame k (0-based). */
  go(k) {
    this.frame = Math.max(0, Math.min(this.count - 1, Math.round(k)));
    if (!this.shown) { this.shown = true; this.attachView(); }
    this.render(true); this.emit();
  }
  seek(t) { this.frame = Math.max(0, Math.min(this.count - 1, t)); if (!this.shown) { this.shown = true; this.attachView(); } this.render(); this.emit(); }
  get current() { return Math.max(0, Math.min(this.count - 1, Math.round(this.frame))); }
  setWhole(on) {
    this.whole = !!on && !!this.info.hasBox; this.invalidate();
    // Bonds across the box come and go with Keep molecules whole.
    const vp = this.app.viewport;
    if ((this.info.addedBonds || []).length && this.app.active === this.d && this.shown && vp.molecule?.atoms?.length === this.atoms) {
      vp.setMolecule(this.displayMolecule(), { keepSelection: true }); this.lastKey = null;
    }
    this.render(true); this.emit();
  }
  /** Playback speed (1–240 frames/s; turns Maximum off), also the default for new trajectories (Settings ▸ Results). */
  setSpeed(v) {
    this.fps = Math.max(1, Math.min(MD_MAX_RATE, Math.round(Number(v) || 15)));
    setResultDefault(this.app, 'mdSpeed', this.fps);
    if (this.maxSpeed) this.setMaxSpeed(false); else { this.anchor = null; this.emit(); }
  }
  /** Maximum speed: a new frame every display refresh (V-Sync) or as fast as frames can be set. */
  setMaxSpeed(on) { this.maxSpeed = !!on; setResultDefault(this.app, 'mdMaxSpeed', this.maxSpeed); this.restartClock(); this.emit(); }
  /** V-Sync: frames timed to the display refresh (animation frames) or to a timer. */
  setVSync(on) { this.vsync = !!on; setResultDefault(this.app, 'mdVSync', this.vsync); this.restartClock(); this.emit(); }
  get speedLabel() { return this.maxSpeed ? 'Max' : `${this.fps} fps`; }
  setAlign(on) { this.align = !!on; this.invalidate(); this.render(true); this.emit(); }

  // ----- playback (macOS MDPlayback: display-refresh callback or timer; holding while a batch arrives) -----
  play() {
    if (this.playing || this.count < 2) return;
    if (this.frame >= this.count - 1 - 1e-6) this.frame = 0;
    this.playing = true; this.anchor = null; this.lastShown = null;
    this.rateN = 0; this.rateT = performance.now();
    if (!this.shown) { this.shown = true; this.attachView(); }
    const vp = this.app.viewport;
    if (vp.cartoon) vp.cartoon.minSyncMs = 50;          // atoms every frame, the cartoon at up to 20 Hz
    if (vp.interactions) vp.interactions.minDetectMs = 100;   // hydrogen bonds found again at up to 10 Hz
    this.startClock();
    this.emit();
  }
  pause() {
    if (!this.playing) return;
    this.playing = false; this.stopClock();
    const vp = this.app.viewport;
    if (vp.cartoon) vp.cartoon.minSyncMs = 0;
    if (vp.interactions) vp.interactions.minDetectMs = 0;
    this.frame = this.current; this.render(true); this.emit();
  }
  toggle() { if (this.playing) this.pause(); else this.play(); }
  startClock() {
    this.stopClock();
    if (this.vsync) {
      // Every display refresh, before the viewport draws (Viewport.onFrame), or our own animation frame without one.
      const vp = this.app.viewport;
      if (vp.onFrame) this.offFrame = vp.onFrame((now) => this.step(now));
      else { const f = (t) => { this.raf = requestAnimationFrame(f); this.step(t); }; this.raf = requestAnimationFrame(f); }
    } else this.timer = setTimeout(() => this.timerStep(), 0);
  }
  stopClock() {
    if (this.offFrame) { this.offFrame(); this.offFrame = null; }
    if (this.raf) { cancelAnimationFrame(this.raf); this.raf = 0; }
    if (this.timer) { clearTimeout(this.timer); this.timer = 0; }
  }
  restartClock() { this.anchor = null; if (this.playing) this.startClock(); }
  /** The frame due at `now` (ms), wrapping or stopping at the end. Returns false once playback has stopped. */
  step(now) {
    if (!this.playing || this.disposed) { this.stopClock(); return false; }
    const n = this.count;
    if (this.lastShown != null && this.lastShown !== this.current) this.anchor = null;   // the slider moved while playing
    let next;
    if (this.maxSpeed) next = this.current + 1;
    else if (!this.anchor) { this.anchor = { t: now, frame: this.frame }; next = this.frame; }
    else next = this.anchor.frame + ((now - this.anchor.t) / 1000) * this.fps;
    if (next > n - 1 + (this.maxSpeed ? 0 : 1e-9)) {
      if (!this.loop) { this.frame = n - 1; this.render(); this.pause(); return false; }
      next = this.maxSpeed ? 0 : next % n;
      if (next > n - 1) next = 0;
      this.anchor = { t: now, frame: next };
    }
    const fr = this.smooth && !this.maxSpeed ? next : Math.floor(next + 1e-9);
    const k = Math.floor(fr + 1e-9);
    const ready = this.cached(k) && (!this.smooth || this.maxSpeed || k + 1 >= n || this.cached(k + 1));
    if (!ready) {
      // Hold on the frame on screen until its batch arrives, then go on from there.
      this.stats.waits++; this.prefetch(k);
      this.anchor = { t: now, frame: this.frame };
      return true;
    }
    const before = this.lastKey;
    this.frame = fr;
    const t0 = performance.now();
    this.render();
    this.stats.pushMs = (this.stats.pushMs || 0) * 0.95 + (performance.now() - t0) * 0.05;   // cost of setting a frame (smoothed)
    if (this.lastKey !== before) {
      this.lastShown = this.current;
      this.rateN++;
      const dt = now - this.rateT;
      if (dt >= 1000) { this.stats.rate = Math.round((this.rateN * 10000) / dt) / 10; this.rateN = 0; this.rateT = now; }
    }
    // The MD tab and status follow at ~15 Hz, not every frame.
    if (now - this.lastEmit > 66) { this.lastEmit = now; this.emit(); }
    return true;
  }
  timerStep() {
    this.timer = 0;
    const now = performance.now();
    if (!this.step(now) || !this.playing) return;
    let wait = 0;
    if (!this.maxSpeed && this.anchor && this.fps > 0) {
      // Until the next frame is due (counted from the anchor).
      const shown = Math.floor(this.frame + 1e-9) - Math.floor(this.anchor.frame + 1e-9);
      wait = Math.max(0, this.anchor.t + ((shown + 1) * 1000) / this.fps - performance.now());
    }
    this.timer = setTimeout(() => this.timerStep(), wait);
  }

  // ----- the rest -----
  label() {
    const k = this.current;
    let s = `frame ${k + 1} / ${this.count}`;
    const t = this.info.times?.[k];
    if (t != null) s += ` · ${t.toFixed(1)} ps`;
    return s;
  }
  async useFrame() {
    this.pause();
    const k = this.current;
    try {
      const m = await request('md.frameMolecule', { docId: this.d.docId, frame: k, whole: this.whole, align: this.align });
      if (this.app.active !== this.d) return;   // another tab meanwhile
      this.shown = false;
      await this.app.edit({ type: 'replaceMolecule', molecule: m }, { keepSelection: true, message: `Frame ${k + 1} is now the structure` });
      this.emit();
    } catch (e) { this.app.error('Use This Frame failed', e); }
  }
  dispose({ restore = true } = {}) {
    this.disposed = true; this.playing = false;
    this.stopClock();
    if (this.app.viewport.cartoon) this.app.viewport.cartoon.minSyncMs = 0;
    if (this.app.viewport.interactions) this.app.viewport.interactions.minDetectMs = 0;
    this.cache.clear();
    if (restore && this.app.active === this.d) this.app.viewport.setMolecule(this.d.molecule, { keepSelection: true });
    this.d.mdFrame = null;
  }
}

// ---------- loading ----------

/** Reads `path` onto document `d` (same atoms). Returns the controller, or null. */
export async function loadTrajectory(app, d, path, { quiet = false, frame } = {}) {
  if (!d || !d.molecule?.atoms?.length) { app.status('Open the structure (PDB, GRO…) first, then add its trajectory.'); return null; }
  const name = baseName(path);
  let info;
  try {
    info = await requestWithProgress('md.load', { docId: d.docId, path, budgetMB: defaults(app).budgetMB }, { label: `Reading ${name}…`, app });
  } catch (e) {
    if (e.code === 'cancelled') { app.status('Cancelled'); return null; }
    if (!quiet) app.error(`Could not read ${name}`, e);
    return null;
  }
  if (!info.loaded) return null;   // a single-frame GRO
  if (!app.docs.includes(d)) { request('md.close', { docId: d.docId }).catch(() => {}); return null; }   // closed while reading
  d.md?.dispose({ restore: false });
  const c = new MDController(app, d, info);
  d.md = c;
  if (frame != null) c.frame = Math.max(0, Math.min(info.frames - 1, frame));
  app.emit('md', d);
  if (app.active === d) {
    app.settings.panels.results = true; app.emit('panels');
    app.emit('results-tab', 'md');
    c.attachView();
  }
  app.status(`${name}: ${info.frames} frames${strideText(info, 'kept to stay within the memory limit in Settings ▸ Results')}`
    + (info.cut ? '. The file stops in the middle of a frame: the complete ones are shown' : ''));
  return c;
}

export function closeTrajectory(app, d = app.active) {
  if (!d?.md) return;
  d.md.dispose();
  d.md = null;
  request('md.close', { docId: d.docId }).catch(() => {});
  app.emit('md', d);
  app.emit('doc', d);
}

/** A trajectory opened as a document: the structure next to it opens, then the frames are read onto it. */
async function openTrajectoryDocument(app, path, openStructure) {
  const name = baseName(path);
  let probe;
  try { probe = await request('md.probe', { path }); } catch (e) { app.error(`Could not open ${name}`, e); return null; }
  if (!probe.topology) {
    app.status(`${name}: no structure with the same atoms next to it. Open the PDB or GRO file, then drop the trajectory on its window.`);
    await api.messageBox({ type: 'info', message: `No structure found for “${name}”`, detail: 'A trajectory holds only coordinates. Put the starting structure (PDB, GRO or mmCIF, same atoms) next to it, or open that structure and drop the trajectory onto its window.', buttons: ['OK'] });
    return null;
  }
  const d = await openStructure(probe.topology);
  if (!d) return null;
  app.status(`Structure from ${baseName(probe.topology)}`);
  await loadTrajectory(app, d, path);
  return d;
}

/** Dropped on a window: played there when the structure has the same atoms, otherwise opened with its own structure. */
export async function dropTrajectory(app, path) {
  const d = app.active;
  if (d?.molecule?.atoms?.length) {
    let n = null;
    try { n = (await request('md.probe', { path })).atomCount; } catch { n = null; }
    if (n === d.molecule.atoms.length || (n == null && ext(path) === 'mdcrd')) return loadTrajectory(app, d, path);
  }
  return app.openPath(path);
}

export async function chooseTrajectoryFile(app) {
  const d = app.active;
  if (!d?.molecule?.atoms?.length) { app.status('Open the structure (PDB, GRO…) first, then add its trajectory.'); return; }
  const paths = await api.openFileDialog({
    title: `Load MD Trajectory (${d.molecule.atoms.length} atoms)`, defaultPath: d.path || undefined,
    filters: [{ name: 'MD trajectories', extensions: ['xtc', 'trr', 'dcd', 'mdcrd', 'crd', 'trj', 'gro'] }, { name: 'All files', extensions: ['*'] }],
  });
  if (paths?.[0]) await loadTrajectory(app, d, paths[0]);
}

// ---------- the MD tab ----------

class MDChart extends XYChart {
  draw() {
    super.draw();
    const d = this.data;
    if (!d || !d.x?.length || this.cur == null || !this.canvas.clientWidth) return;
    const ctx = this.canvas.getContext('2d');
    const b = this.bounds(), lay = this.layout();
    const css = (n, f) => cssColour(n) || f;
    const top = b.ymax * 1.08, y0 = Math.min(0, b.ymin);
    const px = this.xToPx(d.x[this.cur], b, lay), py = lay.T + lay.ph - ((d.y[this.cur] - y0) / (top - y0)) * lay.ph;
    ctx.save();
    ctx.strokeStyle = css('--text-3', '#888'); ctx.globalAlpha = 0.6; ctx.lineWidth = 1;
    ctx.beginPath(); ctx.moveTo(px + 0.5, lay.T); ctx.lineTo(px + 0.5, lay.T + lay.ph); ctx.stroke();
    ctx.globalAlpha = 1; ctx.fillStyle = '#f08c00';
    ctx.beginPath(); ctx.arc(px, py, 4.5, 0, Math.PI * 2); ctx.fill();
    ctx.restore();
  }
}

export function buildMDTab(app, d, body) {
  const c = d.md;
  if (!c) return null;
  const left = h('div.pane.fixed.traj-controls', { style: { width: '380px' } });
  const right = h('div.pane.chart');
  body.append(left, right);
  const st = d.mdTab || (d.mdTab = { measure: 'rmsd' });
  const svg = (p) => `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round">${p}</svg>`;
  const iconBtn = (title, icon, onclick) => h('button.icon-btn', { title, innerHTML: icon, onclick });
  const n = c.count;
  const slider = h('input', { type: 'range', min: 0, max: Math.max(1, n - 1), step: 'any', value: c.frame, style: { flex: '1' },
    oninput: () => { c.pause(); c.seek(Number(slider.value)); }, onchange: () => c.go(Number(slider.value)) });
  const counter = h('span', { style: { fontVariantNumeric: 'tabular-nums', minWidth: '78px', textAlign: 'right', fontSize: '12px' } });
  const play = h('button.btn.small.primary', { style: { minWidth: '64px' }, onclick: () => c.toggle() });
  const loop = h('input', { type: 'checkbox', checked: c.loop, onchange: () => { c.loop = loop.checked; } });
  const smooth = h('input', { type: 'checkbox', checked: c.smooth, onchange: () => { c.smooth = smooth.checked; c.render(true); } });
  // Speed slider, 1–240 frames/s on a log scale (macOS a2142de, ee0434b); Max and V-Sync next to it.
  const speedOut = sliderValueField({ value: c.fps, min: 1, max: MD_MAX_RATE, digits: 0, suffix: 'fps', label: 'Playback speed', width: 58, commit: (v) => c.setSpeed(Math.round(v)) });
  const toSlider = (v) => Math.log(Math.max(1, v)) / Math.log(MD_MAX_RATE);
  const speed = h('input', { type: 'range', min: 0, max: 1, step: 'any', value: toSlider(c.fps), style: { width: '100px' },
    oninput: () => c.setSpeed(Math.round(MD_MAX_RATE ** Number(speed.value))) });
  const maxSpeed = h('input', { type: 'checkbox', checked: c.maxSpeed, onchange: () => c.setMaxSpeed(maxSpeed.checked) });
  const vsync = h('input', { type: 'checkbox', checked: c.vsync, onchange: () => c.setVSync(vsync.checked) });
  const whole = h('input', { type: 'checkbox', checked: c.whole, disabled: !c.info.hasBox, onchange: () => c.setWhole(whole.checked) });
  const align = h('input', { type: 'checkbox', checked: c.align, onchange: () => c.setAlign(align.checked) });
  const measure = segmented([{ value: 'rmsd', label: 'RMSD', title: 'RMSD to the first frame after superposition' },
    { value: 'rg', label: 'Radius of gyration', title: 'Radius of gyration (unweighted)' }], st.measure, (v) => { st.measure = v; loadSeries(); });
  const readout = h('div.selectable', { style: { fontSize: '12px', color: 'var(--text-2)', marginTop: '6px', lineHeight: '1.5', fontVariantNumeric: 'tabular-nums' } });
  const about = h('div', { style: { fontSize: '11.5px', color: 'var(--text-3)', marginTop: '4px' } });
  left.append(
    h('div.row.traj-wrap', { style: { gap: '2px' } },
      iconBtn('First frame', ICONS.prev, () => { c.pause(); c.go(0); }),
      iconBtn('Previous frame', svg('<path d="M15 5l-8 7 8 7z"/>'), () => { c.pause(); c.go(c.current - 1); }),
      play,
      iconBtn('Next frame', svg('<path d="M9 5l8 7-8 7z"/>'), () => { c.pause(); c.go(c.current + 1); }),
      iconBtn('Last frame', ICONS.next, () => { c.pause(); c.go(n - 1); }),
      h('span.grow'), counter),
    h('div.row', {}, slider),
    h('div.row.traj-wrap', {}, h('span.traj-speed', { title: `Playback speed in frames per second (1–${MD_MAX_RATE}); the default is in Settings ▸ Results` },
      h('label', {}, 'Speed'), speed, speedOut),
      h('label.check', { title: 'Maximum speed: a new frame every screen refresh (with V-Sync) or as fast as frames can be set' }, maxSpeed, 'Max'),
      h('label.check', { title: 'Time frames to the display refresh for even playback (Settings ▸ Results)' }, vsync, 'V-Sync')),
    h('div.row.traj-wrap', {},
      h('label.check', { title: 'Start again from the first frame' }, loop, 'Loop'),
      h('label.check', { title: 'Interpolate atom positions between frames at the display rate' }, smooth, 'Smooth')),
    h('div.row.traj-wrap', {},
      h('label.check', { title: c.info.hasBox ? 'Join molecules split across the periodic box' : 'Needs the periodic box in the trajectory' }, whole, 'Keep molecules whole'),
      h('label.check', { title: 'Superpose every frame on the first (protein CA atoms, else the solute\'s heavy atoms)' }, align, 'Remove drift')),
    h('div.row.traj-wrap', {}, h('span.grow'),
      h('button.btn.small', { title: 'Make this frame the structure (undoable), e.g. to save it or set up a calculation', onclick: () => c.useFrame() }, 'Use This Frame'),
      h('button.btn.small', { title: 'Stop showing the trajectory', onclick: () => closeTrajectory(app, d) }, 'Close Trajectory')),
    readout, about);
  const canvas = h('canvas.chart-canvas');
  right.append(h('div.row', { style: { marginBottom: '4px' } }, measure), canvas);
  const chart = new MDChart(canvas, {});
  let series = null; // {frames, x, y}
  canvas.addEventListener('click', (e) => {
    if (!chart.data) return;
    const b = chart.bounds(), lay = chart.layout();
    const x = chart.pxToX(e.offsetX, b, lay);
    let best = 0; for (let i = 0; i < chart.data.x.length; i++) if (Math.abs(chart.data.x[i] - x) < Math.abs(chart.data.x[best] - x)) best = i;
    c.pause(); c.go(series.frames[best]);
  });
  const what = c.info.fitKind === 'ca' ? 'protein Cα atoms' : 'heavy atoms of the solute';
  about.textContent = `${c.name} · ${c.info.atoms} atoms · ${n} frames${strideText(c.info)}` + (c.info.cut ? ' · the last frame in the file is incomplete' : '')
    + (c.info.hasBox ? ' · periodic box' : '') + ` · fit on ${c.info.fitAtoms} ${what}`;

  let seriesReq = 0;
  async function loadSeries() {
    const my = ++seriesReq;
    chart.set(null);
    if (n < 2) return;
    try {
      const r = await request('md.series', { docId: d.docId, measure: st.measure, whole: c.whole });
      if (my !== seriesReq) return;
      series = r;
      chart.set({ x: Float32Array.from(r.x), y: Float32Array.from(r.y), sticks: [], xLabel: r.xLabel, yLabel: r.yLabel, line: true, markers: false });
      sync();
    } catch (e) { if (my === seriesReq) app.status(`MD chart: ${e.message}`); }
  }
  let lastWhole = c.whole;
  function sync() {
    play.textContent = c.playing ? 'Pause' : 'Play';
    if (document.activeElement !== slider) slider.value = c.frame;
    const k = c.current;
    counter.textContent = `${k + 1} / ${n}`;
    let near = null;
    if (series?.frames?.length) {
      near = 0; for (let i = 0; i < series.frames.length; i++) if (Math.abs(series.frames[i] - k) < Math.abs(series.frames[near] - k)) near = i;
    }
    if (chart.cur !== near) { chart.cur = near; chart.draw(); }
    clear(readout);
    readout.append(h('div', {}, c.shown ? c.label() : `${c.label()} · the structure is shown (move the slider to see the frames)`));
    if (near != null && series.frames[near] === k) readout.append(h('div', {}, `${st.measure === 'rmsd' ? 'RMSD' : 'Rg'} ${series.y[near].toFixed(2)} Å`));
    if (c.whole !== lastWhole) { lastWhole = c.whole; loadSeries(); }
    whole.checked = c.whole; align.checked = c.align;
    speedOut.show(c.fps);
    speed.style.opacity = speedOut.style.opacity = c.maxSpeed ? '0.4' : '';
    maxSpeed.checked = c.maxSpeed; vsync.checked = c.vsync;
    if (document.activeElement !== speed) speed.value = toSlider(c.fps);
    if (c.playing && c.stats.rate) readout.append(h('div', {}, `playing at ${c.stats.rate} frames/s${c.vsync ? ' (V-Sync)' : ''}`));
    else if (!c.maxSpeed && c.info.times?.length === n && n > 1) {
      const t = c.info.times, ps = ((t[n - 1] - t[0]) / (n - 1)) * c.fps;
      speedOut.title = `${ps.toPrecision(3)} ps of simulation per second`;
    }
  }
  const off = c.on(sync);
  const onKey = (e) => {
    if (app.active !== d || !body.isConnected || e.target.closest?.('input, textarea, select, [contenteditable]')) return;
    if (e.key === ' ' && !e.defaultPrevented && (e.target === document.body || e.target === app.viewport.renderer.domElement)) { e.preventDefault(); c.toggle(); }
  };
  window.addEventListener('keydown', onKey);
  sync();
  loadSeries();
  return {
    dispose() { off(); c.pause(); window.removeEventListener('keydown', onKey); chart.ro.disconnect(); },
  };
}

// ---------- sessions (macOS VibeViewSession trajectoryFile / mdFrame) ----------

/** View state a saved session or the window restore keeps for `d`. */
export function mdView(d) { return d?.md ? { trajectoryFile: d.md.info.path, mdFrame: d.md.current } : {}; }

/** Re-reads the trajectory of a restored document (in the background). */
export function restoreMD(app, d, v) {
  if (!d || d.md || typeof v?.trajectoryFile !== 'string' || !v.trajectoryFile) return;
  loadTrajectory(app, d, v.trajectoryFile, { quiet: true, frame: Number.isInteger(v.mdFrame) ? v.mdFrame : undefined }).catch(() => {});
}

// ---------- console ----------

const USAGE = 'traj [load <file> | <frame> | first | last | play | stop | speed <fps>|max | vsync on|off | whole on|off | align on|off | use | off]';

async function consoleTraj(app, args, print) {
  const d = app.active;
  if (!d) { print('No document.', 'error'); return; }
  const a0 = args[0]?.toLowerCase();
  const onOff = (s) => s == null || ['on', 'yes', 'true'].includes(s.toLowerCase());
  if (a0 === 'load' || a0 === 'open') {
    if (args.length < 2) { print('usage: traj load file.xtc', 'error'); return; }
    let path = args.slice(1).join(' ').replace(/^["']|["']$/g, '');
    if (!/^([a-zA-Z]:)?[\\/]/.test(path) && d.path) path = d.path.replace(/[^\\/]*$/, '') + path;
    if (!isTrajectoryPath(path) && ext(path) !== 'gro') { print('not a trajectory (xtc, trr, dcd, mdcrd)', 'error'); return; }
    let probe;
    try { probe = await request('md.probe', { path }); } catch (e) { print(e.message, 'error'); return; }
    if (probe.atomCount != null && probe.atomCount !== d.molecule.atoms.length) { print(`the trajectory has ${probe.atomCount} atoms but the structure has ${d.molecule.atoms.length}`, 'error'); return; }
    print(`reading ${baseName(path)}…`);
    const c = await loadTrajectory(app, d, path, { quiet: true });
    print(c ? `${c.count} frames of ${c.atoms} atoms${strideText(c.info)}` : `${baseName(path)}: no frames read`, c ? 'success' : 'error');
    return;
  }
  if (a0 === 'speed' || a0 === 'fps') {
    // The playback speed (and the default for new trajectories), with or without a trajectory, as on macOS.
    if (['max', 'maximum'].includes(args[1]?.toLowerCase())) {
      if (d.md) d.md.setMaxSpeed(true); else setResultDefault(app, 'mdMaxSpeed', true);
      print('playing at maximum speed', 'success');
      return;
    }
    const v = Number(args[1]);
    if (args.length < 2 || !Number.isFinite(v) || v < 1 || v > MD_MAX_RATE) { print(`speed: frames per second from 1 to ${MD_MAX_RATE}, or max`, 'error'); return; }
    const fps = Math.round(v);
    if (d.md) d.md.setSpeed(fps); else { setResultDefault(app, 'mdSpeed', fps); setResultDefault(app, 'mdMaxSpeed', false); }
    print(`playing at ${fps} frames/s`, 'success');
    return;
  }
  if (a0 === 'vsync') {
    const on = onOff(args[1]);
    if (d.md) d.md.setVSync(on); else setResultDefault(app, 'mdVSync', on);
    print(`V-Sync ${on ? 'on' : 'off'}`, 'success');
    return;
  }
  const c = d.md;
  if (!c) { print('no trajectory: traj load file.xtc (or open a trajectory file)', 'error'); return; }
  switch (a0) {
    case undefined: case 'info': {
      let s = `${c.count} frames of ${c.atoms} atoms${strideText(c.info)}`;
      const t = c.info.times;
      if (t?.length) s += `, ${t[0].toFixed(1)}–${t[t.length - 1].toFixed(1)} ps`;
      if (c.info.hasBox) s += ', periodic box';
      print(s); print(`showing ${c.label()}`);
      return;
    }
    case 'first': c.pause(); c.go(0); break;
    case 'last': c.pause(); c.go(c.count - 1); break;
    case 'play': c.play(); print('playing', 'success'); return;
    case 'stop': case 'pause': c.pause(); break;
    case 'whole': c.setWhole(onOff(args[1])); if (!c.info.hasBox) print('the trajectory has no periodic box', 'warning'); break;
    case 'align': case 'fit': c.setAlign(onOff(args[1])); break;
    case 'use': await c.useFrame(); print('frame is now the structure', 'success'); return;
    case 'off': case 'close': closeTrajectory(app, d); print('trajectory closed', 'success'); return;
    default: {
      const k = Number(a0);
      if (!Number.isInteger(k) || k < 1 || k > c.count) { print(`frame from 1 to ${c.count}`, 'error'); return; }
      c.pause(); c.go(k - 1);
    }
  }
  print(c.label(), 'success');
}

// ---------- install ----------

export function installMD(app) {
  app.md = { load: (path, d = app.active) => loadTrajectory(app, d, path), drop: (path) => dropTrajectory(app, path), choose: () => chooseTrajectoryFile(app),
    close: () => closeTrajectory(app), controller: () => app.active?.md || null };
  // Opening a trajectory (File ▸ Open, Files, recent files, the command line) finds its structure; a GRO file
  // with several frames plays them.
  const openPath = app.openPath.bind(app);
  app.openPath = async (path, ...rest) => {
    if (isTrajectoryPath(path)) return openTrajectoryDocument(app, path, (p) => openPath(p, ...rest));
    const d = await openPath(path, ...rest);
    if (d && ext(path) === 'gro' && !d.md) await loadTrajectory(app, d, path, { quiet: true });
    return d;
  };
  // The frame stays on screen: after the viewport was reset to the document molecule (tab switch, edits), show it
  // again; edits that change the atoms close the trajectory.
  app.on('molecule', () => {
    const d = app.active, c = d?.md;
    if (!c) return;
    if (d.molecule.atoms.length !== c.atoms) { app.status(`${c.name}: closed (the structure no longer has the trajectory's ${c.atoms} atoms)`); closeTrajectory(app, d); return; }
    queueMicrotask(() => c.attachView());
  });
  // Settings ▸ Results ▸ Playback speed (or another window's slider) changes the speed of every player.
  app.on('result-defaults', (rd) => {
    for (const d of app._mdDocs || []) {
      const c = d.md;
      if (!c || !rd) continue;
      let changed = false;
      if (rd.mdSpeed && c.fps !== Math.min(MD_MAX_RATE, rd.mdSpeed)) { c.fps = Math.min(MD_MAX_RATE, rd.mdSpeed); c.anchor = null; changed = true; }
      if (typeof rd.mdVSync === 'boolean' && c.vsync !== rd.mdVSync) { c.vsync = rd.mdVSync; c.restartClock(); changed = true; }
      if (typeof rd.mdMaxSpeed === 'boolean' && c.maxSpeed !== rd.mdMaxSpeed) { c.maxSpeed = rd.mdMaxSpeed; c.restartClock(); changed = true; }
      if (changed) c.emit();
    }
  });
  app.on('docs', (docs) => {
    // Closed documents: stop their players.
    for (const d of app._mdDocs || []) if (!docs.includes(d) && d.md) { d.md.dispose({ restore: false }); d.md = null; }
    app._mdDocs = [...docs];
  });
  // Console: `traj …` (front-end command, chained with the other intercepts).
  const prev = app.consoleIntercept;
  app.consoleIntercept = async (line, print) => {
    const words = line.trim().split(/\s+/);
    const w0 = words[0]?.toLowerCase();
    if (w0 === 'help' && ['traj', 'md', 'trajectory'].includes(words[1]?.toLowerCase())) {
      print(USAGE); print('MD trajectories (XTC, TRR, DCD, AMBER mdcrd, multi-frame GRO) on the structure: load one, go to a frame, play, keep molecules whole, remove drift, or make the frame the structure.');
      return true;
    }
    if (!['traj', 'md', 'trajectory'].includes(w0) || line.includes(';')) return prev ? prev(line, print) : false;
    await consoleTraj(app, words.slice(1), print);
    return true;
  };
}

/** Smoke test (VIBEVIEW_SMOKE_MD): "play" plays for a second, "rg" switches the chart, "frame:N" shows frame N (1-based),
 *  "whole:off", "align:on"; several with ",". Logs what the player did. */
export async function smokeMD(app, spec, log) {
  const wait = (ms) => new Promise((r) => setTimeout(r, ms));
  for (let k = 0; k < 100 && !app.active?.md; k++) await wait(100);
  const c = app.active?.md;
  if (!c) { log('md smoke: no trajectory'); return { ok: false }; }
  for (const s of spec.split(',').map((x) => x.trim()).filter(Boolean)) {
    const [what, arg] = s.split(':');
    if (what === 'play') {
      c.play(); await wait(Number(arg) || 1200);
      const vp = app.viewport;
      log(`md smoke: played at ${c.stats.rate} frames/s measured (speed ${c.speedLabel}, V-Sync ${c.vsync ? 'on' : 'off'}, waits ${c.stats.waits}, set frame ${(c.stats.pushMs || 0).toFixed(2)} ms, draw ${(vp.perf?.lastMs ?? 0).toFixed(1)} ms)`);
      c.pause();
    }
    else if (what === 'speed') { if (arg === 'max') c.setMaxSpeed(true); else c.setSpeed(Number(arg)); }
    else if (what === 'vsync') c.setVSync(arg !== 'off');
    else if (what === 'loop') c.loop = arg !== 'off';
    else if (what === 'rg' || what === 'rmsd') { app.active.mdTab = { ...(app.active.mdTab || {}), measure: what }; app.emit('results-tab', 'md'); await wait(800); }
    else if (what === 'frame') { c.go(Number(arg) - 1); await wait(400); }
    else if (what === 'whole') { c.setWhole(arg !== 'off'); await wait(400); }
    else if (what === 'align') { c.setAlign(arg !== 'off'); await wait(400); }
  }
  await wait(600);
  log(`md smoke: ${c.name}, ${c.count} frames × ${c.atoms} atoms, chunk ${c.chunk}, showing ${c.label()}, whole ${c.whole}, align ${c.align}, stats ${JSON.stringify(c.stats)}`);
  return { ok: c.stats.shown > 0 };
}
