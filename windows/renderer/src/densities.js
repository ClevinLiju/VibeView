// Electron / spin density and excited-state pictures (macOS 7638c55 + 0f385af Results/DensityActions.swift,
// DensityControls.swift, UVVisView.swift).
//
// A density is drawn instead of an orbital: the ground-state electron density (optionally ESP-mapped) or spin
// density (Orbitals tab), or, for an excited state picked in the UV-Vis tab, the difference density, the hole and
// electron densities or the main natural transition orbitals. The engine builds them from the wavefunction and the
// orbital-pair amplitudes the Gaussian / ORCA output prints (analysis.densitySurface, analysis.excitedStates,
// analysis.excitedDensity; Methods+Density.swift) and caches the grids, so an isovalue change only re-runs marching
// cubes. Long grids show progress and Cancel in the status bar (activity.js via requestWithProgress).
//
// ELF and NCI (macOS 6dae04d, ρ/∇ρ/τ from analytic gradients; on Windows on the CPU in the engine,
// Methods+RealSpace.swift) are ground-state kinds too: the ELF isosurface (isovalue 0.5–0.98), and the NCI reduced-gradient
// surface s = isovalue (0.2–1.0) coloured per vertex by sign(λ₂)ρ (blue attractive, green van der Waals, red clash).
//
// Per document: d.density = {view, isovalue, info, busy} with view {kind: total|spin|esp|elf|nci} or
// {state (0-based), kind: difference|holeElectron|holeNTO|electronNTO}; the surfaces are entries of d.surfaces marked
// `density: true` with their own `colors`, drawn in the orbital look's display mode and opacity.
// Console: `density total|spin|esp|elf|nci|off [iso]`, `excited <n> [difference|hole|electron|nto|nto-electron|off] [iso]`
// arrive as the view change `density` (app.applyViewChange → 'density-command').
import { h, clear } from './dom.js';
import { request, requestWithProgress, api } from './api.js';
import { resultDefaults } from './result-defaults.js';
import { surfaceLook } from './orbital-look.js';
import { sliderValueField } from './slider-value.js';
import { buildExtremaList } from './esp-extrema.js';

/** Colours as on macOS: spin blue α excess / orange β excess; excitations green where density arrives, blue where it leaves. */
const COLORS = {
  total: { positive: '#598ceb', negative: '#598ceb' },
  spin: { positive: '#3373f2', negative: '#f29926' },
  difference: { positive: '#33b866', negative: '#386be8' },
  hole: { positive: '#386be8', negative: '#386be8' },
  electron: { positive: '#33b866', negative: '#33b866' },
  elf: { positive: '#40b89e', negative: '#40b89e' },
  nci: { positive: '#ffffff', negative: '#ffffff' }, // the mesh carries its own sign(λ₂)ρ colours
};

export const EXCITED_PICTURES = [
  { value: 'difference', label: 'Difference density', help: 'Excited minus ground-state density: green where the excitation adds density, blue where it removes it.' },
  { value: 'holeElectron', label: 'Hole and electron', help: 'Where the electron leaves (hole, blue) and where it goes (electron, green).' },
  { value: 'holeNTO', label: 'Hole NTO', help: 'The main natural transition orbital the electron leaves; its share of the excitation is shown.' },
  { value: 'electronNTO', label: 'Electron NTO', help: 'The main natural transition orbital the electron moves into.' },
];

const GROUND = { total: 'Electron density', esp: 'ESP-mapped density', spin: 'Spin density', elf: 'ELF', nci: 'NCI' };

/** ELF and NCI isovalues are not densities: linear sliders over their own ranges (macOS DensityView.isovalueRange). */
const LINEAR_RANGE = { elf: [0.5, 0.98], nci: [0.2, 1.0] };

export function densityTitle(view) {
  if (!view) return '';
  if (view.state != null) return `S${view.state + 1} ${(EXCITED_PICTURES.find((p) => p.value === view.kind)?.label || view.kind).toLowerCase()}`;
  return GROUND[view.kind] || 'Density';
}

function defaultIsovalue(app, view) {
  const rd = resultDefaults(app);
  if (view.state != null) return view.kind === 'holeNTO' || view.kind === 'electronNTO' ? rd.ntoIso : rd.excitedIso;
  if (view.kind === 'elf') return 0.8;
  if (view.kind === 'nci') return 0.5;
  return view.kind === 'spin' ? rd.spinIso : view.kind === 'esp' ? rd.espIso : rd.totalIso;
}

const sameView = (a, b) => !!a && !!b && a.kind === b.kind && (a.state ?? null) === (b.state ?? null);
const isExcited = (view) => view?.state != null;

