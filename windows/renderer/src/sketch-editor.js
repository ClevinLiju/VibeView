// 2D sketch editor (macOS 0.5.2 DrawingPanel "Edit" mode: SketchModel.swift / SketchCanvas.swift), plus wedge and
// hash bonds for stereo. Draw a molecule in 2D (atoms, single/double/triple bonds, wedges/hashes, elements, rings,
// zig-zag chains, charges, free-text labels (R1, Ar), move, erase, undo/redo, clean-up), then "Render 3D" builds it as the structure, a new document
// or a layer, and SVG / CDXML / MOL save the drawing as it is. Hydrogens are implicit (normal valences), as in ChemDraw. Model units are bond lengths, y up.
//
// Engine: structure.fromSketch (live SMILES with @/@@ from the wedges and / \ from the drawn double bonds; build;
// layout clean-up), drawing.depict (load the 3D structure's drawing), drawing.export (save). Opened from Build ▸ 2D Sketch Editor… (Ctrl+Alt+K),
// the 2D Structure section's Edit button, `draw edit` / `draw 'SMILES'` in the console.
import { h, modal, toast } from './dom.js';
import { request, copyText } from './api.js';
import { FORMATS, saveDrawing } from './drawing2d.js';
import { adoptBuilt, stereoText } from './smiles-build.js';
import { element as elementData } from './elements.js';

const NS = 'http://www.w3.org/2000/svg';
const ACCENT = '#3B82F6';
const LABEL_COLOR = { 7: '#2F50F8', 8: '#E01F1F', 9: '#1FA01F', 17: '#1FA01F', 35: '#A52A2A', 53: '#6A1B9A', 15: '#E07000', 16: '#B8A000', 5: '#D67F00', 1: '#555555', 14: '#7A6A50' };
const SYMBOLS = { 0: 'X', 1: 'H', 5: 'B', 6: 'C', 7: 'N', 8: 'O', 9: 'F', 14: 'Si', 15: 'P', 16: 'S', 17: 'Cl', 35: 'Br', 53: 'I' };
const ELEMENT_KEYS = { c: 6, n: 7, o: 8, s: 16, f: 9, p: 15, i: 53, h: 1, b: 35, l: 17 };   // b = Br, l = Cl (ChemDraw-like hotkeys)
const PALETTE_ELEMENTS = [6, 7, 8, 16, 9, 17, 35, 53, 15, 1];
const VALENCES = { 5: [3], 6: [4], 7: [3, 5], 8: [2], 15: [3, 5], 16: [2, 4, 6], 9: [1], 17: [1], 35: [1], 53: [1], 14: [4], 1: [1] };

const ICONS = {
  draw: '<path d="M4 20l4-1 11-11-3-3L5 16l-1 4z"/><path d="M14 6l3 3"/>',
  move: '<path d="M12 3v18M3 12h18M9 6l3-3 3 3M9 18l3 3 3-3M6 9l-3 3 3 3M18 9l3 3-3 3"/>',
  chain: '<path d="M3 16l4.5-6 4.5 6 4.5-6 4.5 6"/>',
  single: '<path d="M5 19L19 5"/>',
  double: '<path d="M4 16L16 4M8 20L20 8"/>',
  triple: '<path d="M3 14L14 3M6.5 17.5L17.5 6.5M10 21L21 10"/>',
  wedge: '<path d="M4 20L18 4.5 21 7.5z" fill="currentColor"/>',
  hash: '<path d="M6 18l1.2 1.2M8.6 15.2l2 2M11.2 12.4l2.8 2.8M13.8 9.6l3.6 3.6M16.4 6.8l4.4 4.4"/>',
  benzene: '<path d="M12 3l7.8 4.5v9L12 21l-7.8-4.5v-9z"/><circle cx="12" cy="12" r="4.4"/>',
  ring6: '<path d="M12 3l7.8 4.5v9L12 21l-7.8-4.5v-9z"/>',
  ring5: '<path d="M12 3.5l8.1 5.9-3.1 9.6H7l-3.1-9.6z"/>',
  ring4: '<rect x="5" y="5" width="14" height="14"/>',
  ring3: '<path d="M12 4.5l8 14H4z"/>',
  plus: '<circle cx="12" cy="12" r="8"/><path d="M12 8v8M8 12h8"/>',
  minus: '<circle cx="12" cy="12" r="8"/><path d="M8 12h8"/>',
  label: '<path d="M5 18L9.5 6 14 18M6.6 14h5.8"/><path d="M18.5 5v14M16.5 5h4M16.5 19h4"/>',
  erase: '<path d="M8.5 19.5h11"/><path d="M4.6 14.6l8.5-8.5a2 2 0 0 1 2.8 0l2.9 2.9a2 2 0 0 1 0 2.8l-7.6 7.7H8.5l-3.9-3.9a.7.7 0 0 1 0-1z"/>',
  undo: '<path d="M9 14L4 9l5-5"/><path d="M4 9h10.5a5.5 5.5 0 0 1 0 11H11"/>',
  redo: '<path d="M15 14l5-5-5-5"/><path d="M20 9H9.5a5.5 5.5 0 0 0 0 11H13"/>',
  clean: '<path d="M15 4V2M15 16v-2M8 9h2M20 9h2M17.8 11.8l1.4 1.4M17.8 6.2l1.4-1.4M12.2 6.2l-1.4-1.4"/><path d="M3 21l9-9"/>',
  clear: '<path d="M4 7h16M10 11v6M14 11v6M6 7l1 13h10l1-13M9 7V4h6v3"/>',
  fit: '<path d="M4 9V4h5M20 9V4h-5M4 15v5h5M20 15v5h-5"/>',
};
const icon = (k) => `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round">${ICONS[k]}</svg>`;

const TOOLS = [
  { id: 'draw', icon: 'draw', title: 'Draw (D): click to add a carbon, click an atom to grow a bond, drag between atoms to bond them, click a bond to cycle single → double → triple' },
  { id: 'move', icon: 'move', title: 'Move (M): drag an atom or a bond. With Shift, swing the whole branch around the atom it hangs from, keeping its bond lengths' },
  { id: 'chain', icon: 'chain', title: 'Chain: drag to draw a zig-zag carbon chain' },
  { sep: true },
  { id: 'bond1', icon: 'single', title: 'Single bond (1): click a bond to make it single, or grow from an atom' },
  { id: 'bond2', icon: 'double', title: 'Double bond (2): click a bond, or grow from an atom' },
  { id: 'bond3', icon: 'triple', title: 'Triple bond (3)' },
  { id: 'wedge', icon: 'wedge', title: 'Wedge (W): bond toward you. Click a bond (again to flip its direction) or grow from the stereocentre' },
  { id: 'hash', icon: 'hash', title: 'Hash (Q): bond away from you. Click a bond (again to flip its direction) or grow from the stereocentre' },
  { sep: true },
  { id: 'ring6a', icon: 'benzene', title: 'Benzene ring: click space, an atom (spiro) or a bond (fused)' },
  { id: 'ring6', icon: 'ring6', title: 'Cyclohexane ring' },
  { id: 'ring5', icon: 'ring5', title: 'Cyclopentane ring' },
  { id: 'ring4', icon: 'ring4', title: 'Cyclobutane ring' },
  { id: 'ring3', icon: 'ring3', title: 'Cyclopropane ring' },
  { sep: true },
  { id: 'plus', icon: 'plus', title: 'Positive charge: click an atom (+)' },
  { id: 'minus', icon: 'minus', title: 'Negative charge: click an atom (−)' },
  { id: 'label', icon: 'label', title: 'Label (T or Shift+L): click an atom and type any text, such as R1, Ar or X; an empty label removes it' },
  { id: 'erase', icon: 'erase', title: 'Erase (E): click an atom or bond (Delete removes the atom or bond under the pointer)' },
];

