// Tool cards (macOS ccdf7ac, e4fc030, 2296c41: Window/ToolCards.swift): the active tool's controls at the top of the
// inspector, Avogadro-style. Windows has five tools, so the macOS cards map onto them:
//   Select = Pick (all / none / invert, by element, whole fragment, one bond further, atom numbers "1-5, 8")
//            + View (macOS Orbit: fit, look along X/Y/Z, orthographic; left drag orbits in Select)
//            + Move exactly (macOS Shift: translate / rotate by typed amounts about the origin, the centre or an atom,
//              one undo step; centre at origin; align to principal axes)
//   Place  = Sketch (what is placed, add hydrogens, clean up, the hint that was in the library)
//   Link   = bond order and hint;  Gauge = the measurement list;  Delete = delete the selection, remove hydrogens
// Gauge's list and Link's bond order live in the card; they float in the 3D view (measurepanel.js, the tool pill in
// viewport-pills.js) while the card can't be seen: inspector hidden or showing Files. Measurements kept from Gauge
// stay listed under the card as "Measurements" while other tools are active.
// Engine: edit.apply manipulate / alignPrincipalAxes / centerAtOrigin, selection.grow / fragments / parse
// (Methods+Manipulate.swift, MolBuild/Manipulate.swift). Console: `tool`, `shift`, `select grow|fragment`.
import { h, $, clear, segmented, select } from './dom.js';
import { request } from './api.js';
import { element } from './elements.js';
import { ICONS } from './icons.js';
import { TOOLS } from './shell.js';
import { openPeriodicTable } from './sidebar.js';

export const CLEANUP_ATOM_LIMIT = 500;   // synchronous UFF clean-up from the card (macOS cleanUpAtomLimit)
const AXES = ['X', 'Y', 'Z'];
const BOND_ORDERS = [{ value: 1, label: 'Single' }, { value: 2, label: 'Double' }, { value: 3, label: 'Triple' }];
const SKETCH_HINT = 'Click empty space to place · click a hydrogen to substitute it · click a heavy atom to change it · Ctrl-click an atom to grow from it · click a bond to cycle its order';

/** The card is on screen: inspector shown, on its Inspector tab (files-browser.js). */
export function toolCardVisible(app) { return !!app.settings.panels?.inspector && app.settings.files?.tab !== 'files'; }

/** "1.5", "", " -2 " → numbers (empty = 0); anything else → null (MolBuild Manipulate.vector). */
export function vectorFromFields(fields) {
  const v = [0, 0, 0];
  for (let k = 0; k < 3; k++) {
    const t = String(fields[k] ?? '').trim().replace(',', '.');
    if (!t) continue;
    const x = Number(t);
    if (!Number.isFinite(x)) return null;
    v[k] = x;
  }
  return v;
}

/** Shift ▸ Apply as one edit (exported for the console and the smoke test). */
export async function manipulate(app, { translate = [0, 0, 0], rotate = [0, 0, 0], centre = 'selection', atom = null, scope = 'selection' } = {}) {
  const d = app.active; if (!d || !d.molecule.atoms.length) return false;
  const atoms = scope === 'selection' && d.selection.size ? [...d.selection] : [];
  const r = await app.edit({ type: 'manipulate', atoms, translate, rotate, centre, atom: atom == null ? undefined : atom },
    { keepSelection: true, message: atoms.length ? `Moved ${atoms.length} atom${atoms.length === 1 ? '' : 's'}` : 'Moved the structure' });
  return r != null;
}

