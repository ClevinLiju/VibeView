// Gauge sliders: one slider per measurement in the measurements panel (measurepanel.js). Dragging changes the
// distance / angle / dihedral live (engine geometry.modifyPreview, the document is untouched, at most one
// request in flight); releasing commits one undo step (edit.apply modifyGeometry, the same machinery as the
// right-click Modify Bond / Angle / Dihedral panel in modify.js). Each row can choose which side moves.
import { h } from './dom.js';
import { request } from './api.js';

const MOVES = ['smaller', 'last', 'first', 'both'];

/** Atoms reachable from `moving` without crossing `fixed` (engine GeometryEdit.movingSide; a ring gives [moving]). */
function movingSide(adj, fixed, moving) {
  const seen = new Set([moving]);
  const stack = [moving];
  while (stack.length) {
    const x = stack.pop();
    for (const n of adj[x] || []) {
      if (x === moving && n === fixed) continue;
      if (n === fixed) return new Set([moving]);
      if (!seen.has(n)) { seen.add(n); stack.push(n); }
    }
  }
  return seen;
}

/**
 * Why this measurement cannot be changed by moving one side with `moving` (null when it can). Same rule as the
 * engine (GeometryModify.movingAtoms): a lone atom with other neighbours can only move by breaking a ring.
 * A dihedral about a ring bond is never rotatable.
 */
export function ringLock(mol, atoms, moving = 'smaller') {
  const n = atoms.length;
  if (n < 2 || n > 4 || atoms.some((i) => !mol.atoms[i])) return 'Unknown atoms';
  const adj = mol.atoms.map(() => []);
  for (const b of mol.bonds) { adj[b.a]?.push(b.b); adj[b.b]?.push(b.a); }
  const stuck = (side, end) => side.size === 1 && adj[end].length > 1;
  const what = n === 2 ? 'bond' : n === 3 ? 'angle' : 'dihedral';
  if (n === 4 && stuck(movingSide(adj, atoms[1], atoms[2]), atoms[2])) return 'The central bond is in a ring: it cannot be rotated';
  const first = stuck(movingSide(adj, atoms[1], atoms[0]), atoms[0]);
  const last = stuck(movingSide(adj, atoms[n - 2], atoms[n - 1]), atoms[n - 1]);
  const locked = moving === 'first' ? first : moving === 'last' ? last : moving === 'both' ? first || last : first && last;
  if (!locked) return null;
  return moving === 'smaller' || (first && last)
    ? `This ${what} is in a ring: it cannot be changed by moving one side`
    : `That side is part of a ring: choose another side to change this ${what}`;
}

/** Slider range for a measurement whose value was `base` when the row first showed it. */
export function sliderRange(kind, base) {
  if (kind === 'distance') { const b = Math.max(base, 0.5); return { min: Math.max(0.5, b * 0.5), max: Math.max(1, b * 2), step: 0.001 }; }
  if (kind === 'angle') return { min: 0, max: 180, step: 0.1 };
  return { min: -180, max: 180, step: 0.1 };
}

/** Values the engine accepts (distance > 0.3 Å, 0° < angle < 180°, dihedral wrapped to −180…180). */
function clampValue(kind, v) {
  if (kind === 'distance') return Math.max(0.31, v);
  if (kind === 'angle') return Math.min(179.95, Math.max(0.05, v));
  return ((v + 540) % 360) - 180;
}

const digits = (m) => (m.kind === 'distance' ? 3 : 1);

/** Live drag state shared by every row (only one slider is dragged at a time). */
let live = null;

/** True while a gauge slider is being dragged (the panel must not re-render then). */
export function gaugeDragging() { return !!live; }

/**
 * Builds the slider line of a measurement row. `input` is the row's value field (shows the live value).
 * The row's side choice is kept on the measurement (`m.moving`, default 'smaller').
 */
