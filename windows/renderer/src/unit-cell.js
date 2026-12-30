// Periodic structures (port of macOS 412ed36: MolRender UnitCellLayer.swift + InspectorView CellSection +
// CrystalActions.swift). A crystal CIF, VASP POSCAR/CONTCAR or extended XYZ arrives with `molecule.cell`
// ({origin, a, b, c, lengths, angles, volume, density}, engine Methods+Crystal.swift). The layer draws the box as
// thin lines plus short coloured a/b/c axis stubs from the origin, labelled on the 2D overlay (so image export
// includes them). The inspector's Unit Cell section shows the parameters and builds supercells / wraps atoms
// (crystal.supercell, crystal.wrap). View option `showUnitCell` (default on); console `cell show|hide` sets it
// through the view change `unitCell`.
import * as THREE from 'three';
import { h, clear, toast } from './dom.js';
import { request } from './api.js';

// macOS UnitCellLayerBuilder.axisColors (a red, b green, c blue), sRGB.
export const CELL_AXIS_COLORS = ['#d92626', '#26b333', '#264de6'];
// Label text: brighter on dark scenes, darker on light ones, so a/b/c stay readable over atoms.
const LABEL_ON_DARK = ['#ff7a7a', '#6ee07a', '#8fa8ff'];
const LABEL_ON_LIGHT = ['#b01e1e', '#1d8a28', '#1f3fc0'];
const EDGES = [[0, 1], [2, 3], [4, 5], [6, 7], [0, 2], [1, 3], [4, 6], [5, 7], [0, 4], [1, 5], [2, 6], [3, 7]];
const v3 = (a) => new THREE.Vector3(a[0], a[1], a[2]);
const Y = new THREE.Vector3(0, 1, 0);

/** The 8 corners: bit 0 → a, bit 1 → b, bit 2 → c (MolCore UnitCell.corners). */
export function cellCorners(cell) {
  const o = v3(cell.origin || [0, 0, 0]), a = v3(cell.a), b = v3(cell.b), c = v3(cell.c);
  return [...Array(8)].map((_, n) => o.clone().addScaledVector(a, n & 1).addScaledVector(b, (n >> 1) & 1).addScaledVector(c, (n >> 2) & 1));
}

export class UnitCellLayer {
  constructor(vp) {
    this.vp = vp;
    this.group = new THREE.Group();
    this.group.name = 'vibeview.unitCell';
    vp.scene.add(this.group);
    (vp.aoExcluded ||= []).push(this.group); // lines stay out of the AO G-buffer
    (vp.overlayDrawers ||= []).push((ctx) => this.drawLabels(ctx));
    this.cell = null; this.key = ''; this.dark = null;
  }

  visible() { return this.vp.options.showUnitCell !== false; }

  /** Rebuild when the shown molecule's cell, the option or the scene brightness changed. Cheap when nothing did. */
  sync() {
    const vp = this.vp;
    const cell = this.visible() ? vp.molecule?.cell || null : null;
    const dark = vp.foreground() === '#f2f2f2';
    const key = cell ? JSON.stringify([cell.origin, cell.a, cell.b, cell.c]) : '';
    if (key === this.key && dark === this.dark) return;
    this.key = key; this.dark = dark; this.cell = cell;
    this.rebuild();
  }

  rebuild() {
    for (const c of [...this.group.children]) { this.group.remove(c); c.geometry?.dispose(); c.material?.dispose(); }
    const vp = this.vp;
    vp.dirty = true;
    const cell = this.cell;
    if (!cell) return;
    const P = cellCorners(cell);
    const pos = [];
    for (const [i, j] of EDGES) pos.push(P[i].x, P[i].y, P[i].z, P[j].x, P[j].y, P[j].z);
    const g = new THREE.BufferGeometry();
    g.setAttribute('position', new THREE.Float32BufferAttribute(pos, 3));
    const edges = new THREE.LineSegments(g, new THREE.LineBasicMaterial({
      color: new THREE.Color(this.dark ? '#d8dbe2' : '#3a3d45'), transparent: true, opacity: 0.8, toneMapped: false,
    }));
    edges.name = 'cell.edges';
    this.group.add(edges);
    // a, b, c stubs from the origin: thin cylinders, a third of each vector (at least 1 Å, at most the vector).
    const o = v3(cell.origin || [0, 0, 0]);
    [cell.a, cell.b, cell.c].forEach((vec, k) => {
      const v = v3(vec), len = v.length();
      if (len < 1e-6) return;
      const l = Math.min(len, Math.max(1, len / 3)), dir = v.clone().divideScalar(len);
      const m = new THREE.Mesh(new THREE.CylinderGeometry(0.06, 0.06, l, 12, 1),
        new THREE.MeshBasicMaterial({ color: new THREE.Color(CELL_AXIS_COLORS[k]), toneMapped: false }));
      m.position.copy(o).addScaledVector(dir, l / 2);
      m.quaternion.setFromUnitVectors(Y, dir);
      m.name = 'cell.axis.' + 'abc'[k];
      this.group.add(m);
    });
  }