// ---------- geometry helpers ----------
const sub = (a, b) => [a[0] - b[0], a[1] - b[1]];
const add = (a, b) => [a[0] + b[0], a[1] + b[1]];
const mul = (a, s) => [a[0] * s, a[1] * s];
const len = (a) => Math.hypot(a[0], a[1]);
const dist = (a, b) => Math.hypot(a[0] - b[0], a[1] - b[1]);
const norm = (a) => { const l = len(a); return l > 1e-9 ? [a[0] / l, a[1] / l] : [1, 0]; };
const rot = (d, deg) => { const t = (deg * Math.PI) / 180; return [d[0] * Math.cos(t) - d[1] * Math.sin(t), d[0] * Math.sin(t) + d[1] * Math.cos(t)]; };

/** Directions for `count` new bonds at `p`, in the largest free angle (MolCore Depiction.freeDirections). */
function freeDirections(p, neighbours, count) {
  const angles = neighbours.map((q) => Math.atan2(q[1] - p[1], q[0] - p[0])).sort((a, b) => a - b);
  if (!angles.length) return Array.from({ length: count }, (_, k) => [Math.cos((k * 2 * Math.PI) / count), Math.sin((k * 2 * Math.PI) / count)]);
  if (angles.length === 1) {
    const back = angles[0] + Math.PI;
    const spread = count === 1 ? 0 : Math.min((2 * Math.PI) / 3, (2 * Math.PI) / (count + 1));
    return Array.from({ length: count }, (_, k) => { const a = back + (k - (count - 1) / 2) * spread; return [Math.cos(a), Math.sin(a)]; });
  }
  let bestStart = 0, bestGap = -1;
  angles.forEach((a, k) => { const b = k + 1 < angles.length ? angles[k + 1] : angles[0] + 2 * Math.PI; if (b - a > bestGap) { bestGap = b - a; bestStart = a; } });
  return Array.from({ length: count }, (_, k) => { const a = bestStart + (bestGap * (k + 1)) / (count + 1); return [Math.cos(a), Math.sin(a)]; });
}

// ---------- the model ----------
/** Sketch state: atoms {z, p:[x,y], q, label?: free text, was?: the element before it was labelled}, bonds {a, b, order, stereo: null|'wedge'|'hash'} (stereo narrow end = a). */
export class SketchModel {
  constructor() { this.atoms = []; this.bonds = []; this.undoStack = []; this.redoStack = []; }
  get isEmpty() { return !this.atoms.length; }
  state() { return JSON.stringify({ atoms: this.atoms, bonds: this.bonds }); }
  restore(s) { const o = JSON.parse(s); this.atoms = o.atoms; this.bonds = o.bonds; }
  snapshot() { this.undoStack.push(this.state()); if (this.undoStack.length > 200) this.undoStack.shift(); this.redoStack = []; }
  undo() { const s = this.undoStack.pop(); if (s == null) return false; this.redoStack.push(this.state()); this.restore(s); return true; }
  redo() { const s = this.redoStack.pop(); if (s == null) return false; this.undoStack.push(this.state()); this.restore(s); return true; }
  clear() { if (this.isEmpty) return; this.snapshot(); this.atoms = []; this.bonds = []; }

  addAtom(z, p) { this.atoms.push({ z, p: [p[0], p[1]], q: 0 }); return this.atoms.length - 1; }
  setElement(i, z) { const a = this.atoms[i]; a.z = z; delete a.label; delete a.was; delete a.isotope; }
  /** Free text on atom i makes it a generic atom (z 0); empty text gives the element back (X when there was none). */
  setLabel(i, text) {
    const a = this.atoms[i];
    if (!text) return this.setElement(i, a.was ?? a.z);
    if (a.z) a.was = a.z;
    a.z = 0; a.label = text; delete a.isotope;
  }
  bondIndex(a, b) { return this.bonds.findIndex((x) => (x.a === a && x.b === b) || (x.a === b && x.b === a)); }
  neighbours(i) { const out = []; for (const b of this.bonds) { if (b.a === i) out.push(b.b); else if (b.b === i) out.push(b.a); } return out; }
  hasMultiple(i) { return this.bonds.some((b) => (b.a === i || b.b === i) && b.order > 1); }
  addBond(a, b, order = 1, stereo = null) {
    if (a === b) return -1;
    const k = this.bondIndex(a, b);
    if (k >= 0) return k;
    this.bonds.push({ a, b, order, stereo }); return this.bonds.length - 1;
  }

  /** Implicit hydrogens (Depiction.implicitHydrogens: N+ and O+ gain a bond, anions lose one, carbocations lose one). */
  hydrogens(i) {
    const a = this.atoms[i];
    const vs = VALENCES[a.z]; if (!vs) return 0;
    let sum = 0; for (const b of this.bonds) if (b.a === i || b.b === i) sum += b.order;
    const shift = a.z === 6 || a.z === 14 ? -Math.abs(a.q) : a.z === 5 ? -a.q : a.q;
    for (const v of vs) { const eff = v + shift; if (eff >= sum) return Math.max(0, eff - sum); }
    return 0;
  }

  /** How many bonds atom i has beyond what its element and charge can take: {over, most, bonds}, or null without a limit
   *  (labels, metals). N and Cl, Br take more once they have a double bond (nitro and perchlorate drawn without charges). */
  excess(i) {
    const { z, q, label } = this.atoms[i];
    if (label || !VALENCES[z]) return null;
    let bonds = 0, n = 0, multiple = false;
    for (const b of this.bonds) {
      const other = b.a === i ? b.b : b.b === i ? b.a : -1;
      if (other < 0 || (this.atoms[other].z && !VALENCES[this.atoms[other].z])) continue;   // a metal: the bond costs nothing
      bonds += b.order; n += 1; multiple ||= b.order > 1;
    }
    const most = { 1: 1, 5: q < 0 ? 4 : 3, 6: q ? 3 : 4, 7: q > 0 ? 4 : q < 0 ? 2 : multiple && n <= 3 ? 5 : 3, 8: q > 0 ? 3 : q < 0 ? 1 : 2, 9: 1,
      14: q < 0 ? 6 : 4, 15: q > 0 ? 4 : q < 0 ? 6 : 5, 16: 6, 17: multiple ? 7 : 1, 35: multiple ? 7 : 1, 53: 7 }[z];
    return { over: Math.max(0, bonds - most), most, bonds };
  }
  /** Atoms on top of each other, and bonds of separate fragments that cross. */
  overlaps() {
    const part = this.atoms.map((_, i) => i);
    const root = (i) => { while (part[i] !== i) i = part[i]; return i; };
    for (const b of this.bonds) part[root(b.a)] = root(b.b);
    let count = 0;
    this.atoms.forEach((a, i) => { for (let j = 0; j < i; j++) if (dist(a.p, this.atoms[j].p) < 0.25) count++; });
    const side = (p, q, r) => (q[0] - p[0]) * (r[1] - p[1]) - (q[1] - p[1]) * (r[0] - p[0]);
    this.bonds.forEach((x, k) => {
      const a = this.atoms[x.a].p, b = this.atoms[x.b].p;
      for (let l = 0; l < k; l++) {
        const y = this.bonds[l]; if (root(x.a) === root(y.a)) continue;
        const c = this.atoms[y.a].p, d = this.atoms[y.b].p;
        if (side(a, b, c) * side(a, b, d) < 0 && side(c, d, a) * side(c, d, b) < 0) count++;
      }
    });
    return count;
  }
  /** Why the edit since the last snapshot can't stand, or null. What was already wrong before it (a loaded structure) may stay. */
  refusal() {
    const old = new SketchModel(); old.restore(this.undoStack.at(-1));
    for (let i = 0; i < this.atoms.length; i++) {
      const e = this.excess(i);
      if (!e?.over || e.over <= ((i < old.atoms.length && old.excess(i)?.over) || 0)) continue;
      const { z, q } = this.atoms[i], name = SYMBOLS[z] + (q ? (q > 0 ? '+' : '−') : '');
      const hint = !q && (z === 7 || z === 8) ? ' Give it a + charge first.' : !q && z === 5 ? ' Give it a − charge first.' : '';
      return `${name} can't take ${e.bonds} bonds (at most ${e.most}).${hint}`;
    }
    return this.overlaps() > old.overlaps() ? 'That would lie on top of another part of the drawing.' : null;
  }
  /** The next order of a bond: single, double, triple, single, leaving out a triple bond that has no room. (After a snapshot.) */
  cycle(b) { b.order = (b.order % 3) + 1; if (b.order === 3 && this.refusal()) b.order = 1; }