/** Re-adds the document's surfaces in the current look (after a look change or when its density changed). */
function redraw(app, d) {
  if (app.active !== d) return;
  app.viewport.clearSurfaces();
  for (const s of d.surfaces) { if (s.density) s.look = surfaceLook(app, s); app.viewport.addSurfaces(s.meshes, s.look, s.tag); }
}

/** Runs `fn(d)` for every document that is closed (its running computations can stop). */
export function whenClosed(app, fn) {
  let open = new Set(app.docs || []);
  app.on('docs', (docs) => {
    const now = new Set(docs);
    for (const d of open) if (!now.has(d)) fn(d);
    open = now;
  });
}

const pending = new WeakMap(); // doc -> {seq, token}
let seqCounter = 0;

/** Stops a density computation of `d` that is still running (an orbital is about to be drawn instead). */
export function cancelDensity(app, d) {
  const p = pending.get(d);
  if (p) { pending.delete(d); if (p.token != null) api.cancel(p.token); }
  if (d.density) { d.density = null; app.emit('density-changed', d); }
}

/** Takes the density surfaces off the document and the view. */
export function hideDensity(app, d) {
  cancelDensity(app, d);
  if (d.surfaces.some((s) => s.density)) { d.surfaces = d.surfaces.filter((s) => !s.density); redraw(app, d); }
  if (d.cache.hiddenSurfaces?.some((s) => s.density)) delete d.cache.hiddenSurfaces;
}

/**
 * Draws `view` for document `d` (null hides the density). `isovalue` defaults to the current one when the same
 * picture is redrawn, else to Settings ▸ Results. Resolves to the engine result, or null (hidden, superseded, failed).
 */
export async function showDensity(app, d, view, { isovalue } = {}) {
  if (!d) return null;
  if (!view) { hideDensity(app, d); return null; }
  const prev = d.density;
  const iso = Number(isovalue) > 0 ? Number(isovalue) : sameView(prev?.view, view) ? prev.isovalue : defaultIsovalue(app, view);
  const old = pending.get(d);
  if (old?.token != null) api.cancel(old.token);
  const mine = { seq: ++seqCounter, token: null };
  pending.set(d, mine);
  const title = densityTitle(view);
  const drawn = prev?.busy ? prev.drawn : prev?.failed ? null : prev;   // the picture still on the view
  d.density = { view, isovalue: iso, info: `Computing ${title.toLowerCase()}…`, busy: true, drawn };
  app.emit('density-changed', d);
  const look = app.settings.orbitalLook;
  const quality = look.quality || 'normal';
  const method = isExcited(view) ? 'analysis.excitedDensity' : 'analysis.densitySurface';
  const params = isExcited(view)
    ? { docId: d.docId, state: view.state, kind: view.kind, isovalue: iso, quality }
    : { docId: d.docId, kind: view.kind === 'esp' ? 'total' : view.kind, esp: view.kind === 'esp', isovalue: iso, quality };
  let res;
  try {
    res = await requestWithProgress(method, params, { label: `Computing the ${title.toLowerCase()} (${quality} grid)…`, app, onToken: (t) => { mine.token = t; } });
  } catch (e) {
    if (pending.get(d) !== mine) return null;
    pending.delete(d);
    if (e.code === 'cancelled') { d.density = d.surfaces.some((s) => s.density) ? drawn : null; app.emit('density-changed', d); return null; }
    // As on macOS: the picture goes and the reason takes its place.
    if (d.surfaces.some((s) => s.density)) { d.surfaces = d.surfaces.filter((s) => !s.density); redraw(app, d); }
    d.density = { view, isovalue: iso, info: e.message, failed: true };
    app.emit('density-changed', d);
    return null;
  }
  if (pending.get(d) !== mine) return null;
  pending.delete(d);
  // An orbital (or another density) on show gives way, as on macOS where picking a density hides the orbital.
  app.emit('density-shown', d);
  let entries;
  if (isExcited(view)) {
    entries = (res.surfaces || []).map((s) => ({
      meshes: s.meshes, tag: `density:${s.role}`, density: true,
      occupied: s.role !== 'electronNTO', colors: COLORS[s.role] || null,
    }));
  } else {
    entries = [{ meshes: res.meshes, tag: `density:${view.kind}`, density: true, occupied: true, colors: COLORS[view.kind === 'esp' ? 'total' : view.kind] || COLORS.total }];
  }
  for (const s of entries) s.look = surfaceLook(app, s);
  d.surfaces = entries; // replaces an orbital or an older density
  delete d.cache.hiddenSurfaces;
  redraw(app, d);
  // As on macOS: a large surface (electron density, ESP) newly picked refits the view once it is drawn.
  if (app.active === d && !isExcited(view) && (view.kind === 'total' || view.kind === 'esp') && !sameView(prev?.view, view)) app.viewport.fit();
  d.density = { view, isovalue: iso, info: res.info || `${title} at ${iso}`, result: res };
  app.emit('density-changed', d);
  return res;
}