  /** "a", "b", "c" just past the end of each axis stub, plus "0" at the origin, in the axis colours. */
  drawLabels(ctx) {
    this.sync();
    const cell = this.cell;
    if (!cell) return;
    const vp = this.vp;
    const o = v3(cell.origin || [0, 0, 0]);
    ctx.font = 'italic 700 14px "Segoe UI", system-ui, sans-serif';
    ctx.textAlign = 'center'; ctx.textBaseline = 'middle';
    [cell.a, cell.b, cell.c].forEach((vec, k) => {
      const v = v3(vec), len = v.length();
      if (len < 1e-6) return;
      const l = Math.min(len, Math.max(1, len / 3));
      const p = vp.project(o.clone().addScaledVector(v, (l + 0.45) / len));
      if (p.z >= 1) return;
      const t = 'abc'[k], tw = ctx.measureText(t).width;
      ctx.fillStyle = this.dark ? 'rgba(20,22,26,0.78)' : 'rgba(255,255,255,0.85)';
      ctx.beginPath(); ctx.roundRect(p.x - tw / 2 - 5, p.y - 9, tw + 10, 18, 5); ctx.fill();
      ctx.fillStyle = this.dark ? LABEL_ON_DARK[k] : LABEL_ON_LIGHT[k];
      ctx.fillText(t, p.x, p.y);
    });
  }
}

const fmtN = (x, d) => (Number.isFinite(x) ? x.toFixed(d) : '–');

/** One-line description, as macOS UnitCell.summary. */
export function cellSummary(cell) {
  const [a, b, c] = cell.lengths, [al, be, ga] = cell.angles;
  return `a ${fmtN(a, 3)}  b ${fmtN(b, 3)}  c ${fmtN(c, 3)} Å · α ${fmtN(al, 1)}  β ${fmtN(be, 1)}  γ ${fmtN(ga, 1)}°`;
}

export async function makeSupercell(app, n) {
  const d = app.active; if (!d?.molecule.cell) return false;
  try {
    const r = await request('crystal.supercell', { docId: d.docId, n });
    app.applyMolecule(d, r.molecule, r.summary, { fit: true });
    d.dirty = true; app.updateTitle();
    if (app.active === d) app.viewport.fit(); // the grown cell (viewport.js extraBounds)
    app.status(`Supercell ${n.join('×')}: ${r.molecule.atoms.length} atoms`);
    return true;
  } catch (e) { app.error('Supercell failed', e); return false; }
}

export async function wrapIntoCell(app) {
  const d = app.active; if (!d?.molecule.cell) return false;
  try {
    const r = await request('crystal.wrap', { docId: d.docId });
    app.applyMolecule(d, r.molecule, r.summary, { keepSelection: false });
    d.dirty = true; app.updateTitle();
    app.status('Atoms wrapped into the cell');
    return true;
  } catch (e) { app.error('Wrap into cell failed', e); return false; }
}

