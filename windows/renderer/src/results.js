// Results panel: Summary, Orbitals, Vibrations (+ IR/Raman), UV-Vis and Trajectory tabs.
import { h, $, clear, segmented, select, decodeF32, fmt, toast, modal, liveInput } from './dom.js';
import { request, api, requestWithProgress, copyText } from './api.js';
import { XYChart, LevelDiagram } from './chart.js';
import { cssColour } from './colour-palette.js';
import { measuredControls } from './experimental-spectrum.js';
import { ICONS } from './icons.js';
import { hasResultData } from './shell.js';
import { buildZMatrixTab } from './zmatrix.js';
import { sendFormchkPath, prompt } from './dialogs.js';
import { openCalcSetup } from './calc-setup.js';
import { findMethod, findBasis } from './calc-catalog.js';
import { buildChargesSummary } from './charges.js';
import { buildWavefunctionPane } from './wavefunction.js';
import { buildMDTab } from './md.js';
import { buildNMRTab, installNMRCommands } from './nmr.js';
import { buildDipoleRow, installDipole } from './dipole-layer.js';
import { installESPExtrema } from './esp-extrema.js';
import { buildDOS } from './dos.js';
import { buildVolumeRow, installCubes } from './cubes.js';
import { findPeaks, peakControls, peakSettings } from './peak-labels.js';
import { installClipPlane } from './clip-plane.js';
import { ensembleControls, requestAveraged, thermoSettings, thermoParams } from './spectra-ensemble.js';
import { chartExportButton } from './chart-export.js';
import { buildDensityRow, buildExcitedPanel, cancelDensity, hideDensity, installDensityCommands } from './densities.js';
import { ORBITAL_MODES } from './result-defaults.js';
import { sliderValueField } from './slider-value.js';
import { surfaceLook, surfaceParams, setLookMode, GLASS_OPACITY, ENCLOSED, GLASS_ENCLOSED } from './orbital-look.js';
import { installOrbitals, setShown, setLocalization, localization, localizedSets, loadLocalized, keptOf, keptId, isKept, keepOrbital, removeKept, refreshKept, colorWell, orbitalTitle, describeOrbital } from './orbitals.js';
import { buildPathStrip, installPathOrbitals } from './orbital-path.js';

const HARTREE_EV = 27.211386;

export function buildResults(app) {
  const root = $('#results');
  const tabsEl = h('div.tabs');
  const body = h('div.tab-body');
  root.append(tabsEl, body);
  const state = { tab: 'summary' };
  installOrbitals(app); // names on the view, kept orbitals, console `orbital` (orbitals.js)
  installPathOrbitals(app); // orbitals along an IRC or scan (orbital-path.js)
  installDensityCommands(app); // console `density` / `excited` (densities.js)
  installNMRCommands(app); // console `nmr`, δ labels per document (nmr.js)
  installDipole(app); // console `dipole` (dipole-layer.js)
  installESPExtrema(app); // console `esp extrema` (esp-extrema.js)
  installCubes(app); // console `cube` (cubes.js)
  installClipPlane(app); // console `clip` (clip-plane.js)
  const tabs = [
    { id: 'md', label: 'MD', show: (d) => !!d.md, build: buildMDTab }, // MD trajectory on the structure (md.js)
    { id: 'summary', label: 'Summary', show: (d) => hasResultData(d), build: buildSummary },
    { id: 'orbitals', label: 'Orbitals', show: (d) => d.summary.orbitalCount > 0 || d.summary.hasWavefunction || (d.summary.volumeNames || []).length > 0, build: buildOrbitals },
    { id: 'vibrations', label: 'Vibrations', show: (d) => d.summary.modeCount > 0, build: buildVibrations },
    { id: 'uvvis', label: 'UV-Vis', show: (d) => d.summary.excitedStateCount > 0, build: buildUVVis },
    { id: 'nmr', label: 'NMR', show: (d) => d.summary.nmrNucleusCount > 0, build: buildNMRTab }, // nmr.js
    { id: 'trajectory', label: 'Trajectory', show: (d) => d.summary.frameCount > 1 || d.summary.profilePointCount > 1, build: buildTrajectory },
    { id: 'zmatrix', label: 'Coordinates', show: (d) => true, build: buildZMatrixTab }, // zmatrix.js
  ];
  let current = null; let builtFor = null;
  const seen = new Set(); // documents the panel has shown (a calculation output first opens on Summary)
  const render = () => {
    const d = app.active;
    clear(tabsEl);
    if (!d || !(hasResultData(d) || app.zmatrixOpen || d.md)) { clear(body); current?.dispose?.(); current = null; builtFor = null; return; }
    const visible = tabs.filter((t) => t.show(d));
    const frames = d.summary.frameCount || 1;
    const isCalcOutput = !!d.summary.program && d.summary.format !== 'pdb';
    // An opened calculation output shows the Results panel on its Summary tab (also when the panel was hidden);
    // the "Play" button next to the tabs reaches an optimization's Trajectory tab from anywhere.
    if (!seen.has(d.docId)) {
      seen.add(d.docId);
      if (isCalcOutput && visible.some((t) => t.id === 'summary')) {
        // An output with NMR shieldings opens on its NMR tab (macOS EditorModel).
        state.tab = d.summary.nmrNucleusCount > 0 && visible.some((t) => t.id === 'nmr') ? 'nmr' : 'summary';
        if (!app.settings.panels.results) { app.settings.panels.results = true; queueMicrotask(() => app.emit('panels')); }
      }
    }
    if (!visible.some((t) => t.id === state.tab)) state.tab = visible[0].id;
    // macOS: a centred segmented control; the Play button and the close button sit at the right.
    const seg = h('div.seg-tabs', { role: 'tablist' }, visible.map((t) => h('button.tab' + (t.id === state.tab ? '.on' : ''), { role: 'tab', 'aria-selected': String(t.id === state.tab), onclick: () => { state.tab = t.id; render(); } }, t.label)));
    const side = h('div.tabs-side.right');
    tabsEl.append(h('div.tabs-side'), seg, side);
    if (frames > 1) {
      const what = isCalcOutput ? 'optimization' : d.summary.format === 'pdb' ? 'models' : 'frames';
      side.append(h('button.btn.small' + (state.tab === 'trajectory' ? '' : '.primary'), {
        style: { marginRight: '6px', display: 'inline-flex', alignItems: 'center', gap: '4px' },
        title: `Animate the ${frames} ${isCalcOutput ? 'optimisation steps' : what} in the 3D view (Trajectory tab)`,
        onclick: () => {
          const st = d.cache.traj || (d.cache.traj = {});
          st.autoplay = true;
          if (state.tab === 'trajectory') { builtFor = null; } else state.tab = 'trajectory';
          render();
        },
      }, h('span', { innerHTML: ICONS.play.replace('<svg ', '<svg width="12" height="12" '), style: { display: 'inline-flex' } }), `Play ${what} (${frames})`));
    }
    side.append(h('button.icon-btn', { title: 'Hide results (Ctrl+Alt+R)', innerHTML: '&#x2715;', onclick: () => app.command('panel.results') }));
    const s = d.summary;
    const key = `${d.docId}:${state.tab}:${s.modeCount}:${s.orbitalCount}:${s.frameCount}:${s.excitedStateCount}:${s.profilePointCount || 0}:${s.atomCount}:${!!s.hasWavefunction}:${!!s.formchkPending}:${d.md ? d.md.info.path : ''}`;
    if (builtFor === key) return;
    current?.dispose?.();
    clear(body);
    builtFor = key;
    current = visible.find((t) => t.id === state.tab).build(app, d, body) || null;
    // Draggable dividers between the tab's panes (widths remembered per tab; Orbitals wide/normal apart).
    installPaneSplitters(body, () => state.tab + (state.tab === 'orbitals' && app.settings.orbitalLook?.wide ? ':wide' : ''));
  };
  app.on('doc', () => render());
  app.on('engine-restarted', () => { builtFor = null; render(); });
  app.on('results-tab', (req) => {
    // "trajectory:play" (Play button, smoke tests via VIBEVIEW_SMOKE_TAB) opens the Trajectory tab and starts playback.
    // Smoke tests: "orbitals>summary" switches to the second tab once the first orbital surface is drawn;
    // "vibrations:3" animates mode 3 (0-based).
    const [first, next] = String(req).split('>');
    if (next) app.smokeNextTab = next;
    const [id, arg] = first.split(':');
    if (id === 'vibrations' && arg != null && /^\d+$/.test(arg)) app.pendingMode = Number(arg);
    if (id === 'zmatrix') app.zmatrixOpen = true;
    // "vibrations:vcd", "uvvis:ecd": the kind of spectrum; "+mean" also averages the open conformers, "+panel" shows the list.
    const spec = /^(ir|raman|vcd|uvvis|ecd)?(\+mean)?(\+panel)?$/.exec(arg || '');
    if (arg && spec && app.active) {
      if (id === 'vibrations' && spec[1]) app.active.cache.vibKind = spec[1];
      if (id === 'uvvis' && spec[1]) app.active.cache.uvKind = spec[1];
      if (spec[2]) (app.ensemble ||= { basis: 'auto', left: new Set() }).on = true;
      if (spec[3]) setTimeout(() => document.querySelector('.ensemble-button')?.click(), 700);
    }
    if (id === 'trajectory' && arg === 'play' && app.active) (app.active.cache.traj || (app.active.cache.traj = {})).autoplay = true;
    if (id === 'orbitals' && (arg === 'wide' || arg === 'normal')) app.settings.orbitalLook.wide = arg === 'wide'; // smoke: orbitals:wide
    state.tab = id; builtFor = null; app.settings.panels.results = true; app.emit('panels'); render();
  });
  app.on('molecule', () => current?.onMolecule?.());
  installFormchkStatus(app, () => { builtFor = null; render(); });
  app.on('results-changed', () => { builtFor = null; render(); });
  render();
}

// ---------- Resizable panes ----------
// Every tab lays its panes out side by side in .tab-body. A divider between two panes sizes one of them: the
// fixed-width pane of the pair, otherwise the left one; the other pane takes the rest. Double-click resets.
const PANE_SIZES_KEY = 'vibeview.results.paneWidths';
const PANE_MIN = 140;
function loadPaneSizes() {
  try { const s = JSON.parse(localStorage.getItem(PANE_SIZES_KEY) || '{}'); return s && typeof s === 'object' ? s : {}; } catch { return {}; }
}
function savePaneSizes(s) { try { localStorage.setItem(PANE_SIZES_KEY, JSON.stringify(s)); } catch { /* storage off */ } }
function installPaneSplitters(body, keyFn) {
  const panes = [...body.children].filter((c) => c.classList.contains('pane'));
  if (panes.length < 2) { body.reapplyPanes = null; return; }
  const pairs = [];
  for (let i = 0; i < panes.length - 1; i++) {
    const a = panes[i], b = panes[i + 1];
    const sizeLeft = a.classList.contains('fixed') || !b.classList.contains('fixed');
    pairs.push({ target: sizeLeft ? a : b, partner: sizeLeft ? b : a, sign: sizeLeft ? 1 : -1, after: a });
  }
  const defaults = new Map(pairs.map((p) => [p.target, { flex: p.target.style.flex, width: p.target.style.width, minWidth: p.target.style.minWidth }]));
  const setWidth = (el, w) => {
    if (w == null) { Object.assign(el.style, defaults.get(el)); return; }
    el.style.flex = `0 1 ${w}px`; el.style.width = `${w}px`; el.style.minWidth = `${Math.min(w, PANE_MIN)}px`;
  };
  const apply = () => {
    const saved = loadPaneSizes()[keyFn()] || [];
    pairs.forEach((p, i) => setWidth(p.target, Number.isFinite(saved[i]) ? saved[i] : null));
  };
  const store = (i, w) => {
    const all = loadPaneSizes(); const k = keyFn();
    const arr = Array.isArray(all[k]) ? all[k] : [];
    arr[i] = w; while (arr.length && arr[arr.length - 1] == null) arr.pop();
    if (arr.length) all[k] = arr; else delete all[k];
    savePaneSizes(all);
  };
  pairs.forEach((p, i) => {
    const sp = h('div.pane-split', { title: 'Drag to resize · double-click to reset' });
    p.after.after(sp);
    sp.addEventListener('pointerdown', (e) => {
      if (e.button !== 0) return;
      e.preventDefault();
      try { sp.setPointerCapture(e.pointerId); } catch { /* synthetic event */ }
      sp.classList.add('dragging'); document.body.classList.add('pane-resizing');
      const start = p.target.getBoundingClientRect().width, room = start + p.partner.getBoundingClientRect().width;
      const x0 = e.clientX; let w = start;
      const move = (ev) => {
        w = Math.round(Math.max(PANE_MIN, Math.min(room - PANE_MIN, start + p.sign * (ev.clientX - x0))));
        setWidth(p.target, w);
      };
      const up = () => {
        sp.classList.remove('dragging'); document.body.classList.remove('pane-resizing');
        sp.removeEventListener('pointermove', move); sp.removeEventListener('pointerup', up); sp.removeEventListener('pointercancel', up);
        if (w !== start) store(i, w);
      };
      sp.addEventListener('pointermove', move); sp.addEventListener('pointerup', up); sp.addEventListener('pointercancel', up);
    });
    sp.addEventListener('dblclick', () => { setWidth(p.target, null); store(i, null); });
  });
  body.reapplyPanes = apply;
  apply();
}

// ---------- Gaussian checkpoints: automatic formchk (engine Formchk.swift) ----------
const fileOf = (p) => String(p || '').split(/[\\/]/).pop();
/**
 * Shows the automatic .chk → .fchk conversion: `doc.wavefunction` (background formchk after opening a Gaussian log)
 * updates the document and the Results panel; `job.finished` of a Gaussian job reports `fchk` / `formchkError`.
 */
function installFormchkStatus(app, rerender) {
  // engine-info arrives at startup and after an engine restart (which forgets the path)
  app.on('engine-info', () => sendFormchkPath(app, { force: !!app.settings.programPaths?.formchk }));
  if (app.engineInfo) sendFormchkPath(app);
  api.onEvent((name, p) => {
    if (name === 'doc.wavefunction') {
      const d = app.docs.find((x) => x.docId === p.docId);
      if (!d) return;
      if (p.summary) d.summary = p.summary;
      else d.summary = { ...d.summary, formchkPending: false };
      delete d.cache.orbitals; delete d.cache.result;
      if (d === app.active) rerender();
      if (p.ok) {
        app.status(`Orbitals ready: ${fileOf(p.fchk)} (made by formchk)`);
        toast(`${d.name}: formchk made ${fileOf(p.fchk)}. Orbital surfaces are available.`, { kind: 'ok',
          action: { label: 'Show orbitals', run: () => { if (app.active !== d) app.activate(d); app.emit('results-tab', 'orbitals'); } } });
      } else if (p.errorCode !== 'cancelled' && p.errorCode !== 'other_calculation') {   // a checkpoint of another calculation: the Orbitals tab says so
        toast(`${d.name}: automatic formchk failed: ${p.error || 'unknown error'}`, { kind: 'error', timeout: 0 });
      }
    } else if (name === 'job.finished' && ('fchk' in p || 'formchkError' in p) && (p.fchk || p.formchkError)) {
      const j = app.ensureJob(p.jobId);
      j.formchk = { fchk: p.fchk || null, error: p.formchkError || null };
      j.lines.push({ jobId: p.jobId, stream: p.formchkError ? 'stderr' : 'stdout', file: null,
        line: p.formchkError ? `formchk: ${p.formchkError}` : `formchk: wrote ${p.fchk}` });
      app.emit('job-log', j, j.lines[j.lines.length - 1]);
      if (p.formchkError && !p.cancelled) {
        toast(`formchk: ${p.formchkError}`, { kind: 'warn', timeout: 0, action: { label: 'Show log', run: () => app.command('calc.jobs', p.jobId) } });
      }
    }
  });
}

