// A measured spectrum over the computed one (Results ▸ Vibrations and UV-Vis): the row of controls that loads it, says
// what its numbers are, scales it and takes it away. The readers and the scaling are in spectrum-files.js.
import { h, clear, toast } from './dom.js';
import { readSpectrum, decodeText, guessUnits, fitSpectrum, measuredFits, convertX, X_UNITS, Y_KINDS, CD_KINDS } from './spectrum-files.js';

const ACCEPT = '.csv,.txt,.tsv,.dat,.asc,.xy,.dx,.jdx,.jcm,.jcamp';
const MAX_BYTES = 60_000_000;
const MAX_POINTS = 6000;

/** Long spectra keep the lowest and highest point of each stretch, so the curve looks the same and draws fast. */
function thin(x, y) {
  if (x.length <= MAX_POINTS) return { x, y };
  const ox = [], oy = [], size = (2 * x.length) / MAX_POINTS;
  for (let s = 0; s < x.length; s += size) {
    let lo = Math.floor(s), hi = lo;
    for (let i = lo; i < Math.min(x.length, Math.floor(s + size)); i++) { if (y[i] < y[lo]) lo = i; if (y[i] > y[hi]) hi = i; }
    for (const i of lo === hi ? [lo] : lo < hi ? [lo, hi] : [hi, lo]) { ox.push(x[i]); oy.push(y[i]); }
  }
  return { x: ox, y: oy };
}

/**
 * Controls for one spectrum view. `kind()`: 'ir' | 'raman' | 'vcd' | 'uvvis' | 'ecd'; `onChange()`: the chart must be drawn again.
 * The spectra are kept on the document (d.measured), so they are still there after switching tabs or documents.
 * Returns {el, overlay(view) → chart overlay or null, range(xUnit) → [lo, hi] or null, columns(view)}.
 */
export function measuredControls(app, d, { kind, onChange }) {
  const store = d.measured ||= {};
  const el = h('div.measured-tools');
  const file = h('input', { type: 'file', accept: ACCEPT, hidden: true, onchange: async () => { const f = file.files[0]; file.value = ''; if (f) await load(f); } });
  const current = () => store[kind()] || null;

  async function load(f) {
    try {
      if (f.size > MAX_BYTES) throw new Error('The file is too large for a spectrum');
      const data = readSpectrum(decodeText(await f.arrayBuffer()), f.name);
      const u = guessUnits(data, kind());
      store[kind()] = { data, name: f.name, xUnit: u.xUnit, yKind: u.yKind, guessed: u.guessed, match: true, height: 1 };
      render(); onChange();
      app.status(`${f.name}: ${data.x.length} ${data.peaks ? 'peaks' : 'points'}${data.notes.length ? '. ' + data.notes.join(' ') : ''}`);
      if (data.notes.length) toast(data.notes.join(' '), { kind: 'warn' });
    } catch (e) { app.error(`Could not read ${f.name}`, e); }
  }

  const pick = (pairs, value, title, set) => h('select', { title, onchange: (e) => { set(e.target.value); current().guessed = false; render(); onChange(); } },
    pairs.map(([v, label]) => h('option', { value: v, selected: v === value }, label)));

  let note = null;
  function render(view = lastView) {
    clear(el).append(file);
    const s = current();
    if (!s) {
      el.append(h('span', { style: { flex: 1 } }), h('button.btn.small', { title: 'Draw a measured spectrum over the computed one: JCAMP-DX (.dx, .jdx) or two columns of text (.csv, .txt)', onclick: () => file.click() }, 'Overlay measured…'));
      return;
    }
    const height = h('input', { type: 'number', min: 0.01, max: 100, step: 0.05, value: s.height, style: { width: '52px' }, title: 'Stretches the measured spectrum (absorbance or intensity)',
      onchange: () => { const v = Number(height.value); s.height = v > 0 && v < 1e6 ? v : 1; height.value = s.height; onChange(); } });
    const canMeasure = view && measuredFits(s.yKind, view);
    el.append(h('span.measured-key', { 'aria-hidden': 'true' }), 
      h('button.btn.small.measured-name', { title: [s.name, s.data.title, ...s.data.notes, 'Click to use another file'].filter(Boolean).join('\n'), onclick: () => file.click() }, s.name),
      pick(X_UNITS, s.xUnit, 'Unit of the file’s x axis', (v) => { s.xUnit = v; }),
      pick(kind() === 'ecd' || kind() === 'vcd' ? CD_KINDS : Y_KINDS, s.yKind, 'What the file’s y values are', (v) => { s.yKind = v; }),
      h('label', {}, '×'), height);
    if (canMeasure) {
      const match = h('input', { type: 'checkbox', checked: s.match, onchange: () => { s.match = match.checked; onChange(); } });
      el.append(h('label.check', { title: 'Scale the strongest band in the plotted range to the strongest computed band. Off: the values as measured' }, match, 'Match'));
    }
    note = h('span.measured-note', {}, s.guessed ? 'Units guessed: check them.' : '');
    el.append(note, h('span', { style: { flex: 1 } }),
      h('button.btn.small', { title: 'Remove: take the measured spectrum off the plot', 'aria-label': 'Remove measured spectrum', onclick: () => { delete store[kind()]; render(); onChange(); } }, '✕'));
  }

  let lastView = null;
  render();
  return {
    el, render, load,
    overlay(view) {
      const changed = !lastView || lastView.percentT !== view.percentT || lastView.epsilon !== view.epsilon || lastView.deltaEpsilon !== view.deltaEpsilon;
      lastView = view;
      if (changed) render();
      const s = current();
      if (!s) return null;
      const r = fitSpectrum(s.data, s, view);
      if (note) note.textContent = !r ? 'Nothing in the plotted range: check the x unit.' : s.guessed ? 'Units guessed: check them.' : '';
      return r && { ...(s.data.peaks ? r : thin(r.x, r.y)), peaks: s.data.peaks };
    },
    /** Extent of the measured spectrum on an axis. */
    range(xUnit) {
      const s = current();
      if (!s) return null;
      const a = convertX(s.data.x[0], s.xUnit, xUnit), b = convertX(s.data.x[s.data.x.length - 1], s.xUnit, xUnit);
      return a == null || b == null ? null : [Math.min(a, b), Math.max(a, b)];
    },
  };
}
