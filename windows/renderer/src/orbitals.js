// Orbitals on the view (macOS KeptOrbitals.swift, ViewportBridge.swift chips): the shown orbital's name with a close
// button, several orbitals kept side by side in their own colours, and the console's `orbital …` steps.
//
// Per document:
//   d.shownOrbital  {index (0-based), spin, localized, occupied, title} of the orbital the Orbitals tab draws, or null
//   d.localization  'ibo' | 'pm' | null: which localised orbitals the tab lists instead of the canonical ones
//   d.kept          [{index, spin, localized, method, occupied, color, track?}]; `track`: an orbital followed along the
//                   path (orbital-path.js), drawn only while the Trajectory tab shows the path
// The tab (results.js) draws the shown orbital itself; kept ones are drawn here, one engine request after another, as
// viewport surfaces with an id. Each document counts its own requests, so nothing drawn for one stops another's.
import { h, $, clear, liveInput, toast } from './dom.js';
import { request, requestWithProgress, api } from './api.js';
import { surfaceLook, surfaceParams, nextKeptColor, setLookMode } from './orbital-look.js';
import { hideDensity, whenClosed } from './densities.js';

const minus = (s) => String(s).replace('-', '−');
export const keptOf = (d) => (d.kept ||= []);
export const keptId = (k) => (k.track != null ? `path${k.track}` : `${k.spin === 'beta' ? 'b' : 'a'}${k.localized ? `L-${k.method}-` : ''}${k.index}`);

/** Localised orbital sets of a document: {"ibo:alpha": result | promise | {error}}. */
export const localizedSets = (d) => (d.cache.localizedSets ||= {});
/** The localisation in use ('ibo' | 'pm'), or null for the canonical orbitals. */
export const localization = (d) => (d.summary?.hasWavefunction && d.localization) || null;
/** Switches the localisation; orbitals kept from the other method go, as their numbers name different orbitals now. */
export function setLocalization(app, d, method) {
  if (method && method !== d.localization && keptOf(d).some((k) => k.localized && k.track == null && k.method !== method)) {
    removeKept(app, d, (k) => k.localized && k.track == null && k.method !== method);
  }
  d.localization = method;
}
const setOf = (d, method, spin) => { const s = localizedSets(d)[`${method}:${spin}`]; return s?.orbitals ? s : null; };

/** "HOMO−1 (MO 129)", or "C1–C2 σ (LMO 12)" for a localised orbital. */
export function orbitalTitle(d, o) {
  if (o.track != null) return d.pathOrbitals?.tracks[o.track]?.title || 'Orbital along the path';
  const cols = d.cache.orbitals?.columns || [];
  const spin = cols.some((c) => c.spin === 'beta') ? (o.spin === 'beta' ? ' β' : ' α') : '';
  const n = o.index + 1;
  if (o.localized) {
    const l = setOf(d, o.method, o.spin)?.orbitals[o.index]?.label;
    return l ? `${l} (LMO ${n}${spin})` : `LMO ${n}${spin}`;
  }
  const col = cols.find((c) => (c.spin === 'beta') === (o.spin === 'beta'));
  let homo = -1;
  for (const lv of col?.levels || []) if (lv.isHOMO) homo = Math.max(homo, ...lv.orbitalIndices);
  if (homo < 0) return `MO ${n}${spin}`;
  const k = o.index - homo;
  const name = k === 0 ? 'HOMO' : k < 0 ? `HOMO${k}` : k === 1 ? 'LUMO' : `LUMO+${k - 1}`;
  return `${minus(name)} (MO ${n}${spin})`;
}

const same = (a, b) => !!a && !!b && a.track == null && b.track == null && keptId(a) === keptId(b);
export const isKept = (d, o) => keptOf(d).find((k) => same(k, o)) || null;