// ---------- Summary ----------
function buildSummary(app, d, body) {
  const left = h('div.pane');
  const right = h('div.pane');
  body.append(left, right);
  const wfn = d.summary.hasWavefunction ? buildWavefunctionPane(app, d) : null; // Summary ▸ Wavefunction (wavefunction.js)
  if (wfn) right.append(wfn.el);
  left.append(h('div.empty', {}, 'Loading…'));
  (async () => {
    let r;
    try { r = d.cache.result || (d.cache.result = await request('doc.result', { docId: d.docId })); } catch (e) { clear(left).append(h('div.empty', {}, e.message)); return; }
    clear(left);
    const kv = h('div.kv.selectable');
    const s = d.summary;
    const rows = [
      ['File', d.path || '–'], ['Program', s.program || r.program || '–'], ['Format', s.format || '–'],
      ['Level of theory', r.info?.levelOfTheory || '–'],
      ['Termination', r.normalTermination ? 'normal' : s.program || r.program ? 'not normal' : '–'],   // a structure file ran nothing
    ];
    if (s.formchkPending) rows.push(['Checkpoint', 'converting .chk to .fchk with formchk…']);
    else { const fc = (s.companions || []).find((c) => /\.fchk?$/i.test(c.fileName || '') && c.used); if (fc && /formchk/.test(fc.note || '')) rows.push(['Checkpoint', `${fc.fileName} (made by formchk)`]); }
    const e = r.energies || [];
    if (e.length) rows.push(['Final energy', `${e[e.length - 1].toFixed(8)} Eh  (${(e[e.length - 1] * HARTREE_EV).toFixed(4)} eV)`]);
    if (e.length > 1) rows.push(['Energy steps', String(e.length)]);
    if (r.dipole) rows.push(['Dipole', `${Math.hypot(...r.dipole).toFixed(4)} D  (${r.dipole.map((x) => x.toFixed(3)).join(', ')})`]);
    for (const row of r.info?.rows || []) rows.push([row.label, row.value]);
    for (const [k, v] of rows) kv.append(h('span.k', {}, k), h('span.v', { title: String(v) }, String(v)));
    left.append(h('h3', { class: 'sub' }, ''), kv);
    if (r.dipole || s.hasWavefunction) left.append(buildDipoleRow(app, d));
    if (r.routeSection) left.append(h('pre.preview', {}, r.routeSection));
    const comp = s.companions || [];
    if (comp.length) {
      left.append(h('div', { style: { marginTop: '10px', fontWeight: 600, fontSize: '12px' } }, 'Companion files'));
      const t = h('table.list', {}, h('tr', {}, h('th', {}, 'File'), h('th', {}, 'Role'), h('th', {}, 'Used'), h('th', {}, 'Note')));
      for (const c of comp) t.append(h('tr', {}, h('td', {}, c.fileName), h('td', {}, c.role), h('td', {}, c.used ? 'yes' : 'no'), h('td', {}, c.note || '')));
      left.append(t);
    }
    // atomic charges by scheme (charges.js)
    const chargeRow = buildChargesSummary(app, d);
    if (chargeRow) right.append(chargeRow);
    // thermochemistry
    if (s.modeCount > 0) {
      const set = thermoSettings(app);   // kept for the session; conformer averages of spectra use them too
      const T = h('input', { type: 'number', value: set.temperature, step: 1, style: { width: '80px' } });
      const P = h('input', { type: 'number', value: set.pressure, step: 0.1, style: { width: '64px' } });
      const sc = h('input', { type: 'number', value: set.frequencyScale, step: 0.001, style: { width: '64px' } });
      const q = h('input', { type: 'checkbox', checked: set.quasiRRHO });
      const std = h('select', {}, h('option', { value: 'gas', selected: set.standard === 'gas' }, 'gas, at p'), h('option', { value: '1M', selected: set.standard === '1M' }, '1 mol/L'));
      const out = h('div');
      let seq = 0;
      const run = async () => {
        const my = ++seq;
        P.disabled = std.value === '1M';
        Object.assign(set, { temperature: Number(T.value), pressure: Number(P.value), standard: std.value, frequencyScale: Number(sc.value), quasiRRHO: q.checked });
        const params = thermoParams(app);
        try {
          const t = await request('analysis.thermo', { docId: d.docId, ...params });
          const peers = await conformerTable(app, d, params);
          if (my !== seq) return;
          const tbl = h('table.list', {}, h('tr', {}, h('th', {}, 'Quantity'), h('th.num', {}, 'Hartree'), h('th.num', {}, 'kcal/mol')));
          for (const row of t.rows || []) tbl.append(h('tr', {}, h('td', {}, row.label), h('td.num', {}, row.hartree != null ? row.hartree.toFixed(6) : '–'), h('td.num', {}, row.kcal != null ? row.kcal.toFixed(2) : '–')));
          clear(out).append(tbl);
          if (t.frequenciesUsed < s.modeCount) out.append(h('div', { style: { fontSize: '12px', color: 'var(--text-2)', marginTop: '4px' } }, `${s.modeCount - t.frequenciesUsed} imaginary mode(s) left out.`));
          if (d.molecule.atoms.some((a) => a.isotope)) out.append(h('div', { style: { fontSize: '12px', color: 'var(--text-2)', marginTop: '4px' } }, 'The stated isotopes are not applied: the frequencies are the file’s, and the masses here are those of the natural elements.'));
          if (peers) out.append(peers);
        } catch (e) { if (my === seq) clear(out).append(h('div.errors', {}, e.message)); }
      };
      for (const i of [T, P, sc, q, std]) i.addEventListener('change', run);
      right.append(h('div', { style: { fontWeight: 600, fontSize: '12px', margin: '8px 0 4px' } }, 'Thermochemistry'),
        h('div.row', {}, h('label', {}, 'T (K)'), T, h('label', {}, 'p (atm)'), P, h('label', {}, 'Freq. scale'), sc),
        h('div.row', {}, h('label', {}, 'Standard state'), std,
          h('label.check', { title: 'Grimme’s quasi-RRHO: below about 100 cm⁻¹ the vibrational entropy goes over to that of a free rotor' }, q, 'quasi-RRHO entropy')), out);
      run();
    }
    if (wfn) right.append(wfn.el); // after the charges and thermochemistry
    if (!right.children.length) right.append(h('div.empty', {}, 'No further results in this file.'));
  })();
  return wfn;
}

/** Free energies of the open documents with this formula and frequencies, and their Boltzmann populations; null for one. */
async function conformerTable(app, d, params) {
  const docs = app.docs.filter((x) => x.summary?.modeCount > 0 && x.summary.formula === d.summary.formula && (x.molecule?.charge ?? 0) === (d.molecule?.charge ?? 0));
  if (docs.length < 2) return null;
  const rows = [];
  for (const x of docs) {
    const t = await request('analysis.thermo', { docId: x.docId, ...params }).catch(() => null);
    const g = t?.rows?.find((r) => r.label.startsWith('Gibbs free energy'))?.hartree;
    if (g != null) rows.push({ x, g, level: (x.cache.result ||= await request('doc.result', { docId: x.docId }).catch(() => null))?.info?.levelOfTheory });
  }
  if (rows.length < 2) return null;
  const min = Math.min(...rows.map((r) => r.g));
  const RT = 0.0019872043 * params.temperature;
  for (const r of rows) { r.dG = (r.g - min) * 627.5094740631; r.w = Math.exp(-r.dG / RT); }
  const sum = rows.reduce((a, r) => a + r.w, 0);
  rows.sort((a, b) => a.dG - b.dG);
  const tbl = h('table.list', {}, h('tr', {}, h('th', {}, 'Open conformers'), h('th.num', {}, 'ΔG (kcal/mol)'), h('th.num', {}, 'Population')));
  for (const r of rows) tbl.append(h('tr', { style: r.x === d ? { fontWeight: 600 } : {} }, h('td', {}, r.x.name), h('td.num', {}, r.dG.toFixed(2)), h('td.num', {}, `${((100 * r.w) / sum).toFixed(1)} %`)));
  const mixed = new Set(rows.map((r) => r.level).filter(Boolean)).size > 1;
  return h('div', { style: { marginTop: '8px' } }, tbl, h('div', { style: { fontSize: '12px', color: 'var(--text-2)', marginTop: '4px' } },
    mixed ? 'Careful: these files use different levels of theory, so their energies can’t be compared.' : 'Boltzmann populations. They only mean something for minima at the same level of theory.'));
}

// ---------- Orbitals ----------
/**
 * Level diagram + orbital list + surface controls. Keyboard (diagram or list focused): ↑/↓ next/previous orbital,
 * PgUp/PgDn five at a time, H / L jump to HOMO / LUMO, +/− zoom, 0 recentres on the gap. "Wide" hides the side
 * panels and makes the Results panel taller while the Orbitals tab is shown (orbitalLook.wide, remembered).
 */