export function buildToolCards(app) {
  const pane = $('#inspector .rs-inspector') || $('#inspector');
  const st = (app.settings.toolCards ||= {});
  const head = h('div.tc-head');
  const body = h('div.tc-body');
  const card = h('div.section.tool-card', {}, head, body);
  const measures = h('div.section.tool-card-measures', { hidden: true });
  const host = h('div.tool-card-host', {}, card, measures);
  pane.prepend(host);

  const doc = () => app.active;
  const mol = () => app.active?.molecule;
  const hasAtoms = () => !!mol()?.atoms.length;
  const btn = (label, title, onclick, cls = '') => h('button.btn.small' + cls, { type: 'button', title, onclick }, label);
  const sub = (title, key, content) => {   // foldable subsection, folded until opened (state remembered)
    const caret = h('span.tc-caret');
    const box = h('div.tc-sub' + (st[key] === true ? '' : '.folded'), {},
      h('button.tc-sub-head', { type: 'button', onclick: () => { st[key] = !box.classList.toggle('folded'); app.saveSettingsSoon(); } }, caret, title),
      h('div.tc-sub-body', {}, ...content));
    return box;
  };

  // ---------------- Select: Pick + View + Move exactly ----------------
  const elSelect = h('select.tc-element', { title: 'Select every atom of an element', onchange: () => {
    const z = Number(elSelect.value); elSelect.value = '';
    const d = doc(); if (!d || !z) return;
    app.setSelection(d.molecule.atoms.map((a, i) => (a.z === z ? i : -1)).filter((i) => i >= 0));
  } });
  const fillElements = () => {
    const zs = [...new Set((mol()?.atoms || []).map((a) => a.z))].sort((a, b) => a - b);
    clear(elSelect).append(h('option', { value: '' }, 'Element…'), ...zs.map((z) => h('option', { value: String(z) }, `${element(z).symbol} (${element(z).name})`)));
  };
  const selectionVia = async (method, extra = {}) => {
    const d = doc(); if (!d || !d.selection.size) return;
    try { const r = await request(method, { docId: d.docId, atoms: [...d.selection], ...extra }); if (app.active === d) app.setSelection(r.atoms || []); }
    catch (e) { app.error?.('Selection failed', e); }
  };
  const fragBtn = btn('Fragment', 'Extend the selection to the whole molecules it touches', () => selectionVia('selection.fragments'));
  const growBtn = btn('Grow', 'Add the atoms bonded to the selection', () => selectionVia('selection.grow'));
  const specErr = h('div.tc-error', { hidden: true });
  const spec = h('input.tc-spec', { type: 'text', spellcheck: false, placeholder: 'Atoms, e.g. 1-5, 8 or C,O', title: 'Atom numbers, ranges, elements or the console\'s atom spec; Enter selects',
    onkeydown: (e) => { e.stopPropagation(); if (e.key === 'Enter') { e.preventDefault(); selectSpec(); } } });
  async function selectSpec() {
    const d = doc(); if (!d || !spec.value.trim()) return;
    try {
      const r = await request('selection.parse', { docId: d.docId, spec: spec.value, selection: [...d.selection] });
      specErr.hidden = true; if (app.active === d) app.setSelection(r.atoms || []);
    } catch (e) { specErr.textContent = e.message || String(e); specErr.hidden = false; }   // selection left alone
  }
  const selCount = h('div.tc-caption');
  const pickAll = btn('All', 'Select every atom (Ctrl+A)', () => app.selectAll());
  const pickNone = btn('None', 'Clear the selection (Ctrl+Shift+A)', () => app.selectNone());
  const pickInv = btn('Invert', 'Invert the selection (Ctrl+I)', () => app.selectInvert());

  const orthoBox = h('input.vv-switch', { type: 'checkbox', onchange: () => app.viewport.setOptions({ projection: orthoBox.checked ? 'orthographic' : 'perspective' }) });
  const viewRow = h('div.tc-row', {},
    btn('Fit', 'Fit the structure in the view (Ctrl+0)', () => app.viewport.fit()),
    h('span.tc-label', {}, 'Look along'),
    ...AXES.map((a) => btn(a, `View along ${a}`, () => app.viewport.viewAlong(a.toLowerCase()), '.tc-axis')));
  const orthoRow = h('label.tc-switch-row', { title: 'Orthographic projection (Ctrl+Shift+O)' }, h('span', {}, 'Orthographic'), orthoBox);

  // Move exactly (Shift): typed text, read when Apply is pressed (as on macOS, 2296c41).
  const axisRow = (cls) => {
    const inputs = AXES.map((a) => h('input.tc-num', { type: 'text', inputmode: 'decimal', spellcheck: false, placeholder: '0', dataset: { decimal: '1' }, 'aria-label': `${cls} ${a}`,
      oninput: () => refreshShift(), onkeydown: (e) => { e.stopPropagation(); if (e.key === 'Enter') { e.preventDefault(); applyShift(); } } }));
    const row = h('div.tc-axes', {}, ...inputs.map((inp, k) => h('label.tc-axis-field', {}, h('span', {}, AXES[k]), inp)));
    return { row, inputs };
  };
  const tr = axisRow('Translate'), rt = axisRow('Rotate');
  let centre = 'selection';
  const centreSeg = select([{ value: 'origin', label: 'Origin' }, { value: 'selection', label: 'Centre' }, { value: 'atom', label: 'Atom' }],
    centre, (v) => { centre = v; refreshShift(); });
  centreSeg.title = 'Origin, the centre of the atoms that move, or one atom';
  const atomNum = h('input.tc-num.tc-atom', { type: 'number', min: 1, step: 1, value: 1, title: 'Atom number (1-based)', onkeydown: (e) => e.stopPropagation() });
  let scope = 'selection';
  const scopeSeg = select([{ value: 'selection', label: 'Selected atoms' }, { value: 'everything', label: 'Everything' }], scope, (v) => { scope = v; refreshShift(); });
  const shiftErr = h('span.tc-error.inline', { hidden: true }, 'Not a number');
  const applyBtn = h('button.btn.small.primary', { type: 'button', title: 'Rotate about X, then Y, then Z (fixed axes) around the centre, then translate; one undo step', onclick: () => applyShift() }, 'Apply');
  const resetBtn = btn('Reset', 'Clear the fields', () => { for (const i of [...tr.inputs, ...rt.inputs]) i.value = ''; refreshShift(); });
  const centreBtn = btn('Centre at Origin', 'Move the structure so its centre is at the origin', () => app.edit({ type: 'centerAtOrigin' }, { keepSelection: true, message: 'Centred at the origin' }));
  const axesBtn = btn('Principal Axes', 'Centre the structure and turn its principal axes onto x, y and z', () => app.edit({ type: 'alignPrincipalAxes' }, { keepSelection: true, message: 'Aligned to the principal axes' }));
  const atomRow = h('div.tc-row', {}, h('span.tc-label', {}, 'Atom'), atomNum);
  const shiftBox = [
    h('div.tc-label.block', {}, 'Translate by (Å)'), tr.row,
    h('div.tc-row', {}, h('span.tc-label', {}, 'Rotate around'), centreSeg), atomRow,
    h('div.tc-label.block', {}, 'Rotate by (°)'), rt.row,
    h('div.tc-row', {}, h('span.tc-label', {}, 'Move'), scopeSeg),
    h('div.tc-row.tc-apply', {}, resetBtn, shiftErr, h('span.grow'), applyBtn),
    h('div.tc-row.tc-wrap', {}, centreBtn, axesBtn),
  ];
  function shiftValues() { return { t: vectorFromFields(tr.inputs.map((i) => i.value)), r: vectorFromFields(rt.inputs.map((i) => i.value)) }; }
  function refreshShift() {
    const d = doc(); const n = d?.molecule.atoms.length || 0;
    const { t, r } = shiftValues();
    shiftErr.hidden = !!(t && r);
    const zero = t && r && t.every((x) => x === 0) && r.every((x) => x === 0);
    applyBtn.disabled = !n || !t || !r || zero;
    atomRow.hidden = centre !== 'atom';
    atomNum.max = String(Math.max(1, n));
    const hasSel = !!d?.selection.size;
    scopeSeg.value = hasSel ? scope : 'everything';
    scopeSeg.disabled = !hasSel;
    centreBtn.disabled = axesBtn.disabled = !n;
  }
  async function applyShift() {
    const { t, r } = shiftValues(); if (!t || !r || applyBtn.disabled) return;
    const n = Number(atomNum.value);
    await manipulate(app, { translate: t, rotate: r, centre, atom: Number.isInteger(n) ? n - 1 : null, scope: doc()?.selection.size ? scope : 'everything' });
  }

  const selectCard = h('div.tc-card', { dataset: { tool: 'select' } },
    h('div.tc-row', {}, pickAll, pickNone, pickInv),
    h('div.tc-row', {}, elSelect, fragBtn, growBtn),
    spec, specErr, selCount,
    sub('View', 'viewOpen', [viewRow, orthoRow]),
    sub('Move exactly', 'shiftOpen', shiftBox));

  // ---------------- Place: Sketch ----------------
  const payloadBtn = h('button.btn.small.element-btn.tc-payload', { type: 'button', title: 'Element or fragment to place (Ctrl+T)', onclick: () => openPeriodicTable(app) });
  const addH = btn('Add Hydrogens', 'Add hydrogens (Ctrl+Shift+H)', () => app.command('build.addHydrogens'));
  const clean = btn('Clean Up', 'Tidy the geometry with the UFF force field (Ctrl+Shift+K)', () => app.command('build.cleanUp'));
  // Auto-optimise while editing (auto-optimise.js): SURFF with ORCA 7, otherwise UFF.
  const autoOpt = h('input', { type: 'checkbox', onchange: () => app.autoOptimise?.set(autoOpt.checked) });
  app.on('auto-optimise', (on) => { autoOpt.checked = on; });
  const placeCard = h('div.tc-card', { dataset: { tool: 'place' } },
    h('div.tc-row', {}, h('span.tc-label', {}, 'Placing'), payloadBtn),
    h('div.tc-row.tc-wrap', {}, addH, clean),
    h('div.tc-row', {}, h('label.check', { title: 'Relax the structure after every edit: SURFF with ORCA 7 (Settings ▸ Auto-Optimise), otherwise UFF. Undo takes back the whole relaxation.' }, autoOpt, 'Auto-optimise while editing')),
    h('div.tc-caption', {}, SKETCH_HINT));
  const payloadTitle = () => {
    const p = app.payload || {};
    if (p.kind === 'element') return element(p.z).name;
    return p.name || p.label || p.id || '–';
  };

  // ---------------- Link ----------------
  const orderSeg = segmented(BOND_ORDERS, app.bondOrder || 1, (v) => { app.bondOrder = Number(v); app.emit('tool', app.tool); });
  const linkCard = h('div.tc-card', { dataset: { tool: 'link' } },
    h('div.tc-row', {}, h('span.tc-label', {}, 'Bond order')), orderSeg,
    h('div.tc-caption', {}, 'Click two atoms to bond them (keys 1–3 set the order). Click a bond to cycle its order, Ctrl-click it to delete it.'));

  // ---------------- Gauge (the measurement list is measurepanel.js's panel, moved in) ----------------
  const gaugeSlot = h('div.tc-gauge-slot');
  const gaugeCard = h('div.tc-card', { dataset: { tool: 'gauge' } }, gaugeSlot);

  // ---------------- Delete ----------------
  const delSel = btn('Delete Selected Atoms', 'Delete the selected atoms (Del)', () => app.deleteSelection());
  const delH = btn('Remove Hydrogens', 'Delete every hydrogen (or those on the selected atoms)', () => {
    const d = doc(); if (!d) return;
    app.edit({ type: 'removeHydrogens', atoms: d.selection.size ? [...d.selection] : undefined }, { message: 'Hydrogens removed' });
  });
  const deleteCard = h('div.tc-card', { dataset: { tool: 'delete' } },
    h('div.tc-row.tc-wrap', {}, delSel, delH),
    h('div.tc-caption', {}, 'Click an atom or bond to delete it. Ctrl+Z undoes.'));

  const cards = [selectCard, placeCard, linkCard, gaugeCard, deleteCard];
  body.append(...cards);

  // ---------------- Measurements: where measurepanel.js's panel lives ----------------
  const placeMeasurePanel = () => {
    const mp = app.measurePanel; if (!mp) return;
    const vis = toolCardVisible(app);
    const target = !vis ? $('#viewport-wrap') : app.tool === 'gauge' ? gaugeSlot : measures;
    if (mp.el.parentNode !== target) target.append(mp.el);
    mp.el.classList.toggle('in-card', vis);
    measures.hidden = !vis || app.tool === 'gauge' || !doc()?.measurements?.length;
    mp.render();
  };

  // ---------------- refresh ----------------
  const refreshTool = () => {
    const t = TOOLS.find((x) => x.id === app.tool) || TOOLS[0];
    clear(head).append(h('span.tc-icon', { innerHTML: ICONS[t.id] || '' }), h('span.tc-title', {}, t.label), h('span.tc-key', {}, t.key));
    for (const c of cards) c.hidden = c.dataset.tool !== t.id;
    orderSeg.setValue(app.bondOrder || 1);
    placeMeasurePanel();
  };
  const refreshSel = () => {
    const d = doc(); const n = d?.molecule.atoms.length || 0; const k = d?.selection.size || 0;
    selCount.textContent = `${k} of ${n} atom${n === 1 ? '' : 's'} selected`;
    for (const b of [pickAll, pickInv]) b.disabled = !n;
    pickNone.disabled = !k;
    fragBtn.disabled = growBtn.disabled = !k;
    delSel.disabled = !k;
    refreshShift();
  };
  const refreshMol = () => {
    const n = mol()?.atoms.length || 0;
    fillElements(); elSelect.disabled = !n; spec.disabled = !n;
    addH.disabled = delH.disabled = !n;
    clean.disabled = !n || n > CLEANUP_ATOM_LIMIT;
    clean.title = n > CLEANUP_ATOM_LIMIT ? `Clean up runs here for up to ${CLEANUP_ATOM_LIMIT} atoms; use xtb for larger structures` : 'Tidy the geometry with the UFF force field (Ctrl+Shift+K)';
    refreshSel();
  };
  const refreshPayload = () => {
    payloadBtn.textContent = '';
    payloadBtn.append(h('span', {}, payloadTitle()), h('span.tc-chev', {}, '▾'));
    payloadBtn.title = `Element or fragment to place: ${payloadTitle()} (Ctrl+T)`;
  };
  const refreshOptions = () => { orthoBox.checked = app.viewport.options.projection === 'orthographic'; };

  app.on('tool', refreshTool);
  app.on('doc', () => { refreshMol(); placeMeasurePanel(); specErr.hidden = true; });
  app.on('molecule', refreshMol);
  app.on('selection', refreshSel);
  app.on('payload', refreshPayload);
  app.on('options', refreshOptions);
  app.on('measurements', placeMeasurePanel);
  app.on('panels', placeMeasurePanel);
  app.on('right-tab', placeMeasurePanel);
  refreshTool(); refreshMol(); refreshPayload(); refreshOptions();
  installToolConsole(app);
}