/** Sets (or clears, null) the orbital the tab draws; kept ones hide while they are also the shown one. */
export function setShown(app, d, o) {
  d.shownOrbital = o;
  refreshKept(app, d);
  app.emit('orbitals-shown', d);
}

/** Keeps an orbital on the view in its own colour (nothing when it is there already). */
export function keepOrbital(app, d, o) {
  const have = isKept(d, o);
  if (have) return have;
  const look = app.settings.orbitalLook;
  const avoid = look.mode === 'glass' ? [o.occupied === false ? look.glassVirtual : look.glassOccupied] : [];
  const k = { index: o.index, spin: o.spin === 'beta' ? 'beta' : 'alpha', localized: !!o.localized, method: o.localized ? o.method : null,
    occupied: o.occupied !== false, color: nextKeptColor(keptOf(d).map((x) => x.color), avoid) };
  keptOf(d).push(k);
  if (d.density) hideDensity(app, d);
  changed(app, d);
  return k;
}

export function removeKept(app, d, which) {
  d.kept = keptOf(d).filter((k) => !which(k));
  changed(app, d);
}

/** Keeps a followed orbital, or lets go of it. */
export function toggleTrack(app, d, track) {
  if (keptOf(d).some((k) => k.track === track)) { removeKept(app, d, (k) => k.track === track); return; }
  keptOf(d).push({ index: 0, spin: 'alpha', localized: true, method: 'ibo', occupied: true, track, color: nextKeptColor(keptOf(d).map((k) => k.color)) });
  if (d.density) hideDensity(app, d);
  changed(app, d);
}

export function keepReacting(app, d) {
  if (!d.pathOrbitals) return 0;
  d.kept = keptOf(d).filter((k) => k.track == null);
  for (const t of d.pathOrbitals.reacting) d.kept.push({ index: 0, spin: 'alpha', localized: true, method: 'ibo', occupied: true, track: t, color: nextKeptColor(d.kept.map((k) => k.color)) });
  if (d.pathOrbitals.reacting.length && d.density) hideDensity(app, d);
  changed(app, d);
  return d.pathOrbitals.reacting.length;
}

function changed(app, d) { refreshKept(app, d); app.emit('kept-changed', d); }

/** Index (into the computed frames) nearest the frame the Trajectory tab shows. */
export function pathFrame(d) {
  const p = d.pathOrbitals;
  if (!p) return null;
  const st = p.fromProfile ? d.cache.trajProfile : d.cache.traj;
  const step = Math.round(st?.frame ?? p.defaultFrame);
  let best = 0;
  for (let i = 1; i < p.steps.length; i++) if (Math.abs(p.steps[i] - step) < Math.abs(p.steps[best] - step)) best = i;
  return best;
}

// ---------- drawing ----------
const work = new WeakMap(); // doc -> {gen, token}

const onView = (d, k) => (k.track != null ? !!d.pathOnView && !!d.pathOrbitals : !same(k, d.shownOrbital));

function show(app, d, k) {
  if (app.active !== d || !k.meshes) return;
  const id = keptId(k);
  k.look = surfaceLook(app, k);
  app.viewport.clearSurfaces(id);
  app.viewport.addSurfaces(k.meshes, k.look, `orbital ${id}`, id);
}