  atomNear(p, r = 0.28) {
    let best = -1, bd = r;
    this.atoms.forEach((a, i) => { const d = dist(p, a.p); if (d < bd) { bd = d; best = i; } });
    return best;
  }
  bondNear(p, r = 0.18) {
    let best = -1, bd = r;
    this.bonds.forEach((b, k) => {
      const a = this.atoms[b.a].p, c = this.atoms[b.b].p;
      const e = sub(c, a), l2 = e[0] * e[0] + e[1] * e[1]; if (l2 < 1e-9) return;
      const t = Math.max(0.1, Math.min(0.9, ((p[0] - a[0]) * e[0] + (p[1] - a[1]) * e[1]) / l2));
      const d = dist(p, add(a, mul(e, t))); if (d < bd) { bd = d; best = k; }
    });
    return best;
  }
  hit(p) { const a = this.atomNear(p); if (a >= 0) return { atom: a }; const b = this.bondNear(p); if (b >= 0) return { bond: b }; return null; }

  /** Where a new bond from atom i points: 120° zig-zag, away from crowding (SketchModel.growDirection). */
  growDirection(i) {
    const nb = this.neighbours(i), p = this.atoms[i].p;
    if (nb.length === 1) {
      const back = norm(sub(p, this.atoms[nb[0]].p));
      const c1 = rot(back, 60), c2 = rot(back, -60);
      const crowd = (d) => { const q = add(p, d); let s = 0; this.atoms.forEach((a, k) => { if (k !== i) s += 1 / Math.max((a.p[0] - q[0]) ** 2 + (a.p[1] - q[1]) ** 2, 0.05); }); return s; };
      return crowd(c1) <= crowd(c2) ? c1 : c2;
    }
    if (!nb.length) return [Math.cos(Math.PI / 6), Math.sin(Math.PI / 6)];
    return freeDirections(p, nb.map((j) => this.atoms[j].p), 1)[0];
  }

  /** New bond (with a new atom of element z, or onto an atom already there) from atom i. Returns the bond index. */
  grow(i, z, order = 1, stereo = null) {
    const q = add(this.atoms[i].p, this.growDirection(i));
    const j0 = this.atomNear(q, 0.3);
    const j = j0 >= 0 && j0 !== i ? j0 : this.addAtom(z, q);
    const k = this.bondIndex(i, j);
    if (k >= 0) return k;
    return this.addBond(i, j, order, stereo);
  }

  deleteAtom(i) {
    this.bonds = this.bonds.filter((b) => b.a !== i && b.b !== i).map((b) => ({ ...b, a: b.a > i ? b.a - 1 : b.a, b: b.b > i ? b.b - 1 : b.b }));
    this.atoms.splice(i, 1);
  }

  /** The branch that atom i belongs to: the smallest part with i in it that one bond outside rings cuts off, and the atom it hangs from. */
  branch(i) {
    let best = null;
    for (const b of this.bonds) for (const [start, pivot] of [[b.a, b.b], [b.b, b.a]]) {
      const ids = new Set([start]), stack = [start];
      while (stack.length) { const x = stack.pop(); for (const y of this.neighbours(x)) if (!(x === start && y === pivot) && !ids.has(y)) { ids.add(y); stack.push(y); } }
      if (ids.has(i) && !ids.has(pivot) && (!best || ids.size < best.ids.length)) best = { ids: [...ids], pivot };
    }
    return best;
  }
  /** Starts moving what is at p: an atom, a bond, or with `swing` a branch. Returns a function that takes the pointer's place, or null. */
  mover(p, swing) {
    const hit = this.hit(p); if (!hit) return null;
    const b = this.bonds[hit.bond];
    const arm = swing ? (b ? [b.a, b.b] : [hit.atom]).map((i) => this.branch(i)).filter(Boolean).sort((x, y) => x.ids.length - y.ids.length)[0] : null;
    const ids = arm ? arm.ids : b ? [b.a, b.b] : [hit.atom];
    const from = ids.map((i) => this.atoms[i].p), c = arm && this.atoms[arm.pivot].p;
    const angle = (q) => (Math.atan2(q[1] - c[1], q[0] - c[0]) * 180) / Math.PI;
    return (q) => ids.forEach((i, k) => { this.atoms[i].p = arm ? add(c, rot(sub(from[k], c), angle(q) - angle(p))) : add(from[k], sub(q, p)); });
  }

  /** Snapped end point of a drag from atom i toward p: 30° steps, one bond length, onto an atom nearby. */
  snapEnd(i, p) {
    const start = this.atoms[i].p;
    const d = sub(p, start); if (len(d) < 0.2) return null;
    const near = this.atomNear(p, 0.3);
    if (near >= 0 && near !== i) return { atom: near, p: this.atoms[near].p };
    const ang = Math.round(Math.atan2(d[1], d[0]) / (Math.PI / 6)) * (Math.PI / 6);
    const q = add(start, [Math.cos(ang), Math.sin(ang)]);
    const j = this.atomNear(q, 0.3);
    return j >= 0 && j !== i ? { atom: j, p: this.atoms[j].p } : { atom: -1, p: q };
  }

  // ----- rings -----
  ringPoints(n, c, start) {
    const R = 0.5 / Math.sin(Math.PI / n);
    return Array.from({ length: n }, (_, k) => add(c, mul([Math.cos(start + (k * 2 * Math.PI) / n), Math.sin(start + (k * 2 * Math.PI) / n)], R)));
  }
  /** Ring points for the ring tool at a hit (null: none, atom: spiro, bond: fused). */
  ringFor(n, hit, p) {
    if (!hit) return this.ringPoints(n, p, n % 2 === 0 ? Math.PI / 2 : Math.PI / 2);
    if (hit.atom != null) {
      const i = hit.atom, dir = this.growDirection(i), R = 0.5 / Math.sin(Math.PI / n);
      const c = add(this.atoms[i].p, mul(dir, R));
      return this.ringPoints(n, c, Math.atan2(this.atoms[i].p[1] - c[1], this.atoms[i].p[0] - c[0]));
    }
    const b = this.bonds[hit.bond], a = this.atoms[b.a].p, c = this.atoms[b.b].p;
    const mid = mul(add(a, c), 0.5), e = sub(c, a);
    let perp = norm([-e[1], e[0]]);
    let score = 0; for (const x of this.atoms) score += (x.p[0] - mid[0]) * perp[0] + (x.p[1] - mid[1]) * perp[1];
    // the side with fewer atoms; the pointer decides when it is clearly on one side
    const side = (p[0] - mid[0]) * perp[0] + (p[1] - mid[1]) * perp[1];
    if (Math.abs(side) > 0.08 ? side < 0 : score > 0) perp = mul(perp, -1);
    const apothem = 0.5 / Math.tan(Math.PI / n);
    const center = add(mid, mul(perp, apothem));
    let pts = this.ringPoints(n, center, Math.atan2(a[1] - center[1], a[0] - center[0]));
    if (dist(pts[1], c) > 0.2) pts = [pts[0], ...pts.slice(1).reverse()];
    return pts;
  }
  addRing(pts, aromatic) {
    const ids = pts.map((q) => { const j = this.atomNear(q, 0.25); return j >= 0 ? j : this.addAtom(6, q); });
    ids.forEach((a, k) => {
      const b = ids[(k + 1) % ids.length]; if (a === b) return;
      const want = aromatic && k % 2 === 0 ? 2 : 1;
      const e = this.bondIndex(a, b);
      if (e >= 0) { if (want === 2 && this.bonds[e].order === 1 && !this.hasMultiple(a) && !this.hasMultiple(b)) { this.bonds[e].order = 2; this.bonds[e].stereo = null; } }
      else this.addBond(a, b, want === 2 && !this.hasMultiple(a) && !this.hasMultiple(b) ? 2 : 1);
    });
  }