function buildOrbitals(app, d, body) {
  const look = app.settings.orbitalLook;
  body.classList.add('orb-tab');
  // Surfaces put away when the user last left this tab (dispose below) come back with it.
  if (d.cache.hiddenSurfaces) {
    if (!d.surfaces.length) {
      d.surfaces = d.cache.hiddenSurfaces;
      if (app.active === d) for (const s of d.surfaces) app.viewport.addSurfaces(s.meshes, s.look, s.tag);
      if (d.cache.hiddenShown) setShown(app, d, d.cache.hiddenShown);
    }
    delete d.cache.hiddenSurfaces; delete d.cache.hiddenShown;
  }
  // --- diagram pane: toolbar + canvas ---
  const canvas = h('canvas.levels.orb-canvas', { tabIndex: 0, title: '' });
  const wideBtn = h('button.btn.small.orb-wide-btn', { onclick: () => setWide(!look.wide) });
  const dtools = h('div.orb-tools',
    {},
    h('button.btn.small', { title: 'Show the HOMO (H)', onclick: () => pickSpecial('HOMO') }, 'HOMO'),
    h('button.btn.small', { title: 'Show the LUMO (L)', onclick: () => pickSpecial('LUMO') }, 'LUMO'),
    h('button.icon-btn', { title: 'Zoom in (Ctrl+wheel, +)', innerHTML: '+', onclick: () => diagram.zoom(0.7) }),
    h('button.icon-btn', { title: 'Zoom out (Ctrl+wheel, −)', innerHTML: '&minus;', onclick: () => diagram.zoom(1 / 0.7) }),
    h('button.btn.small', { title: 'Centre the view on the HOMO–LUMO gap (0, or double-click the diagram)', onclick: () => diagram.resetView() }, 'Gap'),
    h('span.grow'), wideBtn);
  // Levels | DOS (dos.js)
  let dos = null;
  const levelTools = [...dtools.children].filter((c) => c !== wideBtn && !c.classList.contains('grow'));
  const showDOS = (on) => {
    look.dos = on;
    for (const c of levelTools) c.hidden = on;
    canvas.parentElement.hidden = on;
    if (on && !dos) diagPane.append((dos = buildDOS(app, d)).el);
    else if (!on && dos) { dos.dispose(); dos.el.remove(); dos = null; }
    diagPane.classList.toggle('has-dos', on);
  };
  dtools.prepend(segmented([{ value: 'levels', label: 'Levels', title: 'Orbital energy levels' }, { value: 'dos', label: 'DOS', title: 'Density of states from the orbital energies' }], look.dos ? 'dos' : 'levels', (v) => { showDOS(v === 'dos'); app.saveSettingsSoon(); }));
  const diagPane = h('div.pane.fixed.orb-diagram', {}, dtools, h('div.orb-canvas-wrap', {}, canvas));
  if (look.dos) showDOS(true);
  // --- list pane ---
  const spinSeg = h('div.orb-spin');
  // Canonical | IBO | Pipek–Mezey (macOS OrbitalsView): the occupied orbitals rotated into bonds, lone pairs and cores
  // (analysis.localizedOrbitals; the surfaces come from analysis.orbitalSurface {localized, method}). Virtuals stay canonical.
  const hasWF = !!d.summary.hasWavefunction;
  const locTip = 'The occupied orbitals rotated into bonds, lone pairs and cores. They span the same space, so the density is unchanged; empty orbitals stay canonical.';
  const locSeg = hasWF ? segmented([
    { value: 'canonical', label: 'Canonical', title: 'The orbitals as the calculation gives them' },
    { value: 'ibo', label: 'IBO', title: `Intrinsic bond orbitals. ${locTip}\nBuilt from atomic orbitals polarised for the molecule, so they hardly depend on the basis set. G. Knizia, J. Chem. Theory Comput. 9, 4834 (2013).` },
    { value: 'pm', label: 'Pipek–Mezey', title: `Pipek–Mezey orbitals. ${locTip}\nBased on Mulliken populations. J. Pipek and P. G. Mezey, J. Chem. Phys. 90, 4916 (1989).` },
  ], localization(d) || 'canonical', (v) => setLocalized(v === 'canonical' ? null : v)) : null;
  const locNote = h('div.orb-loc-note');
  const listBox = h('div.orb-list', { tabIndex: 0 });
  const listPane = h('div.pane.fixed.orb-listpane', {}, spinSeg, locSeg ? h('div.orb-loc', {}, locSeg, locNote) : null, listBox,
    h('div.orb-hint', {}, '↑ ↓ PgUp PgDn step · H/L HOMO/LUMO · click again or Esc hides · Ctrl+click keeps on the view'));
  const right = h('div.pane.orb-controls');
  body.append(diagPane, listPane, right);

  const info = h('div.orb-info.selectable', {}, 'Click a level or a row to show its orbital.');
  let selected = d.cache.orbitalSel || null; // {orbital, spin, level}
  const diagram = new LevelDiagram(canvas, (level, column, orbital) => {
    pick({ orbital: orbital ?? level.orbitalIndices[0], spin: column.spin === 'beta' ? 'beta' : 'alpha', level });
  });
  // How orbitals are drawn: rebuilt when the display mode or the size setting changes, as the rows differ.
  const lookBox = h('div.orb-look');
  const lookSig = () => JSON.stringify([look.isovalue, look.enclosed, look.quality]);
  let drawnLook = lookSig();
  const saveLook = () => app.saveSettingsSoon();
  const lab = (t) => h('label', { style: { width: '64px', flex: 'none' } }, t);
  function sliderRow(name, title, { value, min, max, step, scale = 1, digits, suffix = '', set, live }) {
    const range = h('input', { type: 'range', min, max, step, value, title });
    const out = sliderValueField({ value, min, max, digits, scale, suffix, label: name, width: 56, commit: (v) => { range.value = v; set(v); } });
    if (live) { liveInput(range, (v) => set(Number(v))); range.addEventListener('input', () => out.show(Number(range.value))); } else {
      range.addEventListener('input', () => out.show(Number(range.value)));
      range.addEventListener('change', () => set(Number(range.value)));
    }
    return h('div.row', {}, lab(name), h('div.grow', {}, range), out);
  }
  const redrawAll = () => { saveLook(); drawnLook = lookSig(); if (d.shownOrbital) show(); refreshKept(app, d); };
  const well = (value, title, set) => liveInput(h('input', { type: 'color', value, title }), (v) => { set(v); restyle(false); saveLook(); });
  function renderLook() {
    clear(lookBox);
    const glass = look.mode === 'glass';
    lookBox.append(...[
      h('div.row', {}, lab('Size by'), h('div.grow', {}, segmented([
        { value: 'iso', label: 'Isovalue', title: 'A fixed |ψ|' },
        { value: 'share', label: '% density', title: 'The lobes enclose that share of the orbital’s electron (80 % is a common choice), so diffuse and compact orbitals look alike in size' },
      ], look.enclosed ? 'share' : 'iso', (v) => { look.enclosed = v === 'share' ? GLASS_ENCLOSED : null; renderLook(); redrawAll(); }))),
      look.enclosed
        ? sliderRow('Enclosed', 'Share of the orbital’s density inside the lobes', { value: look.enclosed, min: ENCLOSED[0], max: ENCLOSED[1], step: 0.01, scale: 100, digits: 0, suffix: '%', set: (v) => { look.enclosed = v; redrawAll(); } })
        : sliderRow('Isovalue', 'Isovalue (a.u.): smaller values draw bigger lobes', { value: look.isovalue, min: 0.002, max: 0.1, step: 0.001, digits: 3, set: (v) => { look.isovalue = v; redrawAll(); } }),
      h('div.row', {}, lab('Quality'), h('div.grow', {}, segmented(['draft', 'normal', 'high', 'ultra'].map((q) => ({ value: q, label: q[0].toUpperCase() + q.slice(1), title: 'Grid spacing: finer grids give smoother surfaces but take longer' })), look.quality, (v) => { look.quality = v; redrawAll(); }))),
      h('div.row', {}, lab('Display'), h('div.grow', { title: 'Glass: see-through lobes with dark rims and a glossy finish, one hue per kind of orbital (pale + lobe, dark − lobe)' }, select(ORBITAL_MODES.map(([value, label]) => ({ value, label })), look.mode, (v) => {
        const before = look.enclosed;
        setLookMode(look, v); saveLook(); renderLook(); restyle(true); app.emit('orbital-restyle');
        if (look.enclosed !== before) redrawAll();
      }))),
      glass ? sliderRow('Opacity', 'Opacity of the glass lobes seen face-on', { value: look.glassOpacity, min: GLASS_OPACITY[0], max: GLASS_OPACITY[1], step: 0.01, scale: 100, digits: 0, suffix: '%', live: true, set: (v) => { look.glassOpacity = v; restyle(false); saveLook(); } })
        : look.mode === 'transparent' || look.mode === 'wireframe' ? sliderRow('Opacity', 'Opacity of the lobes', { value: look.opacity, min: 0.1, max: 1, step: 0.02, scale: 100, digits: 0, suffix: '%', live: true, set: (v) => { look.opacity = v; restyle(false); saveLook(); } }) : null,
      glass ? h('div.row', {}, lab('Occupied'), well(look.glassOccupied, 'Occupied orbitals: the + lobe is a pale tint of this colour, the − lobe a dark shade', (v) => { look.glassOccupied = v; }),
        h('label', { style: { marginLeft: '12px' } }, 'Virtual'), well(look.glassVirtual, 'Virtual orbitals: the + lobe is a pale tint of this colour, the − lobe a dark shade', (v) => { look.glassVirtual = v; }))
        : h('div.row', {}, lab('Occupied'), ...['positive', 'negative'].map((k) => well(look.occupied[k], `Occupied orbitals, ${k} lobe`, (v) => { look.occupied[k] = v; })),
          h('label', { style: { marginLeft: '12px' } }, 'Virtual'), ...['positive', 'negative'].map((k) => well(look.virtual[k], `Virtual orbitals, ${k} lobe`, (v) => { look.virtual[k] = v; }))),
    ].filter(Boolean));
  }
  renderLook();
  // Kept on the view: colour, name, ✕ (the same orbitals as the names on the view, orbitals.js).
  const keptBox = h('div.orb-kept');
  const keepBtn = h('button.btn', { title: 'Keep this orbital on the view in its own colour, then pick another to show beside it (Ctrl+click in the list does the same)', onclick: () => { const o = d.shownOrbital; if (!o) return; hide(); keepOrbital(app, d, o); } }, 'Keep');
  const hideBtn = h('button.btn', { title: 'Remove the orbital surface (also: click the orbital again, Esc, or the ✕ on the view)', onclick: () => hide() }, 'Hide');
  function renderKept() {
    keepBtn.disabled = hideBtn.disabled = !d.shownOrbital;
    clear(keptBox);
    const kept = keptOf(d);
    if (!kept.length) return;
    keptBox.append(h('div.orb-kept-h', {}, 'Kept on the view'));
    for (const k of kept) keptBox.append(h('div.orb-kept-row', {}, colorWell(app, d, k), h('span.grow', {}, orbitalTitle(d, k)),
      h('button.icon-btn', { title: 'Remove this orbital from the view', 'aria-label': 'Remove this orbital from the view', onclick: () => removeKept(app, d, (x) => x === k) }, '✕')));
  }
  renderKept();
  const vols = d.summary.volumeNames || [];
  const volumeRow = buildVolumeRow(app, d, (name) => volume(name)); // volumes, Save Cube…, Combine… (cubes.js)
  const densityRow = buildDensityRow(app, d);
  right.append(...[
    info,
    h('div.btn-row', { style: { margin: '0 0 6px' } }, keepBtn, hideBtn,
      h('button.btn', { title: 'Remove every orbital and density surface from the view', onclick: () => { hide(); hideDensity(app, d); d.surfaces = []; app.viewport.clearSurfaces(); removeKept(app, d, () => true); info.textContent = 'Surfaces cleared.'; } }, 'Clear all')),
    keptBox,
    lookBox,
    densityRow, // electron / ESP-mapped / spin density with its isovalue (densities.js)
    volumeRow,
  ].filter(Boolean)); // Element.append would print a literal "null"

  // --- wide layout ---
  const resultsEl = $('#results');
  function applyWide() {
    const on = !!look.wide;
    document.body.classList.toggle('orb-wide', on);
    body.classList.toggle('wide', on);
    wideBtn.textContent = on ? 'Normal width' : 'Wide';
    wideBtn.classList.toggle('on', on);
    wideBtn.title = on ? 'Back to the normal layout' : 'Wide: hide the side panels and enlarge the orbitals area (remembered)';
    if (on) {
      if (resultsEl.dataset.orbPrevHeight == null) resultsEl.dataset.orbPrevHeight = resultsEl.style.height || '';
      const center = $('#center');
      const want = Math.round((center?.clientHeight || 800) * 0.55);
      if (resultsEl.offsetHeight < want) resultsEl.style.height = want + 'px';
    } else restoreHeight();
    body.reapplyPanes?.(); // pane widths are remembered separately for the wide and normal layouts
  }
  function restoreHeight() {
    if (resultsEl.dataset.orbPrevHeight != null) { resultsEl.style.height = resultsEl.dataset.orbPrevHeight; delete resultsEl.dataset.orbPrevHeight; }
  }
  function setWide(on) { look.wide = on; app.saveSettingsSoon(); applyWide(); }
  applyWide();

  // --- orbital list ---
  let entries = [];   // per spin channel: [{orbital, spin, level, colSpin}] ascending in energy
  let channel = selected?.spin === 'beta' ? 'beta' : 'alpha';
  const channels = () => [...new Set((d.cache.orbitals?.columns || []).map((c) => (c.spin === 'beta' ? 'beta' : 'alpha')))];
  function buildEntries() {
    entries = [];
    for (const col of d.cache.orbitals?.columns || []) {
      const spin = col.spin === 'beta' ? 'beta' : 'alpha';
      if (spin !== channel) continue;
      for (const level of col.levels) for (const orbital of level.orbitalIndices) entries.push({ orbital, spin, level, colSpin: col.spin });
    }
    entries.sort((a, b) => a.level.energyEV - b.level.energyEV || a.orbital - b.orbital);
  }
  // Localised orbitals per method and spin (orbitals.js loadLocalized): a result, a pending promise, or an error.
  const locCache = () => localizedSets(d);
  const localized = () => (hasWF ? localization(d) : null);
  const locOf = (spin) => { const c = localized() && locCache()[`${localized()}:${spin}`]; return c?.orbitals ? c : null; };
  function ensureLocalized(spin) {
    const method = localized();
    if (!method || locCache()[`${method}:${spin}`]) return;
    const p = loadLocalized(app, d, method, spin);
    renderLocNote();
    p.then((r) => {
      if (disposed || localized() !== method) return;
      if (!r) { setLocalized(null); return; }   // cancelled
      if (r.note) app.status(r.note);
      renderList(); redrawShown();
    });
  }
  /** Localisation changed or arrived: the orbital on show is redrawn from the set in use, with its new name. */
  function redrawShown() {
    if (!selected) return;
    info.textContent = describe(selected);
    if (d.shownOrbital) show();
  }
  function renderLocNote() {
    clear(locNote);
    const method = localized();
    if (!method) return;
    const c = locCache()[`${method}:${channel}`];
    locNote.textContent = !c ? '' : c.then ? 'Localising…' : c.error ? `Could not localise: ${c.error}`
      : `${c.note ? c.note + ' ' : ''}${c.orbitals.length} ${c.methodUsed === 'ibo' ? 'intrinsic bond orbitals' : 'Pipek–Mezey orbitals'} (${c.sweeps} sweeps). Energies are ⟨F⟩ from the canonical ones.`;
  }
  function setLocalized(method) {
    setLocalization(app, d, method);
    locSeg?.setValue(method || 'canonical');
    if (method) ensureLocalized(channel);
    renderList();
    redrawShown();
  }
  function renderList() {
    clear(spinSeg);
    const ch = channels();
    if (ch.length > 1) {
      spinSeg.append(segmented([{ value: 'alpha', label: 'α spin' }, { value: 'beta', label: 'β spin' }], channel, (v) => { channel = v; ensureLocalized(channel); buildEntries(); renderList(); }));
    }
    buildEntries();
    renderLocNote();
    listTop = listBox.scrollTop;   // the same rows stay in view when the list is rebuilt
    clear(listBox);
    const loc = locOf(channel);
    if (loc) { renderLocalizedList(loc); return; }
    const rows = [];
    for (let i = entries.length - 1; i >= 0; i--) { // highest energy first, like the diagram
      const en = entries[i], lv = en.level;
      const occ = lv.isOccupied ?? lv.occupation > 0.01; // natural orbitals: at least half full
      rows.push({ k: i, cls: (occ ? '.occ' : '.virt') + (lv.isHOMO || lv.isLUMO ? '.frontier' : ''),
        pick: (e) => pick({ orbital: en.orbital, spin: en.spin, level: lv }, e), orbital: en.orbital,
        num: en.orbital + 1, label: lv.label || '', energy: lv.energyEV, occ: +lv.occupation.toFixed(2) });
    }
    mountRows('Label', rows);
    if (!entries.length) listBox.append(h('div.empty', {}, 'No orbitals'));
  }
  /** Localised occupied orbitals (named by where they sit) below the canonical empty ones (macOS localizedList). */
  function renderLocalizedList(loc) {
    const rows = [];
    const occN = channels().length > 1 ? 1 : 2;
    // the virtuals keep their entries index (k) so keyboard stepping and selection marks work across both
    for (let i = entries.length - 1; i >= 0; i--) {
      const en = entries[i];
      if (en.level.isOccupied ?? en.level.occupation > 0.01) continue;
      rows.push({ k: i, cls: '.virt', pick: (e) => pick({ orbital: en.orbital, spin: en.spin, level: en.level }, e), orbital: en.orbital,
        num: en.orbital + 1, label: en.level.label || '', energy: en.level.energyEV, occ: 0 });
    }
    const kOf = new Map(entries.map((e, i) => [e.orbital, i]));
    for (let k = loc.orbitals.length - 1; k >= 0; k--) {
      const o = loc.orbitals[k];
      const i = kOf.get(o.index), en = i != null ? entries[i] : null;
      const why = (o.atoms || []).map((a) => `atom ${a.atom + 1}: ${a.population.toFixed(2)} e`).join(', ');
      rows.push({ k: i ?? -1, cls: '.occ', title: why, pick: (e) => pick({ orbital: o.index, spin: channel, level: en?.level || null }, e), orbital: o.index,
        num: o.index + 1, label: o.label, energy: o.energyEV, occ: occN });
    }
    mountRows('Orbital', rows);
  }

  // Virtualised rows: only the rows in view (and a margin) are in the DOM, between two spacer rows, so a list of
  // 1000+ orbitals opens at once and scrolls smoothly (macOS b7559fa: lazy stacks instead of Lists).
  let vrows = [], vpos = new Map(), vtb = null, vhead = null, rowH = 0, listTop = 0, vFirst = -1, vLast = -1, vFrame = 0;
  function mountRows(heading, rows) {
    vrows = rows; vpos = new Map(rows.map((r, p) => [r.k, p])); vFirst = vLast = -1;
    vhead = h('thead', {}, h('tr', {}, h('th.num', {}, '#'), h('th', {}, heading), h('th.num', {}, 'E (eV)'), h('th.num', {}, 'Occ')));
    vtb = h('tbody');
    listBox.append(h('table.list.orb-table', {}, vhead, vtb));
    paintRows(true); listBox.scrollTop = listTop;
    markList();
  }
  function rowEl(r) {
    const made = makeup(channel)?.[r.orbital];
    const kept = keptOf(d).length ? isKept(d, describeOrbital(d, { index: r.orbital, spin: channel })) : null;
    const tip = [made ? `Made of ${made} (Mulliken shares)` : r.title, kept ? 'Kept on the view (Ctrl+click to remove)' : ''].filter(Boolean).join('\n');
    return h('tr' + r.cls, { dataset: { k: r.k }, title: tip || undefined, onclick: r.pick },
      h('td.num', {}, r.num), h('td', {}, kept ? h('span.orb-dot.kept', { style: { background: kept.color } }) : h('span.orb-dot'), r.label), h('td.num', {}, r.energy.toFixed(3).replace('-', '−')), h('td.num', {}, r.occ));
  }
  const spacer = (px) => h('tr.vpad', { style: { height: `${px}px` } }, h('td', { colSpan: 4, style: { padding: '0', border: 'none' } }));
  function paintRows(force = false) {
    if (!vtb) return;
    if (!rowH && vrows.length) { // measure one real row
      const tr = rowEl(vrows[0]); vtb.append(tr); rowH = tr.offsetHeight; tr.remove();
    }
    const rh = rowH || 20;
    const head = vhead?.offsetHeight || 0;
    const view = listBox.clientHeight || 600; // not laid out yet: a screenful
    const first = Math.max(0, Math.floor((listBox.scrollTop - head) / rh) - 15);
    const last = Math.min(vrows.length, Math.ceil((listBox.scrollTop + view) / rh) + 15);
    if (!force && first === vFirst && last === vLast) return;
    vFirst = first; vLast = last;
    const k = indexOfSel();
    const frag = [spacer(first * rh)];
    for (let p = first; p < last; p++) { const tr = rowEl(vrows[p]); if (vrows[p].k === k && k >= 0) tr.classList.add('on'); frag.push(tr); }
    frag.push(spacer((vrows.length - last) * rh));
    vtb.replaceChildren(...frag);
  }
  listBox.addEventListener('scroll', () => { if (!vFrame) vFrame = requestAnimationFrame(() => { vFrame = 0; paintRows(); }); });
  const listResize = new ResizeObserver(() => paintRows());
  listResize.observe(listBox);
  function indexOfSel() { return selected ? entries.findIndex((e) => e.orbital === selected.orbital && e.spin === selected.spin) : -1; }
  function markList(scroll = true) {
    const k = indexOfSel();
    const p = k >= 0 ? vpos.get(k) : undefined;
    if (scroll && p != null) scrollRowIntoView(p);
    paintRows(true);
  }
  function scrollRowIntoView(p) {
    const rh = rowH || 20;
    const head = vhead?.offsetHeight || 0;
    const top = p * rh, bot = head + (p + 1) * rh;
    if (top < listBox.scrollTop) listBox.scrollTop = top - 2;
    else if (bot > listBox.scrollTop + listBox.clientHeight) listBox.scrollTop = bot - listBox.clientHeight + 2;
  }
  function describe(sel) {
    const lv = sel.level;
    const spin = channels().length > 1 ? (sel.spin === 'beta' ? ' β' : ' α') : '';
    const lo = locOf(sel.spin)?.orbitals[sel.orbital];
    if (lo) return `${lo.label} · localised orbital ${sel.orbital + 1}${spin} · ⟨F⟩ ${lo.energyEV.toFixed(3).replace('-', '−')} eV · occupied`;
    if (!lv) return `Orbital ${sel.orbital + 1}${spin}`;
    return `${lv.label ? lv.label + ' · ' : ''}orbital ${sel.orbital + 1}${spin} · ${lv.energyEV.toFixed(3).replace('-', '−')} eV · ${(lv.isOccupied ?? lv.occupation > 0.01) ? 'occupied' : 'virtual'}${lv.isFractional ? ` (natural orbital, ${+lv.occupation.toFixed(3)} e⁻)` : ''}`;
  }

  // --- make-up (atom and s/p/d shares, analysis.orbitalMakeup): computed on the first hover or pick ---
  const makeups = d.cache.makeup || (d.cache.makeup = {});
  const makeupKey = (spin) => `${locOf(spin) ? localized() : 'canonical'}:${spin}`;
  const makeup = (spin) => { const m = makeups[makeupKey(spin)]; return Array.isArray(m) ? m : null; };
  async function loadMakeup(spin) {
    if (!hasWF) return null;
    const key = makeupKey(spin), lo = !!locOf(spin);
    if (!makeups[key]) {
      makeups[key] = request('analysis.orbitalMakeup', { docId: d.docId, spin, ...(lo ? { localized: true, method: localized() } : {}) })
        .then((r) => (makeups[key] = r.texts), () => (makeups[key] = []));
      await makeups[key];
      if (!disposed) paintRows(true);
    }
    return makeups[key];
  }
  listBox.addEventListener('pointerenter', () => { if (!disposed) loadMakeup(channel); });

  // --- selection and navigation ---
  let showTimer = 0;
  /** A click: shows the orbital, hides it when it is the one on show; Ctrl+click keeps it on the view or lets it go. */
  function pick(sel, e) {
    const o = describeOrbital(d, { index: sel.orbital, spin: sel.spin });
    const shown = d.shownOrbital && d.shownOrbital.index === o.index && d.shownOrbital.spin === o.spin;
    if (e?.ctrlKey) {
      const k = isKept(d, o);
      if (k) removeKept(app, d, (x) => x === k); else { if (shown) hide(); keepOrbital(app, d, o); }
    } else if (shown) hide(); else choose(sel, { now: true });
  }
  /** Takes the shown orbital off the view and clears the selection. */
  function hide() {
    cancelPending();
    selected = null; d.cache.orbitalSel = null; delete d.cache.hiddenShown;
    if (d.surfaces.some((s) => s.orbital)) { d.surfaces = d.surfaces.filter((s) => !s.orbital); if (app.active === d) app.viewport.clearSurfaces(); for (const s of d.surfaces) if (app.active === d) app.viewport.addSurfaces(s.meshes, s.look, s.tag); }
    diagram.setSelected(null); markList(false);
    info.textContent = 'Click a level or a row to show its orbital.';
    setShown(app, d, null);
  }
  function choose(sel, { now = false } = {}) {
    selected = sel; d.cache.orbitalSel = sel;
    if (sel.spin !== channel && channels().includes(sel.spin)) { channel = sel.spin; renderList(); } else markList();
    diagram.setSelected({ orbital: sel.orbital, spin: sel.spin });
    if (sel.level) diagram.ensureVisible(sel.level.energyEV);
    info.textContent = describe(sel);
    clearTimeout(showTimer);
    if (now) show(); else showTimer = setTimeout(show, 90); // keyboard stepping: a held key repeats faster than this, single steps draw at once
  }
  function step(delta) {
    if (!entries.length) return;
    let k = indexOfSel();
    if (k < 0) { const homo = entries.findIndex((e) => e.level.isHOMO); k = homo >= 0 ? homo : 0; if (delta > 0) k--; else if (delta < 0) k++; }
    k = Math.max(0, Math.min(entries.length - 1, k + delta));
    const en = entries[k];
    choose({ orbital: en.orbital, spin: en.spin, level: en.level });
  }
  const onKey = (e) => {
    if (e.ctrlKey || e.altKey || e.metaKey) return;
    const k = e.key;
    let handled = true;
    if (k === 'ArrowUp') step(1);
    else if (k === 'ArrowDown') step(-1);
    else if (k === 'PageUp') step(5);
    else if (k === 'PageDown') step(-5);
    else if (k === 'h' || k === 'H') pickSpecial('HOMO');
    else if (k === 'l' || k === 'L') pickSpecial('LUMO');
    else if (k === '+' || k === '=') diagram.zoom(0.7);
    else if (k === '-' || k === '_') diagram.zoom(1 / 0.7);
    else if (k === '0') diagram.resetView();
    else if (k === 'Escape' && d.shownOrbital) hide();
    else handled = false;
    if (handled) { e.preventDefault(); e.stopPropagation(); }
  };
  canvas.addEventListener('keydown', onKey);
  listBox.addEventListener('keydown', onKey);
  canvas.addEventListener('pointerdown', () => canvas.focus({ preventScroll: true }));

  // --- surfaces ---
  function restyle(full) {
    for (const s of d.surfaces) s.look = surfaceLook(app, s);
    if (app.active !== d) return;
    // The cheap path paints every current surface alike: densities with colours of their own are re-added.
    if (full || d.surfaces.some((s) => s.colors)) {
      app.viewport.clearSurfaces();
      for (const s of d.surfaces) app.viewport.addSurfaces(s.meshes, s.look, s.tag);
    } else if (d.surfaces.length) app.viewport.restyleSurfaces(d.surfaces[0].look);
    if (!full) for (const k of keptOf(d)) if (k.meshes) app.viewport.restyleSurfaces(k.look = surfaceLook(app, k), keptId(k));
  }
  // One surface request at a time: a newer request (e.g. the next orbital while stepping) cancels the running one.
  let seq = 0; let running = null; let disposed = false;
  function cancelPending() { clearTimeout(showTimer); seq++; if (running?.token != null) api.cancel(running.token); running = null; }
  /** Returns the result, null when superseded or cancelled; throws engine errors (callers decide how to report). */
  async function runSurface(method, params, label, occupied) {
    if (running?.token != null) api.cancel(running.token);
    cancelDensity(app, d); // an orbital or volume takes the place of a density (densities.js)
    const my = ++seq; const cur = running = { token: null };
    // Status-bar activity with progress, elapsed time and Cancel (activity.js; engine request.progress).
    const grid = params.quality && method !== 'analysis.volumeSurface' ? ` (${params.quality} grid)` : '';
    try {
      const res = await requestWithProgress(method, { docId: d.docId, ...params }, { label: `Computing ${label}${grid}…`, app, onToken: (t) => { cur.token = t; } });
      if (my !== seq || disposed || app.active !== d) return null;
      const orbital = method === 'analysis.orbitalSurface';
      if (!orbital) setShown(app, d, null);   // a volume takes the orbital's place
      const lk = surfaceLook(app, { occupied });
      app.viewport.clearSurfaces();
      d.surfaces = [{ meshes: res.meshes, look: lk, tag: label, occupied, orbital, ...(orbital ? {} : { volume: params.name }) }];
      app.viewport.addSurfaces(res.meshes, lk, label);
      if (app.smokeNextTab) {
        const t = app.smokeNextTab; app.smokeNextTab = null;
        setTimeout(() => {
          app.emit('results-tab', t);
          try { api.smokeLog?.(`left orbitals for ${t}: viewport surfaces ${app.viewport.surfaces.children.length}, kept ${d.cache.hiddenSurfaces?.length || 0}`); } catch { /* not in smoke mode */ }
        }, 300);
      }
      return res;
    } catch (e) {
      if (my !== seq) return null;
      if (e.code === 'cancelled') { if (!d.surfaces.some((s) => s.orbital)) setShown(app, d, null); info.textContent = 'Cancelled.'; return null; } // the activity reports it in the status bar
      throw e;
    } finally {
      if (my === seq) running = null;
    }
  }
  const howTo = (why) => h('button.btn.small', { onclick: () => noSurfacesPopup(app, d, why, true) }, 'How to get them…');
  async function show() {
    clearTimeout(showTimer);
    if (!selected) return;
    const orbs = d.cache.orbitals;
    if (orbs && orbs.canDrawSurfaces === false) {
      const why = noSurfacesText(d, orbs);
      info.replaceChildren(`${describe(selected)}. ${why.short} `, howTo(why));
      noSurfacesPopup(app, d, why);
      return;
    }
    const sel = selected;
    const shown = describeOrbital(d, { index: sel.orbital, spin: sel.spin });
    if (shown.localized && !locOf(sel.spin)) { ensureLocalized(sel.spin); if (locCache()[`${localized()}:${sel.spin}`]?.then) { setShown(app, d, shown); return; } shown.localized = false; shown.method = null; }   // drawn when the set arrives
    setShown(app, d, shown);
    const occ = sel.level ? (sel.level.isOccupied ?? sel.level.occupation > 0.01) : true;
    let res;
    try {
      const lo = shown.localized;
      res = await runSurface('analysis.orbitalSurface', { orbital: sel.orbital, spin: sel.spin, ...surfaceParams(app), ...(lo ? { localized: true, method: shown.method } : {}) }, `${lo ? 'localised ' : ''}orbital ${sel.orbital + 1}`, occ);
    } catch (e) {
      setShown(app, d, null);
      info.textContent = `${describe(sel)}. Could not draw the surface: ${e.message}`;
      noSurfacesPopup(app, d, noSurfacesText(d, orbs, e));
      return;
    }
    if (res) {
      const size = `±${res.isovalue.toPrecision(3)} a.u.`;
      const nothing = !res.meshes.some((m) => m.triangleCount > 0);
      const text = nothing ? `${describe(sel)}: no surface at ${size}. Try a smaller isovalue.`
        : `${describe(sel)} · ${look.enclosed ? `${Math.round(look.enclosed * 100)} % of the density (${size})` : size}`;
      info.textContent = text;
      const made = await loadMakeup(sel.spin);
      if (made?.[sel.orbital] && selected === sel && info.textContent === text) info.textContent = `${text} · ${made[sel.orbital]}`;
    }
  }
  function pickSpecial(kind) {
    const cols = d.cache.orbitals?.columns || [];
    const ordered = [...cols].sort((a, b) => ((a.spin === 'beta' ? 'beta' : 'alpha') === channel ? -1 : 0) - ((b.spin === 'beta' ? 'beta' : 'alpha') === channel ? -1 : 0));
    for (const col of ordered) {
      const lv = col.levels.find((l) => (kind === 'HOMO' ? l.isHOMO : l.isLUMO));
      if (lv) { choose({ orbital: kind === 'HOMO' ? lv.orbitalIndices[lv.orbitalIndices.length - 1] : lv.orbitalIndices[0], spin: col.spin === 'beta' ? 'beta' : 'alpha', level: lv }, { now: true }); return; }
    }
    app.status(`No ${kind} found`);
  }
  async function volume(name) {
    try {
      const r = await runSurface('analysis.volumeSurface', { name, isovalue: look.isovalue }, name, true);
      if (r) { info.textContent = `Volume ${name} at ±${look.isovalue}`; app.emit('volume-shown', d); }
    } catch (e) { app.error(`Volume ${name} failed`, e); }
  }
  function showIndex(o) {
    const cols = d.cache.orbitals?.columns || [];
    let level = null;
    for (const col of cols) {
      if ((o.spin === 'beta') !== (col.spin === 'beta')) continue;
      level = col.levels.find((l) => l.orbitalIndices.includes(o.index)) || null;
      if (level) break;
    }
    choose({ orbital: o.index, spin: o.spin === 'beta' ? 'beta' : 'alpha', level }, { now: true });
  }
  (async () => {
    try {
      const r = d.cache.orbitals || (d.cache.orbitals = await request('analysis.orbitals', { docId: d.docId }));
      if (disposed) return;
      diagram.set(r.columns);
      // a remembered selection keeps its level object from the cached result
      if (selected) {
        const col = r.columns.find((c) => (c.spin === 'beta') === (selected.spin === 'beta'));
        selected.level = col?.levels.find((l) => l.orbitalIndices.includes(selected.orbital)) || null;
        diagram.setSelected({ orbital: selected.orbital, spin: selected.spin });
        if (selected.level) diagram.ensureVisible(selected.level.energyEV);
        info.textContent = describe(selected);
      } else if (r.canDrawSurfaces === false) { const why = noSurfacesText(d, r); info.replaceChildren(`${why.short} `, howTo(why)); }
      if (r.canDrawSurfaces !== false && app.active === d) app.viewport.warmSurfaces(surfaceLook(app, { occupied: true }));
      renderList();
      if (!selected) { // opens on the frontier orbitals, not on the highest virtual
        const p = vpos.get(entries.findIndex((e) => e.level.isLUMO));
        if (p != null) { listBox.scrollTop = (p + 1) * (rowH || 20) - listBox.clientHeight / 2; paintRows(); }
      }
      ensureLocalized(channel);
      if (d.cache.drawOnReturn) { delete d.cache.drawOnReturn; if (selected && !app.pendingOrbital) show(); }   // left while it was being computed
      if (app.smokeOrbital && !d.surfaces.length) {
        // VIBEVIEW_SMOKE_ORBITAL=HOMO, LUMO, or e.g. HOMO-2 / LUMO+1 (reached with the arrow keys, as a user would)
        const m = /^(HOMO|LUMO)([+-]\d+)?$/i.exec(String(app.smokeOrbital).replace('−', '-'));
        pickSpecial(m ? m[1].toUpperCase() : app.smokeOrbital);
        const n = m && m[2] ? Number(m[2]) : 0;
        for (let i = 0; i < Math.abs(n); i++) canvas.dispatchEvent(new KeyboardEvent('keydown', { key: n > 0 ? 'ArrowUp' : 'ArrowDown', bubbles: true }));
      }
      if (app.pendingOrbital) { showIndex(app.pendingOrbital); app.pendingOrbital = null; }
    } catch (e) {
      if (disposed) return;
      diagram.set([]);
      renderList();
      // Cube-only documents have volumes but no orbital list: point at the Volume row instead of an error.
      if (e.code === 'not_found' && vols.length) { info.textContent = 'This file holds volume data only: pick a volume below and click Show.'; if (!d.surfaces.length) volume(vols[0]); } else info.textContent = e.message;
    }
  })();
  const off = app.on('show-orbital', (o) => { if (d.cache.orbitals && app.active === d) { app.pendingOrbital = null; showIndex(o); } });
  // Console `orbital localised [on|off|ibo|pm]` / `orbital canonical`, ✕ on the view, Esc, `orbital off` (orbitals.js).
  const offLoc = app.on('orbitals-localized', (method) => { if (app.active === d && hasWF) setLocalized(method); });
  const offHide = app.on('hide-orbital', (doc) => { if (doc === d) hide(); });
  const refreshRows = (doc) => { if (doc === d) { renderKept(); paintRows(true); } };
  const offKept = ['kept-changed', 'kept-color', 'orbitals-shown'].map((ev) => app.on(ev, refreshRows));
  // A density drawn (densities.js) replaces the orbital: a pending orbital request stops.
  const offDensity = app.on('density-shown', (doc) => { if (doc !== d) return; if (running) cancelPending(); if (d.shownOrbital) { selected = null; d.cache.orbitalSel = null; diagram.setSelected(null); markList(false); setShown(app, d, null); } });
  // Settings ▸ Results changed the orbital look (settings-dialog.js): controls and surfaces follow.
  const offLook = app.on('orbital-look', () => {
    renderLook(); restyle(true);
    if (drawnLook !== lookSig()) { drawnLook = lookSig(); if (d.shownOrbital) show(); }
  });
  return {
    /** An edit starts a new cache (app.js applyMolecule): the orbitals, which come from the file, go into it. */
    onMolecule() {
      const cache = d.cache;
      if (app.active !== d || cache.orbitals) return;
      cache.orbitalSel = selected;
      request('analysis.orbitals', { docId: d.docId }).then((r) => { cache.orbitals = r; }, () => { /* shown when the tab is opened again */ });
    },
    dispose() {
      if (running) { if (d.shownOrbital) d.cache.drawOnReturn = true; cancelPending(); } else clearTimeout(showTimer);
      disposed = true;
      diagram.dispose(); off(); offLoc(); offLook(); offHide(); for (const f of offKept) f(); offDensity(); densityRow.dispose?.(); volumeRow.dispose(); dos?.dispose(); listResize.disconnect(); cancelAnimationFrame(vFrame);
      // Leaving the Orbitals tab (another tab, another document, panel emptied): the orbital / density surfaces
      // leave the 3D view and are kept on the document until the tab is shown again.
      if (d.surfaces.length) {
        d.cache.hiddenSurfaces = d.surfaces; d.surfaces = [];
        if (app.active === d) app.viewport.clearSurfaces();
      }
      d.cache.hiddenShown = d.cache.hiddenSurfaces?.some((s) => s.orbital) ? d.shownOrbital : null;
      if (d.shownOrbital) setShown(app, d, null);
      document.body.classList.remove('orb-wide'); body.classList.remove('orb-tab', 'wide'); restoreHeight();
    },
  };
}

