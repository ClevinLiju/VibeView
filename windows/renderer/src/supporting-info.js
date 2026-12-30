// File ▸ Export Supporting Information: coordinates, charge and multiplicity, level of theory, E, ZPE, H, G and imaginary
// frequencies of the open documents as one text for a paper's SI, and the same values as a CSV table (supporting-text.js).
import { h, modal, toast } from './dom.js';
import { api, request, copyText } from './api.js';
import { saveFileDialog } from './save-dialog.js';
import { supportingText, supportingCSV, supportingEntry } from './supporting-text.js';

const hasResults = (d) => !!(d.summary?.hasResult || d.summary?.modeCount || d.summary?.program);
const L_ATM = 0.0820573661;   // gas constant, L·atm/(mol·K)

/** The engine's answers for one document. Its trajectory frame on show doesn't matter: the final geometry is asked for. */
async function collect(d, params) {
  const s = d.summary;
  const result = await request('doc.result', { docId: d.docId }).catch(() => null);
  const [thermo, modes] = s.modeCount > 0
    ? await Promise.all([request('analysis.thermo', { docId: d.docId, ...params }).catch(() => null), request('analysis.modes', { docId: d.docId }).catch(() => null)])
    : [null, null];
  const edited = !!(s.isDirty || d.dirty);
  let molecule = d.molecule;
  if (!modes?.geometry && !edited && s.frameCount > 1) molecule = await request('doc.molecule', { docId: d.docId, frame: s.frameCount - 1 }).catch(() => d.molecule);
  return supportingEntry({ name: d.name.replace(/\.[^.]+$/, ''), summary: s, result, thermo, modes, molecule, edited });
}

export function openSupportingInfo(app) {
  const docs = app.docs.filter(hasResults);
  if (!docs.length) { toast('Open calculation outputs first: supporting information is made from the open documents with results.', { kind: 'warn' }); return null; }
  const st = { temperature: 298.15, pressure: 1, standard: 'gas', frequencyScale: 1, quasiRRHO: false, ...app.settings.supportingInfo };
  const chosen = new Set(docs);
  let entries = [], seq = 0;

  const preview = h('textarea.si-preview', { readOnly: true, spellcheck: false, 'aria-label': 'Preview' });
  const list = h('div.si-docs');
  const state = h('span.grow.hint');
  const saveText = h('button.btn.primary', { onclick: () => save('txt') }, 'Save Text…');
  const saveCSV = h('button.btn', { onclick: () => save('csv') }, 'Save CSV…');
  const copy = h('button.btn', { onclick: () => copyText(preview.value).then((ok) => app.status(ok ? 'Supporting information copied' : 'Could not copy the supporting information')) }, 'Copy Text');

  const number = (key, title, step, lo, hi) => {
    const i = h('input', { type: 'number', value: st[key], step, min: lo, max: hi, title, style: { width: '76px' }, onchange: () => {
      const v = Number(i.value);
      if (i.value.trim() && v >= lo && v <= hi) st[key] = v; else i.value = st[key];
      refresh();
    } });
    return i;
  };
  const pressure = number('pressure', 'Pressure of the ideal gas', 0.1, 1e-6, 1e6);
  const standard = h('select', { onchange: () => { st.standard = standard.value; refresh(); } },
    h('option', { value: 'gas', selected: st.standard !== '1M' }, 'gas, at p'), h('option', { value: '1M', selected: st.standard === '1M' }, '1 mol/L'));
  const quasi = h('input', { type: 'checkbox', checked: st.quasiRRHO, onchange: () => { st.quasiRRHO = quasi.checked; refresh(); } });

  const body = h('div.si', {},
    h('div.si-side', {}, h('b', {}, 'Structures'), list),
    h('div.si-main', {},
      h('div.row', {}, h('label', {}, 'T (K)'), number('temperature', 'Temperature', 1, 1, 10000), h('label', {}, 'p (atm)'), pressure, h('label', {}, 'Freq. scale'), number('frequencyScale', 'Factor for the frequencies in ZPE, H and G', 0.001, 0.1, 2)),
      h('div.row', {}, h('label', {}, 'Standard state'), standard,
        h('label.check', { title: 'Grimme’s quasi-RRHO: below about 100 cm⁻¹ the vibrational entropy goes over to that of a free rotor' }, quasi, 'quasi-RRHO entropy')),
      preview));
  const dlg = modal('Export Supporting Information', body, { width: 980, cls: 'si-modal', footer: [state, copy, saveCSV, saveText], onClose: () => { seq++; } });

  for (const d of docs) {
    const box = h('input', { type: 'checkbox', checked: true, onchange: () => { if (box.checked) chosen.add(d); else chosen.delete(d); refresh(); } });
    list.append(h('label.check', { title: d.path || d.name }, box, h('span', {}, d.name, h('small', {}, [d.summary.formula, d.summary.levelOfTheory, d.summary.modeCount ? null : 'no frequencies'].filter(Boolean).join(' · ')))));
  }

  async function refresh() {
    const my = ++seq;
    pressure.disabled = st.standard === '1M';
    app.settings.supportingInfo = { ...st }; app.saveSettingsSoon();
    for (const b of [saveText, saveCSV, copy]) b.disabled = true;
    state.textContent = 'Reading the results…';
    const params = { temperature: st.temperature, pressure: st.standard === '1M' ? L_ATM * st.temperature : st.pressure, frequencyScale: st.frequencyScale, quasiRRHO: st.quasiRRHO };
    const fresh = [];
    for (const d of docs) {
      if (!chosen.has(d)) continue;
      fresh.push(await collect(d, params));
      if (my !== seq) return;
    }
    entries = fresh;
    preview.value = entries.length ? supportingText(entries, st) : '';
    const gaps = entries.filter((e) => e.missing.length).length;
    state.textContent = !entries.length ? 'Choose at least one structure.' : `${entries.length} structure${entries.length === 1 ? '' : 's'}${gaps ? `, ${gaps} with missing values (listed at the top)` : ''}`;
    for (const b of [saveText, saveCSV, copy]) b.disabled = !entries.length;
  }

  async function save(kind) {
    const csv = kind === 'csv';
    const path = await saveFileDialog({ title: csv ? 'Save Energies as CSV' : 'Save Supporting Information', defaultPath: `supporting-information.${kind}`,
      filters: [{ name: csv ? 'CSV' : 'Text', extensions: [kind] }] });
    if (!path) return;
    try {
      await api.writeTextFile(path, csv ? supportingCSV(entries, st) : supportingText(entries, st));
      toast(`Saved ${path.split(/[\\/]/).pop()}`, { kind: 'ok', action: { label: 'Show in Explorer', run: () => api.revealInExplorer(path) } });
    } catch (e) { app.error('Could not save', e); }
  }
  refresh();
  return dlg;
}