export function gaugeSliderLine(app, m, input) {
  const d = app.active, mol = d.molecule;
  const moving = m.moving || 'smaller';
  // The range stays put while the user drags and commits (it is re-centred only when the value leaves it).
  let r = sliderRange(m.kind, m.sliderBase ?? m.value);
  if (m.sliderBase == null || m.value < r.min || m.value > r.max) { m.sliderBase = m.value; r = sliderRange(m.kind, m.value); }
  const lock = ringLock(mol, m.atoms, moving);
  const slider = h('input.mp-slider', {
    type: 'range', min: r.min, max: r.max, step: r.step, value: m.value, disabled: !!lock,
    title: lock || `Drag to change the ${m.kind}; release to apply (one undo step)`,
  });
  slider.value = String(Math.min(r.max, Math.max(r.min, m.value)));
  const name = (i) => `${mol.atoms[i]?.symbol ?? '?'}${i + 1}`;
  const first = name(m.atoms[0]), last = name(m.atoms[m.atoms.length - 1]);
  const labels = { smaller: 'Auto', last: `${last} side`, first: `${first} side`, both: 'Both' };
  const tips = { smaller: 'Moves whichever end is smaller', last: `Moves ${last} and its attached atoms`, first: `Moves ${first} and its attached atoms`, both: 'Moves both ends, half each' };
  const moveSel = h('select.mp-move', {
    title: 'Which side moves when the value changes', onchange: () => { m.moving = moveSel.value; app.emit('measurements', d.measurements); },
  }, MOVES.map((v) => h('option', { value: v, selected: v === moving, title: tips[v] }, labels[v])));
  moveSel.value = moving;
  const lockIcon = lock ? h('span.mp-lock', { title: lock, innerHTML: '<svg viewBox="0 0 16 16" width="12" height="12"><circle cx="8" cy="8" r="5.2" fill="none" stroke="currentColor" stroke-width="1.6"/><path d="M5 11 11 5" stroke="currentColor" stroke-width="1.6"/></svg>' }) : null;

  const show = (v) => { input.value = v.toFixed(digits(m)); };
  const start = () => {
    if (live && live.m === m) return live;
    const vp = app.viewport;
    // Change the structure itself (not a vibration or a trajectory frame), like Modify Bond / Angle / Dihedral.
    if (vp.vibration) vp.stopVibration();
    if (d.frame != null) vp.setDisplayedPositions(d.molecule.atoms.map((a) => a.pos));
    const s = live = { m, docId: d.docId, moving, start: m.value, value: m.value, want: null, inflight: null };
    // Released: 'change' commits, but it isn't sent when the slider is back at its start or was removed (another tab).
    s.release = () => setTimeout(() => finish(s), 0);
    window.addEventListener('pointerup', s.release);
    window.addEventListener('pointercancel', s.release);
    return live;
  };
  const preview = (s) => {
    if (s.inflight) return;
    s.inflight = (async () => {
      try {
        while (s.want != null && live === s) {
          const v = s.want; s.want = null;
          const res = await request('geometry.modifyPreview', { docId: s.docId, atoms: m.atoms, moving: s.moving, value: v });
          if (live !== s || app.active?.docId !== s.docId) return;
          app.viewport.setPositionsFast(res.positions);
          app.viewport.dirty = true;
        }
      } catch (e) { app.status(String(e.message || e)); } finally { s.inflight = null; }
    })();
  };
  slider.addEventListener('input', () => {
    const s = start();
    s.value = clampValue(m.kind, Number(slider.value));
    s.want = s.value;
    show(s.value);
    preview(s);
  });
  async function finish(s) {
    if (s.finished) return;
    s.finished = true;
    window.removeEventListener('pointerup', s.release);
    window.removeEventListener('pointercancel', s.release);
    const v = clampValue(m.kind, Number(slider.value));
    s.want = null;
    if (s.inflight) await s.inflight;
    live = null;
    if (app.active?.docId !== s.docId) return;
    if (Math.abs(v - s.start) < 1e-9) { app.viewport.setDisplayedPositions(app.active.molecule.atoms.map((a) => a.pos)); return; }
    const unit = m.kind === 'distance' ? ' Å' : '°';
    await app.edit({ type: 'modifyGeometry', atoms: m.atoms, value: v, moving: s.moving }, { keepSelection: true, message: `${m.kind[0].toUpperCase() + m.kind.slice(1)} set to ${v.toFixed(digits(m))}${unit}` });
    app.emit('measurements', app.active?.measurements || []);
  }
  slider.addEventListener('change', () => { if (live?.m === m) finish(live); });
  // Arrow keys step the slider (each step is one undo step); keep them away from the viewer's shortcuts.
  slider.addEventListener('keydown', (e) => e.stopPropagation());
  return h('div.mp-slide', {}, slider, lockIcon, moveSel);
}

/** Typed value in the row's field: same edit as the slider (honours the row's side choice). */
export async function setGaugeValue(app, m, value) {
  const v = clampValue(m.kind, value);
  await app.edit({ type: 'modifyGeometry', atoms: m.atoms, value: v, moving: m.moving || 'smaller' }, { keepSelection: true });
  app.emit('measurements', app.active?.measurements || []);
}