// ---------- "Cannot draw orbitals" explanation (once per document and reason) ----------
const popupsShown = new WeakMap(); // doc -> Set of reasons already shown
/** Why orbital surfaces cannot be drawn for `d`, and what to do about it. `err`: a failed surface request. */
function noSurfacesText(d, orbs, err) {
  const s = d.summary || {};
  const file = fileOf(d.path) || d.name || 'this file';
  const base = file.replace(/\.[^.]+$/, '');
  const prog = String(s.program || '').toLowerCase();
  if (s.formchkPending) {
    return { key: 'formchk-pending', short: 'formchk is converting the checkpoint; surfaces follow when it finishes.',
      reason: `formchk is converting the Gaussian checkpoint (.chk → .fchk) for ${file}. Orbital surfaces become available as soon as it finishes.`,
      steps: ['Wait a moment: a notification appears when the .fchk is ready, and the Orbitals tab updates by itself.'] };
  }
  const engineReason = orbs?.noSurfacesReason;
  const reason = err ? `The engine could not compute this orbital: ${err.message}` : engineReason
    || `${file} lists the orbital energies but not the molecular-orbital coefficients (the wavefunction), so VibeView can draw the level diagram but not the orbital shapes.`;
  const steps = [];
  if (/gaussian/.test(prog)) {
    steps.push('Choose Checkpoint…: the .chk or .fchk of this run, whatever its name. VibeView runs formchk on a .chk when Gaussian is on this computer, and checks that the file belongs to this output.');
    steps.push('Compute Orbitals…: no checkpoint left? A single point at this geometry gives the orbitals again: with the same method and basis set, or with xtb for a quick approximate picture.');
    steps.push('For the next runs, add pop=full gfinput to the route: the output alone is then enough. Or keep %chk=… with the output’s name.');
  } else if (/orca/.test(prog)) {
    steps.push(`Open a Molden file of the run (${base}.molden.input), or put it next to the output: VibeView picks it up automatically.`);
    steps.push(`Only the .gbw? Convert it with orca_2mkl ${base} -molden.`);
    // The engine's reason already says what the output lacks and which input lines it does not have yet.
    if (!engineReason) steps.push('Re-running? Add ! PrintBasis and %output Print[P_MOs] 1 end to print the basis set and the orbital coefficients.');
  } else if (/q-?chem/.test(prog)) {
    steps.push('Run the job with PRINT_ORBITALS TRUE and MOLDEN_FORMAT TRUE in $rem (Calculation Setup writes them) and open its output, or open the .fchk that GUI 2 writes.');
  } else if (/xtb/.test(prog)) {
    steps.push('Re-run xtb with --molden and open the molden.input it writes.');
  } else {
    steps.push('Open a file that contains the wavefunction: Gaussian .fchk, Molden (.molden, .molden.input), or an orbital cube (.cube).');
    steps.push('Re-run the calculation with the orbitals written out (Gaussian %chk + formchk, ORCA orca_2mkl -molden, xtb --molden).');
  }
  const key = err ? `error:${err.code || ''}:${err.message}` : `nosurf:${engineReason || ''}`;
  return { key, reason, steps, short: err ? `Could not draw the surface: ${err.message}` : 'Energy levels only: no orbital coefficients in this file.' };
}
/** The user names the checkpoint of an output without orbitals. */
export async function attachCheckpoint(app, d, path = null) {
  const p = path ?? (await api.openFileDialog({ title: `Checkpoint of ${d.name}`, defaultPath: d.path || undefined, filters: [{ name: 'Gaussian checkpoint', extensions: ['chk', 'fchk', 'fch'] }] }))?.[0];
  if (!p) return false;
  const done = (s) => {
    d.summary = s; delete d.cache.orbitals; delete d.cache.result;
    if (d === app.active) { app.emit('results-changed'); app.emit('results-tab', 'orbitals'); }
    toast(`Orbitals of ${fileOf(p)} added to ${d.name}`, { kind: 'ok' });
    return true;
  };
  app.status(`Reading ${fileOf(p)}…`);
  try { return done(await request('doc.attachCheckpoint', { docId: d.docId, path: p })); } catch (e) {
    if (e.code !== 'other_calculation' || /other atoms/.test(e.message)) { app.error('Couldn’t use the checkpoint', e); return false; }
    const c = await prompt.ask({ type: 'warning', title: 'Another calculation?', message: e.message, detail: 'Its orbitals may belong to another geometry or method.', buttons: ['Use Anyway', 'Cancel'], defaultId: 1, cancelId: 1 });
    if (c !== 0) return false;
    try { return done(await request('doc.attachCheckpoint', { docId: d.docId, path: p, force: true })); } catch (x) { app.error('Couldn’t use the checkpoint', x); return false; }
  }
}
/** Calculation Setup with a single point at the geometry shown, at the output's own level where VibeView knows it. */
export function computeOrbitals(app, d) {
  const programs = app.engineInfo?.programs || {};
  const own = ['gaussian', 'orca', 'qchem', 'xtb'].find((p) => String(d.summary.program || '').toLowerCase().replace('-', '').includes(p));
  const program = own && programs[own] ? own : ['gaussian', 'orca', 'xtb'].find((p) => programs[p]) || own || null;
  const level = String(d.summary.levelOfTheory || ''), cut = level.indexOf('/');
  const method = findMethod(cut < 0 ? level : level.slice(0, cut)), basis = cut < 0 ? null : findBasis(level.slice(cut + 1));
  return openCalcSetup(app, program, { task: 'energy', ...(method ? { methodId: method.id } : {}), ...(basis ? { basisId: basis.id } : {}) });
}
function noSurfacesPopup(app, d, why, again = false) {
  let seen = popupsShown.get(d);
  if (!seen) popupsShown.set(d, (seen = new Set()));
  if (seen.has(why.key) && !again) return;
  seen.add(why.key);
  let dlg = null;
  const footer = [
    h('button.btn', { onclick: () => { dlg.close(); app.command('file.open'); } }, 'Open file…'),
    d.format === 'gaussianOutput' || d.summary.format === 'gaussianOutput' ? h('button.btn', { onclick: () => { dlg.close(); attachCheckpoint(app, d); } }, 'Choose Checkpoint…') : null,
    d.summary.atomCount && !d.summary.formchkPending ? h('button.btn', { onclick: () => { dlg.close(); computeOrbitals(app, d); } }, 'Compute Orbitals…') : null,
    h('button.btn.primary', { onclick: () => dlg.close() }, 'OK'),
  ];
  dlg = modal('Orbital surfaces unavailable', h('div.orb-popup', {},
    h('p', {}, why.reason),
    why.steps.length ? [h('div.orb-popup-h', {}, 'What you can do'), h('ul', {}, why.steps.map((t) => h('li', {}, t)))] : null,
    h('p.orb-popup-note', {}, 'The level diagram, energies and occupations stay available. This message opens by itself once for this file; “How to get them…” in the Orbitals tab shows it again.')),
  { width: 600, footer: footer.filter(Boolean) });
}