/** The density surfaces the Orbitals tab put away when it was left come back (the UV-Vis tab shows its picture). */
export function restoreDensity(app, d) {
  const hid = d.cache.hiddenSurfaces;
  if (!d.surfaces.length && hid?.length && hid.every((s) => s.density) && d.density) {
    d.surfaces = hid; delete d.cache.hiddenSurfaces; redraw(app, d);
  }
}

/**
 * Isovalue slider for the density on show; redraws on release. Densities: log-scaled 0.0002 … 0.1 a.u.; ELF and NCI:
 * linear over their own ranges (NCI's isovalue is the reduced gradient s).
 */
function isovalueRow(app, d) {
  const kind = isExcited(d.density?.view) ? null : d.density?.view?.kind;
  const lin = LINEAR_RANGE[kind];
  const lo = lin ? lin[0] : 0.0002, hi = lin ? lin[1] : 0.1;
  const toPos = lin ? (v) => (Math.min(Math.max(v, lo), hi) - lo) / (hi - lo) : (v) => Math.log(Math.max(v, lo) / lo) / Math.log(hi / lo);
  const fromPos = lin ? (t) => lo + t * (hi - lo) : (t) => lo * Math.pow(hi / lo, t);
  const cur = d.density?.isovalue || 0.02;
  const apply = (v) => { if (d.density) showDensity(app, d, d.density.view, { isovalue: v }); };
  // Typed values reach further than the slider: small densities need isovalues below its end.
  const val = sliderValueField({ value: cur, min: lin ? lo : 0.00001, max: lin ? hi : 1, digits: lin ? 3 : (v) => (v < 0.001 ? 5 : 4),
    label: kind === 'nci' ? 'Reduced gradient' : 'Isovalue', width: 62, commit: (v) => { range.value = toPos(v); apply(v); } });
  const title = kind === 'nci' ? 'Reduced density gradient s: larger values draw bigger interaction surfaces'
    : kind === 'elf' ? 'ELF value (0–1): higher values keep only the most localised pairs (bonds, lone pairs, cores)'
      : 'Isovalue (a.u.): smaller values draw a bigger, softer surface';
  const range = h('input', { type: 'range', min: 0, max: 1, step: 0.001, value: toPos(cur), title });
  range.addEventListener('input', () => { val.show(fromPos(Number(range.value))); });
  range.addEventListener('change', () => apply(Number(fromPos(Number(range.value)).toPrecision(3))));
  return h('div.row.dens-iso', {}, h('label', { style: { width: '64px', flex: 'none' } }, kind === 'nci' ? 's' : 'Isovalue'), h('div.grow', {}, range), val);
}

/** Density info for a document (spin, states): analysis.excitedStates, cached on the document. */
export async function densityOptions(d) {
  if (d.cache.excited) return d.cache.excited;
  try { d.cache.excited = await request('analysis.excitedStates', { docId: d.docId }); } catch { d.cache.excited = { hasWavefunction: !!d.summary?.hasWavefunction, hasSpin: false, states: [] }; }
  return d.cache.excited;
}

/** Orbitals tab: "Density: None | Electron density | ESP-mapped density | Spin density", isovalue and summary. */
export function buildDensityRow(app, d) {
  const root = h('div.dens-row');
  const hasWF = !!d.summary?.hasWavefunction;
  let hasSpin = d.summary?.multiplicity > 1 || !!d.summary?.isUnrestricted;
  function render() {
    clear(root);
    const view = d.density?.view;
    const ground = view && !isExcited(view) ? view.kind : '';
    const opts = [['', 'None'], ['total', 'Electron density'], ['esp', 'ESP on the density'], ...(hasSpin ? [['spin', 'Spin density']] : []),
      ['-', '──────────'], ['elf', 'ELF (bonds and lone pairs)'], ['nci', 'NCI (non-covalent interactions)']];
    const sel = h('select', {
      disabled: !hasWF,
      title: hasWF ? 'Draw the total electron density, the density coloured by the electrostatic potential (red negative, blue positive), the spin density (α − β: blue α excess, orange β excess) of an open-shell structure, the electron localisation function (ELF), or non-covalent interactions (NCI: blue hydrogen bonds, green van der Waals, red steric clashes)'
        : 'Needs the .fchk or Molden file of the calculation',
      onchange: () => showDensity(app, d, sel.value ? { kind: sel.value } : null),
    }, opts.map(([v, l]) => h('option', { value: v, selected: v === ground, disabled: v === '-' }, l)));
    root.append(h('div.row', {}, h('label', { style: { width: '64px', flex: 'none' } }, 'Density'), sel));
    if (ground) {
      root.append(isovalueRow(app, d));
      if (d.density.info) root.append(h('div.dens-info.selectable', {}, d.density.info));
    }
    if (ground === 'esp' || d.espExtrema) root.append(buildExtremaList(app, d));
  }
  render();
  if (hasWF) densityOptions(d).then((o) => { if (o.hasSpin !== hasSpin) { hasSpin = !!o.hasSpin; render(); } });
  const offs = ['density-changed', 'esp-extrema'].map((ev) => app.on(ev, (doc) => { if (doc === d) render(); }));
  root.dispose = () => { for (const f of offs) f(); };
  return root;
}

