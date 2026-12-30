// Coordinates tab (results panel; Table, Gaussian / ORCA Z-matrix text, XYZ text) and the Build > From Z-Matrix… dialog.
// macOS 78d12bb / 28876fd: the Z-Matrix tab became "Coordinates" with an XYZ view; View > Show Coordinates and the
// console `coords [xyz|zmatrix|table]` open it.
//
// - Table of the current molecule as a Z-matrix (connectivity-following or input order). Hovering a row highlights the
//   atom and its reference atoms in the viewport, clicking selects the atom. Editing a distance/angle/dihedral moves the
//   structure (engine `zmatrix.edit`, one undo step), like Molden's Z-matrix editor. Reference cells take atom numbers.
// - Text view (Gaussian, with or without variables, or ORCA `* int`), editable: Apply keeps atom indices when the atoms
//   match, otherwise it replaces the structure; "New document" opens it as a new document.
// - Incremental builder: element + reference atoms (default: selection / last atom and its neighbours) + distance,
//   angle and dihedral (defaults from covalent radii and hybridisation via `zmatrix.addAtom {dryRun}`).
// - XYZ view (engine `xyztext.*`, MolIO XYZText): the structure as XYZ text. Edits are checked as you type (the first
//   problem shows as "Line N: …" and Apply waits until it is fixed); Apply moves the atoms when the elements match line
//   for line, otherwise rebuilds the structure (one undo step). A draft survives structure changes; above 5,000 atoms
//   only Copy and Open as New Document are offered.
import { h, clear, segmented, modal, toast } from './dom.js';
import { request, copyText } from './api.js';
import { elementBySymbol } from './elements.js';

let activeTab = null;

/** Per-document view state (survives tab rebuilds). */
const STATE = new WeakMap();
function stateOf(d) {
  let s = STATE.get(d);
  if (!s) { s = { ordering: 'connectivity', view: 'table', variables: false, order: null, refs: null, xyzDraft: null, builder: { symbol: 'C', bondOrder: 1, addH: false } }; STATE.set(d, s); }
  return s;
}

const SAMPLE = `0 1
C
C  1  1.53
H  1  1.09  2  110.0
H  1  1.09  2  110.0  3  120.0
H  1  1.09  2  110.0  3  -120.0
H  2  1.09  1  110.0  3  180.0
H  2  1.09  1  110.0  6  120.0
H  2  1.09  1  110.0  6  -120.0
`;

/** Opens a document from an engine `zmatrix.apply` result (mode "new"). */
function openCreated(app, r) {
  const blank = app.active && !app.active.path && !app.active.dirty && !app.active.molecule.atoms.length ? app.active : null;
  const d = app.makeDoc(r.summary, r.molecule);
  d.name = r.summary.title || 'Z-Matrix';
  d.dirty = true;
  if (blank) app.closeDoc(blank, { force: true, silent: true });
  app.activate(d, { fit: true });
  return d;
}

/** Applies a molecule returned by a zmatrix.* edit to the document. */
function applyResult(app, d, r, { fit = false } = {}) {
  app.applyMolecule(d, r.molecule, r.summary, { keepSelection: true, fit });
  d.dirty = true; app.updateTitle();
}

