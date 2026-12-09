// Per-atom colours (macOS AtomColors.swift): right-click > Colour (swatches, custom, reset) for the clicked atom,
// the selection or every atom of an element, and the inspector's colour well. The colour is stored on the engine
// atom (Atom.customColor, edit op `setAtomColor`), so it follows deletions and undo and is saved in sessions.
import { h } from './dom.js';
import { element, cssColor } from './elements.js';

/** Swatches offered in the menu (macOS AtomColors.swatches order: vivid hues, then neutrals). */
export const SWATCHES = ['#e6194b', '#f58231', '#ffe119', '#3cb44b', '#42d4f4', '#4363d8', '#911eb4', '#f032e6', '#ffffff', '#a9a9a9', '#404040', '#000000'];

const hex2 = (x) => Math.round(Math.max(0, Math.min(1, x)) * 255).toString(16).padStart(2, '0');
/** "#rrggbb" of an atom: its custom colour, else its element colour. */
export function atomHex(a) {
  if (Array.isArray(a?.color)) return '#' + a.color.slice(0, 3).map(hex2).join('');
  return cssColor(a?.z ?? 6);
}

/** Applies `color` ("#rrggbb" or null = element colour) to `target` = {atoms:[…]} or {element: z}. */
export function setAtomColor(app, target, color) {
  return app.edit({ type: 'setAtomColor', ...target, color }, { keepSelection: true });
}

/** A row of swatches plus a custom-colour picker; `pick(hex)` is called once. */
function swatchRow(current, pick) {
  const custom = h('input.ac-custom', { type: 'color', value: current || '#808080', title: 'Other colour…' });
  custom.addEventListener('change', () => pick(custom.value));
  custom.addEventListener('mousedown', (e) => e.stopPropagation());
  return h('div.ac-swatches', {},
    SWATCHES.map((c) => h('button.ac-swatch', { title: c, style: { background: c }, onclick: () => pick(c) })), custom);
}

/** Context-menu items for right-clicking atom `i` (with the selection already containing it). */
export function colorMenuItems(app, d, i) {
  const atoms = d.molecule.atoms;
  const a = atoms[i];
  if (!a) return []; // the structure changed under the click (macOS 45c7706: guard atom indices in click handlers)
  const sel = d.selection.size > 1 && d.selection.has(i) ? [...d.selection] : [i];
  const sym = element(a.z).symbol;
  const items = [{ sep: true }];
  const row = (label, target, current) => {
    items.push({ label, header: true });
    items.push({ el: (close) => swatchRow(current, (c) => { close(); setAtomColor(app, target, c); }) });
  };
  row(sel.length > 1 ? `Colour ${sel.length} selected atoms` : `Colour ${sym}${i + 1}`, { atoms: sel }, atomHex(a));
  row(`Colour every ${sym} atom`, { element: a.z }, atomHex(a));
  if (sel.some((k) => atoms[k]?.color)) items.push({ label: sel.length > 1 ? 'Reset colour of the selection' : 'Reset colour', run: () => setAtomColor(app, { atoms: sel }, null) });
  if (atoms.some((x, k) => x.z === a.z && x.color && !sel.includes(k))) items.push({ label: `Reset every ${sym} atom`, run: () => setAtomColor(app, { element: a.z }, null) });
  if (atoms.some((x) => x.color)) items.push({ label: 'Reset all atom colours', run: () => app.edit({ type: 'setAtomColor', color: null }, { keepSelection: true }) });
  return items;
}

/** Inspector colour well for the selection: shows the first selected atom's colour; Reset returns to the element colour. */
export function buildAtomColorRow(app) {
  const well = h('input', { type: 'color', value: '#808080', title: 'Colour of the selected atoms (stored on the atoms; saved in sessions)' });
  const reset = h('button.btn.small', { title: 'Back to the element colour' }, 'Reset');
  const row = h('div.row', { style: { marginTop: '6px' } }, h('label', { style: { width: '74px' } }, 'Colour'), well, reset);
  const sel = () => [...(app.active?.selection || [])];
  well.addEventListener('change', () => { if (sel().length) setAtomColor(app, { atoms: sel() }, well.value); });
  reset.addEventListener('click', () => { if (sel().length) setAtomColor(app, { atoms: sel() }, null); });
  const refresh = () => {
    const d = app.active; const s = sel();
    row.hidden = !d || !s.length;
    if (row.hidden) return;
    const atoms = d.molecule?.atoms || [];
    if (document.activeElement !== well) well.value = atomHex(atoms[s[0]]);
    reset.disabled = !s.some((k) => atoms[k]?.color);
  };
  app.on('selection', refresh); app.on('payload', refresh); app.on('docs', refresh); app.on('molecule', refresh);
  refresh();
  return row;
}

/**
 * Smoke test (VIBEVIEW_SMOKE_MEASURE=colour[:menu]): colours atom 1 red and every hydrogen blue through the edit op,
 * checks the colours come back on the atoms, then (":menu") opens the right-click menu of atom 1 for the screenshot.
 */
export async function smokeColors(app, spec, log) {
  const d = app.active; if (!d) return { ok: false };
  await setAtomColor(app, { atoms: [0] }, '#e6194b');
  await setAtomColor(app, { element: 1 }, '#4363d8');
  const atoms = app.active.molecule.atoms;
  const ok = Array.isArray(atoms[0].color) && Math.abs(atoms[0].color[0] - 0xe6 / 255) < 1e-6
    && atoms.filter((a) => a.z === 1).every((a) => Array.isArray(a.color) && Math.abs(a.color[2] - 0xd8 / 255) < 1e-6);
  log(`colour: atom 1 ${JSON.stringify(atoms[0].color)}; coloured ${atoms.filter((a) => a.color).length}/${atoms.length}`);
  if (spec.includes(':menu')) {
    const { showContextMenu } = await import('./app.js');
    app.setSelection([0]);
    showContextMenu(Math.round(window.innerWidth * 0.45), 120, colorMenuItems(app, app.active, 0).slice(1));
  }
  return { ok };
}