// ---------- Spectrum line shapes (shared by IR/Raman and UV-Vis) ----------
// The engine broadens the sticks (analysis.spectrum `shape`, `fwhm`, `gaussianFWHM`, `lorentzianFWHM`, `eta`,
// `transmittance`); every width is a FWHM in the panel's broadening unit (cm⁻¹ for vibrations, eV for UV-Vis).
const LINE_SHAPES = [
  { value: 'gaussian', label: 'Gaussian' },
  { value: 'lorentzian', label: 'Lorentzian' },
  { value: 'voigt', label: 'Voigt' },
  { value: 'pseudoVoigt', label: 'Pseudo-Voigt' },
  { value: 'sticks', label: 'Sticks only' },
];
/** Per-panel display choice, remembered across documents and sessions (same defaults as the macOS app). */
const SPECTRUM_DISPLAY = {
  vibrational: { key: 'vibeview.spectrum.vibrational.display', def: { profile: { kind: 'lorentzian', fwhm: 20, gaussianFWHM: 10, lorentzianFWHM: 10, eta: 0.5 }, transmittance: true } },
  electronic: { key: 'vibeview.spectrum.electronic.display', def: { profile: { kind: 'gaussian', fwhm: 0.35, gaussianFWHM: 0.25, lorentzianFWHM: 0.15, eta: 0.5 }, transmittance: false } },
};
function loadSpectrumDisplay(which) {
  const { key, def } = SPECTRUM_DISPLAY[which];
  const out = { profile: { ...def.profile }, transmittance: def.transmittance };
  try {
    const s = JSON.parse(localStorage.getItem(key) || 'null');
    if (s && typeof s === 'object') {
      const p = s.profile || {};
      if (LINE_SHAPES.some((o) => o.value === p.kind)) out.profile.kind = p.kind;
      for (const k of ['fwhm', 'gaussianFWHM', 'lorentzianFWHM']) if (Number.isFinite(p[k]) && p[k] > 0) out.profile[k] = p[k];
      if (Number.isFinite(p.eta)) out.profile.eta = Math.min(1, Math.max(0, p.eta));
      if (typeof s.transmittance === 'boolean') out.transmittance = s.transmittance;
    }
  } catch { /* corrupt or storage off: defaults */ }
  return out;
}
function saveSpectrumDisplay(which, s) {
  try { localStorage.setItem(SPECTRUM_DISPLAY[which].key, JSON.stringify(s)); } catch { /* storage off */ }
}
/** Olivero–Longbothum Voigt FWHM (0.02 %), the same formula the engine uses. */
function voigtFWHM(g, l) { return 0.5346 * l + Math.sqrt(0.2166 * l * l + g * g); }
function effectiveFWHM(p) { return p.kind === 'voigt' ? voigtFWHM(p.gaussianFWHM, p.lorentzianFWHM) : p.kind === 'sticks' ? 0 : p.fwhm; }
/** analysis.spectrum parameters for a profile. */
function profileParams(p) {
  const o = { shape: p.kind, fwhm: p.fwhm };
  if (p.kind === 'voigt') { o.gaussianFWHM = p.gaussianFWHM; o.lorentzianFWHM = p.lorentzianFWHM; }
  if (p.kind === 'pseudoVoigt') o.eta = p.eta;
  return o;
}
/** Runs `fn` at most once at a time; calls made while it runs collapse into one more run afterwards. */
function coalesce(fn) {
  let running = false, again = false;
  const run = async () => {
    if (running) { again = true; return; }
    running = true;
    try { do { again = false; await fn(); } while (again); } finally { running = false; }
  };
  return run;
}
/**
 * Line-shape picker plus the width controls that shape needs (the macOS LineShapeControls). Mutates `profile`
 * and calls onChange() on every change. opts: {unit, min, max, step, digits}.
 */
function lineShapeControls(profile, { unit, min, max, step, digits, hint }, onChange) {
  // display: contents, so the picker and each width control wrap one by one inside the surrounding .chart-tools row.
  const root = h('span', { style: { display: 'contents' } });
  const widths = h('span', { style: { display: 'contents' } });
  const kind = select(LINE_SHAPES, profile.kind, (v) => { profile.kind = v; renderWidths(); onChange(); });
  kind.title = hint || 'Line shape used to broaden the sticks';
  const voigtOut = h('span', { style: { color: 'var(--text-2)', fontVariantNumeric: 'tabular-nums' }, title: 'FWHM of the resulting Voigt band' });
  const showVoigt = () => { voigtOut.textContent = `→ ${effectiveFWHM(profile).toFixed(digits)}`; voigtOut.title = `FWHM of the resulting Voigt band: ${effectiveFWHM(profile).toFixed(digits + 1)} ${unit}`; };
  function slider(label, key, title, lo = min, hi = max, st = step, dg = digits, u = unit) {
    const set = (v) => { profile[key] = v; if (profile.kind === 'voigt') showVoigt(); onChange(); };
    // A typed width may lie outside the slider's range (very narrow or very broad bands).
    const out = sliderValueField({ value: profile[key], min: key === 'eta' ? 0 : 0.0001, max: key === 'eta' ? 1 : hi * 10, digits: dg, suffix: u, label, width: u ? 72 : 46,
      commit: (v) => { r.value = v; set(v); } });
    const r = h('input', { type: 'range', min: lo, max: hi, step: st, value: Math.min(hi, Math.max(lo, profile[key])), title, style: { width: '70px' },
      oninput: () => { out.show(Number(r.value)); set(Number(r.value)); } });
    return [h('label', { title }, label), r, out];
  }
  function renderWidths() {
    clear(widths);
    switch (profile.kind) {
      case 'gaussian': case 'lorentzian':
        widths.append(...slider('FWHM', 'fwhm', `Full width at half maximum (${unit})`)); break;
      case 'pseudoVoigt':
        widths.append(...slider('FWHM', 'fwhm', `Full width at half maximum (${unit})`),
          ...slider('η', 'eta', 'Lorentzian fraction: η·Lorentzian + (1 − η)·Gaussian, same FWHM', 0, 1, 0.01, 2, ''));
        break;
      case 'voigt':
        widths.append(...slider('Gauss', 'gaussianFWHM', `Gaussian FWHM (${unit})`), ...slider('Lorentz', 'lorentzianFWHM', `Lorentzian FWHM (${unit})`), voigtOut);
        showVoigt(); break;
      default: break; // sticks only: no widths
    }
  }
  renderWidths();
  root.append(kind, widths);
  return root;
}

const ZOOM_HINT = 'Ctrl+wheel: zoom. Wheel or drag: move the zoomed plot. Double-click: show everything';

/** "Mirror image" for circular dichroism: the calculation was made for one enantiomer, the other has the opposite spectrum. */
function mirrorBox(st, onChange) {
  const box = h('input', { type: 'checkbox', checked: !!st.mirror, onchange: () => { st.mirror = box.checked; onChange(); } });
  return h('label.check', { title: 'Show the spectrum of the other enantiomer: every sign turned round. The structure stays as it is' }, box, 'Mirror image');
}
/** The single conformers' curves of an averaged spectrum. */
const behindCurves = (s) => s.conformers?.map((c) => decodeF32(c.yB64));
/** x range and tallest band of a computed spectrum, to fit a measured one to: "Sticks only" has no curve, so the sticks and
 *  the measured spectrum itself give them (then the chart has to be told: `xRange`). */
function plottedExtent(s, x, y, measured) {
  if (x.length) return { range: [Math.min(x[0], x[x.length - 1]), Math.max(x[0], x[x.length - 1])], y };
  const xs = [...s.sticks.map((k) => k.x), ...(measured || [])];
  return { range: [Math.min(...xs), Math.max(...xs)], y: s.sticks.map((k) => k.height), fixed: !!measured };
}
const labelledSticks = (s, ensemble) => (s.conformers ? s.sticks.map((k) => ({ ...k, label: `${ensemble.nameOf(s.conformers[k.conformer].docId)}, ${k.label || ''}` })) : s.sticks);