/** HOMO-relative orbital names come from the engine ("HOMO → LUMO"); shares are of the printed amplitudes. */
function stateHeader(s) {
  return h('div.dens-state-head', {},
    h('b', {}, `S${s.index + 1}`),
    h('span.dim', {}, ` ${s.energyEV.toFixed(3)} eV · ${s.wavelengthNM.toFixed(1)} nm · f = ${s.oscillatorStrength.toFixed(4)}`));
}

/**
 * UV-Vis tab: the selected state's main orbital pairs and a picture picker (difference density, hole and electron,
 * hole / electron NTO) with its isovalue and summary. Returns {el, select(index), dispose()}.
 */
export function buildExcitedPanel(app, d) {
  const el = h('div.pane.fixed.dens-excited', { style: { width: '270px' } });
  let selected = isExcited(d.density?.view) ? d.density.view.state : null;
  let opts = null;
  restoreDensity(app, d);
  function render() {
    clear(el);
    if (!opts) { el.append(h('div.dim', {}, 'Loading…')); return; }
    const s = selected != null ? opts.states[selected] : null;
    if (!s) { el.append(h('div.dim.dens-hint', {}, 'Pick a state in the table or the spectrum to see where its electron goes.')); return; }
    el.append(stateHeader(s));
    const amps = s.amplitudes || [];
    for (const a of amps.slice(0, 3)) el.append(h('div.dens-amp', {}, h('span', {}, a.label), h('span.num', {}, `${Math.round(a.share * 100)}%`)));
    const view = d.density?.view;
    const current = isExcited(view) && view.state === selected ? view.kind : '';
    const pic = h('select', {
      disabled: !s.canDraw,
      title: EXCITED_PICTURES.find((p) => p.value === current)?.help || 'Draw where the electron goes in this excitation',
      onchange: () => showDensity(app, d, pic.value ? { state: selected, kind: pic.value } : null),
    }, [h('option', { value: '', selected: !current }, 'No picture'), ...EXCITED_PICTURES.map((p) => h('option', { value: p.value, selected: p.value === current }, p.label))]);
    el.append(h('div.row', { style: { marginTop: '6px' } }, pic));
    if (!s.canDraw && s.reason) el.append(h('div.dim.dens-hint', {}, s.reason));
    if (current) {
      el.append(isovalueRow(app, d));
      if (d.density.info) el.append(h('div.dens-info.selectable', {}, d.density.info));
      const help = EXCITED_PICTURES.find((p) => p.value === current)?.help;
      if (help) el.append(h('div.dim.dens-hint', {}, help));
    }
  }
  render();
  densityOptions(d).then((o) => { opts = o; render(); });
  const off = app.on('density-changed', (doc) => { if (doc === d) render(); });
  return {
    el,
    /** A state picked in the table or chart; a picture on show follows the selected state (as on macOS). */
    select(i) {
      if (i == null || i === selected) return;
      selected = i;
      const view = d.density?.view;
      if (isExcited(view) && view.state !== i) showDensity(app, d, { state: i, kind: view.kind });
      render();
    },
    get selected() { return selected; },
    dispose() { off(); },
  };
}

/** Console `density …` / `excited …` (view change `density`) and look changes made elsewhere. Call once. */
export function installDensityCommands(app) {
  whenClosed(app, (d) => cancelDensity(app, d));
  app.on('density-command', (v) => {
    const d = app.active;
    if (!d || !v) return;
    if (v.off) { hideDensity(app, d); return; }
    if (v.state != null) {
      app.emit('results-tab', 'uvvis');
      app.emit('excited-state-select', v.state);
      showDensity(app, d, { state: v.state, kind: v.kind || 'difference' }, { isovalue: v.isovalue });
      return;
    }
    showDensity(app, d, { kind: v.kind || 'total' }, { isovalue: v.isovalue });
  });
  // Settings ▸ Results or the Orbitals tab changed the display mode / opacity: densities follow.
  app.on('orbital-look', () => { const d = app.active; if (d?.surfaces.some((s) => s.density)) redraw(app, d); });
}