// ---------------------------------------------------------------- tab
export function buildZMatrixTab(app, d, body) {
  const st = stateOf(d);
  const vp = app.viewport;
  const left = h('div.pane.zm-main');
  const right = h('div.pane.fixed.zm-builder');
  body.append(left, right);
  const tools = h('div.zm-tools');
  const content = h('div.zm-content');
  const status = h('div.zm-status');
  left.append(tools, content, status);
  let data = null; let dataError = null; let disposed = false; let seq = 0; let skipRefresh = false; let rowEls = []; let hoverRow = -1;

  const orderingSeg = segmented([{ value: 'connectivity', label: 'Connectivity', title: 'Order atoms along bonds (references are bonded neighbours)' }, { value: 'input', label: 'Input order', title: 'Keep the document atom order' }],
    st.ordering, (v) => { st.ordering = v; st.order = null; st.refs = null; refresh(); });
  const viewSeg = segmented([{ value: 'table', label: 'Table' }, { value: 'gaussian', label: 'Gaussian', title: 'Z-matrix text, Gaussian style' }, { value: 'orca', label: 'ORCA', title: 'Z-matrix text, ORCA * int block' }, { value: 'xyz', label: 'XYZ', title: 'Cartesian coordinates as XYZ text: copy, edit and apply' }], st.view, (v) => { st.view = v; if (v === 'xyz') refreshXYZ(); render(); });
  const varsBox = h('input', { type: 'checkbox', checked: st.variables, onchange: () => { st.variables = varsBox.checked; render(); } });
  const varsLabel = h('label.zm-check', { title: 'Gaussian text with a variables section (R2, A3, D4…)' }, varsBox, 'Variables');
  const copyBtn = h('button.btn.small', { title: 'Copy the Z-matrix text', onclick: () => copyZMatrix() }, 'Copy');
  const pasteBtn = h('button.btn.small', { title: 'Type or paste a Z-matrix (Build > From Z-Matrix…)', onclick: () => openZMatrixDialog(app) }, 'Paste…');
  tools.append(viewSeg, orderingSeg, varsLabel, h('span.grow'), copyBtn, pasteBtn);

  const label = (atom) => {
    const a = d.molecule.atoms[atom];
    return a ? `${a.symbol}${atom + 1}` : `#${atom + 1}`;
  };

  async function refresh() {
    const my = ++seq;
    const n = d.molecule.atoms.length;
    if (!n) { data = null; render(); return; }
    const params = { docId: d.docId, ordering: st.ordering, variables: false };
    if (st.order && st.order.length === n) { params.order = st.order; if (st.refs && st.refs.length === n) params.refs = st.refs; }
    try {
      const r = await request('zmatrix.get', params);
      if (disposed || my !== seq) return;
      take(r);
    } catch (e) {
      if (disposed || my !== seq) return;
      if (params.refs) { st.refs = null; st.order = null; refresh(); return; }
      data = null; dataError = e.message; render();
    }
  }
  function take(r) {
    data = r; dataError = null; st.order = r.order; st.refs = r.refs;
    render();
  }

  function render() {
    viewSeg.setValue(st.view);
    varsLabel.hidden = st.view !== 'gaussian';
    const isXYZ = st.view === 'xyz';
    orderingSeg.hidden = isXYZ; pasteBtn.hidden = isXYZ; copyBtn.hidden = isXYZ; // the XYZ pane has its own Copy
    copyBtn.title = isXYZ ? 'Copy the XYZ text' : 'Copy the Z-matrix text';
    if (isXYZ) { renderXYZ(); return; }
    xyzPane = null;
    clear(content); rowEls = [];
    if (!data && dataError) { content.append(h('div.empty', {}, dataError)); status.textContent = ''; return; }
    if (!data) { content.append(h('div.empty', {}, d.molecule.atoms.length ? 'Loading…' : 'No atoms yet: add one with the builder on the right, or paste a Z-matrix.')); status.textContent = ''; return; }
    if (st.view === 'table') renderTable(); else renderText();
    const bondedRefs = data.rows.filter((r) => r.row > 0 && !r.bonded).length;
    status.textContent = `${data.rows.length} rows · ${st.ordering === 'connectivity' ? 'connectivity order' : 'input order'}${bondedRefs ? ` · ${bondedRefs} distance reference${bondedRefs > 1 ? 's are' : ' is'} not a bond` : ''} · edit a value and press Enter (Ctrl+Z undoes)`;
    syncSelection();
  }

  function numInput(row, field, value, digits) {
    const inp = h('input.zm-num', { type: 'text', value: value.toFixed(digits), spellcheck: false, title: `${field === 'bond' ? 'Distance (Å)' : field === 'angle' ? 'Angle (°)' : 'Dihedral (°)'}: Enter applies, Esc reverts, ↑/↓ step` });
    const orig = inp.value;
    let sent = orig;   // being applied: leaving the field after Enter must not apply it again (a second undo step)
    const commit = async () => {
      const v = Number(inp.value.replace(',', '.'));
      if (inp.value === orig || inp.value === sent) return;
      if (!inp.value.trim()) { inp.value = orig; return; }   // emptied: Number('') would be 0
      if (!Number.isFinite(v)) { inp.value = orig; toast('Not a number', { kind: 'warn' }); return; }
      sent = inp.value;
      try { await editValue(row.row, field, v); } finally { sent = orig; }
    };
    inp.addEventListener('keydown', (e) => {
      if (e.key === 'Enter') { e.preventDefault(); commit(); }
      else if (e.key === 'Escape') { e.stopPropagation(); inp.value = orig; inp.blur(); }
      else if (e.key === 'ArrowUp' || e.key === 'ArrowDown') {
        e.preventDefault();
        const step = (field === 'bond' ? 0.01 : 1) * (e.shiftKey ? 10 : 1) * (e.key === 'ArrowUp' ? 1 : -1);
        const v = Number(inp.value) + step; inp.value = v.toFixed(digits); commit();
      }
    });
    inp.addEventListener('change', commit);
    return inp;
  }

  function refInput(row, k) {
    const rowIdx = [row.bondRow, row.angleRow, row.dihedralRow][k];
    const atom = [row.bondAtom, row.angleAtom, row.dihedralAtom][k];
    const inp = h('input.zm-ref', { type: 'text', value: String(atom + 1), spellcheck: false, title: `${label(atom)} (row ${rowIdx + 1}). Type another atom number to change the reference; it must come earlier in the Z-matrix.` });
    const orig = inp.value;
    const commit = () => {
      if (inp.value === orig) return;
      const target = Number(inp.value) - 1;
      const targetRow = data.order.indexOf(target);
      if (!Number.isInteger(target) || targetRow < 0) { inp.value = orig; toast('No such atom', { kind: 'warn' }); return; }
      if (targetRow >= row.row) { inp.value = orig; toast(`${label(target)} comes after ${label(row.atom)} in the Z-matrix; references must be earlier rows`, { kind: 'warn' }); return; }
      const refs = data.refs.map((x) => [...x]);
      refs[row.row][k] = targetRow;
      st.refs = refs; refresh();
    };
    inp.addEventListener('keydown', (e) => { if (e.key === 'Enter') { e.preventDefault(); commit(); } else if (e.key === 'Escape') { e.stopPropagation(); inp.value = orig; inp.blur(); } });
    inp.addEventListener('change', commit);
    return inp;
  }

  function renderTable() {
    const tbl = h('table.list.zm-table', {}, h('tr', {},
      h('th.num', {}, '#'), h('th', {}, 'Atom'),
      h('th', {}, 'Bond to'), h('th.num', {}, 'Distance (Å)'),
      h('th', {}, 'Angle to'), h('th.num', {}, 'Angle (°)'),
      h('th', {}, 'Dihedral to'), h('th.num', {}, 'Dihedral (°)')));
    for (const row of data.rows) {
      const cells = [h('td.num.dim', {}, String(row.row + 1)), h('td.zm-atom', {}, label(row.atom))];
      const pair = (k, field, value, digits) => {
        if (value == null) { cells.push(h('td'), h('td')); return; }
        cells.push(h('td', {}, refInput(row, k)), h('td.num', {}, numInput(row, field, value, digits)));
      };
      pair(0, 'bond', row.bond, 4); pair(1, 'angle', row.angle, 2); pair(2, 'dihedral', row.dihedral, 2);
      const tr = h('tr', {
        class: row.row > 0 && !row.bonded ? 'zm-nobond' : null,
        onmouseenter: () => highlight(row.row), onmouseleave: () => highlight(-1),
        onclick: (e) => { if (e.target.tagName === 'INPUT') return; app.setSelection(e.shiftKey ? [...d.selection, row.atom] : [row.atom]); },
      }, cells);
      rowEls.push(tr);
      tbl.append(tr);
    }
    content.append(tbl);
  }

  function currentText() {
    if (!data) return '';
    if (st.view === 'orca') return data.orca;
    return st.variables ? data.gaussianVariables : data.gaussian;
  }
  function renderText() {
    const ta = h('textarea.zm-text', { spellcheck: false, value: currentText() });
    const err = h('div.errors');
    const apply = async (newDocument) => {
      try {
        const r = await request('zmatrix.apply', newDocument ? { text: ta.value, newDocument: true, title: `${d.name.replace(/\.[^.]+$/, '')} (Z-matrix)` } : { docId: d.docId, text: ta.value, order: data.order });
        if (newDocument) { openCreated(app, r); return; }
        applyResult(app, d, r, { fit: r.mode === 'replace' });
        app.status(r.mode === 'positions' ? 'Z-matrix applied' : 'Structure replaced from the Z-matrix');
      } catch (e) { err.textContent = e.message; }
    };
    content.append(ta, err, h('div.btn-row', {},
      h('button.btn.small.primary', { onclick: () => apply(false), title: 'Same atoms in the same order: move them (bonds and atom numbers kept). Otherwise: replace the structure. One undo step.' }, 'Apply to structure'),
      h('button.btn.small', { onclick: () => apply(true) }, 'Open as new document'),
      h('button.btn.small', { onclick: () => { ta.value = currentText(); err.textContent = ''; } }, 'Revert')));
  }

  async function copyZMatrix() {
    if (st.view === 'xyz') { copyXYZ(); return; }
    const t = st.view === 'orca' ? data?.orca : (st.variables ? data?.gaussianVariables : data?.gaussian);
    if (!t) return;
    try { await copyText(t); app.status('Z-matrix copied'); } catch (e) { toast(`Copy failed: ${e.message}`, { kind: 'error' }); }
  }

  async function editValue(row, field, value) {
    try {
      const r = await request('zmatrix.edit', { docId: d.docId, ordering: st.ordering, order: data.order, refs: data.refs, row, field, value });
      skipRefresh = true; // the molecule event below would rebuild the table and drop the focus
      const keepFocus = document.activeElement?.classList.contains('zm-num') ? [row, field] : null;
      applyResult(app, d, r);
      skipRefresh = false;
      seq++;
      take(r.zmatrix);
      if (keepFocus) focusCell(...keepFocus);
    } catch (e) { toast(e.message, { kind: 'error' }); render(); }
  }
  function focusCell(row, field) {
    const tr = rowEls[row]; if (!tr) return;
    const inputs = tr.querySelectorAll('input.zm-num');
    const k = { bond: 0, angle: 1, dihedral: 2 }[field];
    const el = inputs[Math.min(k, inputs.length - 1)];
    if (el) { el.focus(); el.select(); }
  }

  function highlight(r) {
    hoverRow = r;
    if (r < 0 || !data?.rows[r]) { vp.setHover(null); vp.setPendingPicks(app.pending || []); return; }
    const row = data.rows[r];
    vp.setHover({ kind: 'atom', index: row.atom });
    vp.setPendingPicks([row.bondAtom, row.angleAtom, row.dihedralAtom].filter((x) => x != null));
  }
  function syncSelection() {
    if (!data) return;
    data.rows.forEach((row, k) => rowEls[k]?.classList.toggle('on', d.selection.has(row.atom)));
  }

  // ---------- XYZ text (engine xyztext.*) ----------
  let xyz = null; let xyzSeq = 0; let xyzPane = null; let xyzCheckT = null; let xyzProblem = null; let xyzParseSeq = 0;
  const docTitle = () => (d.molecule.title || d.name || 'Coordinates').replace(/\.[^.]+$/, '');
  async function refreshXYZ() {
    const my = ++xyzSeq;
    if (!d.molecule.atoms.length) { xyz = null; if (st.view === 'xyz') render(); return; }
    try {
      const r = await request('xyztext.get', { docId: d.docId });
      if (disposed || my !== xyzSeq) return;
      xyz = r;
    } catch (e) { if (disposed || my !== xyzSeq) return; xyz = { error: e.message }; }
    if (st.view === 'xyz') render();
  }
  /** The full text (large structures fetch it on demand). */
  async function fullXYZ() {
    if (st.xyzDraft != null) return st.xyzDraft;
    if (xyz?.text != null) return xyz.text;
    return (await request('xyztext.get', { docId: d.docId, full: true })).text;
  }
  async function copyXYZ() {
    try { await copyText(await fullXYZ()); app.status('XYZ copied'); } catch (e) { toast(`Copy failed: ${e.message}`, { kind: 'error' }); }
  }
  async function openXYZAsNew() {
    try {
      const r = await request('xyztext.apply', { text: await fullXYZ(), newDocument: true, title: docTitle() });
      openCreated(app, r);
    } catch (e) { toast(e.message, { kind: 'error' }); }
  }
  function renderXYZ() {
    const n = d.molecule.atoms.length;
    // A draft being typed keeps its text area (and caret) while the structure or table refreshes.
    if (xyzPane && content.contains(xyzPane) && st.xyzDraft != null && xyz?.editable) { xyzPane.update(); return; }
    clear(content); rowEls = []; xyzPane = null;
    if (!n) { content.append(h('div.empty', {}, 'No atoms.')); status.textContent = ''; return; }
    if (!xyz) { content.append(h('div.empty', {}, 'Loading…')); status.textContent = ''; if (!xyzSeq) refreshXYZ(); return; }
    if (xyz.error) { content.append(h('div.empty', {}, xyz.error)); status.textContent = ''; return; }
    if (!xyz.editable) {
      content.append(h('div.empty.xyz-large', {},
        h('div', {}, `${n.toLocaleString('en-US')} atoms: too many to edit here.`),
        h('div.btn-row', {}, h('button.btn.small', { onclick: copyXYZ }, 'Copy XYZ'), h('button.btn.small', { onclick: openXYZAsNew }, 'Open as New Document'))));
      status.textContent = `${n} atoms · the XYZ editor is limited to ${xyz.maxEditableAtoms.toLocaleString('en-US')} atoms`;
      return;
    }
    const ta = h('textarea.zm-text.xyz-text', { spellcheck: false, value: st.xyzDraft ?? xyz.text, 'aria-label': 'XYZ coordinates' });
    const note = h('div.xyz-note');
    const revert = h('button.btn.small', { onclick: () => { st.xyzDraft = null; xyzProblem = null; ta.value = xyz.text; update(); } }, 'Revert');
    const openNew = h('button.btn.small', { onclick: openXYZAsNew }, 'Open as New Document');
    const apply = h('button.btn.small.primary', { title: 'Update the structure from this text: the same atoms move in place, added or removed lines rebuild it (Ctrl+Enter). One undo step.', onclick: () => applyXYZ() }, 'Apply');
    const update = () => {
      const edited = st.xyzDraft != null;
      ta.classList.toggle('edited', edited && !xyzProblem);
      ta.classList.toggle('invalid', !!xyzProblem);
      clear(note);
      if (xyzProblem) note.append(h('span.xyz-err', {}, '⚠ ' + xyzProblem));
      else if (edited) note.append(h('span.xyz-edited', {}, '✎ Edited'));
      revert.hidden = !edited;
      apply.disabled = !edited || !!xyzProblem;
      openNew.disabled = !!xyzProblem;
      status.textContent = `${n} atoms · XYZ in Å · ${edited ? 'Apply updates the structure (Ctrl+Enter); Revert discards the edit' : 'edit the text, then Apply (Ctrl+Z undoes)'}`;
    };
    const check = async () => {
      const my = ++xyzParseSeq;
      if (st.xyzDraft == null) { xyzProblem = null; update(); return; }
      try {
        const r = await request('xyztext.parse', { text: st.xyzDraft });
        if (disposed || my !== xyzParseSeq) return;
        xyzProblem = r.ok ? null : r.error.text;
      } catch (e) { if (my === xyzParseSeq) xyzProblem = e.message; }
      update();
    };
    ta.addEventListener('input', () => {
      st.xyzDraft = ta.value === xyz.text ? null : ta.value;
      if (st.xyzDraft == null) xyzProblem = null;
      update();
      clearTimeout(xyzCheckT); xyzCheckT = setTimeout(check, 200);
    });
    ta.addEventListener('keydown', (e) => { if (e.key === 'Enter' && e.ctrlKey) { e.preventDefault(); if (!apply.disabled) applyXYZ(); } });
    content.append(ta, h('div.btn-row.xyz-row', {}, note, revert, h('span.grow'),
      h('button.btn.small', { onclick: copyXYZ }, 'Copy'), openNew, apply));
    xyzPane = ta; xyzPane.update = update;
    update();
    if (st.xyzDraft != null) check();
  }
  async function applyXYZ() {
    const text = st.xyzDraft;
    if (text == null) return;
    try {
      const r = await request('xyztext.apply', { docId: d.docId, text });
      st.xyzDraft = null; xyzProblem = null; xyzPane = null;
      applyResult(app, d, r, { fit: r.mode === 'replace' });
      app.status(r.message);
    } catch (e) { xyzProblem = e.message; xyzPane?.update?.(); }
  }

  // ---------- builder ----------
  const b = st.builder;
  const elIn = h('input.zm-el', { type: 'text', value: b.symbol, spellcheck: false, title: 'Element symbol' });
  const refIns = [0, 1, 2].map(() => h('input.zm-ref', { type: 'text', placeholder: '–', spellcheck: false, title: 'Atom number (empty: automatic)' }));
  const valIns = ['bond', 'angle', 'dihedral'].map((f) => h('input.zm-val', { type: 'text', placeholder: '', spellcheck: false, title: f === 'bond' ? 'Distance in Å (empty: from covalent radii)' : f === 'angle' ? 'Angle in degrees (empty: from the hybridisation)' : 'Dihedral in degrees (empty: the most open staggered position)' }));
  const orderSel = segmented([{ value: 1, label: '1' }, { value: 2, label: '2' }, { value: 3, label: '3' }], b.bondOrder, (v) => { b.bondOrder = Number(v); suggest(); }, 'small');
  const addH = h('input', { type: 'checkbox', checked: b.addH, onchange: () => { b.addH = addH.checked; } });
  const hint = h('div.zm-hint');
  const addBtn = h('button.btn.primary', { onclick: () => addAtom() }, 'Add atom');
  const grid = h('div.zm-grid', {},
    h('span'), h('span.zm-gh', {}, 'Atom'), h('span.zm-gh', {}, 'Value'), h('span'),
    h('label', {}, 'Bond to'), refIns[0], valIns[0], h('span.zm-unit', {}, 'Å'),
    h('label', {}, 'Angle with'), refIns[1], valIns[1], h('span.zm-unit', {}, '°'),
    h('label', {}, 'Dihedral with'), refIns[2], valIns[2], h('span.zm-unit', {}, '°'));
  right.append(h('div.zm-btitle', {}, 'Add atom'),
    h('div.row', {}, h('label', {}, 'Element'), elIn, h('label', {}, 'Bond'), orderSel),
    grid,
    h('div.row', {}, h('label.zm-check', {}, addH, 'Fill valence with H'), h('span.grow'), addBtn),
    hint);

  const zOf = () => { const e = elementBySymbol(elIn.value.trim()); return e ? e.z : null; };
  const refVal = (i) => { const t = refIns[i].value.trim(); if (!t) return undefined; const n = Number(t) - 1; return Number.isInteger(n) ? n : NaN; };
  const numVal = (i) => { const t = valIns[i].value.trim().replace(',', '.'); if (!t) return undefined; return Number(t); };
  function builderParams() {
    const z = zOf();
    if (!z) throw new Error(`Unknown element "${elIn.value}"`);
    const p = { docId: d.docId, z, bondOrder: b.bondOrder };
    ['bondAtom', 'angleAtom', 'dihedralAtom'].forEach((k, i) => { const v = refVal(i); if (v !== undefined) { if (!Number.isInteger(v) || v < 0 || v >= d.molecule.atoms.length) throw new Error(`No atom ${refIns[i].value}`); p[k] = v; } });
    ['bond', 'angle', 'dihedral'].forEach((k, i) => { const v = numVal(i); if (v !== undefined) { if (!Number.isFinite(v)) throw new Error(`${k} is not a number`); p[k] = v; } });
    return p;
  }
  let sugSeq = 0;
  async function suggest() {
    const my = ++sugSeq;
    let p;
    try { p = builderParams(); } catch (e) { hint.textContent = e.message; hint.classList.add('err'); addBtn.disabled = true; return; }
    addBtn.disabled = false;
    try {
      const r = await request('zmatrix.addAtom', { ...p, dryRun: true });
      if (disposed || my !== sugSeq) return;
      const df = r.defaults;
      [df.bondAtom, df.angleAtom, df.dihedralAtom].forEach((a, i) => { refIns[i].placeholder = a != null ? String(a + 1) : '–'; });
      [[df.bond, 4], [df.angle, 2], [df.dihedral, 2]].forEach(([v, dg], i) => { valIns[i].placeholder = v != null ? v.toFixed(dg) : ''; });
      const names = [df.bondAtom, df.angleAtom, df.dihedralAtom].filter((x) => x != null).map(label);
      hint.classList.remove('err');
      hint.textContent = d.molecule.atoms.length
        ? `New ${elIn.value.trim()}${d.molecule.atoms.length + 1} bonded to ${names[0] || '–'}${names.length > 1 ? `, references ${names.slice(1).join(', ')}` : ''}${df.hybridization && df.hybridization !== 'none' ? ` (${df.hybridization} centre)` : ''}. Empty fields use the grey defaults.`
        : 'The first atom goes to the origin.';
    } catch (e) { if (!disposed && my === sugSeq) { hint.textContent = e.message; hint.classList.add('err'); } }
  }
  async function addAtom() {
    let p;
    try { p = builderParams(); } catch (e) { toast(e.message, { kind: 'warn' }); return; }
    if (b.addH) p.addHydrogens = true;
    try {
      const r = await request('zmatrix.addAtom', p);
      // keep the table order: append the new atom (and any hydrogens) at the end
      const n0 = d.molecule.atoms.length;
      if (data && st.order?.length === n0) {
        const rowOf = (a) => st.order.indexOf(a);
        const df = r.defaults;
        const refs = [df.bondAtom, df.angleAtom, df.dihedralAtom].map((a) => (a == null ? null : rowOf(a)));
        st.order = [...st.order, r.atom]; st.refs = [...st.refs, refs.slice(0, Math.min(3, n0))];
        if (r.molecule.atoms.length !== n0 + 1) { st.order = null; st.refs = null; }
      }
      applyResult(app, d, r, { fit: n0 < 3 });
      app.setSelection([r.atom]);
      for (const i of refIns) i.value = '';
      for (const i of valIns) i.value = '';
      app.status(`Added ${r.molecule.atoms[r.atom].symbol}${r.atom + 1}`);
    } catch (e) { toast(e.message, { kind: 'error' }); }
  }
  elIn.addEventListener('input', () => { b.symbol = elIn.value.trim(); suggest(); });
  for (const i of [...refIns, ...valIns]) { i.addEventListener('change', suggest); i.addEventListener('keydown', (e) => { if (e.key === 'Enter') { e.preventDefault(); suggest().then(() => addAtom()); } }); }
  elIn.addEventListener('keydown', (e) => { if (e.key === 'Enter') { e.preventDefault(); addAtom(); } });

  const offSel = app.on('selection', () => { syncSelection(); suggest(); });
  let molT = null;
  const onMolecule = () => {
    if (st.view === 'xyz') { clearTimeout(xyzMolT); xyzMolT = setTimeout(() => { if (!disposed) refreshXYZ(); }, 60); }
    else xyz = null; // fetched again when the XYZ view opens
    if (skipRefresh) return; clearTimeout(molT); molT = setTimeout(() => { if (!disposed) { refresh(); suggest(); } }, 60);
  };
  let xyzMolT = null;
  refresh(); suggest();
  if (st.view === 'xyz') refreshXYZ();
  const tab = {
    onMolecule,
    dispose() { disposed = true; offSel(); clearTimeout(molT); clearTimeout(xyzMolT); clearTimeout(xyzCheckT); if (hoverRow >= 0) highlight(-1); if (activeTab === tab) activeTab = null; },
    // smoke-test hooks
    get data() { return data; }, highlight, editValue, refresh,
    setView(v) { st.view = v; if (v === 'xyz') refreshXYZ(); render(); },
    get xyz() { return xyz; }, get xyzProblem() { return xyzProblem; },
    /** Smoke: type text into the XYZ editor (as if typed), wait for the check. */
    async typeXYZ(text) { const ta = content.querySelector('textarea.xyz-text'); if (!ta) return false; ta.value = text; ta.dispatchEvent(new Event('input')); await new Promise((r) => setTimeout(r, 600)); return true; },
    applyXYZ,
    setBuilder({ symbol, refs = [], values = [] }) { if (symbol) { elIn.value = symbol; b.symbol = symbol; } refs.forEach((x, i) => { refIns[i].value = x ?? ''; }); values.forEach((x, i) => { valIns[i].value = x ?? ''; }); return suggest(); },
    addAtom,
  };
  activeTab = tab;
  return tab;
}

