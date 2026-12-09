// Energy Diagram (Calculate ▸ Energy Diagram…, Ctrl+Alt+E): output files of the stationary points of a reaction
// (reactant, transition states, intermediates, product) ordered into a reaction profile. Transition states are
// detected from one imaginary frequency; the energy is E, E + ZPE, H or G (printed thermochemistry, or computed from
// the frequencies when the file has none); units kcal/mol, kJ/mol, eV or Eh; labels are editable; export PNG / PDF /
// SVG. Ported from the macOS EnergyDiagramWindow (0.6.0). The engine reads the files (energy.read) and draws the
// diagram (energy.diagram, MolAnalysis/EnergyDiagram.swift), so the preview and every export share one layout.
import { h, clear, toast, modal, segmented } from './dom.js';
import { api, request } from './api.js';
import { saveFileDialog } from './save-dialog.js';

const KINDS = [
  { value: 'electronic', label: 'Electronic E', badge: 'E' },
  { value: 'zpe', label: 'E + ZPE', badge: 'ZPE' },
  { value: 'enthalpy', label: 'Enthalpy H', badge: 'H' },
  { value: 'gibbs', label: 'Gibbs G', badge: 'G' },
];
const UNITS = [
  { value: 'kcal', label: 'kcal/mol' }, { value: 'kJ', label: 'kJ/mol' }, { value: 'eV', label: 'eV' }, { value: 'hartree', label: 'Eh' },
];
const EXPORT_W = 760, EXPORT_H = 460;
const OUTPUT_EXTENSIONS = ['log', 'out', 'output', 'txt', 'fchk', 'fch', 'molden', 'hess', 'xyz'];

// One model for the window (as on macOS): closing and reopening keeps the structures and options.
const model = {
  entries: [],            // {id, path, fileName, label, energies, imaginaryModes, imaginaryFrequencies, isTransitionState, thermoSource}
  kind: 'gibbs', unit: 'kcal', referenceId: null, decimals: 1, title: '',
  showValues: true, showAxis: true, highlightTS: true,
  problems: [],
};
let nextId = 1;
let current = null;      // the open window's controller

function energyOf(e, kind) {
  if (e.energies[kind] != null) return { value: e.energies[kind], fellBack: false };
  if (e.energies.electronic != null) return { value: e.energies.electronic, fellBack: true };
  return null;
}

function diagramParams(format) {
  const levels = [];
  let reference = 0;
  for (const e of model.entries) {
    const v = energyOf(e, model.kind);
    if (!v) continue;
    if (e.id === model.referenceId) reference = levels.length;
    levels.push({ label: e.label, energy: v.value, ts: e.isTransitionState });
  }
  return {
    levels, reference, unit: model.unit, kind: model.kind, decimals: model.decimals, title: model.title,
    showValues: model.showValues, showAxis: model.showAxis, highlightTS: model.highlightTS,
    width: EXPORT_W, height: EXPORT_H, format,
  };
}

/** Reads output files into the model (appended in the given order). */
export async function addEnergyFiles(paths) {
  if (!paths?.length) return;
  const r = await request('energy.read', { paths });
  const fresh = r.entries.map((e) => ({ ...e, id: nextId++ }));
  const wasEmpty = !model.entries.length;
  model.entries.push(...fresh);
  model.problems = r.problems || [];
  // Gibbs only when every structure has it; else the best common choice (macOS rule).
  if (wasEmpty || model.entries.some((e) => e.energies[model.kind] == null)) {
    for (const k of ['gibbs', 'enthalpy', 'zpe', 'electronic']) {
      if (model.entries.every((e) => e.energies[k] != null)) { model.kind = k; break; }
    }
  }
  current?.refresh();
}

