// Help ▸ Keyboard Shortcuts (Ctrl+/ or F1; macOS 412ed36 ShortcutsWindow): every shortcut in one searchable window,
// grouped like the macOS list. Keep it in step with the menus (main/menu.js), the command catalog (commands.js) and the
// 3D view's keys (app.js viewportKey).
import { h, modal, clear } from './dom.js';

const e = (keys, action) => ({ keys, action });

export const SHORTCUT_SECTIONS = [
  { title: 'Files', entries: [
    e('Ctrl+N', 'New document'),
    e('Ctrl+O', 'Open'),
    e('Ctrl+L', 'Find a structure by name (PubChem)'),
    e('Ctrl+S', 'Save'),
    e('Ctrl+Shift+S', 'Save as'),
    e('Ctrl+Alt+O', 'Add layer from files (overlay, align, RMSD)'),
    e('Ctrl+Shift+E', 'Export (structure, image, animation, data)'),
    e('Ctrl+E', 'Export image'),
    e('Ctrl+Shift+P', 'Copy image of the 3D view'),
    e('Ctrl+W', 'Close document'),
    e('Alt+F4', 'Exit'),
    e('Drop files', 'Open them (folders join the Files sidebar; .smi/.csv open as collections)'),
    e('Shift+drop files', 'Add them as layers instead of opening them'),
  ] },
  { title: 'Edit', entries: [
    e('Ctrl+Z', 'Undo'),
    e('Ctrl+Y', 'Redo'),
    e('Ctrl+C', 'Copy the selection (or the whole structure) as a fragment and molfile'),
    e('Ctrl+X', 'Cut the selected atoms'),
    e('Ctrl+V', 'Paste a fragment, coordinates, a structure file or SMILES'),
    e('Ctrl+Shift+V', 'Paste replacing the selected terminal atom (e.g. an H)'),
    e('Delete', 'Delete selected atoms'),
    e('Ctrl+A', 'Select all atoms'),
    e('Ctrl+Shift+A', 'Select none'),
    e('Ctrl+I', 'Invert selection'),
    e('Ctrl+,', 'Settings (viewer, result defaults)'),
  ] },
  { title: 'Tools and building', entries: [
    e('Ctrl+1', 'Select tool'),
    e('Ctrl+2', 'Place tool'),
    e('Ctrl+3', 'Link tool (bonds)'),
    e('Ctrl+4', 'Gauge tool (measure)'),
    e('Ctrl+5', 'Delete tool'),
    e('C, N, O, Cl…', 'Type a symbol to pick an element (Place tool)'),
    e('1 / 2 / 3', 'Bond order (Link tool)'),
    e('Ctrl+T', 'Periodic table'),
    e('Ctrl+Alt+M', 'Structure from SMILES'),
    e('Ctrl+Alt+K', '2D editor (draw, render in 3D)'),
    e('Ctrl+Shift+L', 'Identify the structure (name from PubChem)'),
    e('Ctrl+Shift+H', 'Add hydrogens'),
    e('Ctrl+Shift+K', 'Clean up geometry'),
  ] },
  { title: 'View', entries: [
    e('Ctrl+K', 'Command palette'),
    e('Alt+1 … Alt+4', 'Ball and stick, tube, wireframe, space filling'),
    e('Ctrl+0', 'Fit to window'),
    e('Ctrl+Shift+O', 'Orthographic or perspective projection'),
    e('Ctrl+Alt+L', 'Library sidebar'),
    e('Ctrl+Alt+I', 'Inspector'),
    e('Ctrl+Alt+R', 'Results panel'),
    e('Ctrl+Shift+C', 'Console (command line)'),
    e('Ctrl+Alt+D', '2D structure and SMILES'),
    e('Ctrl+Alt+S', 'Sequence of a protein or nucleic acid'),
    e('Ctrl++ / Ctrl+−', 'Larger, smaller interface (View menu)'),
    e('Ctrl+Shift+0', 'Interface at actual size'),
    e('F11', 'Full screen'),
  ] },
  { title: '3D view (when it has focus)', entries: [
    e('F6 / Shift+F6', 'Next, previous part of the window: 3D view, results, console, inspector, title bar, library'),
    e('Arrow keys', 'Rotate'),
    e('Shift+arrow keys', 'Move the view'),
    e('Alt+Left / Alt+Right', 'Roll'),
    e('+ / −', 'Zoom in, out'),
    e('Home or F', 'Fit to view'),
    e('Page Down / Page Up', 'Atom cursor: next, previous atom (Shift: select them too)'),
    e('Ctrl+arrow keys', 'Atom cursor: nearest atom in that direction'),
    e('Ctrl+Shift+arrow keys', 'Atom cursor: along a bond in that direction'),
    e('Ctrl+Page Down / Ctrl+Page Up', 'Atom cursor: round the atoms bonded to this one'),
    e('End', 'Centre the view on the atom under the cursor'),
    e('Space or Enter', 'Select or deselect the atom under the cursor, or use the active tool on it'),
    e('Shift+Space', 'Select along the bonds from the last selected atom'),
    e('Shift+F10', 'Menu of the atom under the cursor'),
    e('Escape', 'Leave the atom cursor, back to the Select tool, hide the shown orbital, then clear the selection'),
    e('Enter', 'Finish a gauge measurement'),
    e('Left drag', 'Rotate (Alt: roll)'),
    e('Right or middle drag', 'Pan (Ctrl+right drag: zoom)'),
    e('Wheel', 'Zoom'),
    e('Shift+drag on empty space', 'Box select (Select tool)'),
    e('Drag selected atoms', 'Move them (Alt: rotate)'),
    e('Double-click', 'Select fragment, or fit the view'),
    e('Space', 'Play or pause a trajectory (Results ▸ Trajectory)'),
  ] },
  { title: 'Calculate and windows', entries: [
    e('Ctrl+Shift+X', 'Optimise with xtb'),
    e('Ctrl+Alt+C', 'Calculation setup'),
    e('Ctrl+Alt+J', 'Job log'),
    e('Ctrl+Alt+E', 'Energy diagram'),
    e('Ctrl+/ or F1', 'This list'),
  ] },
];

