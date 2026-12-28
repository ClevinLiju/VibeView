// Conformer averages in the spectrum tabs: which open outputs to average, their populations, and the parameters for the engine
// (`ensemble` of analysis.spectrum and analysis.nmr; the rules and the maths are in Methods+Ensemble.swift). The choice is
// shared by every tab and document of the molecule; temperature, standard state, frequency scale and quasi-RRHO are those of
// Results ▸ Summary ▸ Thermochemistry.
import { h, clear, select } from './dom.js';

/** The thermochemistry settings of this session (Summary panel and conformer averages). */
export function thermoSettings(app) {
  return app.thermoSettings ||= { temperature: 298.15, pressure: 1, standard: 'gas', frequencyScale: 1, quasiRRHO: false };
}
/** … as parameters of analysis.thermo. 1 mol/L is an ideal gas at p = RT/V (24.5 atm at 298 K). */
export function thermoParams(app) {
  const t = thermoSettings(app);
  return { temperature: t.temperature, pressure: t.standard === '1M' ? 0.0820573661 * t.temperature : t.pressure, frequencyScale: t.frequencyScale, quasiRRHO: t.quasiRRHO };
}

const BASES = [
  { value: 'auto', label: 'by G, else E' }, { value: 'G', label: 'by free energy G' }, { value: 'E', label: 'by electronic energy E' },
];

/**
 * The "Average…" button with its panel, and a line for refusals. `has(summary)`: whether a document has this kind of data;
 * `onChange()`: load the spectrum again. Returns {button, el, params() → ensemble or null, show(reply.ensemble), fail(message),
 * legend(), refresh(), nameOf(docId), dispose()}. The populations are the legend of the plot (chart.js).
 */