/**
 * Smoke-test hook (VIBEVIEW_SMOKE_MEASURE=gauge[,ring][,index=<k>][,value=<v>][,move=<mode>] or gauge:hbonds[,style=<s>][,zoom=<f>]): adds the automatic monitors
 * (measurepanel.js smokeMeasure), drags the first slider to `value` (default: distance + 0.25 Å) with a few
 * input events, releases it and checks that one edit changed the value. "ring" also monitors a ring bond and
 * checks that its slider is disabled.
 */
export async function smokeGauge(app, spec, log, smokeMeasure) {
  const wait = (ms) => new Promise((r) => setTimeout(r, ms));
  const parts = spec.replace(/^gauge:?/, '').split(',').filter(Boolean);
  const opt = Object.fromEntries(parts.filter((p) => p.includes('=')).map((p) => p.split('=')));
  const d = app.active; if (!d) return { ok: false };
  // "hbonds[,style=<style>]": only report the dashed contacts (interactions.js) after an optional style change.
  if (parts.includes('hbonds')) {
    await wait(1200); // after the automatic cartoon switch for proteins (cartoon.js installCartoon)
    if (opt.style) app.viewport.setOptions({ style: opt.style });
    if (opt.zoom) { app.viewport.distance /= Number(opt.zoom); app.viewport.updateCamera(); app.viewport.dirty = true; }
    await wait(300);
    const L = app.viewport.interactions, weak = L.weakBonds();
    log(`gauge: ${L.count ?? 0} hydrogen bonds drawn dashed; ${weak ? weak.reduce((s, x) => s + x, 0) : 0} weak bonds dashed; style ${app.viewport.options.style}`);
    const mol = d.molecule, nm = (i) => `${mol.atoms[i].symbol}${i + 1}`;
    const list = weak ? mol.bonds.filter((_, k) => weak[k]).slice(0, 8) : [];
    if (list.length) log(`gauge: weak bonds ${list.map((b) => `${nm(b.a)}–${nm(b.b)} ${Math.hypot(...[0, 1, 2].map((k) => mol.atoms[b.a].pos[k] - mol.atoms[b.b].pos[k])).toFixed(2)} Å`).join(', ')}`);
    return { ok: true };
  }
  app.setTool('gauge');
  if (!smokeMeasure(app, 'auto', log).ok) return { ok: false };
  let ok = true;
  if (parts.includes('ring')) {
    const b = d.molecule.bonds.find((x) => ringLock(d.molecule, [x.a, x.b]));
    if (b) app.addMeasurement([b.a, b.b]);
    await wait(100);
    const rows = [...document.querySelectorAll('.measure-panel .mp-row')];
    const locked = rows.filter((r) => r.querySelector('.mp-slider')?.disabled);
    log(`gauge: ring bond ${b ? `${b.a + 1}-${b.b + 1}` : 'none'}; disabled sliders ${locked.length}: ${locked.map((r) => r.querySelector('.mp-slider').title).join(' | ')}`);
    ok = ok && !!b && locked.length >= 1;
  }
  await wait(100);
  const idx = Number(opt.index || 0), m = d.measurements[idx];
  if (opt.move) { m.moving = opt.move; app.emit('measurements', d.measurements); await wait(100); }
  const row = document.querySelectorAll('.measure-panel .mp-row')[idx], slider = row?.querySelector('.mp-slider');
  if (!slider || slider.disabled) return { ok: false };
  const start = m.value, target = opt.value != null ? Number(opt.value) : start + (m.kind === 'distance' ? 0.25 : 20);
  const undoBefore = !!app.active.summary.canUndo;
  for (let k = 1; k <= 5; k++) {
    slider.value = String(start + (target - start) * k / 5);
    slider.dispatchEvent(new Event('input'));
    await wait(60);
  }
  await wait(300);
  const v = app.viewport.positions;
  const shown = app.measureValue({ atoms: app.active.molecule.atoms.map((a, i) => ({ ...a, pos: v[i].toArray() })) }, m.atoms).value;
  log(`gauge: dragging ${m.kind} ${m.atoms.map((i) => i + 1).join('-')} ${start.toFixed(3)} → ${target.toFixed(3)}; displayed ${shown.toFixed(3)}; field ${row.querySelector('.mp-value').value}`);
  slider.dispatchEvent(new Event('change'));
  for (let k = 0; k < 40 && Math.abs(app.active.measurements[idx].value - start) < 1e-6; k++) await wait(50);
  const now = app.active.measurements[idx].value;
  log(`gauge: committed ${now.toFixed(4)} (undo ${undoBefore} → ${!!app.active.summary.canUndo}, ${app.active.summary.undoName || ''})`);
  ok = ok && Math.abs(now - target) < 2e-3 && !!app.active.summary.canUndo;
  return { ok };
}