  chainPoints(a, p) {
    const s = this.atomNear(a); const start = s >= 0 ? this.atoms[s].p : a;
    const d = sub(p, start), l = len(d); if (l < 0.3) return [];
    const n = Math.max(1, Math.round(l / 0.866));
    // snap the chain direction to 30° steps
    const ang = Math.round(Math.atan2(d[1], d[0]) / (Math.PI / 6)) * (Math.PI / 6);
    const u = [Math.cos(ang), Math.sin(ang)], perp = [-u[1], u[0]];
    return Array.from({ length: n + 1 }, (_, k) => add(add(start, mul(u, k * 0.866)), mul(perp, k % 2 ? 0.5 : 0)));
  }
  commitChain(a, p) {
    const pts = this.chainPoints(a, p); if (pts.length < 2) return;
    this.snapshot();
    let prev = this.atomNear(a); if (prev < 0) prev = this.addAtom(6, pts[0]);
    for (const q of pts.slice(1)) { let j = this.atomNear(q, 0.25); if (j < 0) j = this.addAtom(6, q); if (j !== prev) this.addBond(prev, j); prev = j; }
  }

  /** Engine payload. */
  payload() {
    return {
      atoms: this.atoms.map((a) => ({ z: a.z, x: a.p[0], y: a.p[1], charge: a.q, label: a.label, isotope: a.isotope })),
      bonds: this.bonds.map((b) => ({ a: b.a, b: b.b, order: b.order, stereo: b.stereo || undefined })),
    };
  }

  /** From a drawing.depict result (px, y down) with atomZ/atomCharge/bondOrders/wedges. */
  loadDepiction(r) {
    if (!r || r.status !== 'ok' || !r.atomZ) return false;
    const s = r.bondLength || 30;
    const n = r.atomZ.length;
    let cx = 0, cy = 0; for (let i = 0; i < n; i++) { cx += r.atomX[i]; cy += r.atomY[i]; }
    cx /= n || 1; cy /= n || 1;
    this.snapshot();
    this.atoms = r.atomZ.map((z, i) => ({ z, p: [(r.atomX[i] - cx) / s, -(r.atomY[i] - cy) / s], q: r.atomCharge?.[i] || 0, ...(r.atomLabel?.[i] ? { label: r.atomLabel[i] } : {}), ...(r.atomIsotope?.[i] ? { isotope: r.atomIsotope[i] } : {}) }));
    this.bonds = [];
    const wedges = new Map((r.wedges || []).map(([k, from, kind]) => [k, { from, kind }]));
    for (let k = 0; k + 1 < r.bondAtoms.length; k += 2) {
      let a = r.bondAtoms[k], b = r.bondAtoms[k + 1];
      let order = r.bondOrders?.[k / 2] || 1;
      if (order === 4) order = 1;   // aromatic bonds come Kekulé-drawn as 1/2 already; 4 should not happen
      const w = wedges.get(k / 2);
      let stereo = null;
      if (w) { if (w.from === b) [a, b] = [b, a]; stereo = w.kind === 1 ? 'wedge' : 'hash'; }
      this.bonds.push({ a, b, order, stereo });
    }
    return true;
  }
}

// ---------- the editor ----------
let open = null;

