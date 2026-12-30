// NMR tab of the Results panel (macOS 8e4b2b9 Results/NMRView.swift): chemical shifts δ = σ_ref − σ from the computed
// shieldings. Nucleus picker, reference (computed tables per level, generic values, a typed σ_ref, or the mean σ of a
// reference calculation opened from a file), equivalent-nuclei averaging, Lorentzian lines, first-order multiplets from
// J couplings with their names (d, J = 7.2 Hz), ¹H integrals, the mean over conformers, the spectrum (ppm decreasing to the right; click a peak to select its nuclei; zoom + wheel to scroll),
// the signal table, δ labels in the 3D view, Copy and CSV. The science is in the engine (`analysis.nmr`,
// Sources/MolAnalysis/NMRShifts.swift); the curve is drawn here.
import { h, clear, segmented, select, toast } from './dom.js';
import { request, api, copyText } from './api.js';
import { saveFileDialog } from './save-dialog.js';
import { XYChart } from './chart.js';
import { chartExportButton } from './chart-export.js';
import { ensembleControls, requestAveraged } from './spectra-ensemble.js';
import { peakControls, peakSettings } from './peak-labels.js';
import { openNMRComparison } from './nmr-compare.js';

const PREFS_KEY = 'vibeview.nmr';
const ZOOMS = [5, 2, 1, 0.5, 0.2, 0.1];
/** Reference sets opened from files during this session (shared by every document). */
const loadedReferences = [];

function loadPrefs() {
  const def = { fwhm: 2, fwhmInHz: true, protonMHz: 400, equivalence: 'topological', multiplets: true, integrals: true, names: true };
  try { return { ...def, ...(JSON.parse(localStorage.getItem(PREFS_KEY) || '{}') || {}) }; } catch { return def; }
}
function savePrefs(p) { try { localStorage.setItem(PREFS_KEY, JSON.stringify(p)); } catch { /* storage off */ } }

/**
 * Points for the curves of all `sets` of lines over [lo, hi]: 1600 even ones, and where these are coarser than the lines
 * (a 2 Hz line is 0.005 ppm wide, the plot 16 ppm), points on and around every line, so that no peak is missed or cut short.
 */
export function curvePoints(sets, fwhm, lo, hi) {
  const x = Array.from({ length: 1600 }, (_, i) => lo + ((hi - lo) * i) / 1599), g = Math.max(fwhm, 1e-6) / 2;
  if ((hi - lo) / 1599 > g / 4) {
    const at = new Set(sets.flat().filter((l) => l.delta >= lo && l.delta <= hi).map((l) => Math.round((l.delta * 20) / g)));   // to a 20th of the half width
    for (const c of at) for (const k of [0, 0.25, 0.5, 1, 1.5, 2.5, 4, 7, 12]) for (const s of k ? [-1, 1] : [1]) { const v = (c * g) / 20 + s * k * g; if (v > lo && v < hi) x.push(v); }
    x.sort((a, b) => a - b);
  }
  return Float64Array.from(x);
}
/** Lorentzian curve (peak-height normalised per line) at the rising points `x` (NMRSpectrum.curve). */
export function lorentzian(lines, fwhm, x) {
  const g = Math.max(fwhm, 1e-6) / 2, g2 = g * g, reach = g * 300, y = new Float64Array(x.length);
  for (const l of lines) {
    let a = 0, b = x.length;   // the first point within reach
    while (a < b) { const m = (a + b) >> 1; if (x[m] < l.delta - reach) a = m + 1; else b = m; }
    for (let i = a; i < x.length && x[i] <= l.delta + reach; i++) { const d = x[i] - l.delta; y[i] += l.intensity * g2 / (d * d + g2); }
  }
  return y;
}

const f2 = (v) => (v == null || !Number.isFinite(v) ? '–' : v.toFixed(2));
const f3 = (v) => (v == null || !Number.isFinite(v) ? '' : v.toFixed(3));

/** What the δ labels were made for: elements and bonds. Moving atoms doesn't change it. */
const structureOf = (d) => `${d.molecule.atoms.map((a) => a.z)}|${d.molecule.bonds.map((b) => [b.a, b.b])}`;

