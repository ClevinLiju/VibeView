// Parts of Calculation Setup (calc-setup.js) with controls of their own: atoms and coordinates held fixed, the solvent
// (any the program knows by name, or one given by its numbers), the reaction path, and the excited state to follow.
// The engine checks the values and writes them for each program (MolIO CalcSpec.swift, SpecIRC, CalcSolvents.swift).
import { h, clear, select } from './dom.js';
import { request, api } from './api.js';

const sorted = (xs) => [...new Set(xs)].sort((a, b) => a - b);

/** Atom numbers as people type them ("1-5, 8 12") → 0-based indices, or null when a word is no atom of the molecule. */
export function parseAtomList(text, count) {
  const out = [];
  for (const w of text.replace(/\s*[-–:]\s*/g, '-').split(/[\s,;]+/).filter(Boolean)) {
    const m = /^(\d+)(?:-(\d+))?$/.exec(w);
    const a = m && Number(m[1]), b = m && Number(m[2] ?? m[1]);
    if (!m || a < 1 || b < a || b > count) return null;
    for (let i = a; i <= b; i++) out.push(i - 1);
  }
  return out;
}
/** 0-based indices → "1-5, 8". */
export function atomRanges(atoms) {
  const out = [];
  for (const i of sorted(atoms)) { const last = out.at(-1); if (last && last[1] === i - 1) last[1] = i; else out.push([i, i]); }
  return out.map(([a, b]) => (a === b ? `${a + 1}` : `${a + 1}-${b + 1}`)).join(', ');
}

const KIND = { 2: 'Bond', 3: 'Angle', 4: 'Dihedral' };
const MARK = '#2f7cf6';