/** Opens the editor; `opts.smiles` starts from a SMILES, `opts.fromStructure` from the active structure's drawing. */
export function openSketchEditor(app, opts = {}) {
  if (open) { open.close(); }
  const model = app.sketchModel || (app.sketchModel = new SketchModel());
  let tool = app.sketchTool || 'draw';
  let element = 6;
  let scale = 40;            // px per bond length
  let origin = [0, 0];       // model point at the canvas centre
  let hover = null, ghost = null, drag = null, pan = null;
  let liveSeq = 0, liveTimer = null, live = null;
  let lastKeyUndo = 0;   // Ctrl+Z handled here: the menu's edit.undo right after it is ignored
  const W = 820, H = 470;

  const svg = document.createElementNS(NS, 'svg');
  svg.setAttribute('class', 'sk-canvas'); svg.setAttribute('width', W); svg.setAttribute('height', H); svg.setAttribute('viewBox', `0 0 ${W} ${H}`);
  svg.setAttribute('tabindex', '0');
  const hint = h('div.sk-hint', {}, 'Click to place a carbon, click an atom to grow a chain, drag between atoms to bond them. Pick a ring, a bond or an element above; wedge and hash bonds set the stereochemistry.');
  const startBtn = h('button.btn.small', { onclick: () => loadStructure() }, 'Start from the 3D structure');
  const hintWrap = h('div.sk-hint-wrap', {}, hint, startBtn);
  const stage = h('div.sk-stage', {}, svg, hintWrap);
  const smilesText = h('span.sk-smiles.selectable.mono');
  const infoText = h('span.sk-info');
  const copyBtn = h('button.icon-btn', { title: 'Copy SMILES', innerHTML: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"><rect x="8" y="8" width="12" height="12" rx="2"/><path d="M16 8V5a1 1 0 0 0-1-1H5a1 1 0 0 0-1 1v10a1 1 0 0 0 1 1h3"/></svg>', onclick: () => { if (live?.smiles) { copyText(live.smiles); app.status('SMILES copied'); } } });

  // toolbar
  const toolBtns = new Map();
  const toolRow = h('div.sk-tools');
  for (const t of TOOLS) {
    if (t.sep) { toolRow.append(h('span.sk-sep')); continue; }
    const b = h('button.sk-tool', { title: t.title, innerHTML: icon(t.icon), 'aria-label': t.title.split(':')[0], onclick: () => setTool(t.id) });
    toolBtns.set(t.id, b); toolRow.append(b);
  }
  const elBtns = new Map();
  const elRow = h('div.sk-elements');
  for (const z of PALETTE_ELEMENTS) {
    const b = h('button.sk-el', { title: `${SYMBOLS[z]}: click an atom to change it, or click space to place one${z === 6 ? '' : ` (key ${Object.entries(ELEMENT_KEYS).find(([, v]) => v === z)?.[0]?.toUpperCase() || ''} over an atom)`}`, onclick: () => { element = z; setTool('element'); } }, SYMBOLS[z]);
    b.style.setProperty('--el', z === 6 ? '#8a8e98' : (LABEL_COLOR[z] || '#8a8e98'));   // element colour underline
    elBtns.set(z, b); elRow.append(b);
  }
  const undoBtn = h('button.icon-btn', { title: 'Undo (Ctrl+Z)', innerHTML: icon('undo'), onclick: () => { if (model.undo()) changed(); } });
  const redoBtn = h('button.icon-btn', { title: 'Redo (Ctrl+Y)', innerHTML: icon('redo'), onclick: () => { if (model.redo()) changed(); } });
  const cleanBtn = h('button.icon-btn', { title: 'Clean up the layout (tidy angles and spacing)', innerHTML: icon('clean'), onclick: () => cleanUp() });
  const fitBtn = h('button.icon-btn', { title: 'Fit the drawing in the window', innerHTML: icon('fit'), onclick: () => { fit(); render(); } });
  const clearBtn = h('button.icon-btn', { title: 'Clear the sketch', innerHTML: icon('clear'), onclick: () => { model.clear(); changed(); } });
  elRow.append(h('span.grow'), undoBtn, redoBtn, cleanBtn, fitBtn, clearBtn);

  const loadBtn = h('button.btn', { title: 'Replace the sketch with the 2D drawing of the 3D structure', onclick: () => loadStructure() }, 'Load structure');
  const renderBtns = {
    replace: h('button.btn.primary', { title: 'Build a 3D structure from the drawing (hydrogens added, UFF clean-up, stereo kept) and show it in the 3D view', onclick: () => render3D('replace') }, 'Render 3D'),
    new: h('button.btn', { title: 'Build it in 3D as a new document', onclick: () => render3D('new') }, 'New document'),
    layer: h('button.btn', { title: 'Build it in 3D and overlay it on the structure', onclick: () => render3D('layer') }, 'Add as layer'),
  };
  const saveBtns = Object.entries(FORMATS).map(([format, f]) => h('button.btn', { title: `Save the drawing as ${f.name}…`, onclick: () => saveDrawing(app, 'sketch', { sketch: model.payload(), format }) }, f.ext.toUpperCase() + '…'));
  const body = h('div.sk', {}, toolRow, elRow, stage, h('div.sk-status', {}, smilesText, copyBtn, h('span.grow'), infoText));
  const m = modal('2D Editor', body, {
    width: W + 34, cls: 'sk-modal',
    footer: [loadBtn, ...saveBtns, h('span.grow'), renderBtns.layer, renderBtns.new, renderBtns.replace],
    onClose: () => { open = null; app.sketchEditor = null; app.sketchTool = tool; document.removeEventListener('keydown', onKey, true); },
  });
  open = m;

  // ---------- coordinates ----------
  const toView = (p) => [W / 2 + (p[0] - origin[0]) * scale, H / 2 - (p[1] - origin[1]) * scale];
  const toModel = (e) => {
    const r = svg.getBoundingClientRect();
    const x = ((e.clientX - r.left) * W) / r.width, y = ((e.clientY - r.top) * H) / r.height;
    return [origin[0] + (x - W / 2) / scale, origin[1] - (y - H / 2) / scale];
  };
  function fit() {
    if (model.isEmpty) { origin = [0, 0]; scale = 40; return; }
    let lo = [Infinity, Infinity], hi = [-Infinity, -Infinity];
    for (const a of model.atoms) { lo = [Math.min(lo[0], a.p[0]), Math.min(lo[1], a.p[1])]; hi = [Math.max(hi[0], a.p[0]), Math.max(hi[1], a.p[1])]; }
    origin = mul(add(lo, hi), 0.5);
    scale = Math.max(14, Math.min(40, (W - 80) / Math.max(1, hi[0] - lo[0]), (H - 70) / Math.max(1, hi[1] - lo[1])));
  }
  /** Keep new drawings on screen: re-fit only when atoms leave the visible area. */
  function ensureVisible() {
    for (const a of model.atoms) { const v = toView(a.p); if (v[0] < 16 || v[0] > W - 16 || v[1] < 16 || v[1] > H - 16) { fit(); return; } }
  }

  // ---------- drawing ----------
  const el = (tag, attrs, parent) => { const e = document.createElementNS(NS, tag); for (const [k, v] of Object.entries(attrs)) e.setAttribute(k, v); if (parent) parent.append(e); return e; };
  function labelled(i) {
    const a = model.atoms[i];
    return !!a.label || a.z !== 6 || a.q !== 0 || !model.neighbours(i).length;
  }
  const measure = document.createElement('canvas').getContext('2d');
  /** Free-text label: runs away from the bonds with its first (or last) character on the atom, as in the 2D drawing
   *  (StructureDrawing.labelExtent). x0/x1: its extent from the atom in px. */
  function textBox(i, fs) {
    const text = model.atoms[i].label, nb = model.neighbours(i);
    const left = nb.length > 0 && nb.reduce((s, j) => s + model.atoms[j].p[0] - model.atoms[i].p[0], 0) > 0.25 * nb.length;
    measure.font = `${fs}px Arial, Helvetica, sans-serif`;
    const w = measure.measureText(text).width, ch = [...text], end = measure.measureText(left ? ch[ch.length - 1] : ch[0]).width / 2;
    return left ? { left, x0: end - w, x1: end } : { left, x0: -end, x1: w - end };
  }
  /** Bond length (model units) hidden by the label of atom i toward u. */
  function hidden(i, u, L, fs) {
    if (!model.atoms[i].label) return 0.3;
    const { x0, x1 } = textBox(i, fs), pad = 0.08;
    const tx = Math.abs(u[0]) < 1e-6 ? Infinity : ((u[0] > 0 ? x1 : -x0) / scale + pad) / Math.abs(u[0]);
    const ty = Math.abs(u[1]) < 1e-6 ? Infinity : ((fs * 0.4) / scale + pad) / Math.abs(u[1]);
    return Math.min(tx, ty, L * 0.7);
  }
  function labelText(i) {
    const a = model.atoms[i], hcount = a.z === 1 || a.label ? 0 : model.hydrogens(i);
    const sym = SYMBOLS[a.z] || elementData(a.z).symbol;   // (loaded structures hold any element)
    const nb = model.neighbours(i);
    // H on the left when the bonds point right (HO–, H2N–)
    let left = false;
    if (hcount && nb.length) { let sx = 0; for (const j of nb) sx += model.atoms[j].p[0] - a.p[0]; left = sx > 0.3 && nb.length === 1; }
    const hs = hcount ? 'H' + (hcount > 1 ? hcount : '') : '';
    return { sym, hs, left, charge: a.q ? (Math.abs(a.q) > 1 ? Math.abs(a.q) : '') + (a.q > 0 ? '+' : '−') : '' };
  }
  function render() {
    while (svg.firstChild) svg.removeChild(svg.firstChild);
    el('rect', { x: 0, y: 0, width: W, height: H, fill: '#ffffff' }, svg);
    const under = el('g', {}, svg);
    const lw = Math.max(1.2, scale * 0.045), fs = Math.max(10, scale * 0.42);
    const bondsG = el('g', { stroke: '#111', 'stroke-width': lw, 'stroke-linecap': 'round' }, svg);
    const labelsG = el('g', { 'font-family': 'Arial, Helvetica, sans-serif', 'font-size': fs, 'text-anchor': 'middle', 'dominant-baseline': 'central' }, svg);
    const over = el('g', {}, svg);
    // hover highlight
    if (hover?.atom != null && model.atoms[hover.atom]) {
      const c = toView(model.atoms[hover.atom].p);
      el('circle', { cx: c[0], cy: c[1], r: scale * 0.3, fill: ACCENT, 'fill-opacity': 0.22, stroke: ACCENT, 'stroke-opacity': 0.5 }, under);
    } else if (hover?.bond != null && model.bonds[hover.bond]) {
      const b = model.bonds[hover.bond], p = toView(model.atoms[b.a].p), q = toView(model.atoms[b.b].p);
      el('line', { x1: p[0], y1: p[1], x2: q[0], y2: q[1], stroke: ACCENT, 'stroke-opacity': 0.3, 'stroke-width': scale * 0.24, 'stroke-linecap': 'round' }, under);
    }
    const lab = model.atoms.map((_, i) => labelled(i));
    const centroidOf = (ids) => { let s = [0, 0]; for (const j of ids) s = add(s, model.atoms[j].p); return ids.length ? mul(s, 1 / ids.length) : null; };
    model.bonds.forEach((b) => {
      const A = model.atoms[b.a].p, B = model.atoms[b.b].p;
      const e = sub(B, A), L = len(e); if (L < 1e-6) return;
      const u = mul(e, 1 / L), nrm = [-u[1], u[0]];
      // shorten at labelled atoms
      const ta = lab[b.a] ? hidden(b.a, u, L, fs) : 0, tb = lab[b.b] ? hidden(b.b, mul(u, -1), L, fs) : 0;
      const a = add(A, mul(u, ta)), c = sub(B, mul(u, tb));
      const line = (p, q, extra = {}) => { const v1 = toView(p), v2 = toView(q); el('line', { x1: v1[0], y1: v1[1], x2: v2[0], y2: v2[1], ...extra }, bondsG); };
      if (b.order === 1 && b.stereo) {
        const n = add(A, mul(u, ta)), wide = c, hw = 0.13;
        if (b.stereo === 'wedge') {
          const p1 = toView(add(wide, mul(nrm, hw))), p2 = toView(sub(wide, mul(nrm, hw))), p0 = toView(n);
          el('polygon', { points: `${p0[0]},${p0[1]} ${p1[0]},${p1[1]} ${p2[0]},${p2[1]}`, fill: '#111', stroke: 'none' }, bondsG);
        } else {
          const dir = sub(wide, n);
          for (let k = 1; k <= 6; k++) { const t = k / 6.5; const ctr = add(n, mul(dir, t)), hh = mul(nrm, hw * t); line(add(ctr, hh), sub(ctr, hh), { 'stroke-width': lw * 0.8 }); }
        }
        return;
      }
      if (b.order === 1) { line(a, c); return; }
      if (b.order === 3) { const o = mul(nrm, 0.13); line(a, c); line(add(a, o), add(c, o)); line(sub(a, o), sub(c, o)); return; }
      // double: offset toward the side with more substituents (ring centre); symmetric when terminal or labelled
      const others = [...model.neighbours(b.a).filter((j) => j !== b.b), ...model.neighbours(b.b).filter((j) => j !== b.a)];
      const cen = centroidOf(others);
      const sideVal = cen ? (cen[0] - A[0]) * nrm[0] + (cen[1] - A[1]) * nrm[1] : 0;
      const terminal = model.neighbours(b.a).length === 1 || model.neighbours(b.b).length === 1;
      if (!cen || Math.abs(sideVal) < 0.05 || (terminal && (lab[b.a] || lab[b.b]) && others.length < 2)) {
        const o = mul(nrm, 0.08); line(add(a, o), add(c, o)); line(sub(a, o), sub(c, o));
      } else {
        const s = sideVal > 0 ? 1 : -1, o = mul(nrm, 0.17 * s);
        line(a, c);
        const inset = 0.13;
        line(add(add(A, mul(u, Math.max(ta, inset))), o), add(sub(B, mul(u, Math.max(tb, inset))), o));
      }
    });
    // labels
    model.atoms.forEach((a, i) => {
      if (!lab[i]) return;
      const v = toView(a.p);
      const { sym, hs, left, charge } = labelText(i);
      const color = LABEL_COLOR[a.z] || '#111';
      if (a.label) {
        const { left, x0, x1 } = textBox(i, fs);
        el('text', { x: v[0] + (left ? x1 : x0), y: v[1], fill: color, 'text-anchor': left ? 'end' : 'start' }, labelsG).textContent = a.label;
        if (charge) el('text', { x: v[0] + x1 + fs * 0.25, y: v[1] - fs * 0.5, fill: color, 'font-size': fs * 0.72 }, labelsG).textContent = charge;
        return;
      }
      const t = el('text', { x: v[0], y: v[1], fill: color }, labelsG);
      t.textContent = sym;
      if (hs) {
        const w = fs * (sym.length > 1 ? 0.62 : 0.42) + fs * 0.36;
        const ht = el('text', { x: v[0] + (left ? -w : w) + (left && hs.length > 1 ? -fs * 0.2 : 0), y: v[1], fill: color }, labelsG);
        ht.textContent = 'H';
        if (hs.length > 1) { const sub2 = el('text', { x: v[0] + (left ? -w + fs * 0.32 - fs * 0.2 : w + fs * 0.52), y: v[1] + fs * 0.3, fill: color, 'font-size': fs * 0.7 }, labelsG); sub2.textContent = hs.slice(1); }
      }
      if (charge) { const ct = el('text', { x: v[0] + fs * 0.55, y: v[1] - fs * 0.5, fill: color, 'font-size': fs * 0.72 }, labelsG); ct.textContent = charge; }
    });
    // previews
    if (ghost?.ring) {
      const pts = ghost.ring.map(toView);
      el('polygon', { points: pts.map((p) => p.join(',')).join(' '), fill: ACCENT, 'fill-opacity': 0.08, stroke: ACCENT, 'stroke-opacity': 0.7, 'stroke-width': 1.4, 'stroke-dasharray': '4 3' }, over);
    }
    if (ghost?.chain?.length) {
      const pts = ghost.chain.map(toView);
      el('polyline', { points: pts.map((p) => p.join(',')).join(' '), fill: 'none', stroke: ACCENT, 'stroke-width': 1.6, 'stroke-dasharray': '4 3' }, over);
      const lastP = pts[pts.length - 1];
      const tl = el('text', { x: lastP[0] + 8, y: lastP[1] - 8, fill: ACCENT, 'font-size': 12, 'font-family': 'Arial, Helvetica, sans-serif' }, over);
      tl.textContent = String(ghost.chain.length - (model.atomNear(ghost.chain[0]) >= 0 ? 1 : 0));
    }
    if (ghost?.bond) {
      const p = toView(ghost.bond[0]), q = toView(ghost.bond[1]);
      el('line', { x1: p[0], y1: p[1], x2: q[0], y2: q[1], stroke: ACCENT, 'stroke-width': 1.6, 'stroke-dasharray': '4 3' }, over);
      if (ghost.newAtom) el('circle', { cx: q[0], cy: q[1], r: 4, fill: ACCENT, 'fill-opacity': 0.6 }, over);
    }
    hintWrap.hidden = !model.isEmpty;
    startBtn.hidden = !app.active?.molecule.atoms.length;
    undoBtn.disabled = !model.undoStack.length; redoBtn.disabled = !model.redoStack.length;
    for (const b of [cleanBtn, fitBtn, clearBtn, ...saveBtns]) b.disabled = model.isEmpty;
    for (const b of Object.values(renderBtns)) b.disabled = model.isEmpty;
    renderBtns.layer.disabled = model.isEmpty || !app.active?.molecule.atoms.length;
    loadBtn.disabled = !app.active?.molecule.atoms.length;
  }

  function setTool(t) {
    tool = t;
    for (const [id, b] of toolBtns) b.classList.toggle('on', id === t);
    for (const [z, b] of elBtns) b.classList.toggle('on', t === 'element' && z === element);
    ghost = null; render();
  }

  /** Text field over atom i: Enter or clicking away sets the label, Escape leaves it. */
  function editLabel(i) {
    const a = model.atoms[i], v = toView(a.p), old = a.label || '';
    const input = h('input.sk-label-input', { type: 'text', maxLength: Math.max(8, old.length), spellcheck: false, value: old, placeholder: 'R1', 'aria-label': 'Atom label' });
    input.style.left = `${(v[0] / W) * 100}%`; input.style.top = `${(v[1] / H) * 100}%`;
    let done = false;
    const finish = (save) => {
      if (done) return;
      done = true;
      const text = input.value.trim();
      input.remove();
      if (save && text !== old && model.atoms[i] === a) { model.snapshot(); model.setLabel(i, text); edited(); }
    };
    input.addEventListener('keydown', (e) => {
      if (e.key !== 'Enter' && e.key !== 'Escape') return;
      e.preventDefault(); e.stopPropagation();   // Escape would close the editor
      finish(e.key === 'Enter'); svg.focus();
    });
    input.addEventListener('blur', () => finish(true));
    stage.append(input);
    input.focus(); input.select();
  }

  // ---------- live SMILES ----------
  function changed({ refit = false } = {}) {
    if (refit) fit(); else ensureVisible();
    hover = null; ghost = null;
    render();
    clearTimeout(liveTimer);
    liveTimer = setTimeout(updateLive, 120);
  }
  /** After an edit by hand: taken back, with the reason, when an atom would get too many bonds or fragments would overlap. */
  function edited() {
    const why = model.refusal();
    if (why) { model.restore(model.undoStack.pop()); toast(why, { kind: 'warn' }); }
    changed();
  }
  async function updateLive() {
    const my = ++liveSeq;
    if (model.isEmpty) { live = null; smilesText.textContent = '—'; infoText.textContent = ''; return; }
    try {
      const r = await request('structure.fromSketch', model.payload());
      if (my !== liveSeq) return;
      live = r;
      smilesText.textContent = r.smiles; smilesText.title = r.smiles;
      const st = stereoText(r.stereo);
      infoText.textContent = `${r.formula}${st ? ' · ' + st : ''}`;
    } catch (e) { if (my === liveSeq) { live = null; smilesText.textContent = '—'; infoText.textContent = e.message; } }
  }

  async function cleanUp() {
    if (model.isEmpty) return;
    try {
      const sent = JSON.stringify(model.payload());
      const r = await request('structure.fromSketch', { ...JSON.parse(sent), layout: true });
      if (!r.points || JSON.stringify(model.payload()) !== sent) return;   // drawn on meanwhile: other atoms
      model.snapshot();
      r.points.forEach((p, i) => { if (model.atoms[i]) model.atoms[i].p = [p[0], p[1]]; });
      changed({ refit: true });
    } catch (e) { toast(`Clean-up failed: ${e.message}`, { kind: 'warn' }); }
  }

  async function loadStructure() {
    const d = app.active; if (!d || !d.molecule.atoms.length) return;
    try {
      const sel = [...(d.selection || [])].sort((a, b) => a - b);
      const r = await request('drawing.depict', { docId: d.docId, selection: sel });
      if (r.status !== 'ok') { toast(r.message || 'Nothing to draw', { kind: 'warn' }); return; }
      if (!model.loadDepiction(r)) return;
      changed({ refit: true });
      if (r.subset && r.subset !== 'all') toast(`${r.message || 'Only a part of the structure was loaded.'} Render 3D ▸ Replace would put this part in place of the whole structure; use a new document or a layer to keep it.`, { kind: 'warn', timeout: 10000 });
    } catch (e) { toast(`Could not load the structure: ${e.message}`, { kind: 'warn' }); }
  }

  async function loadSMILES(smi) {
    try {
      const r = await request('drawing.depict', { smiles: smi });
      if (r.status !== 'ok') { toast(r.message || 'Not a valid SMILES', { kind: 'warn' }); return false; }
      model.loadDepiction(r); changed({ refit: true }); return true;
    } catch (e) { toast(e.message, { kind: 'warn' }); return false; }
  }

  async function render3D(target) {
    if (model.isEmpty) return;
    const d = app.active;
    if (target !== 'new' && !d) target = 'new';
    if (target === 'layer' && !d?.molecule.atoms.length) target = 'replace';
    const r = await app.runCancellable('structure.fromSketch', { ...model.payload(), build: true, target, docId: target === 'new' ? undefined : d.docId, name: live?.smiles || undefined }, 'Building the 3D structure…');
    if (!r) return;
    await adoptBuilt(app, r, d, r.smiles);
    const st = stereoText(r.stereo);
    app.status(`Rendered ${r.formula} in 3D (${r.atomCount} atoms, UFF geometry${st ? ', ' + st : ''})`);
    if (target === 'replace') m.close();
  }

  // ---------- pointer ----------
  const ringSize = () => ({ ring6a: 6, ring6: 6, ring5: 5, ring4: 4, ring3: 3 }[tool]);
  const bondOrderOfTool = () => ({ bond1: 1, bond2: 2, bond3: 3 }[tool] || 1);
  const stereoOfTool = () => (tool === 'wedge' ? 'wedge' : tool === 'hash' ? 'hash' : null);
  const newElement = () => (tool === 'element' ? element : 6);

  function click(p) {
    const hit = model.hit(p);
    const rs = ringSize();
    if (rs) { model.snapshot(); model.addRing(model.ringFor(rs, hit, p), tool === 'ring6a' && (hit?.atom == null || !model.neighbours(hit.atom).length)); return edited(); }
    switch (tool) {
      case 'draw': case 'chain':
        model.snapshot();
        if (!hit) model.addAtom(element === 6 || tool === 'chain' ? 6 : element, p);
        else if (hit.atom != null) model.grow(hit.atom, 6);
        else { const b = model.bonds[hit.bond]; model.cycle(b); b.stereo = null; }
        return edited();
      case 'element':
        if (hit?.bond != null) return;
        model.snapshot();
        if (!hit) model.addAtom(element, p);
        else if (model.atoms[hit.atom].z === element && !model.atoms[hit.atom].label) model.grow(hit.atom, element);
        else model.setElement(hit.atom, element);
        return edited();
      case 'bond1': case 'bond2': case 'bond3': {
        const o = bondOrderOfTool();
        model.snapshot();
        if (!hit) { const a = model.addAtom(6, p); model.grow(a, 6, o); }
        else if (hit.atom != null) model.grow(hit.atom, 6, o);
        else { const b = model.bonds[hit.bond]; b.order = b.order === o && o !== 1 ? 1 : o; b.stereo = null; }
        return edited();
      }
      case 'wedge': case 'hash': {
        const st = stereoOfTool();
        model.snapshot();
        if (!hit) { const a = model.addAtom(6, p); model.grow(a, 6, 1, st); }
        else if (hit.atom != null) model.grow(hit.atom, 6, 1, st);
        else {
          const b = model.bonds[hit.bond];
          if (b.stereo === st) { [b.a, b.b] = [b.b, b.a]; }          // same kind again: flip the narrow end
          else {
            // narrow end at the atom with more neighbours (the likely stereocentre)
            if (model.neighbours(b.b).length > model.neighbours(b.a).length) [b.a, b.b] = [b.b, b.a];
            b.order = 1; b.stereo = st;
          }
        }
        return edited();
      }
      case 'plus': case 'minus':
        if (hit?.atom == null) return;
        model.snapshot(); model.atoms[hit.atom].q += tool === 'plus' ? 1 : -1;
        return edited();
      case 'label':
        if (hit?.atom != null) editLabel(hit.atom);
        return;
      case 'erase':
        if (!hit) return;
        model.snapshot();
        if (hit.atom != null) model.deleteAtom(hit.atom); else model.bonds.splice(hit.bond, 1);
        return changed();
      default:
    }
  }

  function dragEnd(a, b, swing = false) {
    if (tool === 'move') { const move = model.mover(a, swing); if (move) { model.snapshot(); move(b); edited(); } return; }
    if (tool === 'chain') { if (model.chainPoints(a, b).length < 2) return changed(); model.commitChain(a, b); return edited(); }
    if (ringSize() || ['plus', 'minus', 'erase', 'label'].includes(tool)) return click(a);
    const order = bondOrderOfTool(), st = stereoOfTool();
    const z = newElement();
    const start = model.atomNear(a);
    model.snapshot();
    const i = start >= 0 ? start : model.addAtom(z, a);
    const end = model.snapEnd(i, b);
    if (!end) { if (start < 0) model.undo(); return changed(); }
    let j = end.atom;
    if (j < 0) j = model.addAtom(z, end.p);
    const k = model.bondIndex(i, j);
    if (k >= 0) { const bd = model.bonds[k]; if (st) { bd.order = 1; bd.stereo = st; if (bd.a !== i) [bd.a, bd.b] = [bd.b, bd.a]; } else if (order === 1) model.cycle(bd); else bd.order = order; }
    else model.addBond(i, j, st ? 1 : order, st);
    edited();
  }

  function updateGhost(p) {
    const rs = ringSize();
    if (rs && !drag) { ghost = { ring: model.ringFor(rs, model.hit(p), p) }; return; }
    if (drag && tool === 'chain') { ghost = { chain: model.chainPoints(drag.start, p) }; return; }
    if (drag && drag.moved && !ringSize() && !['plus', 'minus', 'erase', 'label', 'move'].includes(tool)) {
      const s = model.atomNear(drag.start);
      const from = s >= 0 ? model.atoms[s].p : drag.start;
      if (s >= 0) { const e = model.snapEnd(s, p); ghost = e ? { bond: [from, e.p], newAtom: e.atom < 0 } : null; }
      else {
        const d = sub(p, from); const ang = Math.round(Math.atan2(d[1], d[0]) / (Math.PI / 6)) * (Math.PI / 6);
        const near = model.atomNear(p, 0.3);
        ghost = { bond: [from, near >= 0 ? model.atoms[near].p : add(from, [Math.cos(ang), Math.sin(ang)])], newAtom: near < 0 };
      }
      return;
    }
    ghost = null;
  }

  svg.addEventListener('pointerdown', (e) => {
    svg.focus();
    if (e.button === 2 || e.button === 1) { pan = { x: e.clientX, y: e.clientY, origin: [...origin] }; svg.setPointerCapture(e.pointerId); e.preventDefault(); return; }
    if (e.button !== 0) return;
    drag = { start: toModel(e), x: e.clientX, y: e.clientY, moved: false };
    svg.setPointerCapture(e.pointerId);
  });
  svg.addEventListener('pointermove', (e) => {
    if (pan) {
      const r = svg.getBoundingClientRect(), k = W / r.width;
      origin = [pan.origin[0] - ((e.clientX - pan.x) * k) / scale, pan.origin[1] + ((e.clientY - pan.y) * k) / scale];
      render(); return;
    }
    const p = toModel(e);
    if (drag && Math.hypot(e.clientX - drag.x, e.clientY - drag.y) > 5) drag.moved = true;
    if (drag?.moved && tool === 'move') {
      if (drag.move === undefined) { drag.move = model.mover(drag.start, e.shiftKey); if (drag.move) model.snapshot(); }
      drag.move?.(p);
    }
    const hv = drag ? null : model.hit(p);
    hover = hv;
    updateGhost(p);
    svg.style.cursor = tool === 'erase' ? (hv ? 'pointer' : 'default') : tool === 'move' ? (hv || drag?.move ? 'move' : 'default') : 'crosshair';
    render();
  });
  svg.addEventListener('pointerup', (e) => {
    if (pan) { pan = null; return; }
    if (!drag) return;
    const d = drag; drag = null; ghost = null;
    const p = toModel(e);
    if (!d.moved) click(d.start); else if (tool !== 'move') dragEnd(d.start, p); else if (d.move) edited();
    hover = model.hit(p); updateGhost(p); render();
  });
  svg.addEventListener('pointerleave', () => { if (!drag) { hover = null; ghost = null; render(); } });
  svg.addEventListener('contextmenu', (e) => e.preventDefault());
  svg.addEventListener('wheel', (e) => {
    e.preventDefault();
    const before = toModel(e);
    scale = Math.max(12, Math.min(110, scale * (e.deltaY < 0 ? 1.12 : 1 / 1.12)));
    const after = toModel(e);
    origin = add(origin, sub(before, after));
    render();
  }, { passive: false });

  // ---------- keys ----------
  function onKey(e) {
    if (!document.body.contains(svg)) return;
    const t = e.target;
    if (t && (t.tagName === 'INPUT' || t.tagName === 'TEXTAREA')) return;
    const k = e.key.toLowerCase();
    if (e.ctrlKey && !e.altKey && (k === 'z' || k === 'y')) {
      e.preventDefault(); e.stopPropagation();
      lastKeyUndo = performance.now();
      if (k === 'y' || e.shiftKey) { if (model.redo()) changed(); } else if (model.undo()) changed();
      return;
    }
    if (e.ctrlKey || e.altKey || e.metaKey) return;
    if ((k === 'delete' || k === 'backspace') && hover) {
      e.preventDefault(); e.stopPropagation();
      model.snapshot(); if (hover.atom != null) model.deleteAtom(hover.atom); else model.bonds.splice(hover.bond, 1);
      return changed();
    }
    // over an atom: element keys change it (ChemDraw-like); + / - charges
    if (hover?.atom != null && ELEMENT_KEYS[k] && !e.shiftKey) {
      e.preventDefault(); e.stopPropagation();
      model.snapshot(); model.setElement(hover.atom, ELEMENT_KEYS[k]); return edited();
    }
    if (hover?.atom != null && (k === '+' || k === '-' || k === '=')) {
      e.preventDefault(); e.stopPropagation();
      model.snapshot(); model.atoms[hover.atom].q += k === '-' ? -1 : 1; return edited();
    }
    // T or Shift+L (L alone is chlorine): label the atom under the pointer, or pick the Label tool
    if (k === 't' ? !e.shiftKey : k === 'l' && e.shiftKey) {
      e.preventDefault(); e.stopPropagation();
      if (hover?.atom != null) editLabel(hover.atom); else setTool('label');
      return;
    }
    const toolKeys = { d: 'draw', m: 'move', '1': 'bond1', '2': 'bond2', '3': 'bond3', w: 'wedge', q: 'hash', e: 'erase' };
    if (toolKeys[k] && !e.shiftKey) { e.preventDefault(); e.stopPropagation(); setTool(toolKeys[k]); }
  }
  document.addEventListener('keydown', onKey, true);

  app.sketchEditor = {
    model, close: () => m.close(), setTool, setElement: (z) => { element = z; setTool('element'); }, loadSMILES, loadStructure, render3D, cleanUp,
    undo: () => { if (model.undo()) changed(); }, redo: () => { if (model.redo()) changed(); },
    /** Edit ▸ Undo / Redo while the editor is open (commands.js). */
    menuUndo: (redo) => { if (performance.now() - lastKeyUndo < 400) return; if (redo ? model.redo() : model.undo()) changed(); },
    /** Smoke test: click / drag in model coordinates. */
    click: (p) => click(p), drag: (a, b, swing) => dragEnd(a, b, swing), hoverAt: (p) => { hover = model.hit(p); updateGhost(p); render(); },
    live: () => live, refresh: () => updateLive(),
  };
  setTool(tool);
  fit();
  changed({ refit: true });
  if (opts.smiles) loadSMILES(opts.smiles);
  else if (opts.fromStructure && model.isEmpty) loadStructure();
  setTimeout(() => svg.focus(), 0);
  return m;
}

/**
 * Smoke test (VIBEVIEW_SMOKE_SKETCH): steps joined by ";": "smiles:<SMILES>", "structure", "tool:<id>",
 * "click:x,y", "drag:x1,y1,x2,y2", "swing:x1,y1,x2,y2" (Shift+drag with the Move tool), "hover:x,y", "element:<Z>", "label:x,y,text" (through the text field), "redo", "render:<replace|new|layer>", "clean", "undo".
 */
export async function smokeSketch(app, spec, log) {
  const wait = (ms) => new Promise((r) => setTimeout(r, ms));
  openSketchEditor(app);
  await wait(200);
  const ed = app.sketchEditor;
  let ok = !!ed;
  for (const step of String(spec).split(';').map((s) => s.trim()).filter(Boolean)) {
    const [cmd, arg = ''] = step.split(/:(.*)/s);
    const nums = arg.split(',').map(Number);
    if (cmd === 'smiles') ok = (await ed.loadSMILES(arg)) && ok;
    else if (cmd === 'structure') await ed.loadStructure();
    else if (cmd === 'tool') ed.setTool(arg);
    else if (cmd === 'element') ed.setElement(Number(arg));
    else if (cmd === 'click') ed.click([nums[0], nums[1]]);
    else if (cmd === 'drag') ed.drag([nums[0], nums[1]], [nums[2], nums[3]]);
    else if (cmd === 'swing') { ed.setTool('move'); ed.drag([nums[0], nums[1]], [nums[2], nums[3]], true); }
    else if (cmd === 'hover') ed.hoverAt([nums[0], nums[1]]);
    else if (cmd === 'clean') await ed.cleanUp();
    else if (cmd === 'undo') ed.undo();
    else if (cmd === 'redo') ed.redo();
    else if (cmd === 'label') {
      ed.setTool('label'); ed.click([nums[0], nums[1]]);
      const input = document.querySelector('.sk-label-input');
      if (input) { input.value = arg.split(',').slice(2).join(','); input.dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter', bubbles: true })); }
      ok = ok && !!input;
    }
    else if (cmd === 'render') { await ed.render3D(arg || 'replace'); await wait(300); }
    await wait(150);
    await ed.refresh?.();
    const l = ed.live?.();
    log(`sketch ${step}: atoms=${ed.model.atoms.length} bonds=${ed.model.bonds.length} labels=${ed.model.atoms.map((a) => a.label).filter(Boolean).join('|') || '-'} smiles=${l?.smiles || '-'} ${l ? stereoText(l.stereo) : ''}`);
  }
  return { ok };
}