/** Brings the kept surfaces on the view in line with d.kept; computes what is missing or out of date. */
export async function refreshKept(app, d) {
  const w = work.get(d) || { gen: 0, token: null };
  work.set(d, w);
  const gen = ++w.gen;
  if (w.token != null) { api.cancel(w.token); w.token = null; }
  const list = keptOf(d).filter((k) => onView(d, k));
  if (app.active === d) {
    const ids = new Set(list.map(keptId)), there = app.viewport.keptSurfaceIds();
    for (const id of there) if (!ids.has(id)) app.viewport.clearSurfaces(id);
    for (const k of list) if (k.meshes && !there.has(keptId(k))) show(app, d, k);
  }
  // Localised orbitals are named after their set: made once, before the surfaces that also need it.
  const sets = new Set(list.filter((k) => k.localized && k.track == null && !localizedSets(d)[`${k.method}:${k.spin}`]).map((k) => `${k.method}:${k.spin}`));
  if (sets.size) {
    for (const s of sets) { await loadLocalized(app, d, ...s.split(':')); if (w.gen !== gen) return; }
    app.emit('kept-changed', d);
  }
  const base = surfaceParams(app);
  const frame = pathFrame(d);
  const sigOf = (k) => JSON.stringify([base.enclosed ?? base.isovalue, base.quality, k.track != null ? frame : 0]);
  const jobs = list.filter((k) => k.sig !== sigOf(k));
  for (const k of jobs) {
    const what = `Drawing ${orbitalTitle(d, k)}${jobs.length > 1 ? ` (${jobs.indexOf(k) + 1} of ${jobs.length})` : ''}…`;
    try {
      const res = await requestWithProgress('analysis.orbitalSurface', { docId: d.docId, ...base,
        ...(k.track != null ? { track: k.track, pathFrame: frame } : { orbital: k.index, spin: k.spin, ...(k.localized ? { localized: true, method: k.method } : {}) }) },
      { label: what, app, onToken: (t) => { if (w.gen === gen) w.token = t; else api.cancel(t); } });
      if (w.gen !== gen) return;
      w.token = null;
      if (!keptOf(d).includes(k)) continue;
      k.meshes = res.meshes; k.sig = sigOf(k); k.problem = null;
      show(app, d, k);
    } catch (e) {
      if (w.gen !== gen) return;   // superseded
      w.token = null;
      k.meshes = null; k.sig = null;
      if (app.active === d) app.viewport.clearSurfaces(keptId(k));
      const cancelled = e.code === 'cancelled';
      for (const x of cancelled ? jobs.slice(jobs.indexOf(k)) : [k]) if (!x.meshes) x.problem = cancelled ? 'Not drawn: cancelled. Click to draw it.' : e.message;
      app.emit('kept-changed', d);
      if (cancelled) return;
    }
  }
  if (jobs.length) app.emit('kept-changed', d);
}

function restyleKept(app, d) {
  if (app.active !== d) return;
  for (const k of keptOf(d)) if (onView(d, k)) show(app, d, k);
}

/** A colour well for a kept orbital. */
export function colorWell(app, d, k) {
  return liveInput(h('input.kept-color', { type: 'color', value: k.color, title: 'Colour of this orbital: a pale tint for the + lobe, a dark shade for the − lobe' }), (v) => {
    k.color = v;
    if (app.active === d) app.viewport.restyleSurfaces(k.look = surfaceLook(app, k), keptId(k));
    app.emit('kept-color', d);
  });
}

// ---------- names on the view ----------
function buildChips(app) {
  const box = h('div.orb-chips');
  $('#viewport-wrap').append(box);
  const chip = (dot, text, tip, close, extra = {}) => h('div.orb-chip', extra, dot, h('span', {}, text), h('button', { type: 'button', title: tip, 'aria-label': tip, onclick: close }, '✕'));
  function render(doc) {
    const d = app.active;
    if (doc && doc !== d) return;
    clear(box);
    if (!d) return;
    for (const k of keptOf(d)) {
      if (!onView(d, k)) continue;
      box.append(chip(colorWell(app, d, k), orbitalTitle(d, k), 'Remove this kept orbital', () => removeKept(app, d, (x) => x === k),
        k.problem ? { class: 'off', title: k.problem, onclick: (e) => { if (!e.target.closest('button, input')) refreshKept(app, d); } } : {}));
    }
    if (d.shownOrbital) box.append(chip(h('i.orb-chip-dot'), orbitalTitle(d, d.shownOrbital), 'Hide the orbital (or run “orbital off”)', () => app.emit('hide-orbital', d)));
  }
  for (const ev of ['orbitals-shown', 'kept-changed']) app.on(ev, render);
  // Another document on the view: its kept orbitals replace the last one's.
  let last = null;
  app.on('doc', () => {
    if (last !== app.active) { last = app.active; app.viewport.clearSurfaces('*'); if (last) { for (const s of last.surfaces) app.viewport.addSurfaces(s.meshes, s.look, s.tag); refreshKept(app, last); } }
    render();
  });
}