// ---------------------------------------------------------------- dialog
/** Build > From Z-Matrix…: type or paste a Z-matrix (Gaussian with/without variables, ORCA `* int`, a Gaussian input). */
export function openZMatrixDialog(app, { text = '' } = {}) {
  const ta = h('textarea.zm-text.zm-dialog-text', { spellcheck: false, placeholder: SAMPLE, value: text });
  const info = h('div.zm-hint');
  const d = app.active;
  const canReplace = () => !!(d && app.docs.includes(d));
  let t = null; let seq = 0;
  const check = async () => {
    const my = ++seq;
    if (!ta.value.trim()) { info.textContent = 'Gaussian style: element, then bond atom + distance, angle atom + angle, dihedral atom + dihedral; references are row numbers or labels. A variables section after a blank line, a "charge multiplicity" line, a whole Gaussian input or an ORCA "* int" block also work.'; info.classList.remove('err'); return null; }
    try {
      const r = await request('zmatrix.parse', { text: ta.value });
      if (my !== seq) return r;
      const m = r.molecule;
      const counts = {};
      for (const a of m.atoms) counts[a.symbol] = (counts[a.symbol] || 0) + 1;
      const formula = Object.keys(counts).sort((a, b) => (a === 'C' ? -1 : b === 'C' ? 1 : a === 'H' ? -1 : b === 'H' ? 1 : a.localeCompare(b))).map((s) => s + (counts[s] > 1 ? counts[s] : '')).join('');
      info.classList.remove('err');
      info.textContent = `${formula}: ${m.atoms.length} atoms, ${m.bonds.length} bonds${r.dummyCount ? `, ${r.dummyCount} dummy atom${r.dummyCount > 1 ? 's' : ''} dropped` : ''}${Object.keys(r.variables || {}).length ? `, ${Object.keys(r.variables).length} variables` : ''} · charge ${m.charge}, multiplicity ${m.multiplicity}`;
      return r;
    } catch (e) { if (my === seq) { info.textContent = e.message; info.classList.add('err'); } return null; }
  };
  ta.addEventListener('input', () => { clearTimeout(t); t = setTimeout(check, 250); });
  const run = async (newDocument) => {
    try {
      const params = newDocument || !canReplace() ? { text: ta.value, newDocument: true, title: 'Z-Matrix' } : { docId: d.docId, text: ta.value };
      const r = await request('zmatrix.apply', params);
      dlg.close();
      if (r.mode === 'new') openCreated(app, r);
      else { applyResult(app, d, r, { fit: true }); app.status('Structure replaced from the Z-matrix'); }
    } catch (e) { info.textContent = e.message; info.classList.add('err'); }
  };
  const footer = h('div.btn-row', {},
    h('button.btn', { onclick: () => { ta.value = SAMPLE; check(); } }, 'Example'),
    h('span.grow'),
    h('button.btn', { onclick: () => dlg.close() }, 'Cancel'),
    canReplace() && d.molecule.atoms.length ? h('button.btn', { onclick: () => run(false), title: 'Replace the current structure (one undo step)' }, 'Replace current') : null,
    h('button.btn.primary', { onclick: () => run(!(canReplace() && !d.molecule.atoms.length)) }, canReplace() && !d.molecule.atoms.length ? 'Build' : 'New document'));
  const dlg = modal('Build from Z-Matrix', h('div', {}, ta, info), { width: 640, footer });
  ta.addEventListener('keydown', (e) => { if (e.key === 'Enter' && e.ctrlKey) { e.preventDefault(); footer.querySelector('.btn.primary').click(); } });
  check();
  return dlg;
}