/** The "Held fixed" row. `atoms()` gives the molecule's atoms ({z}); d is the open document or null (geometry typed as text). */
export function heldFixed(app, d, spec, { atoms, changed }) {
  const list = h('div.calc-held');
  const input = h('input', { type: 'text', spellcheck: false, placeholder: '1-5, 8', 'aria-label': 'Atom numbers', style: { width: '120px' },
    onkeydown: (e) => { if (e.key === 'Enter') { e.preventDefault(); add(); } } });
  const what = select([{ value: 'atoms', label: 'Atoms' }, { value: '2', label: 'Bond' }, { value: '3', label: 'Angle' }, { value: '4', label: 'Dihedral' }], 'atoms',
    (v) => { input.placeholder = v === 'atoms' ? '1-5, 8' : Array.from({ length: Number(v) }, (_, i) => i + 1).join(' '); });
  what.setAttribute('aria-label', 'What to hold fixed');
  const error = h('span.calc-note.warn', { role: 'alert' });
  const picked = d ? [...d.selection] : [];
  const freeze = (more) => { spec.frozenAtoms = sorted([...spec.frozenAtoms, ...more]); done(); };
  const hold = (c) => { if (!spec.frozenCoordinates.some((x) => x.join() === c.join() || [...x].reverse().join() === c.join())) spec.frozenCoordinates.push(c); done(); };
  const done = () => { error.textContent = ''; show(); changed(); };
  function add() {
    const got = parseAtomList(input.value, atoms().length);
    const n = Number(what.value) || 0;
    error.textContent = !got || !got.length ? `Atom numbers from 1 to ${atoms().length}` : n && (got.length !== n || new Set(got).size !== n) ? `${KIND[n]}: ${n} different atoms` : '';
    if (error.textContent) return;
    input.value = '';
    if (n) hold(got); else freeze(got);
  }
  const button = (label, title, run) => h('button.btn.small', { title, onclick: run }, label);
  const value = (c) => (d && c.every((i) => d.molecule.atoms[i]) ? ` (${app.measureValue(d.molecule, c).value.toFixed(c.length === 2 ? 3 : 1)}${c.length === 2 ? ' Å' : '°'})` : '');
  const chip = (text, remove) => h('span.calc-chip', {}, text, h('button.icon-btn', { title: 'Release', 'aria-label': `Release ${text}`, innerHTML: '&#x2715;', onclick: remove }));
  function show() {
    clear(list);
    if (spec.frozenAtoms.length) list.append(chip(`${spec.frozenAtoms.length === 1 ? 'Atom' : 'Atoms'} ${atomRanges(spec.frozenAtoms)}`, () => { spec.frozenAtoms = []; done(); }));
    spec.frozenCoordinates.forEach((c, k) => list.append(chip(`${KIND[c.length]} ${c.map((i) => i + 1).join('-')}${value(c)}`, () => { spec.frozenCoordinates.splice(k, 1); done(); })));
    if (list.children.length > 1) list.append(button('Release all', 'Nothing is held fixed', () => { spec.frozenAtoms = []; spec.frozenCoordinates = []; done(); }));
    if (d) { if (list.children.length) list.append(lookButton); app.viewport.dirty = true; }
  }
  // The dialog covers the structure: it steps aside until the next click or key.
  let back = null;
  const look = () => {
    const dialog = root.closest('.modal');
    const button = h('button.btn.primary.calc-back', { onclick: () => back() }, 'Back to the setup');
    const again = (e) => { e.stopImmediatePropagation(); e.preventDefault(); back?.(); };
    back = () => { back = null; dialog.style.visibility = ''; button.remove(); window.removeEventListener('mousedown', again, true); window.removeEventListener('keydown', again, true); lookButton.focus(); };
    dialog.style.visibility = 'hidden';
    dialog.parentElement.append(button);
    window.addEventListener('mousedown', again, true); window.addEventListener('keydown', again, true);
  };
  const lookButton = h('button.btn.small', { title: 'Show the marked atoms in the 3D view', onclick: () => look() }, 'Show in 3D');
  const root = h('div.calc-options', { role: 'group', 'aria-label': 'Held fixed', hidden: true },
    h('div.row', {}, h('label', {}, 'Hold fixed'), what, input, button('Add', 'Hold these atoms, or this coordinate at the value it has now', add), h('span.grow'),
      picked.length ? button('Selected atoms', `Freeze the ${picked.length} selected`, () => freeze(picked)) : null,
      KIND[picked.length] ? button(`Selected ${KIND[picked.length].toLowerCase()}`, `Hold ${picked.map((i) => i + 1).join('-')} at the value it has now`, () => hold(picked)) : null,
      button('Heavy atoms', 'Freeze every atom but hydrogen', () => freeze(atoms().flatMap((a, i) => (a.z > 1 ? [i] : []))))),
    list, error);

  // The marks in the 3D view: a ring around each frozen atom, a line along each held coordinate.
  const marks = (ctx) => {
    if (root.hidden || app.active !== d) return;
    const vp = app.viewport, at = (i) => (vp.positions[i] ? vp.project(vp.positions[i]) : { z: 1 });   // z ≥ 1: not in view
    ctx.save();
    ctx.strokeStyle = MARK; ctx.lineCap = 'round'; ctx.lineJoin = 'round';
    for (const c of spec.frozenCoordinates) {
      const p = c.map(at);
      if (p.some((q) => q.z >= 1)) continue;
      ctx.lineWidth = 4; ctx.globalAlpha = 0.6;
      ctx.beginPath(); p.forEach((q, k) => (k ? ctx.lineTo(q.x, q.y) : ctx.moveTo(q.x, q.y))); ctx.stroke();
    }
    ctx.globalAlpha = 1; ctx.lineWidth = 2;
    for (const i of spec.frozenAtoms) {
      const q = at(i);
      if (q.z >= 1) continue;
      ctx.beginPath(); ctx.arc(q.x, q.y, 12, 0, 2 * Math.PI); ctx.stroke();
    }
    ctx.restore();
  };
  if (d) (app.viewport.overlayDrawers ||= []).push(marks);
  return {
    root, show, input, what, add,
    dispose() { back?.(); const l = app.viewport.overlayDrawers, k = l ? l.indexOf(marks) : -1; if (k >= 0) l.splice(k, 1); app.viewport.dirty = true; },
  };
}

const CUSTOM = [['epsilon', 'ε', 'Dielectric constant'], ['refractiveIndex', 'n', 'Refractive index at 20-25 °C'],
  ['acidity', 'H-bond acidity', 'Abraham’s hydrogen-bond acidity'], ['basicity', 'H-bond basicity', 'Abraham’s hydrogen-bond basicity'],
  ['surfaceTension', 'surface tension', 'Surface tension at the interface, cal mol⁻¹ Å⁻²'], ['aromaticity', 'aromaticity', 'Fraction of non-hydrogen atoms that are aromatic carbons'],
  ['halogenicity', 'halogenicity', 'Fraction of non-hydrogen atoms that are F, Cl or Br']];