/** Esc: hides the orbital on show; false when there is none. */
export function hideShownOrbital(app) {
  const d = app.active;
  if (!d?.shownOrbital) return false;
  app.emit('hide-orbital', d);
  return true;
}

// ---------- console ----------
/** `orbital …` steps in the order they were typed (view.orbitalActions, Methods+OrbitalCommand.swift). */
async function runActions(app, d, actions) {
  const look = app.settings.orbitalLook;
  if (!d.cache.orbitals) d.cache.orbitals = await request('analysis.orbitals', { docId: d.docId }).catch(() => undefined);
  for (const a of actions) {
    if (app.active !== d) return;
    if (a.off) {
      app.pendingOrbital = null; app.emit('hide-orbital', d);
      if (d.cache.hiddenSurfaces?.some((s) => s.orbital)) { delete d.cache.hiddenSurfaces; d.cache.orbitalSel = null; }   // put away with its tab
    }
    else if (a.index != null) { app.pendingOrbital = a; app.emit('results-tab', 'orbitals'); app.emit('show-orbital', a); }
    else if (typeof a.localized === 'boolean') {
      const method = a.localized ? a.method || localization(d) || 'ibo' : null;
      setLocalization(app, d, method);
      app.emit('results-tab', 'orbitals'); app.emit('orbitals-localized', method);
    } else if (a.look) { setLookMode(look, a.look); app.saveSettingsSoon(); app.emit('orbital-look', look); }
    else if (a.iso != null || a.enclosed != null) {
      if (a.iso != null) { look.isovalue = a.iso; look.enclosed = null; } else look.enclosed = a.enclosed;
      app.saveSettingsSoon(); app.emit('orbital-look', look);
    } else if (a.keep === 'off') removeKept(app, d, () => true);
    else if (a.keep) {
      const s = d.shownOrbital, isShown = s && s.index === a.keep.index && s.spin === a.keep.spin;
      const o = isShown ? s : describeOrbital(d, a.keep);
      if (app.pendingOrbital?.index === a.keep.index) app.pendingOrbital = null;
      if (isShown) app.emit('hide-orbital', d);
      keepOrbital(app, d, o);
    } else if (a.path) app.emit('path-command', d, a.path);
  }
}

/** The orbital as the tab would draw it now: localised when it is occupied and localised orbitals are on. */
export function describeOrbital(d, { index, spin }) {
  const col = (d.cache.orbitals?.columns || []).find((c) => (c.spin === 'beta') === (spin === 'beta'));
  const lv = col?.levels.find((l) => l.orbitalIndices.includes(index));
  const occupied = lv ? (lv.isOccupied ?? lv.occupation > 0.01) : true;
  const method = localization(d), set = method && setOf(d, method, spin);
  const localized = !!method && (set ? index < set.orbitals.length : occupied);
  return { index, spin: spin === 'beta' ? 'beta' : 'alpha', localized, method: localized ? method : null, occupied };
}

/** What `command.execute` needs to know about the orbitals on the view. */
export function orbitalState(d) {
  const s = d.shownOrbital;
  return { ...(s ? { shownOrbital: { index: s.index, spin: s.spin, label: orbitalTitle(d, s) } } : {}), pathOrbitals: !!d.pathOrbitals };
}