/** Inspector ▸ Unit Cell (macOS CellSection): parameters, volume, density, show toggle, supercell, wrap. */
export function buildUnitCellSection(app) {
  const vp = app.viewport;
  const layer = app.unitCellLayer || (app.unitCellLayer = new UnitCellLayer(vp));
  const kv = h('div.kv.cell-kv');
  const show = h('input.vv-switch', { type: 'checkbox', 'aria-label': 'Show cell', checked: vp.options.showUnitCell !== false, onchange: () => vp.setOptions({ showUnitCell: show.checked }) });
  const num = (title) => h('input.cell-n', { type: 'number', min: 1, max: 20, step: 1, value: 2, title });
  const na = num('Repeats along a'), nb = num('Repeats along b'), nc = num('Repeats along c');
  const counts = () => [na, nb, nc].map((i) => Math.max(1, Math.min(20, Math.round(Number(i.value)) || 1)));
  const atomsNote = h('span.cell-note');
  const updateNote = () => {
    const d = app.active; if (!d) return;
    const n = counts(), total = d.molecule.atoms.length * n[0] * n[1] * n[2];
    atomsNote.textContent = `${total.toLocaleString('en-US')} atoms`;
    atomsNote.classList.toggle('warn', total > 200000);
    makeBtn.disabled = total > 200000 || n[0] * n[1] * n[2] === 1;
  };
  for (const i of [na, nb, nc]) i.addEventListener('input', updateNote);
  const makeBtn = h('button.btn.small', { title: 'Repeat the cell along a, b and c (one undo step)', onclick: () => makeSupercell(app, counts()) }, 'Make Supercell');
  const wrapBtn = h('button.btn.small', { title: 'Move atoms that stick out of the cell back inside it', onclick: () => wrapIntoCell(app) }, 'Wrap Atoms');
  const times = () => h('span.cell-x', {}, '×');
  const section = h('div.section.cell-section', {}, h('h3', {}, 'Unit Cell'), kv,
    h('label.tc-switch-row', { title: 'Draw the cell edges and the a, b, c axes' }, h('span', {}, 'Show cell'), show),
    h('div.row.cell-super', {}, h('label', { style: { width: '74px' } }, 'Supercell'), na, times(), nb, times(), nc),
    h('div.row', {}, atomsNote, h('span.grow'), makeBtn),
    h('div.row', {}, h('span.grow'), wrapBtn));

  const refresh = () => {
    const d = app.active, cell = d?.molecule?.cell;
    section.hidden = !cell;
    show.checked = vp.options.showUnitCell !== false;
    layer.sync();
    clear(kv);
    if (!cell) return;
    const [a, b, c] = cell.lengths, [al, be, ga] = cell.angles;
    const rows = [['a', `${fmtN(a, 4)} Å`], ['b', `${fmtN(b, 4)} Å`], ['c', `${fmtN(c, 4)} Å`],
      ['α', `${fmtN(al, 2)}°`], ['β', `${fmtN(be, 2)}°`], ['γ', `${fmtN(ga, 2)}°`],
      ['Volume', `${fmtN(cell.volume, 3)} Å³`]];
    if (cell.density != null) rows.push(['Density', `${fmtN(cell.density, 3)} g/cm³`]);
    for (const [k, v] of rows) kv.append(h('span.k', {}, k), h('span.v.selectable', { title: v }, v));
    updateNote();
  };
  app.on('doc', refresh);
  app.on('molecule', refresh);
  app.on('options', refresh);
  // console `cell show|hide` (view change unitCell, app.applyViewChange)
  app.on('unitcell-command', (visible) => { vp.setOptions({ showUnitCell: !!visible }); toast(visible ? 'Cell shown' : 'Cell hidden'); });
  refresh();
  return section;
}

/** VIBEVIEW_SMOKE_CELL: "supercell:2x2x2", "wrap", "hide" — drives the inspector actions. */
export async function smokeCell(app, spec, log) {
  const d = app.active;
  if (!d?.molecule.cell) { log('cell: the structure has no cell'); return { ok: false }; }
  log(`cell: ${cellSummary(d.molecule.cell)} · V ${d.molecule.cell.volume.toFixed(3)} Å³ · ρ ${d.molecule.cell.density?.toFixed(3)} g/cm³`);
  document.querySelector('.cell-section')?.scrollIntoView({ block: 'start' });
  let ok = true;
  for (const step of spec.split(';')) {
    const [what, arg] = step.split(':');
    if (what === 'supercell') {
      const n = (arg || '2x2x2').split('x').map(Number);
      ok = (await makeSupercell(app, n)) && ok;
      log(`cell: supercell ${n.join('×')} → ${app.active.molecule.atoms.length} atoms, cell ${cellSummary(app.active.molecule.cell)}`);
    } else if (what === 'wrap') ok = (await wrapIntoCell(app)) && ok;
    else if (what === 'hide') app.viewport.setOptions({ showUnitCell: false });
  }
  return { ok };
}

/** View ▸ Periodic Cell and palette commands: cell.toggle, cell.wrap, cell.supercell.<na>x<nb>x<nc>. */
export function runCellCommand(app, what) {
  if (!app.active?.molecule.cell) { toast('This structure has no periodic cell (open a CIF, POSCAR or extended XYZ).', { kind: 'warn' }); return; }
  if (what === 'toggle') { app.viewport.setOptions({ showUnitCell: app.viewport.options.showUnitCell === false }); return; }
  if (what === 'wrap') { wrapIntoCell(app); return; }
  const m = /^supercell\.(\d+)x(\d+)x(\d+)$/.exec(what);
  if (m) makeSupercell(app, m.slice(1).map(Number));
}
