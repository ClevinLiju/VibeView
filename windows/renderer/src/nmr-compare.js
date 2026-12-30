// NMR tab ▸ Compare…: measured shifts, typed or pasted, against the computed ones. The engine reads the text, pairs the shifts
// and does the statistics (analysis.nmrCompare, MolAnalysis/NMRComparison.swift): a shift with atoms goes to their signal, the
// others in order of size, and equivalent atoms count as one. The line measured → computed gives the linear scaling.
import { h, clear, modal, toast } from './dom.js';
import { request, api } from './api.js';
import { saveFileDialog } from './save-dialog.js';
import { XYChart } from './chart.js';
import { chartExportButton } from './chart-export.js';

const n2 = (v) => (v == null ? '–' : v.toFixed(2).replace('-', '−'));

/** Statistics as rows [name, unscaled, scaled]. */
const table = (r) => [['Mean absolute deviation', r.raw?.mae, r.scaled?.mae], ['Root mean square deviation', r.raw?.rmsd, r.scaled?.rmsd], ['Largest deviation', r.raw?.max, r.scaled?.max]];

/** `nucleus`: {element, label, symbol}; `params()`: reference, averaging and conformers of the tab; `text`: typed before; `keep(text)`. */
export function openNMRComparison(app, d, { nucleus, params, text, keep }) {
  const input = h('textarea.nmr-measured', { rows: 7, spellcheck: false, 'aria-label': 'Measured shifts', value: text || '',
    placeholder: nucleus.symbol === 'H' ? 'H4,H5 7.26\nH1 3.69\n1.22' : 'C1 128.4\nC2 77.0\n21.2' });
  const out = h('div.nmr-cmp-out');
  const canvas = h('canvas.chart-canvas');
  const chart = new XYChart(canvas, { formatX: (x) => `measured ${x.toFixed(2)}` });
  let result = null, seq = 0, timer = 0;
  const names = (p) => p.atoms.map((a) => nucleus.symbol + (a + 1)).join(', ');

  async function run() {
    const my = ++seq, t = input.value;
    keep(t);
    if (!t.trim()) { result = null; show(null); return; }
    try { const r = await request('analysis.nmrCompare', { docId: d.docId, element: nucleus.element, text: t, ...params() }); if (my === seq) { result = r; show(null); } } catch (e) { if (my === seq) { result = null; show(e.message); } }
  }
  function show(error) {
    clear(out); canvas.hidden = !result; exportButton.disabled = saveButton.disabled = !result;
    if (error) { out.append(h('div.nmr-warn', {}, error)); return; }
    if (!result) { out.append(h('div.dens-info', {}, 'One signal per line: the atoms, then the shift in ppm. Shifts without atoms are paired in order of size, so give all of them.')); return; }
    const r = result, free = r.pairs.filter((p) => !p.assigned).length;
    if (free) out.append(h('div.nmr-warn', {}, `${free === r.pairs.length ? 'Paired' : `${free} of ${r.pairs.length} paired`} in order of size, not assigned: the statistics then look better than an assignment might.`));
    out.append(h('table.list', {}, h('tr', {}, h('th', {}, 'ppm'), h('th.num', {}, 'As computed'), h('th.num', {}, 'After scaling')),
      table(r).map(([k, a, b]) => h('tr', {}, h('td', {}, k), h('td.num', {}, n2(a)), h('td.num', {}, n2(b))))),
    h('div.dens-info.selectable', {}, r.slope != null ? `δ(computed) = ${r.slope.toFixed(4)} · δ(measured) ${r.intercept < 0 ? '−' : '+'} ${Math.abs(r.intercept).toFixed(2)}, R² = ${r.r2.toFixed(4)}` : 'Scaling needs three or more different shifts.'),
    h('table.list', {}, h('tr', {}, h('th', {}, 'Atoms'), h('th.num', {}, 'Measured'), h('th.num', {}, 'Computed'), h('th.num', {}, 'Δ'), h('th.num', {}, 'Scaled'), h('th.num', {}, 'Δ')),
      r.pairs.map((p) => h('tr', { title: p.assigned ? 'Assigned by you' : 'Paired in order of size', onclick: () => app.setSelection(p.atoms) }, h('td', {}, names(p) + (p.assigned ? '' : ' *')), h('td.num', {}, n2(p.measured)), h('td.num', {}, n2(p.computed)),
        h('td.num', {}, n2(p.computed - p.measured)), h('td.num', {}, n2(p.scaled)), h('td.num', {}, p.scaled == null ? '–' : n2(p.scaled - p.measured))))),
    free ? h('div.dens-info', {}, '* paired in order of size') : '');
    // Both axes span the same shifts, so that the grey diagonal is exact agreement.
    const all = r.pairs.flatMap((p) => [p.measured, p.computed]), lo = Math.min(...all), hi = Math.max(...all), pad = Math.max(0.05 * (hi - lo), 0.2);
    const x = [lo - pad, hi + pad], fit = r.slope != null;
    chart.set({ x, y: fit ? x.map((v) => r.slope * v + r.intercept) : x, line: true, behind: [x], xRange: x, yRange: x, points: r.pairs.map((p) => ({ x: p.measured, y: p.computed })),
      xLabel: `Measured δ(${nucleus.label}) (ppm)`, yLabel: 'Computed δ (ppm)', legend: [...(fit ? [{ text: `y = ${r.slope.toFixed(3)}x ${r.intercept < 0 ? '−' : '+'} ${Math.abs(r.intercept).toFixed(2)}` }] : []), { text: 'y = x', faint: true }] });
  }
  const csv = () => {
    const f = (v) => (v == null ? '' : v.toFixed(3));
    return 'atoms,measured (ppm),computed (ppm),deviation,scaled (ppm),deviation after scaling,paired\n'
      + result.pairs.map((p) => [`"${names(p)}"`, f(p.measured), f(p.computed), f(p.computed - p.measured), f(p.scaled), p.scaled == null ? '' : f(p.scaled - p.measured), p.assigned ? 'assigned' : 'in order of size'].join(',')).join('\n')
      + '\n\nstatistic (ppm),as computed,after scaling\n' + table(result).map(([k, a, b]) => [k, f(a), f(b)].join(',')).join('\n')
      + (result.slope != null ? `\nslope,${result.slope.toFixed(5)}\nintercept,${result.intercept.toFixed(4)}\nR2,${result.r2.toFixed(5)}\n` : '\n');
  };
  const base = `${(d.name || 'nmr').replace(/\.[^.]+$/, '')}-nmr-${nucleus.symbol}-measured`;
  const exportButton = chartExportButton(chart, { name: () => base, title: 'Save the plot as a picture (PNG, SVG)' });
  const saveButton = h('button.btn.small', { title: 'Save the table and the statistics (CSV)', onclick: async () => {
    const p = await saveFileDialog({ title: 'Export comparison', defaultPath: `${base}.csv`, filters: [{ name: 'CSV', extensions: ['csv'] }] });
    if (!p) return;
    try { await api.writeTextFile(p, csv()); toast(`Saved ${p.split(/[\\/]/).pop()}`, { kind: 'ok' }); } catch (e) { toast(`Couldn't save: ${e.message}`, { kind: 'warn' }); }
  } }, 'Table…');
  input.addEventListener('input', () => { clearTimeout(timer); timer = setTimeout(run, 300); });
  modal(`Measured ${nucleus.label} shifts`, h('div.nmr-compare', {}, h('div', {}, input, out), h('div', {}, canvas, h('div.btn-row', {}, exportButton, saveButton))),
    { width: 820, onClose: () => { clearTimeout(timer); chart.ro.disconnect(); } });
  run();
}
