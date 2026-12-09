// Right inspector (macOS Window/InspectorView.swift): short and calm. Under the active tool's card (tool-cards.js):
//   2D Structure (drawing2d.js; only while View ▸ 2D Structure is on),
//   the selection (nothing: Molecule; one atom: Atom N; a bonded pair: Bond a – b; more: N atoms selected),
//   Atomic Charges (only when the output has charges), Surface (switch in the header), Unit Cell (crystals),
//   Symmetry (molecules), Name (PubChem identify).
// Style, labels, colours, material, scene and effects live in the ⋯ Display popover (look-panel.js); interface
// theme, sidebar colour and reopening documents in Settings ▸ Appearance (settings-dialog.js).
import { h, $, clear, select, fmt } from './dom.js';
import { request } from './api.js';
import { element } from './elements.js';
import { buildNamingSection } from './naming.js';
import { buildAtomColorRow } from './atom-colors.js';
import { buildSymmetrySection } from './symmetry-layer.js';
import { buildDrawingSection } from './drawing2d.js';
import { buildChargesSection } from './charges.js';
import { buildSurfaceSection } from './surfaces.js';
import { buildUnitCellSection } from './unit-cell.js';

const BOND_ORDERS = [{ value: '1', label: 'Single' }, { value: '1.5', label: 'Aromatic' }, { value: '2', label: 'Double' }, { value: '3', label: 'Triple' }];

/** "Label  value" row (macOS LabeledContent). */
export function infoRow(label, value, { title } = {}) {
  const v = h('span.ins-v.selectable', { title: title ?? String(value ?? '') }, value ?? '');
  return h('div.ins-row', {}, h('span.ins-k', {}, label), v);
}

/** "Label: n" with a small up/down stepper (macOS Stepper). */
function stepper(label, { min, max, get, set, title }) {
  const text = h('span.ins-step-text');
  const up = h('button.ins-step-btn', { type: 'button', 'aria-label': `${label} up`, innerHTML: '<svg viewBox="0 0 10 6"><path d="M1 5l4-4 4 4"/></svg>', onclick: () => { const v = get(); if (v < max) set(v + 1); } });
  const down = h('button.ins-step-btn', { type: 'button', 'aria-label': `${label} down`, innerHTML: '<svg viewBox="0 0 10 6"><path d="M1 1l4 4 4-4"/></svg>', onclick: () => { const v = get(); if (v > min) set(v - 1); } });
  const row = h('div.ins-row.ins-stepper-row', { title }, text, h('span.ins-stepper', {}, up, down));
  row.refresh = (enabled = true) => {
    const v = get();
    text.textContent = `${label}: ${v}`;
    up.disabled = !enabled || v >= max; down.disabled = !enabled || v <= min;
  };
  return row;
}