/** Opens the Coordinates results tab (formerly Z-Matrix); `view` picks table, gaussian, orca or xyz. */
export function showZMatrixTab(app, view) {
  if (view && app.active) {
    const st = stateOf(app.active);
    st.view = view;
    if (activeTab && view === 'xyz') activeTab.setView('xyz');
  }
  app.zmatrixOpen = true;
  app.emit('results-tab', 'zmatrix');
}

/** View ▸ Show Coordinates and the console `coords` (macOS 78d12bb): the Coordinates tab, XYZ text by default. */
export function showCoordinates(app, mode = 'xyz') {
  const view = { xyz: 'xyz', zmatrix: 'gaussian', 'z-matrix': 'gaussian', zmat: 'gaussian', table: 'table' }[mode] || 'xyz';
  showZMatrixTab(app, view);
}

export const COORDS_USAGE = 'coords [xyz|zmatrix|table]';
export const COORDS_SUMMARY = 'Show the Coordinates tab (XYZ text by default).';

/** Console `coords [xyz|zmatrix|table]` (aliases `coordinates`, `xyz`): a front-end command chained with the others. */
export function installCoordinatesCommand(app) {
  const names = ['coords', 'coordinates', 'xyz'];
  const prev = app.consoleIntercept;
  app.consoleIntercept = async (line, print) => {
    const words = line.trim().split(/\s+/);
    const w0 = words[0]?.toLowerCase();
    if (w0 === 'help' && names.includes(words[1]?.toLowerCase()) && words.length === 2) { print(`usage: ${COORDS_USAGE}`); print(COORDS_SUMMARY); return true; }
    if (!names.includes(w0) || line.includes(';')) return prev ? prev(line, print) : false;
    const arg = (words[1] || 'xyz').toLowerCase();
    const titles = { xyz: 'XYZ', zmatrix: 'Z-matrix', 'z-matrix': 'Z-matrix', zmat: 'Z-matrix', table: 'Table' };
    if (!titles[arg] || words.length > 2) { print('coords: use xyz, zmatrix or table', 'error'); return true; }
    if (!app.active || !app.active.molecule.atoms.length) { print('coords: no atoms', 'error'); return true; }
    showCoordinates(app, arg);
    print(`Coordinates: ${titles[arg]}`, 'success');
    return true;
  };
}