export function openEnergyDiagram(app) {
  if (current) { current.focus(); return current; }
  const list = h('div.ed-list');
  const notes = h('div.ed-notes');
  const addBtn = h('button.btn.small', { onclick: () => chooseFiles() }, '+ Add Files…');
  const clearBtn = h('button.btn.small', { title: 'Remove all', onclick: () => { model.entries = []; model.referenceId = null; model.problems = []; refresh(); } }, 'Clear');
  const kindSel = h('select', { onchange: () => { model.kind = kindSel.value; refresh(); } }, KINDS.map((k) => h('option', { value: k.value }, k.label)));
  const unitSel = segmented(UNITS, model.unit, (v) => {
    const wasEh = model.unit === 'hartree';
    model.unit = v;
    if (v === 'hartree' && model.decimals < 4) model.decimals = 4;
    else if (wasEh && v !== 'hartree' && model.decimals === 4) model.decimals = 1;
    decimals.value = model.decimals;
    redraw();
  }, 'ed-units');
  const refSel = h('select', { onchange: () => { model.referenceId = Number(refSel.value); redraw(); } });
  const decimals = h('input', { type: 'number', min: 0, max: 6, step: 1, value: model.decimals, style: { width: '56px' }, onchange: () => { model.decimals = Math.max(0, Math.min(6, Math.round(Number(decimals.value) || 0))); redraw(); } });
  const titleIn = h('input', { type: 'text', placeholder: 'optional', value: model.title, oninput: () => { model.title = titleIn.value; redrawSoon(); } });
  const toggle = (key, label) => h('label.check', {}, h('input', { type: 'checkbox', checked: model[key], onchange: (e) => { model[key] = e.target.checked; redraw(); } }), label);
  const options = h('div.ed-options', {},
    h('label', {}, 'Energy'), kindSel,
    h('label', {}, 'Units'), unitSel,
    h('label', {}, 'Zero at'), refSel,
    h('label', {}, 'Decimals'), decimals,
    h('label', {}, 'Title'), titleIn,
    h('span'), h('div.ed-toggles', {}, toggle('showValues', 'Show values'), toggle('showAxis', 'Show axis'), toggle('highlightTS', 'Transition states in red')));
  const sidebar = h('div.ed-side', {},
    h('div.ed-side-head', {}, h('b', {}, 'Structures'), h('span.grow'), addBtn, clearBtn),
    list, notes, options);

  const stage = h('div.ed-stage');
  const copyBtn = h('button.btn.small', { onclick: () => copyImage() }, 'Copy Image');
  const exp = (fmt, label) => h('button.btn.small', { onclick: () => exportAs(fmt) }, label);
  const previewHead = h('div.ed-prev-head', {}, h('b', {}, 'Preview'), h('span.grow'), copyBtn, exp('png', 'PNG…'), exp('pdf', 'PDF…'), exp('svg', 'SVG…'));
  const preview = h('div.ed-preview', {}, previewHead, stage);
  const root = h('div.ed-root', {}, sidebar, preview);

  const dlg = modal('Energy Diagram', root, {
    width: 1120, cls: 'ed-modal',
    footer: [h('span.grow', {}, 'Drop output files here (Gaussian, ORCA, Q-Chem, xtb…), one per stationary point. Drag rows into reaction order.'),
      h('button.btn.primary', { onclick: () => dlg.close() }, 'Done')],
    onClose: () => { current = null; },
  });

  // Files dropped from Explorer
  root.addEventListener('dragover', (e) => { if ([...(e.dataTransfer?.types || [])].includes('Files')) { e.preventDefault(); root.classList.add('drop'); } });
  root.addEventListener('dragleave', (e) => { if (e.target === root) root.classList.remove('drop'); });
  root.addEventListener('drop', (e) => {
    root.classList.remove('drop');
    const files = [...(e.dataTransfer?.files || [])];
    if (!files.length) return;
    e.preventDefault(); e.stopPropagation();
    const paths = files.map((f) => api.pathForFile(f)).filter(Boolean)
      .sort((a, b) => a.split(/[\\/]/).pop().localeCompare(b.split(/[\\/]/).pop(), undefined, { numeric: true }));
    addEnergyFiles(paths).catch((err) => app.error?.('Could not read the files', err));
  });

  async function chooseFiles() {
    const paths = await api.openFileDialog({
      title: 'Choose output files, one per stationary point',
      filters: [{ name: 'Calculation outputs', extensions: OUTPUT_EXTENSIONS }, { name: 'All files', extensions: ['*'] }],
    });
    if (paths) await addEnergyFiles(paths).catch((err) => app.error?.('Could not read the files', err));
  }

  let dragId = null;
  function renderList() {
    clear(list);
    if (!model.entries.length) {
      list.append(h('div.ed-empty', {}, h('div.ed-empty-icon', { innerHTML: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.4" stroke-linecap="round"><path d="M3 18h4M9 8h4M15 14h4"/><path d="M7 18l2-10M13 8l2 6" stroke-dasharray="2 2"/></svg>' }),
        'Drop, or add, output files for each stationary point: reactant, transition states, intermediates, product. Drag rows to put them in reaction order.'));
      return;
    }
    model.entries.forEach((e, i) => {
      const label = h('input.ed-label', { type: 'text', value: e.label, title: 'Label', oninput: () => { e.label = label.value; renderRefs(); redrawSoon(); } });
      const badges = KINDS.slice(1).filter((k) => e.energies[k.value] != null).map((k) => h('span.ed-badge', { title: e.thermoSource === 'computed' ? 'Computed from the frequencies (298.15 K, 1 atm)' : 'From the file' }, k.badge + (e.thermoSource === 'computed' ? '*' : '')));
      const imag = e.imaginaryModes ? h('span.ed-imag' + (e.imaginaryModes === 1 ? '' : '.warn'), { title: (e.imaginaryFrequencies || []).map((f) => `${f} cm⁻¹`).join(', ') }, `${e.imaginaryModes} imag.`) : null;
      const ts = h('button.ed-ts' + (e.isTransitionState ? '.on' : ''), { title: 'Transition state (drawn in red; detected from one imaginary frequency)', onclick: () => { e.isTransitionState = !e.isTransitionState; renderList(); redraw(); } }, 'TS');
      const row = h('div.ed-row', { draggable: true, dataset: { id: String(e.id) } },
        h('span.ed-handle', { title: 'Drag to reorder' }, '⋮⋮'),
        h('div.ed-row-main', {}, label, h('div.ed-row-sub', {}, h('span.ed-file', { title: e.path }, e.fileName), ...badges, imag)),
        h('div.ed-move', {},
          h('button.icon-btn', { title: 'Move up', disabled: i === 0, onclick: () => move(i, i - 1) }, '▲'),
          h('button.icon-btn', { title: 'Move down', disabled: i === model.entries.length - 1, onclick: () => move(i, i + 1) }, '▼')),
        ts,
        h('button.icon-btn', { title: 'Remove', innerHTML: '&#x2715;', onclick: () => { model.entries.splice(i, 1); refresh(); } }));
      row.addEventListener('dragstart', (ev) => { dragId = e.id; ev.dataTransfer.effectAllowed = 'move'; ev.dataTransfer.setData('text/plain', String(e.id)); row.classList.add('dragging'); });
      row.addEventListener('dragend', () => { dragId = null; row.classList.remove('dragging'); });
      row.addEventListener('dragover', (ev) => { if (dragId != null) { ev.preventDefault(); row.classList.add('over'); } });
      row.addEventListener('dragleave', () => row.classList.remove('over'));
      row.addEventListener('drop', (ev) => {
        if (dragId == null) return;
        ev.preventDefault(); ev.stopPropagation();
        const from = model.entries.findIndex((x) => x.id === dragId);
        if (from >= 0) move(from, i);
      });
      list.append(row);
    });
  }
  function move(from, to) {
    if (to < 0 || to >= model.entries.length) return;
    const [e] = model.entries.splice(from, 1);
    model.entries.splice(to, 0, e);
    refresh();
  }
  function renderRefs() {
    clear(refSel);
    if (!model.entries.some((e) => e.id === model.referenceId)) model.referenceId = model.entries[0]?.id ?? null;
    for (const e of model.entries) refSel.append(h('option', { value: String(e.id), selected: e.id === model.referenceId }, e.label || e.fileName));
    refSel.disabled = !model.entries.length;
  }
  function renderNotes() {
    clear(notes);
    for (const p of model.problems) notes.append(h('div.ed-warn', {}, p));
    const fb = model.entries.filter((e) => energyOf(e, model.kind)?.fellBack).map((e) => e.label);
    if (fb.length && model.kind !== 'electronic') notes.append(h('div.ed-warn', {}, `No ${KINDS.find((k) => k.value === model.kind).label.toLowerCase()} in ${fb.join(', ')}; the electronic energy is used there.`));
    if (model.entries.some((e) => e.thermoSource === 'computed')) notes.append(h('div.ed-note', {}, '* computed here from the frequencies (RRHO, 298.15 K, 1 atm): the file printed no thermochemistry.'));
  }

  let seq = 0, timer = 0;
  function redrawSoon() { clearTimeout(timer); timer = setTimeout(redraw, 120); }
  async function redraw() {
    clearTimeout(timer);
    renderNotes();
    const my = ++seq;
    if (!model.entries.length) { clear(stage); stage.append(h('div.ed-placeholder', {}, 'The diagram appears here')); return; }
    try {
      const r = await request('energy.diagram', diagramParams('svg'));
      if (my !== seq) return;
      clear(stage);
      stage.append(h('img.ed-svg', { src: 'data:image/svg+xml;charset=utf-8,' + encodeURIComponent(r.svg), alt: 'Energy diagram', draggable: false }));
    } catch (e) { if (my === seq) { clear(stage); stage.append(h('div.ed-placeholder', {}, e.message)); } }
  }
  function refresh() {
    kindSel.value = model.kind;
    unitSel.setValue(model.unit);
    decimals.value = model.decimals;
    copyBtn.disabled = !model.entries.length;
    previewHead.querySelectorAll('button').forEach((b) => { b.disabled = !model.entries.length; });
    renderList(); renderRefs(); redraw();
  }

  async function pngBase64(scale = 4) {
    const r = await request('energy.diagram', diagramParams('svg'));
    const img = new Image();
    img.src = 'data:image/svg+xml;charset=utf-8,' + encodeURIComponent(r.svg);
    await img.decode();
    const c = document.createElement('canvas');
    c.width = EXPORT_W * scale; c.height = EXPORT_H * scale;
    const g = c.getContext('2d');
    g.drawImage(img, 0, 0, c.width, c.height);
    return c.toDataURL('image/png').split(',')[1];
  }
  async function copyImage() {
    try {
      const b64 = await pngBase64(3);
      const bin = Uint8Array.from(atob(b64), (ch) => ch.charCodeAt(0));
      await navigator.clipboard.write([new ClipboardItem({ 'image/png': new Blob([bin], { type: 'image/png' }) })]);
      app.status?.('Diagram copied'); toast('Diagram copied as an image', { kind: 'ok' });
    } catch (e) { toast(`Copy failed: ${e.message}`, { kind: 'error' }); }
  }
  async function exportAs(fmt) {
    const base = (model.title || 'energy-diagram').replace(/[\\/:*?"<>|]+/g, '_');
    const names = { png: 'PNG image (4× resolution)', pdf: 'PDF (vector)', svg: 'SVG (vector)' };
    const path = await saveFileDialog({ title: 'Export Energy Diagram', defaultPath: `${base}.${fmt}`, filters: [{ name: names[fmt], extensions: [fmt] }] });
    if (!path) return;
    try {
      if (fmt === 'svg') { const r = await request('energy.diagram', diagramParams('svg')); await api.writeTextFile(path, r.svg); }
      else if (fmt === 'pdf') { const r = await request('energy.diagram', diagramParams('pdf')); await api.writeFileBase64(path, r.pdfB64); }
      else await api.writeFileBase64(path, await pngBase64(4));
      app.status?.(`Saved ${path}`);
      toast(`Saved ${path.split(/[\\/]/).pop()}`, { kind: 'ok', action: { label: 'Show', run: () => api.revealInExplorer(path) } });
    } catch (e) { app.error?.('Export failed', e); }
  }

  current = {
    refresh, focus: () => dlg.root.querySelector('button.primary')?.focus(), close: () => dlg.close(),
    setLabels(labels) { labels.forEach((l, i) => { if (model.entries[i]) model.entries[i].label = l; }); refresh(); },
    setTitle(t) { model.title = t; titleIn.value = t; redraw(); },
    whenDrawn: () => redraw(),
  };
  refresh();
  return current;
}

/** Smoke test: VIBEVIEW_SMOKE_ENERGY="file1,file2,…[|label1;label2;…[|title[|unit]]]". */
export async function smokeEnergy(app, spec, log) {
  const [files, labels, title, unit] = spec.split('|');
  const ctl = openEnergyDiagram(app);
  await addEnergyFiles(files.split(','));
  if (unit) { model.unit = unit; if (unit === 'hartree') model.decimals = 4; ctl.refresh(); }
  if (labels) ctl.setLabels(labels.split(';'));
  if (title) ctl.setTitle(title);
  await ctl.whenDrawn();
  const svg = (await request('energy.diagram', diagramParams('svg'))).svg;
  log(`energy diagram: ${model.entries.length} levels, kind ${model.kind}, TS ${model.entries.filter((e) => e.isTransitionState).map((e) => e.label).join(',')}, svg ${svg.length} chars`);
  return { ok: model.entries.length > 0 && svg.startsWith('<svg') };
}