export function ensembleControls(app, d, { has, onChange }) {
  const state = app.ensemble ||= { on: false, basis: 'auto', left: new Set() };   // left: documents taken out by the user
  const el = h('div.ensemble-error', { role: 'alert', hidden: true });
  const button = h('button.btn.small.ensemble-button', { 'aria-haspopup': 'dialog', title: 'Boltzmann-weighted mean of the open outputs of this molecule, with the single conformers faintly behind it', onclick: () => (panel ? close() : open()) });
  let reply = null, message = '', panel = null;

  const candidates = () => app.docs.filter((x) => x.summary && has(x.summary) && x.summary.formula === d.summary.formula && (x.molecule?.charge ?? 0) === (d.molecule?.charge ?? 0));
  const members = () => candidates().filter((x) => !state.left.has(x.docId));

  function open() {
    panel = h('div.ensemble-panel', { role: 'dialog', 'aria-label': 'Average conformers' });
    document.body.append(panel);
    render();
    const r = button.getBoundingClientRect(), p = panel.getBoundingClientRect();
    panel.style.left = `${Math.max(8, Math.min(r.left, window.innerWidth - p.width - 8))}px`;
    panel.style.top = `${r.bottom + 4 + p.height < window.innerHeight ? r.bottom + 4 : Math.max(8, r.top - 4 - p.height)}px`;
    document.addEventListener('pointerdown', outside, true); document.addEventListener('keydown', key, true);
    panel.querySelector('input')?.focus();
  }
  function close() {
    panel?.remove(); panel = null;
    document.removeEventListener('pointerdown', outside, true); document.removeEventListener('keydown', key, true);
  }
  const outside = (e) => { if (!panel.contains(e.target) && !button.contains(e.target)) close(); };
  const key = (e) => { if (e.key === 'Escape') { e.stopPropagation(); close(); button.focus(); } };

  function render() {
    const all = candidates();
    button.style.display = all.length < 2 ? 'none' : '';
    button.classList.toggle('primary', state.on && !message);
    button.textContent = state.on && message ? 'Not averaged ▾' : state.on ? `Mean of ${reply ? reply.rows.length : members().length} ▾` : 'Average… ▾';
    el.hidden = !message || !state.on || all.length < 2;
    el.textContent = `Not averaged: ${message}. This is the spectrum of ${d.name} alone.`;
    if (all.length < 2) close();
    if (!panel) return;
    clear(panel);
    const on = h('input', { type: 'checkbox', checked: state.on, onchange: () => { state.on = on.checked; reply = null; message = ''; render(); onChange(); } });
    const basis = select(BASES, state.basis, (v) => { state.basis = v; onChange(); });
    basis.title = 'What the weights come from. G needs frequencies: of the same output, or of another open one with the same geometry';
    const t = thermoSettings(app);
    panel.append(h('label.check', {}, on, `Average the ${all.length} open conformers`), h('div.ensemble-weights', {}, 'Weights', basis));
    const table = h('table.list', {}, h('tr', {}, h('th', {}, ''), h('th', {}, 'Conformer'), h('th.num', {}, `Δ${reply?.basis || 'G'} (kcal/mol)`), h('th.num', {}, 'Population')));
    for (const x of all) {
      const row = reply?.rows.find((r) => r.docId === x.docId);
      const box = h('input', { type: 'checkbox', 'aria-label': x.name, checked: !state.left.has(x.docId), onchange: () => { if (box.checked) state.left.delete(x.docId); else state.left.add(x.docId); reply = null; render(); if (state.on) onChange(); } });
      const what = row && [`${row.name}: ${reply.basis} = ${row.energy.toFixed(6)} Eh`, row.level, row.energyFrom && `energy from ${row.energyFrom}`].filter(Boolean).join('\n');
      table.append(h('tr', { title: what || x.name }, h('td', {}, box), h('td.ensemble-name' + (x === d ? '.current' : ''), {}, x.name),
        h('td.num', {}, row ? row.relativeKcal.toFixed(2) : '–'), h('td.num', {}, row ? `${(100 * row.population).toFixed(1)} %` : '–')));
    }
    panel.append(h('div.ensemble-list', {}, table));
    for (const n of reply?.notes || []) panel.append(h('div.ensemble-note', {}, n));
    panel.append(h('div.ensemble-note', {}, `${t.temperature} K, ${t.standard === '1M' ? '1 mol/L' : `${t.pressure} atm`}${t.quasiRRHO ? ', quasi-RRHO' : ''}${t.frequencyScale !== 1 ? `, frequencies × ${t.frequencyScale}` : ''}: set in Summary ▸ Thermochemistry.`));
  }
  render();
  const ids = () => candidates().map((x) => x.docId).join(' ');
  let known = ids();
  const off = app.on('docs', () => {   // a conformer was opened or closed
    if (app.active !== d || ids() === known) return;
    known = ids(); reply = null; message = ''; render();
    if (state.on) onChange();
  });
  return {
    button, el, refresh: render,
    params() {
      if (!state.on || candidates().length < 2) return null;
      const m = members();
      if (m.length < 2) { message = 'choose at least two conformers'; reply = null; render(); return null; }
      return { docIds: m.map((x) => x.docId), basis: state.basis, ...thermoParams(app) };
    },
    show(r) { reply = r; message = ''; render(); },
    fail(m) { reply = null; message = String(m).replace(/\.$/, ''); render(); },
    /** Lines for the plot: the mean, then the conformers by population. */
    legend() {
      if (!reply) return null;
      const rows = [...reply.rows].sort((a, b) => b.population - a.population), short = (s) => (s.length > 30 ? `${s.slice(0, 14)}…${s.slice(-15)}` : s);
      return [{ text: `Mean, by ${reply.basis} at ${reply.temperature} K`, short: rows.slice(0, 6).map((r) => `${(100 * r.population).toFixed(1)}`).join(' / ') + (rows.length > 6 ? ' / … %' : ' %') }, ...rows.slice(0, 6).map((r) => ({ faint: true, text: `${(100 * r.population).toFixed(1)} %  ${short(r.name)}` })),
        ...(rows.length > 6 ? [{ faint: true, text: `and ${rows.length - 6} more` }] : [])];
    },
    nameOf: (docId) => app.docs.find((x) => x.docId === docId)?.name || docId,
    dispose: () => { close(); off(); },
  };
}

/** Asks for the mean when averaging is on, and for the document's own spectrum when it is off or refused (which is then said). */
export async function requestAveraged(ensemble, ask) {
  const e = ensemble.params();
  if (e) {
    try { const r = await ask({ ensemble: e }); ensemble.show(r.ensemble); return r; } catch (err) { ensemble.fail(err.message); }
  }
  return ask({});
}