/** Smoke test (VIBEVIEW_SMOKE_ZMATRIX): steps separated by ';' —
 *  `tab`, `view:table|gaussian|orca`, `vars`, `edit:<row>:<bond|angle|dihedral>:<value>`, `hover:<row>`,
 *  `add:<symbol>[:<bondAtom>:<angleAtom>:<dihedralAtom>]` (1-based atom numbers), `undo`, `dialog[:<text>]`,
 *  `coords[:xyz|zmatrix|table]`, `xyztype:<line>:<new text>` (edit one line of the XYZ text), `xyzapply`. */
export async function smokeZMatrix(app, spec, log) {
  const wait = (ms) => new Promise((r) => setTimeout(r, ms));
  const until = async (f, ms = 5000) => { const t0 = Date.now(); while (!f() && Date.now() - t0 < ms) await wait(50); return f(); };
  let ok = true;
  for (const step of spec.split(';').map((x) => x.trim()).filter(Boolean)) {
    const [cmd, ...a] = step.split(':');
    try {
      if (cmd === 'tab') { showZMatrixTab(app); await until(() => activeTab?.data); }
      else if (cmd === 'view') activeTab.setView(a[0]);
      else if (cmd === 'vars') { stateOf(app.active).variables = true; activeTab.setView('gaussian'); }
      else if (cmd === 'edit') { await activeTab.editValue(Number(a[0]), a[1], Number(a[2])); }
      else if (cmd === 'hover') activeTab.highlight(Number(a[0]));
      else if (cmd === 'add') { await activeTab.setBuilder({ symbol: a[0], refs: a.slice(1, 4) }); await activeTab.addAtom(); await wait(300); await until(() => activeTab?.data?.rows.length === app.active.molecule.atoms.length); }
      else if (cmd === 'undo') { await app.undo(); await wait(300); }
      else if (cmd === 'coords') { showCoordinates(app, a[0] || 'xyz'); await until(() => activeTab?.xyz?.text != null || activeTab?.xyz?.editable === false); }
      else if (cmd === 'xyztype') { const t = activeTab.xyz?.text || ''; const lines = t.split('\n'); const k = Number(a[0]) - 1; lines[k] = a.slice(1).join(':'); await activeTab.typeXYZ(lines.join('\n')); log(`xyz problem: ${activeTab.xyzProblem || 'none'}`); }
      else if (cmd === 'xyzapply') { await activeTab.applyXYZ(); await wait(400); }
      else if (cmd === 'dialog') { openZMatrixDialog(app, { text: a.length ? a.join(':').replace(/\\n/g, '\n') : SAMPLE }); await wait(600); }
      else { log(`zmatrix smoke: unknown step ${step}`); ok = false; continue; }
      await wait(150);
      const t = activeTab?.data;
      log(`zmatrix smoke ${step}: ${t ? `${t.rows.length} rows, last ${JSON.stringify(t.rows[t.rows.length - 1])}` : 'no table'}; atoms ${app.active?.molecule.atoms.length}, undo "${app.active?.summary.undoName || ''}"`);
    } catch (e) { ok = false; log(`zmatrix smoke ${step} failed: ${e.stack || e}`); }
  }
  return { ok };
}