export function buildInspector(app) {
  const root = $('#inspector');

  // ---------------- selection-dependent section (Molecule / Atom / Bond / Multi) ----------------
  const head = h('h3', {}, 'Molecule');
  const body = h('div.ins-body');
  const colorRow = buildAtomColorRow(app);   // atom-colors.js: hides itself without a selection
  colorRow.classList.add('ins-color-row');
  const tail = h('div.ins-tail');
  const selSection = h('div.section.ins-selection', {}, head, body, colorRow, tail);

  // Molecule (nothing selected)
  const titleIn = h('input.ins-title', { type: 'text', placeholder: 'Title', spellcheck: false, title: 'Title of the structure (written to XYZ comment lines, inputs and exports)' });
  titleIn.addEventListener('keydown', (e) => { e.stopPropagation(); if (e.key === 'Enter') titleIn.blur(); if (e.key === 'Escape') { titleIn.value = app.active?.molecule.title || ''; titleIn.blur(); } });
  titleIn.addEventListener('change', () => {
    const d = app.active; if (!d || titleIn.value === (d.molecule.title || '')) return;
    app.edit({ type: 'setTitle', title: titleIn.value }, { keepSelection: true });
  });
  const setCharge = (patch) => {
    const m = app.active?.molecule; if (!m) return;
    app.edit({ type: 'setCharge', charge: m.charge, multiplicity: m.multiplicity, ...patch }, { keepSelection: true });
  };
  const chargeStep = stepper('Charge', { min: -10, max: 10, get: () => app.active?.molecule.charge ?? 0, set: (v) => setCharge({ charge: v }), title: 'Total charge (Build ▸ Set Charge and Multiplicity… for any value)' });
  const multStep = stepper('Multiplicity', { min: 1, max: 10, get: () => app.active?.molecule.multiplicity ?? 1, set: (v) => setCharge({ multiplicity: v }), title: 'Spin multiplicity 2S+1' });

  const renderMolecule = (d) => {
    head.textContent = 'Molecule';
    const m = d?.molecule;
    if (document.activeElement !== titleIn) titleIn.value = m?.title || '';
    titleIn.disabled = !d;
    const rows = [titleIn];
    if (m?.atoms.length) {
      rows.push(infoRow('Formula', hillFormula(m)),
        infoRow('Mass', `${massOf(m).toFixed(2)} g/mol`),
        infoRow('Size', `${m.atoms.length} atom${m.atoms.length === 1 ? '' : 's'} · ${m.bonds.length} bond${m.bonds.length === 1 ? '' : 's'}`));
    }
    chargeStep.refresh(!!d); multStep.refresh(!!d);
    rows.push(chargeStep, multStep);
    clear(body).append(...rows);
  };

  // Atom N (one atom selected)
  const numField = (value, digits, commit, label) => {
    const inp = h('input.ins-num', { type: 'text', inputmode: 'decimal', spellcheck: false, dataset: { decimal: '1' }, value: value.toFixed(digits), 'aria-label': label });
    inp.addEventListener('keydown', (e) => { e.stopPropagation(); if (e.key === 'Enter') inp.blur(); });
    inp.addEventListener('change', () => {
      const v = Number(inp.value.trim().replace(',', '.'));
      if (inp.value.trim() !== '' && Number.isFinite(v)) commit(v); else inp.value = value.toFixed(digits);
    });
    return inp;
  };
  const renderAtom = (d, i) => {
    const m = d.molecule, a = m.atoms[i];
    head.textContent = `Atom ${i + 1}`;
    const zs = Array.from({ length: 118 }, (_, k) => k + 1);
    const el = select(zs.map((z) => ({ value: z, label: `${element(z).symbol}  ${z}` })), a.z, (v) => app.edit({ type: 'setElement', atom: i, z: Number(v) }, { keepSelection: true }));
    el.classList.add('ins-pop');
    const pos = a.pos || [0, 0, 0];
    const fields = [0, 1, 2].map((k) => numField(pos[k], 5, (v) => {
      const delta = [0, 0, 0]; delta[k] = v - pos[k];
      if (Math.abs(delta[k]) > 1e-9) app.edit({ type: 'moveAtoms', atoms: [i], delta }, { keepSelection: true, message: 'Moved the atom' });
    }, ['x', 'y', 'z'][k]));
    const nb = m.bonds.reduce((n, b) => n + (b.a === i || b.b === i ? 1 : 0), 0);
    const rows = [
      h('div.ins-row', {}, h('span.ins-k', {}, 'Element'), el),
      h('div.ins-caption', {}, 'Position (Å)'),
      h('div.ins-xyz', {}, ...fields.map((f, k) => h('label.ins-xyz-field', {}, h('span', {}, ['x', 'y', 'z'][k]), f))),
      infoRow('Neighbours', String(nb)),
    ];
    if (a.charge) rows.push(infoRow(d.chargeScheme ? `Charge (${d.chargeScheme})` : 'Partial charge', `${a.charge >= 0 ? '+' : '−'}${Math.abs(a.charge).toFixed(4)}`));
    clear(body).append(...rows);
  };

  // Bond a – b (two bonded atoms selected)
  const renderBond = (d, a, b, bond) => {
    head.textContent = `Bond ${a + 1} – ${b + 1}`;
    const v = app.measureValue(d.molecule, [a, b]).value;
    const len = numField(v, 4, (x) => { if (x > 0.2) app.setMeasurementValue({ kind: 'distance', atoms: [a, b] }, x); }, 'Length');
    const order = select(BOND_ORDERS, String(bond.order), (o) => app.edit({ type: 'setBondOrder', a: bond.a, b: bond.b, order: Number(o) }, { keepSelection: true }));
    order.classList.add('ins-pop');
    clear(body).append(
      h('div.ins-row', { title: 'Type a length and press Enter: the smaller side of the structure moves' }, h('span.ins-k', {}, 'Length'), len, h('span.ins-unit', {}, 'Å')),
      h('div.ins-row', {}, h('span.ins-k', {}, 'Order'), order));
  };

  // N atoms selected
  const renderMulti = (d, idx) => {
    const m = d.molecule;
    head.textContent = `${idx.length} atoms selected`;
    const c = [0, 1, 2].map((k) => idx.reduce((s, i) => s + (m.atoms[i].pos?.[k] ?? 0), 0) / idx.length);
    const rows = [infoRow('Centroid x', c[0].toFixed(4)), infoRow('Centroid y', c[1].toFixed(4)), infoRow('Centroid z', c[2].toFixed(4))];
    if (idx.length >= 3 && idx.length <= 4) {
      const picked = [...d.selection].filter((i) => i >= 0 && i < m.atoms.length);   // click order: the angle's apex is the 2nd atom
      const v = app.measureValue(m, picked);
      rows.push(h('div.ins-row', { title: `Atoms ${picked.map((i) => i + 1).join('–')}, in the order they were selected` }, h('span.ins-k', {}, v.kind === 'angle' ? 'Angle' : 'Dihedral'), h('span.ins-v', {}, `${v.value.toFixed(2)}°`),
        h('button.link.ins-keep', { title: 'Keep this measurement in the view', onclick: () => app.addMeasurement(picked) }, 'Keep')));
    } else if (idx.length === 2) {
      const v = app.measureValue(m, idx);
      rows.push(h('div.ins-row', {}, h('span.ins-k', {}, 'Distance'), h('span.ins-v', {}, `${v.value.toFixed(4)} Å`),
        h('button.link.ins-keep', { title: 'Keep this measurement in the view', onclick: () => app.addMeasurement(idx) }, 'Keep')));
    }
    clear(body).append(...rows);
  };

  const renderSelection = () => {
    const d = app.active;
    clear(tail);
    // Only atoms the molecule still has (macOS cae9762: undo removing the selected atom must not break the inspector).
    const idx = d ? [...d.selection].filter((i) => i >= 0 && i < d.molecule.atoms.length).sort((a, b) => a - b) : [];
    if (!d || !idx.length) { renderMolecule(d); return; }
    if (idx.length === 1) { renderAtom(d, idx[0]); return; }
    const bond = idx.length === 2 && d.molecule.bonds.find((b) => (b.a === idx[0] && b.b === idx[1]) || (b.a === idx[1] && b.b === idx[0]));
    if (bond) { renderBond(d, idx[0], idx[1], bond); return; }
    renderMulti(d, idx);
    tail.append(h('button.btn.small', { title: 'Delete the selected atoms (Del)', onclick: () => app.deleteSelection() }, 'Delete Selection'));
  };
  // Re-render on edits, but not under the user's typing.
  const soon = () => { if (!selSection.contains(document.activeElement) || document.activeElement === document.body) renderSelection(); };

  root.append(
    buildDrawingSection(app),   // drawing2d.js: only while View ▸ 2D Structure is on
    selSection,
    buildChargesSection(app),   // charges.js: hidden without charges
    buildSurfaceSection(app),   // surfaces.js: switch in the header, details while on
    buildUnitCellSection(app),  // unit-cell.js: crystals (CIF, POSCAR, extended XYZ); hidden without a cell
    buildSymmetrySection(app),  // symmetry-layer.js: point group, tolerance, Symmetrize, elements
    buildNamingSection(app),    // naming.js: Identify on PubChem
  );

  app.on('doc', renderSelection);
  app.on('molecule', soon);
  app.on('selection', renderSelection);
  app.on('charges', soon);
  renderSelection();
}

const MASSES = {};
function massOf(m) { return m.atoms.reduce((s, a) => s + (MASSES[a.z] ??= element(a.z).mass), 0); }

/** Hill formula (C, H, then alphabetical) for structures without an engine summary formula. */
function hillFormula(m) {
  const n = {};
  for (const a of m.atoms) { const s = element(a.z).symbol; n[s] = (n[s] || 0) + 1; }
  const keys = Object.keys(n).sort();
  const order = n.C ? ['C', ...(n.H ? ['H'] : []), ...keys.filter((k) => k !== 'C' && k !== 'H')] : keys;
  return order.map((k) => k + (n[k] > 1 ? n[k] : '')).join('');
}

export async function detectSymmetry(app) {
  const d = app.active; if (!d) return;
  try {
    const r = await request('analysis.symmetry', { docId: d.docId, tolerance: app.symmetryTolerance ?? 0.1 });
    d.cache.pointGroup = r.pointGroup;
    app.emit('pointgroup', r);
    app.status(`Point group ${r.pointGroup}${r.elements?.length ? ' · ' + r.elements.join(' ') : ''}`);
  } catch (e) { app.error('Symmetry detection failed', e); }
}

export { fmt };
