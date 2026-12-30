// Density of states beside the orbital levels (Orbitals tab ▸ Levels | DOS): the orbital energies broadened with Gaussian or
// Lorentzian lines, the occupied part filled, α up and β down, HOMO and LUMO marked, and the parts of the elements or of the
// selected atoms (Mulliken shares). The numbers come from analysis.dos (Methods+DOS.swift): states/eV, both spins counted.
import { h, segmented, select, decodeF32 } from './dom.js';
import { request } from './api.js';
import { XYChart } from './chart.js';
import { chartExportButton } from './chart-export.js';
import { element } from './elements.js';
import { sliderValueField } from './slider-value.js';

const PREFS = 'vibeview.dos';
/** Colours of the parts that are not elements. */
const PART = ['#d6409f', '#8d8d96'];
/** For elements whose own colour is too pale for a line, or taken. */
const SPARE = ['#0d9f8f', '#c2790a', '#8250df', '#d6409f'];
const css = (c) => { const n = typeof c === 'number' ? '#' + c.toString(16).padStart(6, '0') : String(c); const v = parseInt(n.slice(1), 16); const l = 0.3 * (v >> 16 & 255) + 0.59 * (v >> 8 & 255) + 0.11 * (v & 255); return l > 190 ? null : n; };

export function buildDOS(app, d) {
  const prefs = { fwhm: 0.5, shape: 'gaussian', partial: '' };
  try { Object.assign(prefs, JSON.parse(localStorage.getItem(PREFS) || '{}')); } catch { /* storage off */ }
  const st = d.cache.dos || (d.cache.dos = {});   // window: [lo, hi] eV, null: everything
  let data = null, disposed = false, seq = 0, timer = 0;
  const canvas = h('canvas.chart-canvas'), note = h('div.dens-info.selectable');
  const reload = (wait = 0) => { clearTimeout(timer); timer = setTimeout(load, wait); };
  const chart = new XYChart(canvas, { formatX: (x) => `${x.toFixed(2)} eV`, zoom: { get: () => (data ? [data.xMin, data.xMax] : [0, 1]), full: () => st.full || [0, 1], set: (r) => {
    st.window = r;
    if (data && r) { chart.view = r; chart.draw(); }   // at once from the points at hand, then from finer ones
    reload(120);
  } } });
  canvas.title = 'Ctrl+wheel: zoom. Wheel or drag: move the zoomed plot. Double-click: show every level';
  const save = () => { try { localStorage.setItem(PREFS, JSON.stringify(prefs)); } catch { /* storage off */ } reload(); };
  const field = sliderValueField({ value: prefs.fwhm, min: 0.01, max: 20, digits: 2, suffix: 'eV', label: 'Line width', width: 58, commit: (v) => { prefs.fwhm = v; save(); } });
  const parts = select([{ value: '', label: 'Total only' }, { value: 'element', label: 'By element' }, { value: 'atoms', label: 'Selected atoms' }], prefs.partial, (v) => { prefs.partial = v; save(); });
  parts.ariaLabel = 'Parts';
  parts.title = d.summary.hasWavefunction ? 'Split every orbital by its Mulliken shares' : 'The parts need the wavefunction (.fchk or Molden file)';
  parts.disabled = !d.summary.hasWavefunction;
  const el = h('div.dos', {}, h('div.chart-tools', {},
    segmented([{ value: 'gaussian', label: 'Gauss', title: 'Gaussian lines' }, { value: 'lorentzian', label: 'Lorentz', title: 'Lorentzian lines' }], prefs.shape, (v) => { prefs.shape = v; save(); }),
    h('label', { title: 'Full width at half maximum' }, 'FWHM'), field, parts,
    chartExportButton(chart, { name: () => `${d.name.replace(/\.[^.]+$/, '')}-dos`, csv, title: 'Save the density of states as a picture (PNG, SVG) or a table (CSV)' })), canvas, note);

  const spin = (c) => (c.spin === 'alpha' ? 'α ' : c.spin === 'beta' ? 'β ' : '');
  async function load() {
    const my = ++seq, atoms = [...d.selection].filter((i) => i < d.molecule.atoms.length);
    const partial = d.summary.hasWavefunction ? prefs.partial : '';
    if (partial === 'atoms' && !atoms.length) { note.textContent = 'Select atoms in the view to see their part.'; if (data) return; }
    const ask = (w) => request('analysis.dos', { docId: d.docId, fwhm: prefs.fwhm, shape: prefs.shape, points: 3000, ...(w ? { xMin: w[0], xMax: w[1] } : {}),
      ...(partial === 'element' || (partial === 'atoms' && atoms.length) ? { partial, ...(partial === 'atoms' ? { atoms } : {}) } : {}) });
    try {
      if (!st.full) {
        // Opens on the valence levels: with the cores in, they would be a few pixels wide.
        const r = await ask(null), at = r.channels.flatMap((c) => [c.homoEV, c.lumoEV]).filter((v) => v != null);
        st.full = [r.xMin, r.xMax];
        if (st.window === undefined && at.length) st.window = [Math.max(r.xMin, Math.min(...at) - 25), Math.min(r.xMax, Math.max(...at) + 12)];
      }
      const r = await ask(st.window);
      if (disposed || my !== seq) return;
      data = r; plot();
    } catch (e) { if (disposed || my !== seq) return; data = null; chart.set(null); note.textContent = e.message; }
  }

  function plot() {
    const n = data.pointCount, x = Float64Array.from({ length: n }, (_, i) => data.xMin + ((data.xMax - data.xMin) * i) / (n - 1));
    const curves = [], legend = [];
    for (const c of data.channels) {
      const sign = c.spin === 'beta' ? -1 : 1, up = (b64) => decodeF32(b64).map((v) => sign * v);
      curves.push({ y: up(c.occupiedB64), color: '#3f8ae0', fill: true });
      if (c !== data.channels[0]) curves.push({ y: up(c.totalB64), color: '#3f8ae0' });
      (c.partial || []).forEach((p, k) => {
        const color = prefs.partial === 'element' ? partColours()[k] : PART[k];
        curves.push({ y: up(p), color });
        if (c === data.channels[0]) legend.push({ text: data.groups[k], color });
      });
    }
    const marks = data.channels.flatMap((c) => [['HOMO', c.homoEV], ['LUMO', c.lumoEV]].filter(([, v]) => v != null).map(([t, v]) => ({ x: v, text: spin(c) + t })));
    chart.view = null;
    chart.set({ x, y: decodeF32(data.channels[0].totalB64), line: true, curves, marks, labels: marks, xLabel: 'Orbital energy (eV)', yLabel: 'States/eV',
      legend: legend.length ? [{ text: 'Total' }, ...legend] : null });
    note.textContent = data.channels.map((c) => `${spin(c)}${c.states} states`).join(', ') + ' in all, blue: occupied' + (data.channels.length > 1 ? '; α up, β down.' : '.')
      + (legend.length ? ' Parts: Mulliken shares, which can be slightly negative with diffuse functions.' : '');
  }
  function partColours() {
    const spare = [...SPARE], used = new Set();
    return data.groups.map((symbol) => {
      const a = d.molecule.atoms.find((q) => q.symbol === symbol), own = a && css(element(a.z).color);
      const c = own && !used.has(own) ? own : spare.shift() || PART[1];
      used.add(c);
      return c;
    });
  }

  function csv() {
    const c = chart.data, cols = [['total', c.y]];
    const names = data.channels.flatMap((k) => [`${k.spin} occupied`, ...(k === data.channels[0] ? [] : [`${k.spin} total`]), ...data.groups.map((g) => `${k.spin} ${g}`)]);
    names.forEach((t, i) => cols.push([t, c.curves[i].y]));
    cols[0][0] = `${data.channels[0].spin} total`;
    return ['energy (eV)', ...cols.map(([t]) => t)].join(',') + '\n' + Array.from(c.x, (v, i) => [v.toFixed(4), ...cols.map(([, y]) => y[i].toPrecision(6))].join(',')).join('\n') + '\n';
  }
  const off = app.on('selection', () => { if (app.active === d && prefs.partial === 'atoms') reload(150); });
  load();
  return { el, dispose() { disposed = true; clearTimeout(timer); chart.ro.disconnect(); off(); } };
}
