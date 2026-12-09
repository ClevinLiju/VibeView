// NMR tab of the Results panel (macOS 8e4b2b9 Results/NMRView.swift): chemical shifts δ = σ_ref − σ from the computed
// shieldings. Nucleus picker, reference (computed tables per level, generic values, a typed σ_ref, or the mean σ of a
// reference calculation opened from a file), equivalent-nuclei averaging, Lorentzian lines, first-order multiplets from
// J couplings, the spectrum (ppm decreasing to the right; click a peak to select its nuclei; zoom + wheel to scroll),
// the signal table, δ labels in the 3D view, Copy and CSV. The science is in the engine (`analysis.nmr`,
// Sources/MolAnalysis/NMRShifts.swift); the curve is drawn here.
import { h, clear, segmented, select, toast } from './dom.js';
import { request, api, copyText } from './api.js';
import { saveFileDialog } from './save-dialog.js';
import { XYChart } from './chart.js';

const PREFS_KEY = 'vibeview.nmr';
const ZOOMS = [5, 2, 1, 0.5, 0.2, 0.1];
/** Reference sets opened from files during this session (shared by every document). */
const loadedReferences = [];

function loadPrefs() {
  const def = { fwhm: 2, fwhmInHz: true, protonMHz: 400, equivalence: 'topological', multiplets: true };
  try { return { ...def, ...(JSON.parse(localStorage.getItem(PREFS_KEY) || '{}') || {}) }; } catch { return def; }
}
function savePrefs(p) { try { localStorage.setItem(PREFS_KEY, JSON.stringify(p)); } catch { /* storage off */ } }

/** Lorentzian curve (peak-height normalised per line) on `count` points over [lo, hi] (NMRSpectrum.curve). */
function lorentzian(lines, fwhm, lo, hi, count = 1600) {
  const n = Math.max(2, count), step = (hi - lo) / (n - 1);
  const g = Math.max(fwhm, 1e-6) / 2, g2 = g * g;
  const x = new Float64Array(n), y = new Float64Array(n);
  for (let i = 0; i < n; i++) x[i] = lo + i * step;
  for (const l of lines) {
    const reach = g * 300;
    const a = Math.max(0, Math.floor((l.delta - reach - lo) / step)), b = Math.min(n - 1, Math.floor((l.delta + reach - lo) / step) + 1);
    for (let i = a; i <= b; i++) { const d = x[i] - l.delta; y[i] += l.intensity * g2 / (d * d + g2); }
  }
  return { x, y };
}

const f2 = (v) => (v == null || !Number.isFinite(v) ? '–' : v.toFixed(2));
const f3 = (v) => (v == null || !Number.isFinite(v) ? '' : v.toFixed(3));

/** Shows or hides the δ labels of a document in the 3D view (viewport labelMode `custom` + labelOverrides). */
function setLabels(app, d, map) {
  const vp = app.viewport;
  d.cache.nmrLabels = map ? { map, atomCount: d.summary.atomCount } : null;
  if (app.active !== d) return;
  vp.labelOverrides = map || null;
  if (map) vp.setOptions({ labelMode: 'custom' });
  else if (vp.options.labelMode === 'custom') vp.setOptions({ labelMode: 'none' });
}
const labelsOn = (app, d) => !!d.cache.nmrLabels && app.viewport.options.labelMode === 'custom';

/** δ labels from an `analysis.nmr` reply: the signal's δ (equivalent nuclei averaged), as the table shows. */
function labelMap(r) {
  const map = {};
  for (const e of r.entries) { const s = r.signals[e.signal]; if (s && s.delta != null) map[e.atom] = s.delta.toFixed(2); }
  return map;
}

/** Console `nmr …` (view change `nmr`), document switches (labels are per document). Call once. */
export function installNMRCommands(app) {
  app.on('nmr-command', (v) => {
    const d = app.active;
    if (!d || !v) return;
    if (v.labelsOff) { setLabels(app, d, null); app.emit('nmr-labels'); return; }
    const st = d.cache.nmr || (d.cache.nmr = {});
    if (v.element != null) { st.element = v.element; st.selected = null; }
    if (v.labels) setLabels(app, d, v.labels);
    app.emit('results-tab', 'nmr');
  });
  app.on('doc', (d) => { app.viewport.labelOverrides = d?.cache?.nmrLabels?.map || null; });
  app.on('molecule', () => {
    // Labels belong to the atoms they were made for: drop them when the structure changes size.
    const d = app.active, l = d?.cache?.nmrLabels;
    if (l && d.summary.atomCount !== l.atomCount) setLabels(app, d, null);
  });
}