/** Shows or hides the δ labels of a document in the 3D view (viewport labelMode `custom` + labelOverrides). */
function setLabels(app, d, map) {
  const vp = app.viewport;
  d.cache.nmrLabels = map ? { map, structure: structureOf(d) } : null;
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
  // Labels belong to the atoms they were made for: gone when an edit or another file changes the structure.
  const drop = () => { const d = app.active, l = d?.cache?.nmrLabels; if (l && l.structure !== structureOf(d)) setLabels(app, d, null); };
  app.on('doc', (d) => { drop(); app.viewport.labelOverrides = d?.cache?.nmrLabels?.map || null; });
  app.on('molecule', drop);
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
  main.append(row1, note, canvas, empty, row2);   // the plot stays in sight in a low panel; line width and field are below it
  const table = h('table.list.nmr-table');
  side.append(table);
  // The window belongs to this tab (st.zoom ppm around st.center): the curve is worked out again for what is shown.
  const chart = new XYChart(canvas, { formatX: (x) => `δ ${x.toFixed(2)}`, zoom: {
    get: () => windowRange(), full: () => spectrumOf().range,
    set: (r) => { if (r) { st.zoom = r[1] - r[0]; st.center = (r[0] + r[1]) / 2; } else st.zoom = null; renderSpectrum(); renderNote(); },
  } });
  canvas.title = 'Click a peak to select its nuclei. Ctrl+wheel: zoom. Wheel or drag: move the zoomed plot. Double-click: show everything';
  const ensemble = ensembleControls(app, d, { has: (s) => s.nmrNucleusCount > 0, onChange: () => load() });
  canvas.before(ensemble.el);
  let names = [];   // of these conformers
  let singles = []; // replies of the single conformers when averaging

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

  const shiftParams = () => {
    const referenceId = st.referenceId || null, loaded = loadedReferences.find((s) => s.id === referenceId);
    return { referenceId, reference: { ...(loaded ? loaded.values : {}), ...st.typed }, equivalence: prefs.equivalence };
  };
  const compareParams = () => { const e = data?.ensemble && ensemble.params(); return { ...shiftParams(), ...(e ? { ensemble: e } : {}) }; };
  let loads = 0;
  async function load() {
    try {
      const params = { ...shiftParams(), multiplets: prefs.multiplets, protonMHz: prefs.protonMHz };
      const my = ++loads;
      const r = await requestAveraged(ensemble, (more) => request('analysis.nmr', { docId: d.docId, ...params, ...more }));
      const each = r.ensemble ? await Promise.all(r.ensemble.rows.map((x) => request('analysis.nmr', { docId: x.docId, ...params }).catch(() => null))) : [];
      if (disposed || my !== loads) return;
      data = r; singles = each.filter(Boolean); names = r.ensemble ? r.ensemble.rows.filter((_, i) => each[i]).map((x) => x.name) : [];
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
    {
      const mhz = h('input.nmr-num', { type: 'number', min: 1, step: 100, value: String(prefs.protonMHz), style: { width: '64px' },
        onchange: () => { const v = Number(mhz.value); if (Number.isFinite(v) && v > 0 && v < 10000) { prefs.protonMHz = v; savePrefs(prefs); load(); } else mhz.value = String(prefs.protonMHz); } });
      row2.append(h('label.nmr-field', { title: 'Spectrometer ¹H frequency, which sets how wide lines and multiplets are in ppm' }, mhz, h('span.nmr-muted', {}, 'MHz')));
    }
    const check = (key, label, title, again) => {
      const box = h('input', { type: 'checkbox', checked: prefs[key], onchange: () => { prefs[key] = box.checked; savePrefs(prefs); again(); } });
      row2.append(h('label.nmr-field', { title }, box, label));
    };
    if (data.couplingCount > 0) {
      check('multiplets', 'Multiplets (first order)', 'Split signals by the computed J couplings to ¹H, ¹⁹F and ³¹P, first order: right when the shifts are much further apart than J. Roofing and other second-order effects are not shown. ¹³C and other nuclei are shown decoupled from ¹H', load);
      if (prefs.multiplets) check('names', 'Names', 'Write the pattern and its couplings over the peaks', renderSpectrum);
    }
    row2.append(peakControls(renderSpectrum));
    if (z() === 1) check('integrals', 'Integrals', 'Integral steps and the number of protons under each group of peaks', renderSpectrum);
  }

  function renderNote() {
    clear(note);
    const i = iso(), v = data.reference?.[z()];
    const what = `δ = σ_ref − σ, σ_ref(${i.label}${i.referenceCompound ? ', ' + i.referenceCompound : ''}) = ${v == null ? '–' : v.toFixed(3)} ppm${st.typed[z()] != null ? ' (typed)' : ''}`;
    if (v == null) {
      note.append(h('span.nmr-warn', {}, `No reference for ${i.label}: type σ_ref or open a reference calculation.`));
    }
    note.append(h('span.nmr-muted', { title: what }, data.levelOfTheory ? `Shieldings at ${data.levelOfTheory}` : `σ_ref ${v == null ? '–' : v.toFixed(2)}`));
    if (data.ensemble) note.append(h('span.nmr-muted', { title: 'Conformers interconvert faster than the NMR time scale, so every nucleus has one mean shift and one mean J per partner' }, '· mean shifts and J'));
    if (prefs.multiplets && data.couplingCount > 0) {
      const strong = data.spectra?.[String(z())]?.strong || [];
      const name = (k) => data.signals[k].atoms.map((a) => symbolOf(data.signals[k].element) + (a + 1)).join(',');
      note.append(strong.length
        ? h('span.nmr-warn', { title: strong.map((p) => `${name(p.a)} and ${name(p.b)}: Δν/J = ${p.ratio.toFixed(1)}`).join('\n') }, `· first order only (${strong.length === 1 ? '1 pair' : `${strong.length} pairs`} with Δν < 10 J at ${prefs.protonMHz} MHz)`)
        : h('span.nmr-muted', {}, '· first-order multiplets'));
    }
    note.append(h('span.grow'));
    note.append(h('button.btn.small', { disabled: !data.atomsMatch, title: 'Label every nucleus with its chemical shift in the 3D view',
      onclick: () => { setLabels(app, d, labelsOn(app, d) ? null : labelMap(data)); renderNote(); } }, labelsOn(app, d) ? 'Hide Labels' : 'Show δ as Labels'));
    note.append(h('button.btn.small', { title: `Type or paste measured ${i.label} shifts and compare them with the computed ones`, disabled: v == null, onclick: () => openNMRComparison(app, d, {
      nucleus: { element: z(), label: i.label, symbol: symbolOf(z()) }, text: st.measured?.[z()], keep: (t) => { (st.measured ||= {})[z()] = t; }, params: compareParams }) }, 'Compare…'));
    const own = st.zoom && !ZOOMS.includes(st.zoom);   // set with the wheel
    const zoom = select([{ value: '', label: 'Zoom: all' }, ...(own ? [{ value: String(st.zoom), label: `Zoom ${Number(st.zoom.toPrecision(2))} ppm` }] : []), ...ZOOMS.map((w) => ({ value: String(w), label: `Zoom ${w} ppm` }))], st.zoom ? String(st.zoom) : '', (v) => {
      if (!v) { st.zoom = null; renderSpectrum(); return; }
      zoomTo(Number(v));
    });
    zoom.title = 'Show a narrower part of the spectrum to see the multiplets; scroll (mouse wheel) sideways to move. Clicking a peak centres it.';
    note.append(zoom);
    note.append(h('button.btn.small', { title: 'Copy the shift table (tab-separated)', onclick: async () => {
      toast((await copyText(tsv('\t'))) ? 'Copied the NMR shift table' : 'Could not copy', { kind: 'ok' });
    } }, 'Copy'));
    note.append(h('button.btn.small', { title: 'Save the shift table (CSV)', onclick: exportCSV }, 'Table…'), ensemble.button);
    note.append(chartExportButton(chart, { name: () => `${(d.name || 'nmr').replace(/\.[^.]+$/, '')}-nmr-${iso().symbol}`, csv: curveCSV, title: 'Save the plot as a picture (PNG, SVG) or its curve (CSV)' }));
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
    const w = Math.max(fwhmPPM(), 1e-4), own = singles.map((r) => r.spectra?.[String(z())]?.lines || []);
    const x = curvePoints([lines, ...own], w, lo, hi), sum = lorentzian(lines, w, x);
    let top = 0; for (const v of sum) top = Math.max(top, v);
    top = Math.max(top, 1e-9);
    const y = sum.map((v) => v / top);
    // The single conformers on the same scale as the mean.
    const behind = singles.length ? own.map((l) => lorentzian(l, w, x).map((v) => v / top)) : null;
    const sticks = lines.filter((l) => l.delta >= lo && l.delta <= hi).map((l) => {
      const s = data.signals[l.signal];
      return { x: l.delta, height: l.intensity, sourceIndex: l.signal,
        label: `δ ${l.delta.toFixed(3)} · ${s.atoms.map((a) => symbolOf(s.element) + (a + 1)).join(', ')}` };
    });
    chart.set({ x, y, sticks, xLabel: 'δ (ppm)', yLabel: 'Intensity', reversed: true, xRange: [lo, hi], line: true,
      stickColor: 'rgba(120,126,138,0.75)', ...peakTexts(lo, hi), ...(peakSettings.on ? { peaks: signalPeaks(lines, x, y) } : {}), ...(behind ? { behind, legend: ensemble.legend() } : {}) });
    chart.select(st.selected ?? null);
  }

  /** δ of every signal at the top of its lines (peak-labels.js: the lines of a multiplet belong to one shift). */
  function signalPeaks(lines, x, y) {
    const tops = new Map();
    for (const l of lines) {
      let a = 0, b = x.length - 1;
      while (a < b) { const m = (a + b) >> 1; if (x[m] < l.delta) a = m + 1; else b = m; }
      tops.set(l.signal, Math.max(tops.get(l.signal) || 0, y[a]));
    }
    return [...tops].filter(([, top]) => top >= peakSettings.percent / 100).sort((p, q) => q[1] - p[1])
      .map(([k, top]) => ({ x: data.signals[k].delta, y: top, text: data.signals[k].delta.toFixed(2).replace('-', '−') }));
  }

  /** Names of the multiplets and the ¹H integrals: {labels, integrals} for the chart. */
  function peakTexts(lo, hi) {
    const s = data.spectra?.[String(z())] || {};
    const out = {}, labels = [];
    const groups = integralGroups();
    if (prefs.multiplets && prefs.names && data.couplingCount > 0) {
      for (const m of s.multiplets || []) labels.push({ x: data.signals[m.signal].delta, text: m.label });
    }
    if (z() === 1 && prefs.integrals) {
      const all = data.signals.filter((g) => g.element === 1 && g.delta != null).reduce((a, g) => a + g.count, 0) || 1;
      const w = Math.max(fwhmPPM(), 1e-4), pad = Math.max(12 * w, (hi - lo) * 0.008);
      out.integrals = groups.filter((g) => g.hi + pad > lo && g.lo - pad < hi).map((g) => {
        // The running sum from high to low δ, as it is drawn on paper: arctan steps of the Lorentzian lines.
        const x = [], y = [], a = g.lo - pad, b = g.hi + pad;
        for (let i = 0; i <= 120; i++) {
          const at = b - ((b - a) * i) / 120;
          x.push(at); y.push(g.lines.reduce((q, l) => q + l.intensity * (0.5 + Math.atan((l.delta - at) / (w / 2)) / Math.PI), 0) / all);
        }
        return { x, y, text: `${g.count}H` };
      });
    }
    out.labels = labels.sort((p, q) => q.x - p.x);
    return out;
  }
  /** Lines closer than 25 widths are integrated together: [{lo, hi, count, lines}]. */
  function integralGroups() {
    const { lines } = spectrumOf();
    const gap = 25 * Math.max(fwhmPPM(), 1e-4), out = [];
    for (const l of [...lines].sort((a, b) => a.delta - b.delta)) {
      const g = out[out.length - 1];
      if (g && l.delta - g.hi < gap) { g.hi = l.delta; g.lines.push(l); } else out.push({ lo: l.delta, hi: l.delta, lines: [l] });
    }
    for (const g of out) g.count = Math.round(g.lines.reduce((a, l) => a + l.intensity, 0));
    return out;
  }
  const patternOf = (signal, el = data.signals[signal]?.element) => (prefs.multiplets && data.couplingCount > 0 ? data.spectra?.[String(el)]?.multiplets?.find((m) => m.signal === signal)?.label || '' : '');

  function renderTable() {
    clear(table);
    table.append(h('tr', {}, h('th.num', {}, 'δ (ppm)'), h('th.num', {}, 'σ'), h('th.num', {}, 'n'), h('th', {}, 'Atoms'), h('th', { title: 'First-order pattern, |J| in Hz' }, 'Pattern')));
    const rows = data.signals.filter((s) => s.element === z())
      .sort((a, b) => (b.delta ?? -Infinity) - (a.delta ?? -Infinity));
    for (const s of rows) {
      const atoms = s.atoms.map((a) => symbolOf(s.element) + (a + 1)).join(', ');
      table.append(h('tr' + (st.selected === s.index ? '.on' : ''), { dataset: { i: s.index }, onclick: () => pick(s.index), title: atoms },
        h('td.num', {}, f2(s.delta)), h('td.num.nmr-muted', {}, f2(s.sigma)), h('td.num', {}, String(s.count)), h('td.nmr-atoms', {}, atoms), h('td.nmr-atoms', { title: patternOf(s.index) }, patternOf(s.index))));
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
    if (!chart.data || !data || chart.dragged) return;
    const x = chart.pxToX(e.offsetX, chart.bounds(), chart.layout());
    let best = null;
    for (const s of data.signals) {
      if (s.element !== z() || s.delta == null) continue;
      if (!best || Math.abs(s.delta - x) < Math.abs(best.delta - x)) best = s;
    }
    if (best) pick(best.index);
  });
  // Atoms picked in the 3D view: the signal they make up is marked (no re-selection).
  const offSel = app.on('selection', (sel) => {
    if (app.active !== d || !data || !sel?.size) return;
    const s = data.signals.find((g) => g.element === z() && [...sel].every((a) => g.atoms.includes(a)));
    if (s && s.index !== st.selected) mark(s.index);
  });
  const offLabels = app.on('nmr-labels', () => { if (data) renderNote(); });

  function tsv(sep) {
    let out = ['Atom', 'Element', 'Sigma (ppm)', 'Delta (ppm)', 'Signal', 'Equivalent atoms', 'Pattern (first order)'].join(sep) + '\n';
    for (const e of data?.entries || []) {
      const s = data.signals[e.signal];
      out += [String(e.atom + 1), symbolOf(e.element), f3(e.sigma), f3(e.delta), f3(s.delta), s.atoms.map((a) => a + 1).join(' '), sep === ',' ? `"${patternOf(e.signal, e.element)}"` : patternOf(e.signal, e.element)].join(sep) + '\n';
    }
    if (data?.ensemble) out += `\nMean over conformers by ${data.ensemble.basis} at ${data.ensemble.temperature} K\n` + data.ensemble.rows.map((r) => [sep === ',' ? `"${r.name.replace(/"/g, '""')}"` : r.name, (100 * r.population).toFixed(2) + ' %'].join(sep)).join('\n') + '\n';
    return out;
  }
  function curveCSV() {
    const c = chart.data, more = c.behind || [];
    return ['delta (ppm)', more.length ? 'mean intensity' : 'intensity', ...more.map((_, k) => `"${names[k].replace(/"/g, '""')}"`)].join(',') + '\n'
      + Array.from(c.x, (v, i) => [v.toFixed(5), c.y[i].toPrecision(6), ...more.map((b) => b[i].toPrecision(6))].join(',')).join('\n') + '\n';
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
    dispose() { disposed = true; chart.ro.disconnect(); ensemble.dispose(); offSel(); offLabels(); },
  };
}