// ---------------- console: tool, shift, select grow|fragment (front end, like layers.js's `layer`) ----------------
const TOOL_ALIASES = { select: 'select', pick: 'select', shift: 'select', orbit: 'select', place: 'place', sketch: 'place', build: 'place',
  link: 'link', bond: 'link', gauge: 'gauge', measure: 'gauge', delete: 'delete', erase: 'delete' };
export const TOOL_CONSOLE_HELP = [
  'tool select|place|link|gauge|delete     switch tool (the inspector shows its card)',
  'shift <dx> <dy> <dz> [all]              translate the selection (or everything) by Å',
  'shift rotate <x°> <y°> <z°> [origin|centre|atom N] [all]   rotate about X, then Y, then Z',
  'shift origin | shift principal          centre the structure / align it to its principal axes',
  'select grow | select fragment           extend the selection by one bond / to whole molecules',
];

function installToolConsole(app) {
  const prev = app.consoleIntercept;
  app.consoleIntercept = async (line, print) => {
    const words = line.trim().split(/\s+/);
    const cmd = words[0]?.toLowerCase();
    const d = app.active;
    if (cmd === 'tool') {
      const t = TOOL_ALIASES[(words[1] || '').toLowerCase()];
      if (!t) { print(`usage: ${TOOL_CONSOLE_HELP[0]}`, words[1] ? 'error' : ''); return true; }
      app.setTool(t); print(`Tool: ${TOOLS.find((x) => x.id === t)?.label || t}`, 'success'); return true;
    }
    if (cmd === 'select' && ['grow', 'fragment', 'fragments'].includes((words[1] || '').toLowerCase()) && words.length === 2) {
      if (!d) { print('No document.', 'error'); return true; }
      if (!d.selection.size) { print('Nothing selected.', 'error'); return true; }
      const method = words[1].toLowerCase() === 'grow' ? 'selection.grow' : 'selection.fragments';
      try { const r = await request(method, { docId: d.docId, atoms: [...d.selection] }); if (app.active === d) app.setSelection(r.atoms || []); print(`${r.atoms.length} atoms selected`, 'success'); }
      catch (e) { print(e.message, 'error'); }
      return true;
    }
    if (cmd !== 'shift') return prev ? prev(line, print) : false;
    if (!d || !d.molecule.atoms.length) { print('No structure.', 'error'); return true; }
    const rest = words.slice(1).map((w) => w.toLowerCase());
    const all = rest.includes('all') || rest.includes('everything');
    const args = rest.filter((w) => w !== 'all' && w !== 'everything');
    try {
      if (args[0] === 'origin' || args[0] === 'centre' || args[0] === 'center') {
        await app.edit({ type: 'centerAtOrigin' }, { keepSelection: true }); print('Centred at the origin', 'success'); return true;
      }
      if (args[0] === 'principal' || args[0] === 'axes') {
        await app.edit({ type: 'alignPrincipalAxes' }, { keepSelection: true }); print('Aligned to the principal axes', 'success'); return true;
      }
      const rotating = args[0] === 'rotate';
      const nums = (rotating ? args.slice(1) : args).slice(0, 3);
      const v = nums.length === 3 ? vectorFromFields(nums) : null;
      if (!v) { print(`usage:\n${TOOL_CONSOLE_HELP.slice(1, 4).join('\n')}`, 'error'); return true; }
      let centre = 'selection', atom = null;
      const after = args.slice(rotating ? 4 : 3);
      if (after[0] === 'origin') centre = 'origin';
      else if (after[0] === 'atom') {
        const n = Number(after[1]);
        if (!Number.isInteger(n) || n < 1 || n > d.molecule.atoms.length) { print(`no atom ${after[1] ?? ''} (1–${d.molecule.atoms.length})`, 'error'); return true; }
        centre = 'atom'; atom = n - 1;
      }
      const ok = await manipulate(app, rotating ? { rotate: v, centre, atom, scope: all ? 'everything' : 'selection' } : { translate: v, scope: all ? 'everything' : 'selection' });
      const who = !all && d.selection.size ? `${d.selection.size} selected atoms` : 'the structure';
      if (ok) print(rotating ? `Rotated ${who} by (${v.join(', ')})°` : `Moved ${who} by (${v.join(', ')}) Å`, 'success');
    } catch (e) { print(e.message, 'error'); }
    return true;
  };
}