export function buildNMRTab(app, d, body) {
  const prefs = loadPrefs();
  const st = d.cache.nmr || (d.cache.nmr = {});
  st.typed = st.typed || {};
  let data = null; // last analysis.nmr reply
  let disposed = false;

  const main = h('div.pane.chart.nmr-main');
  const side = h('div.pane.fixed.nmr-side', { style: { width: '300px', padding: 0, borderRight: 'none', borderLeft: '1px solid var(--border)' } });
  body.append(main, side);
  const row1 = h('div.chart-tools.nmr-row');
  const row2 = h('div.chart-tools.nmr-row');
  const note = h('div.chart-tools.nmr-note');
  const canvas = h('canvas.chart-canvas');
  const empty = h('div.nmr-empty', { hidden: true });
  main.append(row1, row2, note, canvas, empty);
  const table = h('table.list.nmr-table');
  side.append(table);
  const chart = new XYChart(canvas, { formatX: (x) => `δ ${x.toFixed(2)}` });

  const elements = () => data?.elements || [];
  const z = () => {
    const zs = elements().map((e) => e.element);
    return zs.includes(st.element) ? st.element : zs.includes(1) ? 1 : zs[0] ?? 1;
  };
  const iso = () => elements().find((e) => e.element === z()) || { element: z(), label: '', symbol: '', xi: 0, referenceCompound: '' };
  const nucleusMHz = () => prefs.protonMHz * (iso().xi || 0) / 100;
  const fwhmPPM = () => (prefs.fwhmInHz ? prefs.fwhm / Math.max(nucleusMHz(), 1) : prefs.fwhm);
  const referenceSets = () => [...(data?.referenceSets || []), ...loadedReferences];
  const referenceSet = () => referenceSets().find((s) => s.id === (st.referenceId || data?.bestReferenceId));
  const symbolOf = (el) => elements().find((e) => e.element === el)?.symbol || String(el);

  async function load() {
    const refId = st.referenceId || null;
    const loaded = loadedReferences.find((s) => s.id === refId);
    const reference = { ...(loaded ? loaded.values : {}), ...st.typed };
    try {
      const r = await request('analysis.nmr', { docId: d.docId, referenceId: refId, reference, equivalence: prefs.equivalence,
        multiplets: prefs.multiplets, protonMHz: prefs.protonMHz });
      if (disposed) return;
      data = r;
      if (!st.referenceId) st.referenceId = r.bestReferenceId;
      if (!elements().some((e) => e.element === st.element)) st.element = z();
      // δ labels on show follow the reference / averaging.
      if (labelsOn(app, d) && r.atomsMatch) setLabels(app, d, labelMap(r));
      render();
    } catch (e) {
      if (disposed) return;
      data = null; clear(row1); clear(row2); clear(note); clear(table);
      canvas.style.display = 'none'; empty.hidden = false; empty.textContent = e.message;
    }
  }

  function render() {
    renderControls();
    renderNote();
    renderSpectrum();
    renderTable();
  }

  function renderControls() {
    clear(row1); clear(row2);
    const els = elements();
    if (els.length > 1) {
      row1.append(segmented(els.map((e) => ({ value: e.element, label: e.label, title: `${e.label} NMR` })), z(), (v) => {
        st.element = Number(v); st.selected = null; render();
      }));
    } else row1.append(h('strong', {}, `${iso().label} NMR`));
    const ref = referenceSet();
    const refSelect = select(referenceSets().map((s) => ({ value: s.id, label: s.title })), st.referenceId || data.bestReferenceId, (v) => {
      st.referenceId = v; st.typed = {}; load();
    });
    refSelect.title = ref?.note || '';
    row1.append(h('label.nmr-field', {}, h('span.nmr-muted', {}, 'Reference'), refSelect));
    row1.append(h('button.btn.small', { onclick: loadReference,
      title: 'Open the output of the reference compound (e.g. TMS) computed at the same level: its mean shielding per element becomes σ_ref' }, 'From File…'));
    const cur = data.reference?.[z()];
    const sigma = h('input.nmr-num', { type: 'text', placeholder: cur != null ? cur.toFixed(3) : '–', value: st.typed[z()] != null ? st.typed[z()].toFixed(3) : '',
      title: `Type your own reference shielding for ${iso().label} (ppm); clear it to use the chosen set`,
      onchange: () => {
        const t = sigma.value.trim().replace(',', '.');
        const v = t === '' ? null : Number(t);
        if (v == null || !Number.isFinite(v)) { delete st.typed[z()]; sigma.value = ''; } else st.typed[z()] = v;
        load();
      } });
    row1.append(h('label.nmr-field', {}, h('span.nmr-muted', {}, 'σ_ref'), sigma));

    const width = h('input.nmr-num', { type: 'number', min: 0, step: prefs.fwhmInHz ? 0.5 : 0.001, value: String(prefs.fwhm), style: { width: '64px' },
      onchange: () => { const v = Number(width.value); if (Number.isFinite(v) && v > 0) { prefs.fwhm = v; savePrefs(prefs); renderSpectrum(); } else width.value = String(prefs.fwhm); } });
    const unit = segmented([{ value: 'hz', label: 'Hz' }, { value: 'ppm', label: 'ppm' }], prefs.fwhmInHz ? 'hz' : 'ppm', (v) => {
      const ppm = fwhmPPM();
      prefs.fwhmInHz = v === 'hz';
      prefs.fwhm = prefs.fwhmInHz ? Math.round(ppm * Math.max(nucleusMHz(), 1) * 1000) / 1000 : Math.round(ppm * 1000) / 1000;
      savePrefs(prefs); renderControls(); renderSpectrum();
    });
    row2.append(h('label.nmr-field', { title: 'Lorentzian full width at half maximum' }, h('span.nmr-muted', {}, 'Width'), width, unit));
    const eq = select([{ value: 'none', label: 'None' }, { value: 'methyl', label: 'Methyl groups' }, { value: 'topological', label: 'Equivalent atoms' }],
      prefs.equivalence, (v) => { prefs.equivalence = v; savePrefs(prefs); st.selected = null; load(); });
    row2.append(h('label.nmr-field', { title: 'Average the shieldings of nuclei that exchange or are equivalent by symmetry: rotating methyl groups, or all constitutionally equivalent atoms' },
      h('span.nmr-muted', {}, 'Equivalent nuclei'), eq));
    if (data.couplingCount > 0) {
      const mult = h('input', { type: 'checkbox', checked: prefs.multiplets, onchange: () => { prefs.multiplets = mult.checked; savePrefs(prefs); load(); } });
      row2.append(h('label.nmr-field', { title: 'Split signals by the computed J couplings (first order; rare nuclei such as ¹³C aren\'t split)' }, mult, 'Multiplets'));
      const mhz = h('input.nmr-num', { type: 'number', min: 1, step: 100, value: String(prefs.protonMHz), style: { width: '64px' },
        onchange: () => { const v = Number(mhz.value); if (Number.isFinite(v) && v > 0 && v < 10000) { prefs.protonMHz = v; savePrefs(prefs); load(); } else mhz.value = String(prefs.protonMHz); } });
      row2.append(h('label.nmr-field', { title: 'Spectrometer ¹H frequency, which sets how wide the multiplets are in ppm' }, mhz, h('span.nmr-muted', {}, 'MHz')));
    }
  }

  function renderNote() {
    clear(note);
    const i = iso(), v = data.reference?.[z()];
    if (v != null) {
      note.append(h('span.nmr-muted', {}, `δ = σ_ref − σ, σ_ref(${i.label}${i.referenceCompound ? ', ' + i.referenceCompound : ''}) = ${v.toFixed(3)} ppm${st.typed[z()] != null ? ' (typed)' : ''}`));
    } else {
      note.append(h('span.nmr-warn', {}, `No reference for ${i.label}: type σ_ref or open a reference calculation.`));
    }
    if (data.levelOfTheory) note.append(h('span.nmr-muted', {}, `· shieldings at ${data.levelOfTheory}`));
    note.append(h('span.grow'));
    note.append(h('button.btn.small', { disabled: !data.atomsMatch, title: 'Label every nucleus with its chemical shift in the 3D view',
      onclick: () => { setLabels(app, d, labelsOn(app, d) ? null : labelMap(data)); renderNote(); } }, labelsOn(app, d) ? 'Hide Labels' : 'Show δ as Labels'));
    const zoom = select([{ value: '', label: 'Zoom: all' }, ...ZOOMS.map((w) => ({ value: String(w), label: `Zoom ${w} ppm` }))], st.zoom ? String(st.zoom) : '', (v) => {
      if (!v) { st.zoom = null; renderSpectrum(); return; }
      zoomTo(Number(v));
    });
    zoom.title = 'Show a narrower part of the spectrum to see the multiplets; scroll (mouse wheel) sideways to move. Clicking a peak centres it.';
    note.append(zoom);
    note.append(h('button.btn.small', { title: 'Copy the shift table (tab-separated)', onclick: async () => {
      toast((await copyText(tsv('\t'))) ? 'Copied the NMR shift table' : 'Could not copy', { kind: 'ok' });
    } }, 'Copy'));
    note.append(h('button.btn.small', { onclick: exportCSV }, 'Export CSV…'));
  }

  /** Lines of the shown nucleus and the full display window. */
  function spectrumOf() {
    const s = data?.spectra?.[String(z())];
    return { lines: s?.lines || [], range: s?.range || [0, 10] };
  }
  /** The visible window [lo, hi] (ppm): the whole range, or `st.zoom` ppm around `st.center`. */
  function windowRange() {
    const { range } = spectrumOf();
    const full = range[1] - range[0];
    if (!st.zoom || st.zoom >= full) return range;
    const c = Math.min(range[1] - st.zoom / 2, Math.max(range[0] + st.zoom / 2, st.center ?? (range[0] + range[1]) / 2));
    st.center = c;
    return [c - st.zoom / 2, c + st.zoom / 2];
  }

  function renderSpectrum() {
    const { lines } = spectrumOf();
    if (!lines.length) {
      chart.set(null); canvas.style.display = 'none'; empty.hidden = false;
      empty.textContent = data?.reference?.[z()] == null ? 'Choose a reference to see the spectrum.' : `No ${iso().label} nuclei.`;
      return;
    }
    canvas.style.display = ''; empty.hidden = true;
    const [lo, hi] = windowRange();
    const c = lorentzian(lines, Math.max(fwhmPPM(), 1e-4), lo, hi, 1600);
    let top = 0; for (const v of c.y) top = Math.max(top, v);
    top = Math.max(top, 1e-9);
    const y = c.y.map((v) => v / top);
    const sticks = lines.filter((l) => l.delta >= lo && l.delta <= hi).map((l) => {
      const s = data.signals[l.signal];
      return { x: l.delta, height: l.intensity, sourceIndex: l.signal,
        label: `δ ${l.delta.toFixed(3)} · ${s.atoms.map((a) => symbolOf(s.element) + (a + 1)).join(', ')}` };
    });
    chart.set({ x: c.x, y, sticks, xLabel: 'δ (ppm)', yLabel: 'Intensity', reversed: true, xRange: [lo, hi], line: true,
      stickColor: 'rgba(120,126,138,0.75)' });
    chart.select(st.selected ?? null);
  }

  function renderTable() {
    clear(table);
    table.append(h('tr', {}, h('th.num', {}, 'δ (ppm)'), h('th.num', {}, 'σ'), h('th.num', {}, 'n'), h('th', {}, 'Atoms')));
    const rows = data.signals.filter((s) => s.element === z())
      .sort((a, b) => (b.delta ?? -Infinity) - (a.delta ?? -Infinity));
    for (const s of rows) {
      const atoms = s.atoms.map((a) => symbolOf(s.element) + (a + 1)).join(', ');
      table.append(h('tr' + (st.selected === s.index ? '.on' : ''), { dataset: { i: s.index }, onclick: () => pick(s.index), title: atoms },
        h('td.num', {}, f2(s.delta)), h('td.num.nmr-muted', {}, f2(s.sigma)), h('td.num', {}, String(s.count)), h('td.nmr-atoms', {}, atoms)));
    }
  }

  function mark(k) {
    st.selected = k;
    chart.select(k);
    for (const tr of table.querySelectorAll('tr[data-i]')) tr.classList.toggle('on', Number(tr.dataset.i) === k);
  }

  /** Selects a signal: table row, spectrum, and its nuclei in the 3D view (when the shieldings belong to it). */
  function pick(k) {
    mark(k);
    const s = data.signals[k];
    if (st.zoom && s.delta != null) { st.center = s.delta; renderSpectrum(); }
    if (data.atomsMatch) app.setSelection(s.atoms);
  }

  function zoomTo(w) {
    st.zoom = w;
    const sig = st.selected != null ? data.signals[st.selected] : data.signals.find((s) => s.element === z() && s.delta != null);
    if (sig?.delta != null) st.center = sig.delta;
    renderSpectrum();
  }

  // Click anywhere on the spectrum: the nearest signal of the shown nucleus.
  canvas.addEventListener('click', (e) => {
    if (!chart.data || !data) return;
    const x = chart.pxToX(e.offsetX, chart.bounds(), chart.layout());
    let best = null;
    for (const s of data.signals) {
      if (s.element !== z() || s.delta == null) continue;
      if (!best || Math.abs(s.delta - x) < Math.abs(best.delta - x)) best = s;
    }
    if (best) pick(best.index);
  });
  // Wheel scrolls a zoomed spectrum sideways (δ decreases to the right).
  canvas.addEventListener('wheel', (e) => {
    if (!st.zoom || !chart.data) return;
    e.preventDefault();
    const delta = (Math.abs(e.deltaX) > Math.abs(e.deltaY) ? e.deltaX : e.deltaY) / 400;
    st.center = (st.center ?? 0) - delta * st.zoom;
    renderSpectrum();
  }, { passive: false });

  // Atoms picked in the 3D view: the signal they make up is marked (no re-selection).
  const offSel = app.on('selection', (sel) => {
    if (app.active !== d || !data || !sel?.size) return;
    const s = data.signals.find((g) => g.element === z() && [...sel].every((a) => g.atoms.includes(a)));
    if (s && s.index !== st.selected) mark(s.index);
  });
  const offLabels = app.on('nmr-labels', () => { if (data) renderNote(); });

  function tsv(sep) {
    let out = ['Atom', 'Element', 'Sigma (ppm)', 'Delta (ppm)', 'Signal', 'Equivalent atoms'].join(sep) + '\n';
    for (const e of data?.entries || []) {
      const s = data.signals[e.signal];
      out += [String(e.atom + 1), symbolOf(e.element), f3(e.sigma), f3(e.delta), f3(s.delta), s.atoms.map((a) => a + 1).join(' ')].join(sep) + '\n';
    }
    return out;
  }

  async function exportCSV() {
    const base = (d.name || 'nmr').replace(/\.[^.]+$/, '');
    const p = await saveFileDialog({ title: 'Export NMR shifts', defaultPath: `${base}-nmr.csv`, filters: [{ name: 'CSV', extensions: ['csv'] }] });
    if (!p) return;
    try { await api.writeTextFile(p, tsv(',')); toast(`Saved ${p.split(/[\\/]/).pop()}`, { kind: 'ok' }); }
    catch (e) { toast(`Couldn't save: ${e.message}`, { kind: 'warn' }); }
  }

  async function loadReference() {
    const paths = await api.openFileDialog({ title: 'Choose the NMR output of the reference compound (e.g. TMS), computed at the same level of theory',
      defaultPath: d.path || undefined,
      filters: [{ name: 'Calculation outputs', extensions: ['out', 'log', 'txt'] }, { name: 'All files', extensions: ['*'] }] });
    const p = paths?.[0];
    if (!p) return;
    try {
      const set = await request('analysis.nmrReference', { path: p });
      const i = loadedReferences.findIndex((s) => s.id === set.id);
      if (i >= 0) loadedReferences.splice(i, 1);
      loadedReferences.push(set);
      st.referenceId = set.id; st.typed = {};
      load();
    } catch (e) { toast(`Couldn't read ${p.split(/[\\/]/).pop()}: ${e.message}`, { kind: 'warn' }); }
  }

  load();
  return {
    dispose() { disposed = true; chart.ro.disconnect(); offSel(); offLabels(); },
  };
}