// ---------- sessions (the macOS app's keys) ----------
const toRGBA = (hex) => { const n = parseInt(hex.slice(1), 16); return { r: (n >> 16 & 255) / 255, g: (n >> 8 & 255) / 255, b: (n & 255) / 255, a: 1 }; };
const fromRGBA = (c) => '#' + [c?.r, c?.g, c?.b].map((x) => Math.round(Math.max(0, Math.min(1, Number(x) || 0)) * 255).toString(16).padStart(2, '0')).join('');
const MAC_METHOD = { ibo: 'ibo', pm: 'pipekMezey' };

/** Kept orbitals and localisation for a saved session (followed path orbitals are not saved: they need their run). */
export function orbitalsView(d) {
  const kept = keptOf(d).filter((k) => k.track == null).map((k) => ({ index: k.index + 1, beta: k.spin === 'beta', localized: k.localized, color: toRGBA(k.color) }));
  const method = localization(d);
  return { ...(kept.length ? { keptOrbitals: kept } : {}), ...(method ? { localizedOrbitals: true, localizationMethod: MAC_METHOD[method] } : {}) };
}

export function restoreOrbitals(app, d, v) {
  if (!d || !v || typeof v !== 'object') return;
  const method = v.localizationMethod === 'pipekMezey' ? 'pm' : 'ibo';
  if (v.localizedOrbitals === true && d.summary.hasWavefunction) d.localization = method;
  if (!Array.isArray(v.keptOrbitals)) return;
  const count = d.summary.orbitalCount || 0;
  for (const k of v.keptOrbitals) {
    if (!k || k.track != null || !Number.isInteger(k.index) || k.index < 1 || (count > 0 && k.index > count)) continue;
    keptOf(d).push({ index: k.index - 1, spin: k.beta ? 'beta' : 'alpha', localized: !!k.localized, method: k.localized ? method : null, occupied: true, color: fromRGBA(k.color) });
  }
  if (!d.kept?.length) return;
  // Their names need the orbital list.
  request('analysis.orbitals', { docId: d.docId }).then((r) => { d.cache.orbitals ||= r; app.emit('kept-changed', d); }, () => {});
  if (app.active === d) changed(app, d);
}

/** The localised set of one spin, computed once. Resolves to the set or {error}; null when cancelled. */
export function loadLocalized(app, d, method, spin) {
  const sets = localizedSets(d), key = `${method}:${spin}`;
  return (sets[key] ||= requestWithProgress('analysis.localizedOrbitals', { docId: d.docId, spin, method },
    { label: `Localising orbitals (${method === 'pm' ? 'Pipek–Mezey' : 'intrinsic bond orbitals'})…`, app, onToken: (t) => { let s = locTokens.get(d); if (!s) locTokens.set(d, s = new Set()); s.add(t); } })
    .then((r) => (sets[key] = r), (e) => (sets[key] = e.code === 'cancelled' ? null : { error: e.message })));
}

/** Call once. */
export function installOrbitals(app) {
  buildChips(app);
  app.on('orbital-actions', (actions, d) => runActions(app, d, actions).catch((e) => toast(e.message, { kind: 'error' })));
  app.on('orbital-restyle', () => { if (app.active) restyleKept(app, app.active); });
  app.on('orbital-look', () => { const d = app.active; if (d?.kept?.length) { restyleKept(app, d); refreshKept(app, d); } });
  // Closed: nothing is computed for it any more. Restarted: the followed orbitals went with the engine.
  whenClosed(app, (d) => { const w = work.get(d); if (w) { w.gen++; if (w.token != null) api.cancel(w.token); } for (const t of locTokens.get(d) || []) api.cancel(t); });
  app.on('engine-restarted', () => { for (const d of app.docs) if (d.pathOrbitals) { d.pathOrbitals = null; removeKept(app, d, (k) => k.track != null); } });
  let t = 0;
  app.on('path-frame', (d) => { if (!d.kept?.some((k) => k.track != null)) return; clearTimeout(t); t = setTimeout(() => refreshKept(app, d), 120); });
}
const locTokens = new WeakMap(); // doc -> tokens of running localisations