/** Solvent of the implicit model: typed, with the program's own list to choose from, or "Custom" with its numbers. */
export function solventPicker(spec, { program, method, changed }) {
  const names = h('datalist', { id: 'calc-solvents' });
  const input = h('input', { type: 'text', spellcheck: false, placeholder: 'Type to search…', 'aria-label': 'Solvent', disabled: true, oninput: () => { if (spec.solvation) { spec.solvation.solvent = input.value.trim(); changed(); } }, onchange: () => fit() });
  input.setAttribute('list', 'calc-solvents');
  const own = h('input', { type: 'checkbox', onchange: () => { if (spec.solvation) spec.solvation.custom = own.checked ? values() : null; show(); changed(); } });
  const ownLabel = h('label.check', { title: 'A solvent given by its dielectric constant and the other numbers the model needs' }, own, 'Custom');
  const fields = Object.fromEntries(CUSTOM.map(([k, , title]) => [k, h('input', { type: 'number', step: 'any', title, 'aria-label': title, style: { width: '72px' },
    oninput: () => { if (spec.solvation?.custom) { spec.solvation.custom = values(); changed(); } } })]));
  const smdOnly = h('span.row.calc-smd', {}, ...CUSTOM.slice(2).flatMap(([k, l, title]) => [h('label', { title }, l), fields[k]]));
  const row = h('div.row.calc-options', { hidden: true }, h('label', {}, 'Custom solvent'), ...CUSTOM.slice(0, 2).flatMap(([k, l, title]) => [h('label', { title }, l), fields[k]]), smdOnly);
  /** Only the numbers the model uses, so one left over from SMD does not go into a PCM input. */
  const values = () => Object.fromEntries(CUSTOM.slice(0, spec.solvation?.model === 'smd' ? 7 : 2).flatMap(([k]) => (fields[k].value.trim() === '' ? [] : [[k, Number(fields[k].value)]])));
  let seq = 0;
  /** The list of the program and model, and the entered name in the spelling of that list. */
  async function fit() {
    const my = ++seq, s = spec.solvation;
    if (!s || !program()) { clear(names); return; }
    let r;
    try { r = await request('calc.solvents', { program: program(), model: s.model, method: method(), solvent: s.solvent || undefined }); } catch { return; }
    if (my !== seq || spec.solvation !== s) return;
    clear(names).append(...r.solvents.map((x) => h('option', { value: x.name }, [x.epsilon && `ε ${x.epsilon}`, ...x.aliases].filter(Boolean).join(', '))));
    if (r.match && r.match !== s.solvent) { s.solvent = r.match; input.value = r.match; changed(); }
  }
  function show() {
    const s = spec.solvation;
    ownLabel.hidden = program() === 'xtb';
    if (ownLabel.hidden && s?.custom) s.custom = null;
    own.checked = !!s?.custom; own.disabled = !s;
    input.disabled = !s; input.hidden = !!s?.custom;
    row.hidden = !s?.custom; smdOnly.hidden = s?.model !== 'smd';
    if (s?.custom) s.custom = values();
  }
  return {
    input, names, ownLabel, row, fit, show, own, fields,
    /** After the model or program changed. */
    refresh() { show(); fit(); },
    set(s) {
      input.value = s?.solvent || '';
      for (const [k] of CUSTOM) fields[k].value = s?.custom?.[k] ?? '';
      show(); fit();
    },
    missing: () => (!spec.solvation ? false : spec.solvation.custom ? CUSTOM.slice(0, spec.solvation.model === 'smd' ? 7 : 2).some(([k]) => fields[k].value.trim() === '') : !spec.solvation.solvent),
  };
}

const IRC = {   // SpecIRC.directions / hessians / algorithms
  gaussian: { directions: ['both', 'forward', 'reverse', 'downhill'], hessians: ['calculate', 'every', 'read'], algorithms: ['HPC', 'EulerPC', 'LQA', 'DVV', 'Euler', 'GS2'], file: ['Gaussian checkpoint', ['chk']] },
  orca: { directions: ['both', 'forward', 'reverse', 'downhill'], hessians: ['calculate', 'numerical', 'read'], algorithms: ['LQA', 'Morokuma'], file: ['ORCA Hessian', ['hess']] },
  qchem: { directions: ['both'], hessians: ['calculate'], algorithms: [] },
};
const WORDS = { both: 'Both directions', forward: 'Forward', reverse: 'Reverse', downhill: 'Downhill', calculate: 'Calculated', numerical: 'Calculated numerically', every: 'Calculated at every point', read: 'Read from a file' };
export const newIRC = () => ({ direction: 'both', maxPoints: 20, stepSize: null, hessian: 'calculate', hessianFile: '', massWeighted: null, algorithm: null });

