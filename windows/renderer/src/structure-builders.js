// Dialogs that build a structure from a description: Metal Complex, Peptide or DNA, and Add Solvent (Build menu, sidebar, command
// palette). The engine builds them (structure.build, Methods+Build.swift); its console commands are `complex`, `build` and `solvate`.
import { h, clear, modal, field } from './dom.js';
import { request } from './api.js';
import { adoptBuilt } from './smiles-build.js';
import { ELEMENTS } from './elements.js';

let options = null;
const getOptions = async () => (options ||= await request('structure.buildOptions', {}));

const select = (label, rows, value, onchange) => h('select.grow', { 'aria-label': label, onchange }, rows.map(([v, text]) => h('option', { value: v, selected: v === value }, text)));
const number = (label, value, attrs, oninput) => h('input', { type: 'number', 'aria-label': label, value: String(value), style: { width: '90px' }, oninput, ...attrs });

/** The dialog around a form: a line that says what will be built (or what is wrong), and buttons that build it. */
function builder(app, title, body, params, { preview = true, targets = ['new', 'replace'], verb = 'Building…', width = 520 } = {}) {
  const info = h('div.sb-info', { role: 'status' });
  const filled = !!app.active?.molecule.atoms.length;
  const go = async (target) => {
    const p = params(), d = app.active;
    const r = await app.runCancellable('structure.build', { ...p, target, docId: d?.docId }, verb);
    if (!r) return;   // the dialog stays open with what was typed
    m.close();
    await adoptBuilt(app, r, d, r.molecule.title || r.formula);
    app.status(r.message);
  };
  const buttons = targets.map((t) => h('button.btn' + (t === 'replace' ? '.primary' : ''), { onclick: () => go(t) }, t === 'new' ? 'New document' : !preview ? 'Add solvent' : filled ? 'Replace structure' : 'Build'));
  let timer = 0, turn = 0;
  const update = (onResult) => {
    if (!preview) return;
    clearTimeout(timer);
    timer = setTimeout(async () => {
      const my = ++turn;
      let r = null, problem = '';
      try { r = await request('structure.build', params()); } catch (e) { problem = e.message; }
      if (my !== turn) return;
      info.textContent = r ? r.message : problem;
      info.classList.toggle('warn', !r);
      for (const b of buttons) b.disabled = !r;
      onResult?.(r);
    }, 200);
  };
  const m = modal(title, h('div.sb', {}, body, info), { width, footer: [h('span.grow'), ...buttons], onClose: () => { clearTimeout(timer); turn++; } });
  return { update, info };
}

/** Build ▸ Metal Complex… */
export async function openComplexBuilder(app) {
  const o = await getOptions();
  // The metals of the periodic table that form such complexes: d and f block, and the heavier p-block metals.
  const metals = ELEMENTS.filter(({ z }) => z === 13 || (z >= 21 && z <= 31) || (z >= 39 && z <= 50) || (z >= 57 && z <= 83) || (z >= 89 && z <= 96));
  let ligands = Array(6).fill('NH3'), isomer = 0;
  const sitesOf = (id) => o.ligands.find((l) => l.id === id).sites;
  const taken = () => ligands.reduce((s, id) => s + sitesOf(id), 0);
  const list = h('div.sb-ligands');
  const geometry = select('Geometry', o.geometries.map((g) => [g.id, `${g.name} (${g.sites})`]), 'octahedral', () => change());
  const metal = select('Metal', metals.map((e) => [e.symbol, `${e.symbol}  ${e.name}`]), 'Co', () => change());
  const charge = number('Oxidation state', 3, { min: -4, max: 8, step: 1 }, () => change());
  const isomers = select('Isomer', [], '', () => { isomer = Number(isomers.value); ui.update(shown); });
  const isomerRow = field('Isomer', isomers);
  const shown = (r) => {
    const names = r?.isomers || [];
    isomerRow.hidden = names.length < 2;
    clear(isomers).append(...names.map((n, i) => h('option', { value: String(i), selected: i === isomer }, n)));
  };
  /** Keeps as many ligands as there are sites: the last ones go, and free sites take the last one-site ligand again. */
  function change(at = -1) {
    const sites = o.geometries.find((g) => g.id === geometry.value).sites;
    while (taken() > sites) { const k = ligands.length - 1 === at ? ligands.length - 2 : ligands.length - 1; if (k < 0) break; ligands.splice(k, 1); if (k < at) at--; }
    const filler = ligands.filter((id) => sitesOf(id) === 1).pop() || 'NH3';
    while (taken() < sites) ligands.push(filler);
    isomer = 0;
    const focus = list.contains(document.activeElement) ? Math.min(at, ligands.length - 1) : -1;
    clear(list).append(...ligands.map((id, i) => select(`Ligand ${i + 1}`, o.ligands.map((l) => [l.id, `${l.id}${l.sites > 1 ? ' (2 sites)' : ''}  ${l.name}`]), id, (e) => { ligands[i] = e.target.value; change(i); })));
    list.children[focus]?.focus();
    ui.update(shown);
  }
  const ui = builder(app, 'Metal Complex', h('div', {},
    field('Geometry (sites)', geometry), h('div.sb-row', {}, field('Metal', metal), field('Oxidation state', charge)), field('Ligands', list), isomerRow,
    h('p.hint', {}, 'Metal–ligand distances are sums of covalent radii (Cordero 2008), shorter for CO, CN⁻ and NO. The charge follows from the oxidation state and the ligands; choose the multiplicity yourself.')),
  () => ({ kind: 'complex', geometry: geometry.value, metal: `${metal.value}${Math.abs(Number(charge.value) || 0)}${Number(charge.value) < 0 ? '-' : '+'}`, ligands, isomer }));
  change();
}