/** A spectrum as CSV: curve (with the single conformers), sticks, populations and the measured spectrum. */
function spectrumTable(s, overlay, xUnit, ensemble) {
  const cell = (v) => (/[",\n]/.test(String(v)) ? `"${String(v).replace(/"/g, '""')}"` : v);
  const x = decodeF32(s.xB64), y = decodeF32(s.yB64), more = behindCurves(s) || [];
  const names = (s.conformers || []).map((c) => ensemble.nameOf(c.docId));
  let csv = [s.xLabel, more.length ? `mean ${s.yLabel}` : s.yLabel, ...names].map(cell).join(',') + '\n';
  for (let i = 0; i < x.length; i++) csv += [x[i], y[i], ...more.map((c) => c[i])].join(',') + '\n';
  csv += '\nstick x,height,label\n' + labelledSticks(s, ensemble).map((k) => [k.x, k.height, k.label || ''].map(cell).join(',')).join('\n');
  if (s.ensemble) csv += `\n\nconformer,${s.ensemble.basis} (Eh),relative (kcal/mol),population at ${s.ensemble.temperature} K\n` + s.ensemble.rows.map((r) => [r.name, r.energy, r.relativeKcal, r.population].map(cell).join(',')).join('\n');
  if (overlay) csv += `\n\nmeasured x (${xUnit}),y as plotted\n` + Array.from(overlay.x, (v, i) => `${v},${overlay.y[i]}`).join('\n');
  return csv + '\n';
}

// ---------- Vibrations ----------
function buildVibrations(app, d, body) {
  const left = h('div.pane.fixed', { style: { width: '330px', padding: 0 } });
  const right = h('div.pane.chart');
  body.append(left, right);
  const table = h('table.list.vib-table');
  left.append(table);
  const vp = app.viewport;
  const st = d.cache.vib || (d.cache.vib = { mode: null, amplitude: 0.5, speed: 1, arrows: false, kind: 'ir', scale: 1, playing: false });
  if (d.cache.vibKind) { st.kind = d.cache.vibKind; delete d.cache.vibKind; }
  if (st.kind === 'vcd' && !d.summary.hasVCD) { st.kind = 'ir'; app.status('This output has no VCD rotational strengths (Gaussian: freq=VCD; ORCA: DOVCD true in %freq)'); }
  const display = loadSpectrumDisplay('vibrational'); // line shape + %T, remembered for every document
  const amp = h('input', { type: 'range', min: 0.05, max: 1.5, step: 0.05, value: st.amplitude, style: { width: '80px' }, oninput: () => { st.amplitude = Number(amp.value); ampOut.show(st.amplitude); vp.setVibrationParams({ amplitude: st.amplitude }); } });
  const ampOut = sliderValueField({ value: st.amplitude, min: 0.05, max: 5, digits: 2, suffix: 'Å', label: 'Amplitude', width: 54,
    commit: (v) => { st.amplitude = v; amp.value = v; vp.setVibrationParams({ amplitude: v }); } });
  const speed = h('input', { type: 'range', min: 0.2, max: 3, step: 0.1, value: st.speed, style: { width: '80px' }, oninput: () => { st.speed = Number(speed.value); vp.setVibrationParams({ speed: st.speed }); } });
  const arrows = h('input', { type: 'checkbox', checked: st.arrows, onchange: () => { st.arrows = arrows.checked; applyMode(); } });
  const playBtn = h('button.btn.small', { onclick: () => { st.playing = !st.playing; applyMode(); } });
  const measured = measuredControls(app, d, { kind: () => st.kind, onChange: () => plot() });
  const kind = segmented([{ value: 'ir', label: 'IR' }, { value: 'raman', label: 'Raman' },
    ...(d.summary.hasVCD ? [{ value: 'vcd', label: 'VCD', title: 'Vibrational circular dichroism, Δε = ε(left) − ε(right)' }] : [])], st.kind,
  (v) => { st.kind = v; chart.view = null; showUnits(); ensemble.refresh(); measured.render(); loadSpectrum(); });
  const mirror = mirrorBox(st, () => loadSpectrum());
  const ensemble = ensembleControls(app, d, { has: (s) => s.modeCount > 0 && (st.kind !== 'vcd' || s.hasVCD), onChange: () => loadSpectrum() });
  // IR in %Transmittance (the default) or the absorbance-like intensity; Raman is always intensity.
  const units = segmented([{ value: 't', label: '%T', title: 'Transmittance T = 100·10^(−k·I), k chosen so the strongest band reaches 15 %T' },
    { value: 'a', label: 'Absorbance', title: 'Absorbance-like IR intensity (km/mol)' }], display.transmittance ? 't' : 'a',
  (v) => { display.transmittance = v === 't'; saveSpectrumDisplay('vibrational', display); loadSpectrum(); });
  const showUnits = () => { units.style.display = st.kind === 'ir' ? '' : 'none'; mirror.style.display = st.kind === 'vcd' ? '' : 'none'; };
  showUnits();
  const scale = h('input', { type: 'number', min: 0.8, max: 1.1, step: 0.001, value: st.scale, style: { width: '60px' }, title: 'Frequency scale factor', onchange: () => { st.scale = Number(scale.value); loadSpectrum(); } });
  const shapeTools = lineShapeControls(display.profile, { unit: 'cm⁻¹', min: 1, max: 100, step: 1, digits: 0,
    hint: 'Line shape. IR and Raman curves are peak-height normalised: an isolated band peaks at its intensity for every shape. VCD bands keep their area' },
    () => { saveSpectrumDisplay('vibrational', display); loadSpectrum(); });
  const canvas = h('canvas.chart-canvas'), missing = h('div.empty', { hidden: true }), exportSlot = h('span');
  right.append(h('div.chart-tools', {}, playBtn, h('label', {}, 'Amplitude'), amp, ampOut, h('label', {}, 'Speed'), speed, h('label.check', {}, arrows, 'Arrows')),
    h('div.chart-tools', {}, kind, units, mirror, h('label', {}, 'Scale'), scale, h('span', { style: { flex: 1 } }), ensemble.button,
      exportSlot,
      h('button.btn.small', { title: 'Export this mode as an animated GIF or video', onclick: () => app.command('file.exportAnimation', { source: 'vibration', mode: st.mode }) }, 'GIF…')),
    h('div.chart-tools', {}, shapeTools, peakControls(() => plot()), measured.el), ensemble.el, missing, canvas);
  canvas.title = ZOOM_HINT;
  const chart = new XYChart(canvas, { zoom: true, onPick: (s) => { if (s.conformer == null || spectrum.conformers[s.conformer].docId === d.docId) selectMode(s.sourceIndex); } });
  exportSlot.append(chartExportButton(chart, { name: () => `${d.name.replace(/\.[^.]+$/, '')}-${st.kind}`, csv: () => spectrumTable(spectrum, overlay, 'cm-1', ensemble) }));
  let modes = [];
  let geometry = null;
  let spectrum = null, overlay = null;

  function selectMode(idx) {
    st.mode = idx; st.playing = true; applyMode();
    table.querySelector(`tr[data-i="${idx}"]`)?.scrollIntoView({ block: 'nearest' });
  }
  /** The selected mode's row stands out (accent bar); while it is being animated it is filled with the accent colour. */
  function markRows() {
    for (const tr of table.querySelectorAll('tr[data-i]')) {
      const on = st.mode != null && Number(tr.dataset.i) === st.mode;
      tr.classList.toggle('on', on);
      tr.classList.toggle('playing', on && st.playing);
    }
  }
  function applyMode() {
    const m = modes.find((x) => x.index === st.mode);
    playBtn.innerHTML = st.playing ? 'Stop' : 'Animate';
    chart.select(st.mode);
    markRows();
    if (!m) { vp.stopVibration(); vp.showArrows(null); return; }
    const base = geometry && geometry.atoms.length === m.displacements.length ? geometry.atoms.map((a) => a.pos) : null;
    if (st.playing) vp.startVibration(m.displacements, { amplitude: st.amplitude, speed: st.speed, base }); else vp.stopVibration();
    vp.showArrows(st.arrows ? m.displacements : null, 1.6, base);
    app.status(`Mode ${m.index + 1}: ${m.frequency.toFixed(1)} cm⁻¹${m.symmetry ? ' (' + m.symmetry + ')' : ''}`);
  }
  const loadSpectrum = coalesce(async () => {
    try {
      // The engine's default range is 0–4000 cm⁻¹; widen it so high modes (e.g. O–H/N–H stretches above
      // 4000 at low levels of theory) and their line shape tails stay on the plot.
      const top = modes.reduce((mx, m) => Math.max(mx, (m.frequency || 0) * (st.scale || 1)), 0);
      const xMax = Math.max(4000, Math.ceil((top + 4 * (effectiveFWHM(display.profile) || 10) + 100) / 500) * 500);
      const percentT = st.kind === 'ir' && display.transmittance;
      spectrum = await requestAveraged(ensemble, (more) => request('analysis.spectrum', { docId: d.docId, kind: st.kind, ...profileParams(display.profile), transmittance: percentT, scale: st.scale,
        ...(st.kind === 'vcd' && st.mirror ? { enantiomer: true } : {}), xMin: 0, xMax, points: xMax, ...more }));
      missing.hidden = true; canvas.style.display = '';
      plot();
      chart.select(st.mode);
    } catch (e) { spectrum = null; chart.set(null); missing.textContent = e.message; missing.hidden = false; canvas.style.display = 'none'; app.status(`Spectrum: ${e.message}`); }
  });
  /** Draws the loaded spectrum, with the measured one over it. */
  function plot() {
    if (!spectrum) return;
    // An engine without %T support answers with intensities (no `transmittance` flag): plot those as they are.
    const isT = spectrum.transmittance === true;
    const x = decodeF32(spectrum.xB64), y = decodeF32(spectrum.yB64);
    const on = plottedExtent(spectrum, x, y, measured.range('cm-1'));
    const peak = isT ? -Math.log10(Math.max(1e-4, on.y.reduce((a, v) => Math.min(a, v), 100) / 100)) : on.y.reduce((a, v) => Math.max(a, Math.abs(v)), 0);
    overlay = measured.overlay({ xUnit: 'cm-1', range: on.range, percentT: isT, epsilon: false, deltaEpsilon: spectrum.kind === 'vcd' ? 1000 : 0, top: peak });
    chart.set({ x, y, sticks: labelledSticks(spectrum, ensemble), xLabel: spectrum.xLabel, yLabel: spectrum.yLabel, reversed: spectrum.xAxisReversed, overlay, behind: behindCurves(spectrum), sticksAbsolute: !!spectrum.conformers, legend: spectrum.conformers && ensemble.legend(),
      ...(on.fixed ? { xRange: on.range } : {}),
      ...(peakSettings.on ? { peaks: findPeaks({ x, y, sticks: spectrum.sticks, baseline: isT ? 100 : 0 }, peakSettings.percent, (v) => v.toFixed(0)) } : {}),
      ...(isT ? { yRange: [0, 105], baseline: 100, sticksAbsolute: true } : {}) });
  }
  (async () => {
    try {
      const r = d.cache.modesResult || (d.cache.modesResult = await request('analysis.modes', { docId: d.docId }));
      modes = r.modes || []; geometry = r.geometry || null;
    } catch (e) { left.append(h('div.empty', {}, e.message)); return; }
    const hasRaman = modes.some((m) => m.ramanActivity != null), hasVCD = modes.some((m) => m.rotationalStrength != null);
    const hasLabel = modes.some((m) => m.label && !/cm/.test(m.label));
    table.append(h('tr', {}, h('th', {}, '#'), h('th.num', {}, 'cm⁻¹'), h('th.num', {}, 'IR'), hasRaman ? h('th.num', {}, 'Raman') : null,
      hasVCD ? h('th.num', { title: 'VCD rotational strength (10⁻⁴⁴ esu² cm²)' }, 'R') : null, h('th', {}, 'Sym'), hasLabel ? h('th', {}, 'Character') : null));
    for (const m of modes) {
      table.append(h('tr', { dataset: { i: m.index }, onclick: () => selectMode(m.index) },
        h('td.vib-idx', {}, m.index + 1), h('td.num' + (m.frequency < 0 ? '.imag' : ''), {}, m.frequency < 0 ? `${Math.abs(m.frequency).toFixed(1)}i` : m.frequency.toFixed(1)),
        h('td.num', {}, fmt(m.irIntensity, 1)), hasRaman ? h('td.num', {}, fmt(m.ramanActivity, 1)) : null,
        hasVCD ? h('td.num', {}, fmt(m.rotationalStrength, 1)) : null, h('td', {}, m.symmetry || ''),
        hasLabel ? h('td', { title: m.label }, m.label) : null));
    }
    if (app.pendingMode !== undefined) { const pm = app.pendingMode; app.pendingMode = undefined; if (pm == null) { st.playing = false; applyMode(); } else selectMode(pm); }
    else { applyMode(); if (st.mode != null) table.querySelector(`tr[data-i="${st.mode}"]`)?.scrollIntoView({ block: 'nearest' }); }
    loadSpectrum();
  })();
  const off = app.on('show-mode', (idx) => {
    if (!modes.length) { app.pendingMode = idx; return; }
    if (idx == null) { st.playing = false; applyMode(); } else selectMode(idx);
  });
  return {
    dispose() { vp.stopVibration(); vp.showArrows(null); chart.ro.disconnect(); ensemble.dispose(); st.playing = false; off(); },
  };
}

// ---------- UV-Vis ----------
function buildUVVis(app, d, body) {
  const left = h('div.pane.fixed', { style: { width: '300px', padding: 0 } });
  const right = h('div.pane.chart');
  body.append(left, right);
  const st = d.cache.uv || (d.cache.uv = { unit: 'nm' });
  if (d.cache.uvKind) { st.kind = d.cache.uvKind; delete d.cache.uvKind; }
  if (st.kind === 'ecd' && !d.summary.hasECD) { st.kind = 'uvvis'; app.status('This output has no rotatory strengths for an ECD spectrum'); }
  const isECD = () => st.kind === 'ecd';
  const kind = segmented([{ value: 'uvvis', label: 'UV-Vis' }, { value: 'ecd', label: 'ECD', title: 'Electronic circular dichroism, Δε = ε(left) − ε(right)' }], st.kind || 'uvvis',
    (v) => { st.kind = v; showTools(); ensemble.refresh(); measured.render(); load(); });
  const gauge = segmented([{ value: 'length', label: 'Length', title: 'Rotatory strengths in the length gauge. They depend on the origin in a finite basis set' },
    { value: 'velocity', label: 'Velocity', title: 'Rotatory strengths in the velocity gauge (independent of the origin). Both agree in a complete basis set' }], st.gauge || 'length', (v) => { st.gauge = v; load(); });
  const mirror = mirrorBox(st, () => load());
  const shift = h('input', { type: 'number', min: -5, max: 5, step: 0.05, value: st.shift || 0, style: { width: '56px' },
    onchange: () => { const v = Number(shift.value); st.shift = Number.isFinite(v) ? Math.max(-5, Math.min(5, v)) : 0; shift.value = st.shift; load(); } });
  const ensemble = ensembleControls(app, d, { has: (s) => s.excitedStateCount > 0 && (!isECD() || s.hasECD), onChange: () => load() });
  let gauges = ['length', 'velocity'];
  const showTools = () => { kind.style.display = d.summary.hasECD ? '' : 'none'; mirror.style.display = isECD() ? '' : 'none'; gauge.style.display = isECD() && gauges.length > 1 ? '' : 'none'; };
  showTools();
  const display = loadSpectrumDisplay('electronic'); // line shape, widths in eV, remembered for every document
  const canvas = h('canvas.chart-canvas');
  const axis = segmented([{ value: 'wavelengthNM', label: 'nm' }, { value: 'energyEV', label: 'eV' }, { value: 'wavenumber', label: 'cm⁻¹' }], st.axis || 'wavelengthNM', (v) => { st.axis = v; chart.view = null; load(); });
  const shapeTools = lineShapeControls(display.profile, { unit: 'eV', min: 0.02, max: 1, step: 0.01, digits: 2,
    hint: 'Line shape. Bands are broadened in energy (widths in eV) and area-normalised: ∫ε dν̃ ∝ f for every shape' },
  () => { saveSpectrumDisplay('electronic', display); load(); });
  let computed = null;   // the spectrum on show, before the measured one
  let overlay = null;
  const measured = measuredControls(app, d, { kind: () => (isECD() ? 'ecd' : 'uvvis'), onChange: () => load() });   // the plotted range follows it
  const chart = new XYChart(canvas, { zoom: true, onPick: (s) => { if (s.conformer == null || computed.conformers[s.conformer].docId === d.docId) mark(s.sourceIndex); } });
  canvas.title = ZOOM_HINT;
  const X_NAMES = { wavelengthNM: 'nm', energyEV: 'eV', wavenumber: 'cm-1' };
  right.append(h('div.chart-tools', {}, kind, axis, gauge, mirror,
    h('label', { title: 'Added to every excitation energy (eV) to correct a systematic error of the method; negative moves the bands to the red' }, 'Shift'), shift, h('span', {}, 'eV'),
    h('span', { style: { flex: 1 } }), ensemble.button, chartExportButton(chart, { name: () => `${d.name.replace(/\.[^.]+$/, '')}-${isECD() ? 'ecd' : 'uvvis'}`, csv: () => spectrumTable(computed, overlay, X_NAMES[st.axis || 'wavelengthNM'], ensemble) })),
  h('div.chart-tools', {}, shapeTools, peakControls(() => computed && plot(st.axis || 'wavelengthNM')), measured.el), ensemble.el, canvas);
  const X_UNIT = { wavelengthNM: 'nm', energyEV: 'eV', wavenumber: 'cm-1' };
  function plot(ax) {
    const x = decodeF32(computed.xB64), y = decodeF32(computed.yB64);
    const on = plottedExtent(computed, x, y, measured.range(X_UNIT[ax]));
    const cd = computed.kind === 'ecd';
    overlay = measured.overlay({ xUnit: X_UNIT[ax], range: on.range, percentT: false, epsilon: !cd, deltaEpsilon: cd ? 1 : 0, top: on.y.reduce((a, v) => Math.max(a, Math.abs(v)), 0) });
    chart.set({ x, y, sticks: labelledSticks(computed, ensemble), xLabel: computed.xLabel, yLabel: computed.yLabel, reversed: computed.xAxisReversed, stickColor: 'rgba(140,90,200,0.9)',
      behind: behindCurves(computed), sticksAbsolute: !!computed.conformers, legend: computed.conformers && ensemble.legend(), overlay, ...(on.fixed ? { xRange: on.range } : {}),
      ...(peakSettings.on ? { peaks: findPeaks({ x, y, sticks: computed.sticks }, peakSettings.percent, (v) => v.toFixed(ax === 'energyEV' ? 2 : 0)) } : {}) });
  }
  const table = h('table.list'); left.append(table);
  // The selected state's orbital pairs and pictures (difference density, hole/electron, NTOs; densities.js).
  const excited = buildExcitedPanel(app, d);
  body.insertBefore(excited.el, right);
  excited.el.hidden = excited.selected == null;   // its room goes to the spectrum until a state is picked
  left.append(h('div.empty', { style: { padding: '8px 10px' } }, 'Pick a state here or in the spectrum to see where its electron goes.'));
  const offExcited = app.on('excited-state-select', (i) => mark(i));
  function mark(i) { excited.el.hidden = i == null && excited.selected == null; chart.select(i); for (const tr of table.querySelectorAll('tr[data-i]')) tr.classList.toggle('on', Number(tr.dataset.i) === i); excited.select(i); }
  /**
   * Plot window from the state wavelengths (as the macOS panel does: 60 nm below the shortest, 120 nm above the
   * longest), converted to the chosen axis. Without it the engine pads by 12 FWHM for Lorentzian-type shapes, which
   * stretches the plot far into the infrared. Null when the states are unknown (the engine default applies).
   */
  function plotRange(states, ax) {
    const nms = states.map((x) => (x.energyEV > 0 ? 1239.841984 / Math.max(0.05, x.energyEV + (st.shift || 0)) : x.wavelengthNM || 0)).filter((x) => x > 0);
    if (!nms.length) return null;
    const mn = Math.min(...nms), mx = Math.max(...nms);
    let lo = Math.max(Math.min(100, mn * 0.9), mn - 60), hi = mx + 120;
    // A measured spectrum widens the plot to what it covers (within reason: not into the near infrared).
    const m = measured.range('nm');
    if (m) { lo = Math.min(lo, Math.max(150, m[0])); hi = Math.max(hi, Math.min(m[1], 1000)); }
    if (ax === 'energyEV') return [1239.841984 / hi, 1239.841984 / lo];
    if (ax === 'wavenumber') return [1e7 / hi, 1e7 / lo];
    return [lo, hi];
  }
  const load = coalesce(async () => {
    try {
      // Stick heights are in the curve's units (ε); the oscillator strengths come from doc.result.
      let states = [];
      try { states = (d.cache.result || (d.cache.result = await request('doc.result', { docId: d.docId }))).excitedStates || []; } catch { /* table shows ε only */ }
      const ax = st.axis || 'wavelengthNM';
      const range = plotRange(states, ax), cd = isECD();
      if (cd && states.length) gauges = [['length', 'rotatoryLength'], ['velocity', 'rotatoryVelocity']].filter(([, k]) => states.some((x) => x[k] != null)).map(([g]) => g);
      const s = await requestAveraged(ensemble, (more) => request('analysis.spectrum', { docId: d.docId, kind: cd ? 'ecd' : 'uvvis', ...profileParams(display.profile), scale: 1, axis: ax,
        ...(range ? { xMin: range[0], xMax: range[1] } : {}), ...(st.shift ? { shift: st.shift } : {}),
        ...(cd ? { gauge: st.gauge && gauges.includes(st.gauge) ? st.gauge : gauges[0], enantiomer: !!st.mirror } : {}), ...more }));
      computed = s;
      if (s.gauges?.length) { gauges = s.gauges; showTools(); gauge.setValue(s.gauge); }
      plot(ax);
      const unit = { wavelengthNM: 'nm', energyEV: 'eV', wavenumber: 'cm⁻¹' }[st.axis || 'wavelengthNM'];
      clear(table).append(h('tr', {}, h('th', {}, 'State'), h('th.num', {}, unit), h('th.num', {}, 'eV'), h('th.num', {}, 'f'),
        cd ? h('th.num', { title: `Rotatory strength (10⁻⁴⁰ erg esu cm/G), ${s.gauge} gauge, as in the file` }, 'R') : null));
      s.sticks.forEach((k) => {
        if (k.conformer != null && s.conformers[k.conformer].docId !== d.docId) return;   // the table is this document's
        const es = states.find((x) => x.index === k.sourceIndex) || states[k.sourceIndex];
        table.append(h('tr', { dataset: { i: k.sourceIndex }, onclick: () => mark(k.sourceIndex) }, h('td', {}, k.label || k.sourceIndex + 1),
          h('td.num', {}, k.x.toFixed(unit === 'eV' ? 3 : 1)), h('td.num', {}, es ? fmt(es.energyEV, 3) : '–'), h('td.num', {}, es ? fmt(es.oscillatorStrength, 4) : '–'),
          cd ? h('td.num', {}, es ? fmt(s.gauge === 'velocity' ? es.rotatoryVelocity : es.rotatoryLength, 2) : '–') : null));
      });
      if (excited.selected != null) mark(excited.selected); // the state whose picture is on show stays selected
    } catch (e) { chart.set(null); clear(table).append(h('tr', {}, h('td', {}, e.message))); }
  });
  load();
  return { dispose() { chart.ro.disconnect(); ensemble.dispose(); excited.dispose(); offExcited(); } };
}

// ---------- Trajectory ----------
const KCAL = 627.5095;

/** The energy chart with a fractional playhead and the converged final step marked. */
class TrajectoryChart extends XYChart {
  draw() {
    super.draw();
    const d = this.data;
    if (!d || !d.x || !d.x.length || !this.canvas.clientWidth) return;
    const ctx = this.canvas.getContext('2d'); // super.draw left the DPR transform in place
    const b = this.bounds(), lay = this.layout();
    const css = (n, f) => cssColour(n) || f;
    const top = b.ymax * 1.08, y0 = Math.min(0, b.ymin);
    const yPx = (y) => lay.T + lay.ph - ((y - y0) / (top - y0)) * lay.ph;
    ctx.save();
    ctx.beginPath(); ctx.rect(lay.L, lay.T, lay.pw, lay.ph); ctx.clip();
    if (this.playhead != null) {
      const px = this.xToPx(this.playheadX != null ? this.playheadX : this.playhead + 1, b, lay);
      ctx.strokeStyle = css('--accent', '#3478f6'); ctx.globalAlpha = 0.55; ctx.lineWidth = 1.5;
      ctx.beginPath(); ctx.moveTo(px, lay.T); ctx.lineTo(px, lay.T + lay.ph); ctx.stroke(); ctx.globalAlpha = 1;
    }
    ctx.restore(); // the final-step ring may overlap the plot border
    // Scan / IRC profile: the highest point (the transition state of an IRC) as a red diamond with its label.
    const pk = this.peakMark;
    if (pk && pk.dataIndex != null && pk.dataIndex < d.x.length) {
      const px = this.xToPx(d.x[pk.dataIndex], b, lay), py = yPx(d.y[pk.dataIndex]);
      const col = css('--danger', '#d93a3a');
      ctx.fillStyle = col;
      ctx.beginPath(); ctx.moveTo(px, py - 7); ctx.lineTo(px + 6, py); ctx.lineTo(px, py + 7); ctx.lineTo(px - 6, py); ctx.closePath(); ctx.fill();
      if (pk.label) {
        ctx.font = '11px "Segoe UI", sans-serif'; ctx.textBaseline = 'middle';
        const right = px + 10 + ctx.measureText(pk.label).width < lay.L + lay.pw;
        ctx.textAlign = right ? 'left' : 'right';
        ctx.fillText(pk.label, right ? px + 10 : px - 10, Math.max(lay.T + 8, py));
      }
    }
    // Final step: a ring (green when the optimizer reported convergence) and a label.
    const m = this.finalMark;
    if (m && m.dataIndex != null && m.dataIndex < d.x.length) {
      const px = this.xToPx(d.x[m.dataIndex], b, lay), py = yPx(d.y[m.dataIndex]);
      const col = m.converged === true ? css('--ok', '#1f8a4c') : m.converged === false ? css('--warn', '#b26a00') : css('--text-2', '#888');
      ctx.strokeStyle = col; ctx.lineWidth = 2;
      ctx.beginPath(); ctx.arc(px, py, 8, 0, Math.PI * 2); ctx.stroke();
      if (m.label) {
        ctx.font = '11px "Segoe UI", sans-serif'; ctx.fillStyle = col; ctx.textBaseline = 'bottom';
        const tw = ctx.measureText(m.label).width;
        ctx.textAlign = px + 10 + tw > lay.L + lay.pw ? 'right' : 'left';
        ctx.fillText(m.label, ctx.textAlign === 'right' ? px - 10 : px + 10, Math.max(lay.T + 14, py - 11));
      }
    }
  }
}

/**
 * Frame coordinates for the player: one `doc.frameCoordinates` call (all frames as one Float32 array), or, from an
 * engine without it, every frame through `doc.molecule`. Cached on the document.
 */
async function loadFrameData(d, n, onProgress) {
  if (d.cache.trajData && d.cache.trajData.count === n) return d.cache.trajData;
  let out = null;
  try {
    const r = await request('doc.frameCoordinates', { docId: d.docId });
    const xyz = decodeF32(r.positionsB64);
    out = { count: r.count, atomCounts: r.atomCounts, xyz, sameTopology: r.sameTopology, mols: new Map() };
  } catch (e) {
    if (e.code && e.code !== 'bad_request') throw e; // older engine: "unknown method" is a bad_request
    const mols = new Map(), counts = [], same = [], parts = [];
    const key = (m) => m.atoms.map((a) => a.z).join(',') + '|' + m.bonds.map((b) => Math.min(b.a, b.b) + '-' + Math.max(b.a, b.b)).sort().join(',');
    let prev = null;
    for (let k = 0; k < n; k++) {
      const m = await request('doc.molecule', { docId: d.docId, frame: k });
      mols.set(k, m);
      counts.push(m.atoms.length);
      const kk = key(m); same.push(k > 0 && kk === prev); prev = kk;
      const f = new Float32Array(m.atoms.length * 3);
      m.atoms.forEach((a, i) => { f[3 * i] = a.pos[0]; f[3 * i + 1] = a.pos[1]; f[3 * i + 2] = a.pos[2]; });
      parts.push(f);
      onProgress?.(k + 1);
    }
    const xyz = new Float32Array(parts.reduce((s, f) => s + f.length, 0));
    let o = 0; for (const f of parts) { xyz.set(f, o); o += f.length; }
    out = { count: n, atomCounts: counts, xyz, sameTopology: same, mols };
  }
  // Byte offsets per frame and topology groups (frames between rebonds share the drawn bonds).
  out.offsets = new Int32Array(out.count + 1);
  out.group = new Int32Array(out.count);
  for (let k = 0; k < out.count; k++) {
    out.offsets[k + 1] = out.offsets[k] + out.atomCounts[k] * 3;
    out.group[k] = k === 0 ? 0 : out.sameTopology[k] ? out.group[k - 1] : out.group[k - 1] + 1;
  }
  d.cache.trajData = out;
  return out;
}

/**
 * Profile data for the player (doc.profileCoordinates: every point's geometry in one Float32 array, same shape as
 * doc.frameCoordinates). Cached on the document.
 */
async function loadProfileData(d) {
  if (d.cache.profileData) return d.cache.profileData;
  const r = await request('doc.profileCoordinates', { docId: d.docId });
  const out = { count: r.count, atomCounts: r.atomCounts, xyz: decodeF32(r.positionsB64), sameTopology: r.sameTopology, mols: new Map() };
  out.offsets = new Int32Array(out.count + 1);
  out.group = new Int32Array(out.count);
  for (let k = 0; k < out.count; k++) {
    out.offsets[k + 1] = out.offsets[k] + out.atomCounts[k] * 3;
    out.group[k] = k === 0 ? 0 : out.sameTopology[k] ? out.group[k - 1] : out.group[k - 1] + 1;
  }
  d.cache.profileData = out;
  return out;
}

/**
 * Trajectory tab. A relaxed scan or IRC (macOS 6dae04d TrajectoryView + ReactionProfileView) shows its energy profile
 * against the scanned / path coordinate first (doc.profile; clicking a point or playing shows that geometry), with
 * "Optimisation Steps" beside it for the steps the output also holds.
 */
function buildTrajectory(app, d, body) {
  const hasProfile = d.summary.profilePointCount > 1, hasSteps = d.summary.frameCount > 1;
  const st = d.cache.traj || (d.cache.traj = {});
  if (!hasProfile) st.source = 'steps';
  else if (!hasSteps || st.source !== 'steps') st.source = 'profile';
  let cur = null;
  function build() {
    cur?.dispose();
    clear(body);
    let header = null;
    if (hasProfile) {
      const name = d.summary.profileKind === 'irc' ? 'IRC Path' : 'Scan Profile';
      header = hasSteps
        ? h('div.row', {}, segmented([{ value: 'profile', label: name, title: 'Energy along the scanned or path coordinate; click a point to see its geometry' },
          { value: 'steps', label: 'Optimisation Steps', title: 'Every geometry step of the output' }], st.source, (v) => { st.source = v; build(); }))
        : h('div.row', {}, h('b', {}, name));
    }
    cur = buildPlayer(app, d, body, st.source === 'profile', header);
  }
  build();
  return { onMolecule() { cur?.onMolecule(); }, dispose() { cur?.dispose(); cur = null; } };
}

function buildPlayer(app, d, body, prof, header) {
  const left = h('div.pane.fixed.traj-controls', { style: { width: '360px' } });
  const right = h('div.pane.chart');
  body.append(left, right);
  if (header) left.append(header);
  const n = prof ? d.summary.profilePointCount : d.summary.frameCount;
  // The document geometry is the last frame, except for PDB models, docked poses and MOL2 sets, which open on the first.
  // A profile's points are not the document geometry (-1: the first one shown is fetched with its bonds).
  let home = prof ? -1 : ['pdb', 'pdbqt', 'mol2'].includes(d.summary.format) ? 0 : n - 1;
  const steps = d.cache.traj || (d.cache.traj = {});
  const st = prof ? (d.cache.trajProfile || (d.cache.trajProfile = {})) : steps;
  if (prof && steps.autoplay) { st.autoplay = true; steps.autoplay = false; } // Play button / smoke trajectory:play
  const fresh = st.frame == null; // no frame chosen yet: follows the engine's `home` once doc.frames has answered
  if (fresh) st.frame = prof ? 0 : home;
  const poses = !prof && d.summary.format === 'pdbqt', titled = poses || (!prof && ['mol2', 'sdf'].includes(d.summary.format));
  if (st.fps == null) st.fps = 4;
  if (st.mode == null) st.mode = st.loop === false ? 'once' : 'loop';
  if (st.smooth == null) st.smooth = !titled; // poses and separate molecules: nothing in between to show
  st.playing = false; // export.js clears this to stop the player; a rebuilt tab starts paused
  const vp = app.viewport;

  // ----- controls -----
  const slider = h('input', { type: 'range', 'aria-label': 'Frame', min: 0, max: Math.max(1, n - 1), step: 'any', value: st.frame, style: { flex: '1' },
    oninput: () => { pause(); seek(Number(slider.value)); }, onchange: () => go(Math.round(Number(slider.value))) });
  const label = h('span', { style: { fontVariantNumeric: 'tabular-nums', minWidth: '78px', textAlign: 'right', fontSize: '12px' } });
  const fps = h('input', { type: 'number', min: 0.25, max: 60, step: 0.25, value: st.fps, style: { width: '58px' },
    title: prof ? 'Playback speed in profile points per second' : 'Playback speed in optimisation steps (frames) per second',
    onchange: () => { st.fps = Math.min(60, Math.max(0.25, Number(fps.value) || 4)); fps.value = st.fps; } });
  const iconBtn = (title, icon, onclick) => h('button.icon-btn', { title, innerHTML: icon, onclick });
  const play = h('button.btn.small.primary', { style: { minWidth: '64px' }, onclick: () => toggle() });
  const smooth = h('input', { type: 'checkbox', checked: st.smooth, onchange: () => { st.smooth = smooth.checked; render(true); } });
  const smoothLabel = h('label.check', { title: 'Interpolate atom positions between steps at the display rate (off: jump from step to step)' }, smooth, 'Smooth');
  const mode = segmented([
    { value: 'once', label: 'Once', title: 'Play to the last step and stop' },
    { value: 'loop', label: 'Loop', title: 'Start again from the first step' },
    { value: 'bounce', label: 'Bounce', title: 'Play forwards and backwards (ping-pong)' },
  ], st.mode, (v) => { st.mode = v; });
  const energyInfo = h('div.selectable', { style: { fontSize: '12px', color: 'var(--text-2)', marginTop: '6px', lineHeight: '1.5', fontVariantNumeric: 'tabular-nums' } });
  const status = h('div', { style: { fontSize: '11.5px', color: 'var(--text-3)', marginTop: '4px' } });
  left.append(
    h('div.row.traj-wrap', { style: { gap: '2px' } },
      iconBtn('First step (Home)', ICONS.prev, () => { pause(); go(0); }),
      iconBtn('Previous step', '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round"><path d="M15 5l-8 7 8 7z"/></svg>', () => { pause(); go(Math.ceil(st.frame - 1e-6) - 1); }),
      play,
      iconBtn('Next step', '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round"><path d="M9 5l8 7-8 7z"/></svg>', () => { pause(); go(Math.floor(st.frame + 1e-6) + 1); }),
      iconBtn('Last step (End)', ICONS.next, () => { pause(); go(n - 1); }),
      h('span.grow'), label),
    h('div.row', {}, slider),
    // Speed / Smooth / Once-Loop-Bounce wrap onto two lines in a narrow pane instead of running out of it.
    h('div.row.traj-wrap', {}, h('span.traj-speed', {}, h('label', { title: fps.title }, prof ? 'Points/s' : 'Steps/s'), fps, smoothLabel), h('div.traj-mode', {}, mode)),
    h('div.row.traj-wrap', {}, h('span.grow'),
      prof ? h('button.btn.small', { title: 'Copy coordinate, energy (Hartree) and relative energy (kcal/mol) as CSV', onclick: () => copyProfile() }, 'Copy data') : null,
      h('button.btn.small', { title: `Make this ${prof ? 'point' : 'step'} the document geometry (undoable)`, onclick: () => adopt() }, 'Use this geometry'),
      prof ? null : h('button.btn.small', { title: 'Export the trajectory as an animated GIF or video', onclick: () => { pause(); app.command('file.exportAnimation', { source: 'trajectory' }); } }, 'GIF…')),
    energyInfo, status);
  const canvas = h('canvas.chart-canvas');
  right.append(canvas);
  const chart = new TrajectoryChart(canvas, { onPick: () => {} });
  const strip = buildPathStrip(app, d, prof); // orbitals followed along the path (orbital-path.js)
  right.append(strip.el);
  canvas.addEventListener('click', (e) => {
    if (!chart.data) return;
    const b = chart.bounds(), lay = chart.layout();
    const x = chart.pxToX(e.offsetX, b, lay);
    let best = 0; for (let i = 0; i < chart.data.x.length; i++) if (Math.abs(chart.data.x[i] - x) < Math.abs(chart.data.x[best] - x)) best = i;
    pause(); go(prof ? best : chart.data.x[best] - 1);
  });

  // ----- data -----
  let info = null;      // doc.frames: frameEnergies, steps (optimizer data), converged, kind, home
  let data = null;      // loadFrameData
  let energies = [];    // per frame (null where unknown)
  let eMin = 0;
  let dataIndexOf = []; // frame -> index into the chart arrays (frames without an energy are not plotted)
  let disposed = false;

  // ----- display -----
  // Positions go to the viewport through reused buffers: a flat Float32Array (setDisplayedPositionsFast, when the
  // viewport has it) or an array of [x, y, z] arrays (setDisplayedPositions).
  let flat = null, nested = null;
  let shownGroup = null;   // topology group whose molecule the viewport draws (null: the document molecule)
  let viewChanged = false; // the viewport shows something other than the document geometry
  let swapping = false;    // a frame molecule is being fetched for a topology change
  let lastShown = NaN;
  // Playback statistics (devtools: __vibeviewTrajectory; logged by the trajectory:play smoke test).
  const stats = { frames: n, shown: 0, interpolated: 0, swaps: 0, pushMs: 0, frame: 0, fast: !!vp.setDisplayedPositionsFast };
  window.__vibeviewTrajectory = stats;
  function ensureBuffers(atoms) {
    if (!flat || flat.length !== atoms * 3) {
      flat = new Float32Array(atoms * 3);
      nested = Array.from({ length: atoms }, () => [0, 0, 0]);
    }
  }
  function push(atoms) {
    if (vp.setDisplayedPositionsFast) {
      const ok = vp.setDisplayedPositionsFast(flat, atoms);
      if (ok !== false) return true;
    }
    for (let i = 0; i < atoms; i++) { const p = nested[i]; p[0] = flat[3 * i]; p[1] = flat[3 * i + 1]; p[2] = flat[3 * i + 2]; }
    return vp.setDisplayedPositions(nested);
  }
  async function frameMolecule(k) {
    let m = data.mols.get(k);
    if (!m) { m = await request(prof ? 'doc.profileMolecule' : 'doc.molecule', prof ? { docId: d.docId, index: k } : { docId: d.docId, frame: k }); data.mols.set(k, m); }
    return m;
  }
  /** Shows playhead `t` (fractional frame index). */
  function render(force = false) {
    if (!data || disposed || app.active !== d) return;
    const t = Math.max(0, Math.min(n - 1, st.frame));
    let i = Math.floor(t + 1e-9); const f = t - i;
    if (i >= n - 1) i = n - 1;
    const lerp = st.smooth && f > 1e-4 && i + 1 < n && data.sameTopology[i + 1] && data.atomCounts[i] === data.atomCounts[i + 1];
    const k = lerp ? i : Math.min(n - 1, st.playing || !st.smooth ? i : Math.round(t));
    const key = lerp ? t : k;
    if (!force && key === lastShown) return;
    const g = data.group[k];
    const docAtoms = d.molecule?.atoms?.length;
    const docCompatible = shownGroup == null && docAtoms === data.atomCounts[k] && data.group[home] === g;
    if (shownGroup !== g && !docCompatible) {
      // Rebond / different atoms: draw that frame's own molecule (stepping, no interpolation across the change).
      if (swapping) return;
      swapping = true;
      frameMolecule(k).then((m) => {
        swapping = false;
        if (disposed || app.active !== d) return;
        vp.setMolecule(m, { keepSelection: true }); stats.swaps++;
        shownGroup = g; viewChanged = true; lastShown = NaN;
        render(true);
      }, (e) => { swapping = false; app.status(e.message); pause(); });
      return;
    }
    const atoms = data.atomCounts[k];
    ensureBuffers(atoms);
    const a = data.offsets[k], xyz = data.xyz;
    if (lerp) {
      const b = data.offsets[k + 1], u = 1 - f;
      for (let j = 0; j < atoms * 3; j++) flat[j] = xyz[a + j] * u + xyz[b + j] * f;
    } else flat.set(xyz.subarray(a, a + atoms * 3));
    const t0 = performance.now();
    const pushed = push(atoms);
    stats.pushMs = Math.max(stats.pushMs, performance.now() - t0);
    if (!pushed) {
      // The viewport holds a different molecule (atom count changed): load the frame itself.
      shownGroup = -1; lastShown = NaN;
      return render(true);
    }
    lastShown = key;
    stats.shown++; if (lerp) stats.interpolated++; stats.frame = t;
    viewChanged = viewChanged || k !== home || lerp;
    if (!prof) d.frame = k;
  }

  // ----- readout -----
  let lastReadout = -1;
  function readout(force = false) {
    const t = Math.max(0, Math.min(n - 1, st.frame));
    const k = Math.min(n - 1, Math.round(t));
    slider.value = t;
    chart.playhead = t;
    if (prof && info?.points?.length) {
      const i = Math.min(n - 1, Math.floor(t)), f = t - i, a = info.points[i].coordinate;
      chart.playheadX = i + 1 < n ? a + (info.points[i + 1].coordinate - a) * f : a;
    }
    if (dataIndexOf[k] != null) chart.selected = dataIndexOf[k];
    chart.draw();
    if (k === lastReadout && !force) return;
    if (k !== lastReadout) strip.frame();
    lastReadout = k;
    const kindWord = prof ? 'Point' : poses ? 'Pose' : info?.kind === 'optimization' ? 'Step' : info?.kind === 'models' ? 'Model' : 'Frame';
    label.textContent = `${kindWord} ${k + 1} / ${n}`;
    const lines = [];
    if (prof && info?.points?.[k]) {
      const p = info.points[k];
      lines.push(`${info.kind === 'irc' ? 's' : 'x'} = ${p.coordinate.toFixed(4)} ${info.kind === 'irc' ? '' : '· ' + info.coordinateLabel}`.trim());
      lines.push(`E = ${p.energy.toFixed(8)} Eh · ΔE = ${p.relativeKcal.toFixed(2)} kcal/mol${k === info.peakIndex ? (info.kind === 'irc' ? ' · transition state' : ' · highest point') : ''}`);
      if (info.barriers) lines.push(`Barrier ${info.barriers.forward.toFixed(2)} (from first) · ${info.barriers.reverse.toFixed(2)} (from last) kcal/mol`);
      clear(energyInfo);
      for (const l of lines) energyInfo.append(h('div', {}, l));
      return;
    }
    const e = energies[k];
    if (e != null) {
      let s = `E = ${e.toFixed(8)} Eh · ΔE = ${((e - eMin) * KCAL).toFixed(2)} kcal/mol`;
      const prev = k > 0 ? energies[k - 1] : null;
      if (info?.populations?.[k] != null) s += ` · population ${(100 * info.populations[k]).toFixed(1)} % (by E at 298 K)`;
      else if (prev != null) s += ` · step ΔE = ${((e - prev) * KCAL).toFixed(3)} kcal/mol`;
      lines.push(s);
    }
    const si = info?.steps?.[k];
    if (si) {
      const parts = [];
      const g = (x) => (Math.abs(x) >= 1e-3 ? x.toFixed(6) : x.toExponential(2));
      if (si.maxForce != null) parts.push(`max force ${g(si.maxForce)}`);
      if (si.rmsForce != null) parts.push(`RMS force ${g(si.rmsForce)}`);
      if (si.gradientNorm != null) parts.push(`|grad| ${g(si.gradientNorm)}`);
      if (si.maxStep != null) parts.push(`max step ${g(si.maxStep)}`);
      if (si.converged === true) parts.push('criteria met');
      if (parts.length) lines.push(parts.join(' · '));
    }
    if (k === n - 1 && info?.kind === 'optimization' && info.converged != null) {
      lines.push(info.converged ? 'Final step: optimisation converged' : 'Final step: the optimisation did not converge');
    }
    clear(energyInfo);
    for (const l of lines) energyInfo.append(h('div', {}, l));
    // Docking poses and multi-molecule files: the title says which one it is (a Vina pose carries its affinity).
    if (titled && data) frameMolecule(k).then((m) => { if (!disposed && lastReadout === k && m.title) energyInfo.prepend(h('div', {}, m.title)); }, () => {});
  }

  // ----- transport -----
  let raf = 0, lastT = 0, dir = 1, holdUntil = 0;
  function setPlayLabel() { play.textContent = st.playing ? 'Pause' : 'Play'; }
  function pause() { if (st.playing) { st.playing = false; setPlayLabel(); } }
  function toggle() {
    if (!data) return;
    st.playing = !st.playing;
    if (st.playing) {
      if (st.mode !== 'bounce' && st.frame >= n - 1 - 1e-6) st.frame = 0; // replay from the start
      dir = st.mode === 'bounce' && st.frame >= n - 1 - 1e-6 ? -1 : 1;
      holdUntil = 0; lastT = performance.now();
      if (!raf) raf = requestAnimationFrame(tick);
    }
    setPlayLabel();
  }
  let wrapPending = false; // loop mode: holding on the last step before starting over
  function tick(now) {
    raf = 0;
    if (disposed) return;
    if (!st.playing) { setPlayLabel(); readout(true); return; } // paused, or stopped by the animation exporter
    const dt = Math.min(0.1, Math.max(0, (now - lastT) / 1000)); lastT = now;
    if (now >= holdUntil) {
      if (wrapPending) { wrapPending = false; st.frame = 0; }
      else {
        st.frame += dir * dt * st.fps;
        if (dir > 0 && st.frame >= n - 1) {
          st.frame = n - 1;
          // a short hold on the final (converged) step makes the end of the optimisation readable
          if (st.mode === 'once') st.playing = false;
          else if (st.mode === 'loop') { holdUntil = now + 700; wrapPending = true; }
          else { dir = -1; holdUntil = now + 400; }
        } else if (dir < 0 && st.frame <= 0) { st.frame = 0; dir = 1; holdUntil = now + 250; }
      }
    }
    render(); readout();
    if (st.playing) raf = requestAnimationFrame(tick); else { setPlayLabel(); readout(true); }
  }
  /** Fractional seek (slider scrubbing): interpolates when Smooth is on. */
  function seek(t) { st.frame = Math.max(0, Math.min(n - 1, t)); render(); readout(); }
  function go(i) { st.frame = Math.max(0, Math.min(n - 1, Math.round(i))); render(true); readout(); }
  async function adopt() {
    pause();
    const k = Math.min(n - 1, Math.round(st.frame));
    go(k);
    try {
      const m = data?.mols.get(k) || await frameMolecule(k);
      await app.edit({ type: 'replaceMolecule', molecule: m }, { message: `${prof ? 'Point' : 'Step'} ${k + 1} is now the document geometry` });
    } catch (e) { app.status(e.message); }
  }
  /** Profile points as CSV on the clipboard (macOS ReactionProfileView Copy Data). */
  async function copyProfile() {
    if (!info?.points) return;
    const rows = [`${info.coordinateLabel},energy (Eh),relative (kcal/mol)`, ...info.points.map((p) => `${p.coordinate.toFixed(6)},${p.energy.toFixed(10)},${p.relativeKcal.toFixed(4)}`)];
    const ok = await copyText(rows.join('\n') + '\n');
    app.status(ok ? `Copied ${info.points.length} profile points` : 'Could not copy the profile points');
  }
  const onKey = (e) => {
    if (app.active !== d || e.target.closest?.('input, textarea, select, [contenteditable]')) return;
    if (!body.isConnected) return;
    if (e.key === ' ' && !e.defaultPrevented && (e.target === document.body || e.target === app.viewport.renderer.domElement)) { e.preventDefault(); toggle(); }
  };
  window.addEventListener('keydown', onKey);
  setPlayLabel();

  // ----- load -----
  status.textContent = prof ? 'Loading the profile…' : 'Loading frames…';
  (async () => {
    if (prof) {
      try {
        info = await request('doc.profile', { docId: d.docId });
        if (!info) throw new Error('no profile');
        const xs = info.points.map((p) => p.coordinate), ys = info.points.map((p) => p.relativeKcal);
        dataIndexOf = xs.map((_, k) => k);
        const lo = xs.reduce((a, x) => Math.min(a, x), Infinity), hi = xs.reduce((a, x) => Math.max(a, x), -Infinity);
        chart.peakMark = info.peakIndex != null ? { dataIndex: info.peakIndex, label: info.kind === 'irc' ? 'TS' : 'max' } : null;
        chart.set({ x: Float32Array.from(xs), y: Float32Array.from(ys), sticks: [], xLabel: info.coordinateLabel,
          yLabel: 'Relative energy (kcal/mol)', line: true, markers: true, xRange: [lo, hi > lo ? hi : lo + 1e-6] });
        if (!st.picked) { st.picked = true; st.frame = info.peakIndex ?? 0; }
      } catch (e) { chart.set(null); status.textContent = `Could not load the profile: ${e.message}`; return; }
      if (disposed) return;
      if (!info.hasGeometry) {
        status.textContent = info.kind === 'irc' ? 'No path geometries: keep the ORCA <job>_IRC_Full_trj.xyz next to the output to step through the path.' : 'The output gives no geometry for these points.';
        readout(true);
        return;
      }
      try { data = await loadProfileData(d); } catch (e) { status.textContent = `Could not load the geometries: ${e.message}`; return; }
      if (disposed) return;
      status.textContent = '';
      shownGroup = -1;
      go(st.frame);
      if (st.autoplay) { st.autoplay = false; st.frame = 0; go(0); toggle(); }
      return;
    }
    try {
      info = await request('doc.frames', { docId: d.docId });
      if (info.home != null) { home = info.home; if (fresh && !st.autoplay) st.frame = home; }
      energies = info.frameEnergies || (info.energies || []).slice(-n);
      // Pad at the front in one go (unshift per missing frame was O(n²) for long MD / optimisations without energies).
      if (energies.length < n) energies = new Array(n - energies.length).fill(null).concat(energies);
      eMin = Infinity;
      for (const e of energies) if (e != null && e < eMin) eMin = e;
      if (eMin === Infinity) eMin = 0;
      const xs = [], ys = [];
      dataIndexOf = new Array(n);
      energies.forEach((e, k) => { if (e != null) { dataIndexOf[k] = xs.length; xs.push(k + 1); ys.push((e - eMin) * KCAL); } });
      if (xs.length > 1) {
        chart.finalMark = info.kind === 'optimization' && dataIndexOf[n - 1] != null
          ? { dataIndex: dataIndexOf[n - 1], converged: info.converged, label: info.converged === true ? 'converged' : info.converged === false ? 'not converged' : '' }
          : null;
        chart.set({ x: Float32Array.from(xs), y: Float32Array.from(ys), sticks: [], xLabel: info.kind === 'optimization' ? 'Optimisation step' : info.kind === 'models' ? 'Model' : info.kind === 'conformers' ? 'Conformer' : 'Frame',
          yLabel: 'ΔE (kcal/mol)', line: true, markers: true, xRange: [1, Math.max(2, n)] });
      } else chart.set(null);
    } catch { chart.set(null); }
    if (disposed) return;
    try {
      data = await loadFrameData(d, n, (k) => { status.textContent = `Loading frames… ${k}/${n}`; });
    } catch (e) { status.textContent = `Could not load the frames: ${e.message}`; return; }
    if (disposed) return;
    status.textContent = data.sameTopology.slice(1).every(Boolean) ? '' : 'Bonds change between some steps: those steps are shown one by one.';
    // Viewport currently draws the document molecule (or a frame we showed before the tab was rebuilt).
    shownGroup = d.frame != null && d.frame !== home ? -1 : null;
    go(st.frame);
    if (st.autoplay) {
      st.autoplay = false; st.frame = 0; go(0); toggle();
      // Smoke tests (VIBEVIEW_SMOKE_TAB=trajectory:play) report how playback went.
      setTimeout(() => { try { api.smokeLog?.(`trajectory: ${JSON.stringify(stats)}`); } catch { /* not in smoke mode */ } }, 1200);
    }
  })();

  return {
    onMolecule() {
      // The document changed (Use this geometry, undo, an edit): the viewport now draws the document molecule.
      shownGroup = null; viewChanged = false; lastShown = NaN; d.frame = null;
    },
    dispose() {
      disposed = true; st.playing = false;
      if (raf) cancelAnimationFrame(raf);
      window.removeEventListener('keydown', onKey);
      chart.ro.disconnect(); strip.dispose();
      if (app.active === d && (viewChanged || (!prof && d.frame != null && d.frame !== home))) vp.setMolecule(d.molecule, { keepSelection: true });
      if (!prof) d.frame = null;
    },
  };
}

/** Smoke runs: VIBEVIEW_SMOKE_DIALOG="checkpoint:<file>|<file>…" gives the output each file in turn; "checkpoint:" opens Compute Orbitals. */
export async function smokeCheckpoint(app, arg, log) {
  const d = app.active, files = arg.slice('checkpoint:'.length).split('|').filter(Boolean);
  prompt.ask = async (q) => { log(`checkpoint asked: ${q.message}`); return 1; };
  if (!files.length) {
    const c = computeOrbitals(app, d);
    await new Promise((r) => setTimeout(r, 1200));
    log(`checkpoint: setup for ${d.summary.levelOfTheory}:\n${c.editor.value}`);
    return { ok: !!c.editor.value };
  }
  for (const f of files) log(`checkpoint ${fileOf(f)}: ${await attachCheckpoint(app, d, f)}, wavefunction ${d.summary.hasWavefunction}`);
  await new Promise((r) => setTimeout(r, 800));
  return { ok: d.summary.hasWavefunction };
}