/** Sections whose entries (or title) match `query`; all of them for an empty query. */
export function filterShortcuts(query, sections = SHORTCUT_SECTIONS) {
  const q = String(query || '').trim().toLowerCase();
  if (!q) return sections;
  return sections.map((s) => ({ title: s.title,
    entries: s.entries.filter((x) => x.action.toLowerCase().includes(q) || x.keys.toLowerCase().includes(q) || s.title.toLowerCase().includes(q)) }))
    .filter((s) => s.entries.length);
}

let current = null;

export function openShortcuts(query = '') {
  if (current) { current.search.focus(); return current; }
  const search = h('input.sc-search', { type: 'search', placeholder: 'Search shortcuts', value: query, autofocus: true, oninput: () => render() });
  const grid = h('div.sc-grid');
  const render = () => {
    clear(grid);
    const secs = filterShortcuts(search.value);
    if (!secs.length) { grid.append(h('div.sc-none', {}, `No shortcut matches “${search.value}”`)); return; }
    for (const s of secs) {
      grid.append(h('section.sc-section', {}, h('h3', {}, s.title),
        ...s.entries.map((x) => h('div.sc-row', {}, /drag|drop|click|wheel/i.test(x.keys) ? h('span.sc-keys.sc-mouse', {}, x.keys) : h('span.sc-keys', {}, ...x.keys.split(/( \/ | … | or )/).map((part) => (/^( \/ | … | or )$/.test(part) ? h('span.sc-sep', {}, part.trim()) : h('kbd', {}, part)))),
          h('span.sc-action', {}, x.action)))));
    }
  };
  render();
  const dlg = modal('Keyboard Shortcuts', h('div.sc-body', {}, search, grid), { width: 820, cls: 'shortcuts-window', onClose: () => { current = null; } });
  current = { ...dlg, search };
  return current;
}

/** F1 opens the list too (the Help menu item carries Ctrl+/). */
export function installShortcutKeys() {
  window.addEventListener('keydown', (ev) => {
    if (ev.key === 'F1' && !ev.ctrlKey && !ev.altKey && !ev.metaKey) { ev.preventDefault(); openShortcuts(); }
  });
}

/** Smoke test (VIBEVIEW_SMOKE_SHORTCUTS): opens the window, optionally filtered ("1" = no filter). */
export function smokeShortcuts(app, spec, log) {
  const q = spec === '1' ? '' : spec;
  openShortcuts(q);
  const rows = document.querySelectorAll('.shortcuts-window .sc-row').length;
  log(`shortcuts: ${rows} rows for "${q}"`);
  return { ok: rows > 0 };
}