/** Build ▸ Peptide or DNA… */
export async function openPolymerBuilder(app) {
  const o = await getOptions();
  const update = () => ui.update();
  const kind = select('Kind', [['peptide', 'Peptide'], ['dna', 'DNA (B form)']], 'peptide', () => { sync(); update(); });
  const sequence = h('textarea.mono', { rows: 3, spellcheck: false, 'aria-label': 'Sequence', placeholder: 'One-letter codes, e.g. ACDEFGHIK', oninput: update });
  const shape = select('Conformation', o.shapes.map((s) => [s.id, `${s.name}  (φ ${s.phi}°, ψ ${s.psi}°)`]), 'alpha', update);
  const mirrored = h('input', { type: 'checkbox', onchange: update }), single = h('input', { type: 'checkbox', onchange: update });
  const start = select('N-terminus', [['charged', 'Charged (NH₃⁺)'], ['neutral', 'Neutral (NH₂)'], ['acetyl', 'Acetyl']], 'charged', update);
  const end = select('C-terminus', [['charged', 'Charged (COO⁻)'], ['neutral', 'Neutral (COOH)'], ['methylamide', 'N-methylamide']], 'charged', update);
  const peptide = h('div', {}, field('Conformation', shape), h('div.sb-row', {}, field('N-terminus', start), field('C-terminus', end)), h('label.check', {}, mirrored, 'D-amino acids (the mirror image)'));
  const dna = h('div', {}, h('label.check', {}, single, 'Single strand'), h('p.hint', {}, 'The sequence runs from 5′ to 3′ as chain A; its complement is chain B. 36° and 3.38 Å per base pair.'));
  const sync = () => { peptide.hidden = kind.value !== 'peptide'; dna.hidden = !peptide.hidden; sequence.placeholder = kind.value === 'dna' ? 'A, C, G and T, e.g. CGCGAATTCGCG' : 'One-letter codes, e.g. ACDEFGHIK'; };
  const ui = builder(app, 'Peptide or DNA', h('div', {}, field('Build', kind), field('Sequence', sequence), peptide, dna), () => (kind.value === 'dna'
    ? { kind: 'dna', sequence: sequence.value, single: single.checked }
    : { kind: 'peptide', sequence: sequence.value, shape: shape.value, mirrored: mirrored.checked, start: start.value, end: end.value }));
  sync(); update();
  setTimeout(() => sequence.focus(), 0);   // after the dialog focused its first field
}

/** Build ▸ Add Solvent… */
export async function openSolventBuilder(app) {
  const o = await getOptions();
  const filled = !!app.active?.molecule.atoms.length;
  const EXTENTS = { padding: ['Box with a margin around the structure', 'Margin (Å)', 10], edge: ['Cubic box', 'Edge (Å)', 30], count: ['Number of molecules, cubic box', 'Molecules', 200], shell: ['Shell around the structure, not periodic', 'Thickness (Å)', 5] };
  const solvent = select('Solvent', o.solvents.map((s) => [s.id, `${s.name}  (${s.density} g/cm³)`]), 'water');
  const extent = select('Extent', Object.entries(EXTENTS).filter(([k]) => filled || k === 'edge' || k === 'count').map(([k, v]) => [k, v[0]]), filled ? 'padding' : 'edge', () => {
    size.value = String(EXTENTS[extent.value][2]); size.setAttribute('aria-label', EXTENTS[extent.value][1]); sizeRow.querySelector('.field-label').textContent = EXTENTS[extent.value][1];
  });
  const size = number(EXTENTS[extent.value][1], EXTENTS[extent.value][2], { min: 1, step: 1 });
  const sizeRow = field(EXTENTS[extent.value][1], size);
  const distance = number('Least distance to the structure (Å)', 2, { min: 1, max: 5, step: 0.1 }), seed = number('Seed', 1, { min: 0, step: 1 });
  builder(app, 'Add Solvent', h('div', {}, field('Solvent', solvent), field('Extent', extent), h('div.sb-row', {}, sizeRow, field('Least distance (Å)', distance), field('Seed', seed)),
    h('p.hint', {}, 'The solvent has its density at 20 °C (Burdick & Jackson solvent tables). The structure is not moved, and a box becomes the unit cell. This is a starting packing, not an equilibrated liquid: minimise and equilibrate it before measuring anything.')),
  () => ({ kind: 'solvent', solvent: solvent.value, [extent.value]: Number(size.value), distance: Number(distance.value), seed: Number(seed.value) }),
  { preview: false, targets: ['replace'], verb: 'Packing the solvent…' });
}