/** The "Reaction path" box (task IRC). */
export function ircBox(spec, { program, orcaMajor, changed }) {
  const root = h('div.calc-options', { role: 'group', 'aria-label': 'Reaction path', hidden: true });
  function show() {
    const p = IRC[program()], i = spec.irc;
    if (!p) return;
    // What another program offers and this one doesn't goes back to the default.
    if (!p.directions.includes(i.direction)) i.direction = 'both';
    if (!p.hessians.includes(i.hessian)) i.hessian = 'calculate';
    const old = program() === 'orca' && orcaMajor() != null && orcaMajor() < 7;   // %irc Method and mass-weighted steps are ORCA 7's
    if (!p.algorithms.includes(i.algorithm) || old) i.algorithm = null;
    if (old && i.massWeighted) i.massWeighted = null;
    const pick = (key, words) => select(words.map((w) => ({ value: w, label: WORDS[w] })), i[key], (v) => { i[key] = v; show(); changed(); });
    const points = h('input', { type: 'number', min: 1, step: 1, value: i.maxPoints, 'aria-label': 'Points', style: { width: '64px' }, oninput: () => { i.maxPoints = Math.round(Number(points.value)); changed(); } });
    const step = h('input', { type: 'number', min: 0, step: 0.01, value: i.stepSize ?? '', placeholder: 'default', 'aria-label': 'Step', style: { width: '76px' }, title: 'Bohr; Bohr amu^½ in mass-weighted coordinates', oninput: () => { i.stepSize = step.value.trim() === '' ? null : Number(step.value); changed(); } });
    const coords = select([{ value: '', label: 'Default coordinates' }, { value: 'true', label: 'Mass-weighted' }, { value: 'false', label: 'Cartesian' }].filter((o) => !old || o.value !== 'true'), i.massWeighted == null ? '' : String(i.massWeighted),
      (v) => { i.massWeighted = v === '' ? null : v === 'true'; changed(); });
    const file = h('input', { type: 'text', value: i.hessianFile, spellcheck: false, 'aria-label': 'Hessian file', placeholder: 'File with the Hessian', style: { flex: 1 }, oninput: () => { i.hessianFile = file.value.trim(); changed(); } });
    clear(root).append(
      h('div.row', {}, h('label', {}, 'Reaction path'), p.directions.length > 1 ? pick('direction', p.directions) : h('span.calc-note', {}, 'Always both directions'),
        h('label', { title: 'The most points in each direction' }, 'points'), points, h('label', {}, 'step (Bohr)'), step, coords,
        p.algorithms.length && !old ? select([{ value: '', label: 'Default algorithm' }, ...p.algorithms.map((a) => ({ value: a, label: a }))], i.algorithm || '', (v) => { i.algorithm = v || null; changed(); }) : null),
      h('div.row', {}, h('label', {}, 'First Hessian'), p.hessians.length > 1 ? pick('hessian', p.hessians) : h('span.calc-note', {}, 'Calculated by a frequency job that runs first'),
        i.hessian === 'read' ? file : null,
        i.hessian === 'read' ? h('button.btn.small', { onclick: async () => {
          const r = await api.openFileDialog({ title: `Choose the ${p.file[0]}`, filters: [{ name: p.file[0], extensions: p.file[1] }] });
          if (r?.[0]) { i.hessianFile = r[0]; show(); changed(); }
        } }, 'Browse…') : null));
  }
  return { root, show };
}

/** Which excited state an optimisation (or frequencies, a path…) follows; blank is the program's own choice. */
export function stateRow(spec, { program, changed }) {
  const root = h('input', { type: 'number', min: 1, step: 1, 'aria-label': 'State', style: { width: '64px' }, oninput: () => { spec.state.root = root.value.trim() === '' ? null : Math.round(Number(root.value)); show(); changed(); } });
  const spin = select([{ value: 'false', label: 'Singlet' }, { value: 'true', label: 'Triplet' }], 'false', (v) => { spec.state.rootTriplet = v === 'true'; changed(); });
  spin.setAttribute('aria-label', 'Spin of the state'); spin.title = 'For a closed-shell molecule';
  const follow = h('input', { type: 'checkbox', onchange: () => { spec.state.followRoot = follow.checked; changed(); } });
  const followLabel = h('label.check', { title: 'Stays with the state when the order of the states changes (ORCA FollowIRoot)' }, follow, 'Keep to the state if the order changes');
  const note = h('span.calc-note');
  const row = h('div.row.calc-options', { hidden: true }, h('label', {}, 'Follow excited state'), root, spin, followLabel, note);
  function show() {
    const s = spec.state;
    root.value = s.root ?? ''; spin.value = String(s.rootTriplet); follow.checked = s.followRoot;
    spin.disabled = follow.disabled = s.root == null;
    followLabel.hidden = program() !== 'orca';
    note.textContent = s.root != null ? '' : program() === 'qchem' ? 'blank: the ground state, with the spectrum at the end' : 'blank: state 1';
  }
  return { row, show, root, spin, follow };
}
