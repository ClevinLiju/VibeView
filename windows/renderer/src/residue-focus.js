// Residue focus and residue names for proteins (port of macOS 0.5.2 MolRender/ResidueFocus.swift and the
// ViewportBridge click handling).
//
// Hover an atom of a protein file: the tooltip names its residue ("GLU 43 · A", "Water · HOH 301 · A") with the atom
// name. In cartoon style a click on a water, ligand, residue or the ribbon focuses that residue: the camera flies in,
// the residue and every residue with a heavy atom within FOCUS_RADIUS Å of it are drawn as ball and stick (a focused
// water shows only the residues it touches, and waters only show when they touch the centre), everything else fades
// toward the background, and polar contacts (N/O/S pairs 2.5–3.5 Å between the centre and its surroundings) are drawn
// as dashed lines with their distances. Esc, a click on empty space or the pill's ✕ leaves the focus and flies back.
// Console: `focus <atom | residue>` / `focus off`.
//
// Residue identity comes from the engine's analysis.secondaryStructure "groups" (Methods+ResidueGroups.swift: PDB
// records, else the residues perceived from the bond graph); atoms without a residue fall back to their bonded
// fragment, so focus also works on any molecule from the console.
import * as THREE from 'three';
import { h, $ } from './dom.js';
import { element } from './elements.js';
import { dashedMaterial } from './interactions.js';

/** macOS makeFocus(atom:radius:) default. */
export const FOCUS_RADIUS = 4.0;
const POLAR = new Set([7, 8, 16]);
const CONTACT_MIN = 2.5, CONTACT_MAX = 3.5;
const CONTACT_RADIUS = 0.06, DASH_PERIOD = 0.25; // macOS: radius 0.07, period max(3.6 r, 0.05)
const DIM = 0.6; // fraction of the way to the background colour for everything outside the focus
const FLY_MS = 450;
const esc = (s) => String(s).replace(/[&<>"]/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' }[c]));

const T = { M: new THREE.Matrix4(), q: new THREE.Quaternion(), s: new THREE.Vector3(), up: new THREE.Vector3(0, 1, 0), u: new THREE.Vector3(), a: new THREE.Vector3(), mid: new THREE.Vector3() };

/**
 * Focus computation, independent of the viewport (also used by the smoke check).
 * `atoms[i]` {z}, `P[i]` {x, y, z}, `info` = {groupAtoms(i) → atom list, isWater(i), skip(i)}.
 * Returns {center, shown: Set, contacts: [{a, b, d}]}.
 */
export function computeFocus(i, atoms, P, info, radius = FOCUS_RADIUS, centerIsWater = false) {
  const center = info.groupAtoms(i);
  const centerSet = new Set(center);
  const heavyCenter = center.filter((c) => atoms[c].z !== 1);
  const shown = new Set(center), contacts = [], seen = new Set();
  // Bounding box of the centre, grown by the radius: atoms outside it cannot be near.
  const lo = [Infinity, Infinity, Infinity], hi = [-Infinity, -Infinity, -Infinity];
  for (const c of heavyCenter) {
    const p = P[c];
    lo[0] = Math.min(lo[0], p.x); lo[1] = Math.min(lo[1], p.y); lo[2] = Math.min(lo[2], p.z);
    hi[0] = Math.max(hi[0], p.x); hi[1] = Math.max(hi[1], p.y); hi[2] = Math.max(hi[2], p.z);
  }
  const r2 = radius * radius;
  for (let j = 0; j < atoms.length; j++) {
    if (centerSet.has(j) || atoms[j].z === 1 || info.skip(j)) continue;
    const pj = P[j];
    if (pj.x < lo[0] - radius || pj.x > hi[0] + radius || pj.y < lo[1] - radius || pj.y > hi[1] + radius || pj.z < lo[2] - radius || pj.z > hi[2] + radius) continue;
    let near = false, inContact = false;
    for (const c of heavyCenter) {
      const pc = P[c];
      const d2 = (pj.x - pc.x) ** 2 + (pj.y - pc.y) ** 2 + (pj.z - pc.z) ** 2;
      if (d2 < r2) near = true;
      if (POLAR.has(atoms[j].z) && POLAR.has(atoms[c].z)) {
        const d = Math.sqrt(d2);
        if (d >= CONTACT_MIN && d <= CONTACT_MAX) { contacts.push({ a: c, b: j, d }); inContact = true; }
      }
    }
    if (!near || shown.has(j)) continue;
    // A focused water shows only the residues it touches; otherwise residues within the radius, and waters only
    // when in contact.
    if ((centerIsWater || info.isWater(j)) && !inContact) continue;
    const res = info.groupAtoms(j);
    const rep = Math.min(...res);
    if (!seen.has(rep)) { seen.add(rep); for (const k of res) shown.add(k); }
  }
  // Contacts to atoms that are not shown (a water outside the contact rule cannot happen; skipped atoms are never
  // contacts) stay; drop any whose partner ended up hidden anyway.
  return { center, shown, contacts: contacts.filter((c) => shown.has(c.b)) };
}

/** Viewport part: residue identity, the focus state, dimming and the dashed contacts (built in molGroup). */
export class ResidueFocus {
  constructor(vp) {
    this.vp = vp;
    this.state = null; // {tag, center, shown, contacts}
    this.savedCamera = null; // camera before the first focus (restored when leaving)
    this.onChange = null;
    this.cacheFor = null; this.adj = null; this.byGroup = null;
    this.mesh = null; this.group = null;
    this.geo = new THREE.CylinderGeometry(1, 1, 1, 8, 1, true);
    this.mat = dashedMaterial(new THREE.Color().setRGB(0.45, 0.72, 1.0, THREE.SRGBColorSpace));
    this.fly = null;
    (vp.overlayDrawers ||= []).push((ctx) => this.drawLabels(ctx));
  }

  active() { return !!this.state; }

  // ---------- residue identity ----------
  groups() {
    const d = this.vp.cartoon?.data, n = this.vp.molecule?.atoms.length;
    return d?.groups && d.atomCount === n && d.groups.atomGroup?.length === n ? d.groups : null;
  }

  /** Per-molecule caches: adjacency and atoms per residue group (hydrogens without a record join their heavy atom). */
  caches() {
    const mol = this.vp.molecule, g = this.groups();
    if (this.cacheFor === mol && this.cacheGroups === g) return;
    this.cacheFor = mol; this.cacheGroups = g;
    const n = mol?.atoms.length || 0;
    this.adj = Array.from({ length: n }, () => []);
    for (const b of mol?.bonds || []) if (b.a < n && b.b < n) { this.adj[b.a].push(b.b); this.adj[b.b].push(b.a); }
    this.atomGroup = null; this.byGroup = null;
    if (!g) return;
    const ag = Int32Array.from(g.atomGroup);
    for (let i = 0; i < n; i++) {
      if (ag[i] >= 0 || mol.atoms[i].z !== 1) continue;
      const k = this.adj[i].find((j) => g.atomGroup[j] >= 0);
      if (k != null) ag[i] = g.atomGroup[k];
    }
    this.atomGroup = ag;
    this.byGroup = new Map();
    for (let i = 0; i < n; i++) { const k = ag[i]; if (k < 0) continue; let l = this.byGroup.get(k); if (!l) this.byGroup.set(k, (l = [])); l.push(i); }
  }

  /** Residue identity of atom i: {name, chain, seq, iCode, atomName, isWater, label} or null. */
  tag(i) {
    const g = this.groups();
    if (!g || i == null || i < 0) return null;
    this.caches();
    const k = this.atomGroup[i];
    if (k == null || k < 0) return null;
    const name = g.name[k], chain = g.chain[k] || '', seq = g.seq[k], iCode = (g.iCode?.[k] || '').trim();
    const isWater = !!g.water?.[k];
    return { group: k, name, chain, seq, iCode, isWater, atomName: this.vp.molecule.atoms[i].label || '',
      label: `${name} ${seq}${iCode}${chain ? ` · ${chain}` : ''}` };
  }

  residueAtoms(i) {
    this.caches();
    const k = this.atomGroup?.[i];
    if (k != null && k >= 0) return this.byGroup.get(k) || [i];
    // Bonded fragment.
    const seen = new Set([i]), stack = [i];
    while (stack.length) { const a = stack.pop(); for (const b of this.adj[a] || []) if (!seen.has(b)) { seen.add(b); stack.push(b); } }
    return [...seen].sort((a, b) => a - b);
  }

  isWater(i) {
    const c = this.vp.cartoon;
    if (c?.ready?.() && c.covered?.[i] === 2) return true;
    return !!this.tag(i)?.isWater;
  }

  // ---------- focus ----------
  /** Focus on the residue containing atom i. Returns the state (null when there is nothing to focus). */
  focusAtom(i, { animate = true } = {}) {
    const vp = this.vp, mol = vp.molecule;
    if (!mol || !(i >= 0 && i < mol.atoms.length)) return null;
    const tag = this.tag(i) || { name: element(mol.atoms[i].z).symbol || mol.atoms[i].symbol, chain: '', seq: i + 1, iCode: '', isWater: false, atomName: '', label: `${mol.atoms[i].symbol}${i + 1}` };
    const cov = vp.cartoon?.ready?.() ? vp.cartoon.covered : null;
    const f = computeFocus(i, mol.atoms, vp.positions, {
      groupAtoms: (j) => this.residueAtoms(j),
      isWater: (j) => this.isWater(j),
      skip: (j) => vp.hidden.has(j) || (cov ? cov[j] === 3 : false), // chains outside the shown assembly
    }, FOCUS_RADIUS, tag.isWater || this.isWater(i));
    if (!this.state && !this.savedCamera) this.savedCamera = { target: vp.target.clone(), distance: vp.distance };
    this.state = { tag, ...f };
    vp.rebuild();
    // Fly in: centre on the residue, radius enough for the neighbours (4–14 Å).
    const c = new THREE.Vector3();
    for (const k of f.center) c.add(vp.positions[k]);
    c.divideScalar(Math.max(1, f.center.length));
    let r = 4;
    for (const k of f.shown) r = Math.max(r, vp.positions[k].distanceTo(c) + 1.2);
    this.flyTo(c, this.distanceFor(Math.min(r, 14)), animate);
    this.onChange?.(this.state);
    return this.state;
  }

  /** Leave the focus; `restore` flies back to the view before it. */
  clear({ restore = true, animate = true } = {}) {
    if (!this.state) return false;
    this.state = null;
    this.vp.rebuild();
    const s = this.savedCamera; this.savedCamera = null;
    if (restore && s) this.flyTo(s.target, s.distance, animate);
    this.onChange?.(null);
    return true;
  }

  /** Viewport.setMolecule: a new molecule (edit, document switch) ends the focus without moving the camera. */
  moleculeChanged() {
    this.fly?.stop(); this.fly = null;
    if (this.state) { this.state = null; this.savedCamera = null; this.onChange?.(null); }
  }

  /** Camera distance that shows a sphere of radius r with the view's real aspect ratio (as Viewport.fit). */
  distanceFor(r) {
    const vp = this.vp;
    const fov = THREE.MathUtils.degToRad(vp.persp.fov);
    const aspect = vp.width / Math.max(1, vp.height);
    const half = Math.min(fov / 2, Math.atan(Math.tan(fov / 2) * aspect));
    return (r / Math.sin(half)) * 1.08;
  }

  flyTo(target, distance, animate) {
    const vp = this.vp;
    vp.cancelMotion();
    this.fly?.stop();
    if (!animate) { vp.target.copy(target); vp.distance = distance; vp.updateCamera(); vp.dirty = true; return; }
    const t0 = performance.now(), from = vp.target.clone(), d0 = vp.distance, to = target.clone();
    const stop = vp.onFrame((now) => {
      const u = Math.min(1, (now - t0) / FLY_MS), e = u * u * (3 - 2 * u);
      vp.target.lerpVectors(from, to, e);
      vp.distance = d0 * Math.pow(distance / d0, e);
      vp.updateCamera(); vp.dirty = true;
      if (u >= 1) { stop(); this.fly = null; }
    });
    this.fly = { stop };
  }

  /** Cartoon.hides: atoms the focus draws explicitly (heavy atoms; hydrogens too when shown, never water H). */
  reveals(i) {
    const s = this.state;
    if (!s || !s.shown.has(i)) return false;
    if (this.vp.molecule.atoms[i].z !== 1) return true;
    return !!this.vp.options.showHydrogens && !this.isWater(i);
  }

  /** Fades toward the background in sRGB (a linear-space lerp toward a dark background barely darkens). */
  dimColor(c) {
    const a = c.getRGB({}, THREE.SRGBColorSpace), b = this.vp.backgroundColor().getRGB({}, THREE.SRGBColorSpace);
    return new THREE.Color().setRGB(a.r + (b.r - a.r) * DIM, a.g + (b.g - a.g) * DIM, a.b + (b.b - a.b) * DIM, THREE.SRGBColorSpace);
  }

  /** Viewport.atomColors: everything outside the focus fades toward the background. */
  dimColors(colors) {
    const s = this.state;
    if (!s) return;
    for (let i = 0; i < colors.length; i++) if (colors[i] && !s.shown.has(i)) colors[i] = this.dimColor(colors[i]);
  }

  /** CartoonGeometry: residues of the focus keep their colour, the rest fade. */
  cartoonDim(data) {
    const s = this.state;
    if (!s || !data) return null;
    return {
      keep: (r) => s.shown.has(data.ca[r]) || s.shown.has(data.n[r]) || s.shown.has(data.c[r]),
      dim: (c) => this.dimColor(c),
    };
  }

  // ---------- dashed contacts ----------
  build(group) {
    this.group = group; this.mesh = null;
    const list = this.state?.contacts || [];
    if (!list.length) return;
    this.dash = new THREE.InstancedBufferAttribute(new Float32Array(list.length), 1);
    this.geo.dispose();   // frees the old dashCount buffer; the rest is uploaded again
    this.geo.setAttribute('dashCount', this.dash);
    this.mesh = new THREE.InstancedMesh(this.geo, this.mat, list.length);
    this.mesh.frustumCulled = false;
    this.mesh.renderOrder = 1;
    group.add(this.mesh);
  }

  sync() {
    const vp = this.vp, list = this.state?.contacts;
    if (!this.mesh || !list) return;
    const P = vp.positions, atoms = vp.molecule.atoms, { M, q, s, up, u, a, mid } = T;
    let k = 0;
    for (const c of list) {
      const p = P[c.a], e = P[c.b];
      if (!p || !e) continue;
      const ra = vp.atomRadius(atoms[c.a].z) * 0.9, rb = vp.atomRadius(atoms[c.b].z) * 0.9;
      u.subVectors(e, p); const len = u.length();
      if (len <= ra + rb + 0.1) continue;
      u.divideScalar(len);
      a.copy(p).addScaledVector(u, ra);
      const l = len - ra - rb;
      mid.copy(a).addScaledVector(u, l / 2);
      q.setFromUnitVectors(up, u); s.set(CONTACT_RADIUS, l, CONTACT_RADIUS);
      M.compose(mid, q, s); this.mesh.setMatrixAt(k, M);
      this.dash.setX(k, Math.max(3, Math.round(l / DASH_PERIOD)));
      k++;
    }
    this.mesh.count = k;
    this.mesh.instanceMatrix.needsUpdate = true;
    this.dash.needsUpdate = true;
  }

  /** Distance labels at the contact midpoints (2D overlay). */
  drawLabels(ctx) {
    const vp = this.vp, list = this.state?.contacts;
    if (!list?.length) return;
    const dark = vp.foreground() === '#f2f2f2';
    ctx.font = '600 11px "Segoe UI", system-ui, sans-serif';
    ctx.textAlign = 'center'; ctx.textBaseline = 'middle';
    const m = new THREE.Vector3(), placed = [];
    for (const c of list) {
      const p = vp.positions[c.a], e = vp.positions[c.b];
      if (!p || !e) continue;
      const s = vp.project(m.addVectors(p, e).multiplyScalar(0.5));
      if (!(s.z < 1)) continue;
      const t = `${c.d.toFixed(2)} Å`, w = ctx.measureText(t).width;
      // Contacts sharing an atom put their labels close together: nudge a label up or down when it would overlap.
      const hit = (y) => placed.some((r) => Math.abs(r.x - s.x) < (r.w + w) / 2 + 8 && Math.abs(r.y - y) < 16);
      const y = [0, -17, 17, -34, 34].map((dy) => s.y + dy).find((yy) => !hit(yy)) ?? s.y;
      placed.push({ x: s.x, y, w });
      ctx.fillStyle = dark ? 'rgba(20,22,26,0.78)' : 'rgba(255,255,255,0.85)';
      ctx.beginPath(); ctx.roundRect(s.x - w / 2 - 4, y - 8, w + 8, 16, 4); ctx.fill();
      ctx.fillStyle = dark ? '#8cc4ff' : '#1f6fd1';
      ctx.fillText(t, s.x, y);
    }
  }
}

// ---------- console ----------

/**
 * Atom for a `focus` argument list: "12" or "C12" (atom, as on macOS), "#12"/"atom 12", or a residue:
 * "LYS 48 A", "LYS48", "A:48", "48:A", "HOH 301", "residue 48", "48 A", and for RNA "G 5 A", "G5". Returns an atom index
 * or an error string.
 */
export function resolveFocusSpec(args, mol, groups) {
  const n = mol.atoms.length;
  const atomNo = (k) => (Number.isInteger(k) && k >= 1 && k <= n ? k - 1 : `no atom ${k} (1–${n})`);
  if (args[0]?.toLowerCase() === 'atom' && args.length === 2) return atomNo(Number(args[1]));
  if (args.length === 1) {
    const a = args[0];
    if (/^#?\d+$/.test(a)) return atomNo(Number(a.replace('#', '')));
    const m = /^([A-Za-z]{1,2})(\d+)$/.exec(a);
    if (m && mol.atoms[Number(m[2]) - 1]?.symbol?.toLowerCase() === m[1].toLowerCase()) return Number(m[2]) - 1;
  }
  if (!groups) return 'no residues in this structure (give an atom number)';
  const isNumber = (x) => /^-?\d+[A-Za-z]?$/.test(x);
  const words = [];   // name and chain, in the order given
  let seq = null;
  for (const w of args.filter((x) => !/^res(idue)?$/i.test(x))) {
    const parts = w.split(':').filter(Boolean), colon = parts.length > 1;
    parts.forEach((x, k) => {
      const chainNumber = colon && k === 0 && parts.every(isNumber) && groups.chain.includes(x);   // "1:48" in a file with a chain 1
      if (seq == null && isNumber(x) && !chainNumber) seq = x; else words.push({ x, chainFirst: colon || seq != null });
    });
  }
  // Name and number in one word ("LYS48", "JZ4167", "G5"): three-character names first (the PDB convention).
  const cut = (w) => [3, 2, 4, 1].map((L) => [w.slice(0, L), w.slice(L)]).find(([a, b]) => /^[A-Za-z][A-Za-z0-9]*$/.test(a) && (a.length >= 3 || /^[A-Za-z]+$/.test(a)) && isNumber(b));
  const joined = seq != null && words.length === 1 ? cut(words[0].x) : null;   // "LYS48 1": 1 can be a chain as well
  if (seq == null) for (const w of words) { const c = cut(w.x); if (c) { [w.x, seq] = c; break; } }
  if (seq == null) return 'give a residue number (e.g. focus LYS 48 A, focus HOH 301, focus A:48)';
  if (words.length > 2) return `cannot read "${words[2].x}"`;
  // One letter can be a name (RNA's A, C, G and U) or a chain: both readings are tried, the likelier one first.
  const [p, q] = words;
  const readings = !p ? [{}] : q ? [{ name: p.x, chain: q.x }, { name: q.x, chain: p.x }]
    : p.chainFirst ? [{ chain: p.x }, { name: p.x }] : [{ name: p.x }, { chain: p.x }];
  if (joined) readings.push({ name: joined[0], chain: seq, number: joined[1] });
  const same = (a, b) => (a || '').toUpperCase() === b.toUpperCase();
  const find = ({ name, chain, number = seq }, exact) => {
    const num = parseInt(number, 10), ic = /[A-Za-z]$/.test(number) ? number.slice(-1) : '';
    return groups.name.findIndex((nm, k) => groups.seq[k] === num && (!ic || same(groups.iCode?.[k], ic))
      && (!name || same(nm, name)) && (!chain || (exact ? groups.chain[k] === chain : same(groups.chain[k], chain))));
  };
  let hit = -1;
  for (const r of readings) for (const exact of [true, false]) if (hit < 0) hit = find(r, exact);   // (chains a and A are two)
  if (hit < 0) return `no residue ${args.join(' ')}`;
  let first = -1;
  for (let i = 0; i < n; i++) if (groups.atomGroup[i] === hit) { if (first < 0) first = i; if (mol.atoms[i].z !== 1) return i; }
  return first >= 0 ? first : `residue ${seq} has no atoms`;
}

/** Text of the focus pill and the console reply (macOS focusLabel). */
export function focusLabel(s) {
  return (s.tag.isWater ? 'Water · ' : '') + s.tag.label + (s.contacts.length ? ` · ${s.contacts.length} contact${s.contacts.length === 1 ? '' : 's'}` : '');
}

// ---------- app wiring ----------

/** Pill, click/hover/Esc handling and the `focus` console command. */
export function installResidueFocus(app) {
  const vp = app.viewport, rf = vp.residueFocus;
  const text = h('span.rf-text');
  const pill = h('div.focus-pill', { hidden: true },
    h('span.rf-icon', { innerHTML: '<svg viewBox="0 0 16 16" width="13" height="13"><circle cx="8" cy="8" r="5" fill="none" stroke="currentColor" stroke-width="1.4"/><circle cx="8" cy="8" r="1.6" fill="currentColor"/><path d="M8 0.8v2.6M8 12.6v2.6M0.8 8h2.6M12.6 8h2.6" stroke="currentColor" stroke-width="1.4"/></svg>' }),
    text,
    h('button.icon-btn.rf-close', { title: 'Leave focus (Esc, or click empty space)', innerHTML: '&#x2715;', onclick: () => rf.clear() }));
  $('#viewport-wrap').append(pill);
  rf.onChange = (s) => {
    pill.hidden = !s;
    if (s) text.textContent = focusLabel(s);
  };
  const focus = (i) => {
    const s = rf.focusAtom(i);
    if (s) app.setSelection(s.center.filter((k) => vp.molecule.atoms[k].z !== 1)); // the focused residue highlighted
    return s;
  };

  app.focusResidue = focus;   // sequence-viewer.js, ligand-diagram.js

  // A click on the ribbon between atoms: the residue whose CA is nearest on screen (within 22 px, front-most).
  const ribbonResidue = (x, y) => {
    const d = vp.cartoon?.data;
    if (!vp.cartoon?.ready?.() || !d) return null;
    let best = null;
    for (const ca of vp.cartoon.caIndex) {
      const s = vp.project(vp.positions[ca]);
      if (!(s.z < 1)) continue;
      const dd = Math.hypot(s.x - x, s.y - y);
      if (dd >= 22) continue;
      if (!best || s.z < best.z - 0.002 || (Math.abs(s.z - best.z) <= 0.002 && dd < best.d)) best = { ca, d: dd, z: s.z };
    }
    return best?.ca ?? null;
  };

  // Plain clicks with the Select tool in cartoon style focus (after the normal selection handling).
  const onClick = app.onClick.bind(app);
  app.onClick = async (x, y, e, pick) => {
    await onClick(x, y, e, pick);
    if (app.tool !== 'select' || vp.options.style !== 'cartoon' || e.shiftKey || e.ctrlKey || e.altKey || app.modify?.active) return;
    if (pick?.kind === 'atom') focus(pick.index);
    else if (!pick) { const ca = ribbonResidue(x, y); if (ca != null) focus(ca); else rf.clear(); }
  };

  // Esc leaves the focus first (then deselects as usual).
  const viewportKey = app.viewportKey.bind(app);
  app.viewportKey = (e) => {
    if (e.key === 'Escape' && !e.ctrlKey && rf.active() && !app.modify?.active) rf.clear();
    return viewportKey(e);
  };

  // Hover: name the residue ("GLU 43 · A" with the atom name, "Water" with the residue).
  const updateHover = app.updateHover.bind(app);
  app.updateHover = (x, y) => {
    updateHover(x, y);
    const hv = vp.hover, tip = $('#tooltip');
    if (hv?.kind !== 'atom' || tip.hidden) return;
    const t = rf.tag(hv.index);
    if (!t) return;
    const a = vp.molecule.atoms[hv.index], el = element(a.z).name;
    const title = t.isWater ? 'Water' : t.label;
    const sub = t.isWater ? t.label : (t.atomName ? `${t.atomName} · ${el}` : el);
    tip.innerHTML = `<b>${esc(title)}</b> <span class="dim">${esc(sub)} · ${a.symbol}${hv.index + 1}</span>`;
    tip.style.left = Math.min(x + 16, vp.width - tip.offsetWidth - 8) + 'px';
    tip.style.top = Math.max(8, y - tip.offsetHeight - 10) + 'px';
  };

  // Console: `focus <atom | residue>` / `focus off` (front-end command, chained with other intercepts).
  const prev = app.consoleIntercept;
  app.consoleIntercept = async (line, print) => {
    const words = line.trim().split(/\s+/);
    if (words[0]?.toLowerCase() !== 'focus' || line.includes(';')) return prev ? prev(line, print) : false;
    const args = words.slice(1);
    if (!app.active || !vp.molecule?.atoms.length) { print('No structure.', 'error'); return true; }
    if (!args.length) { print('usage: focus <atom> | focus <residue, e.g. LYS 48 A, HOH 301, A:48> | focus off', 'error'); return true; }
    if (args[0].toLowerCase() === 'off') { rf.clear(); print('focus cleared', 'success'); return true; }
    // Residue data arrives shortly after a protein is opened.
    for (let k = 0; k < 40 && !rf.groups() && vp.molecule.atoms.length >= 7 && vp.molecule.atoms.some((a) => a.z === 7); k++) await new Promise((r) => setTimeout(r, 100));
    const i = resolveFocusSpec(args, vp.molecule, rf.groups());
    if (typeof i === 'string') { print(i, 'error'); return true; }
    const s = focus(i);
    if (!s) { print(`nothing to focus at atom ${i + 1}`, 'error'); return true; }
    print(focusLabel(s), 'success');
    return true;
  };
}

/** Smoke check (VIBEVIEW_SMOKE_FOCUS): "<residue spec>" focuses through the console, "click" clicks the ribbon at
 *  the first CA on screen, "hover" names the residue under the first CA. Logs what is shown. */
export async function smokeFocus(app, spec, log) {
  const vp = app.viewport, rf = vp.residueFocus;
  // "dialog:<command>" just opens a dialog for the screenshot (e.g. dialog:calc.xtb, the xtb Output section).
  if (spec.startsWith('dialog:')) { app.command(spec.slice(7)); await new Promise((r) => setTimeout(r, 400)); return { ok: !!document.querySelector('.xtb-output') || spec !== 'dialog:calc.xtb' }; }
  for (let k = 0; k < 60 && !rf.groups(); k++) await new Promise((r) => setTimeout(r, 100));
  const atoms = vp.molecule?.atoms || [];
  const cov = vp.cartoon?.ready?.() ? vp.cartoon.covered : null;
  const waters = cov ? atoms.filter((a, i) => cov[i] === 2 && a.z === 8 && vp.atomVisible(i)).length : 0;
  log(`focus smoke: groups ${rf.groups()?.name.length ?? 0}, visible water O ${waters}, style ${vp.options.style}`);
  let ok = !!rf.groups();
  if (spec === 'hover' || spec === 'click') {
    const ca = [...(vp.cartoon?.caIndex || [])].find((i) => { const s = vp.project(vp.positions[i]); return s.z < 1 && s.x > 40 && s.y > 40 && s.x < vp.width - 40 && s.y < vp.height - 40; });
    if (ca == null) { log('focus smoke: no CA on screen'); return { ok: false }; }
    const s = vp.project(vp.positions[ca]);
    if (spec === 'hover') {
      app.updateHover(s.x, s.y);
      const tip = $('#tooltip');
      log(`focus smoke hover: ${tip.textContent}`);
      return { ok: ok && !tip.hidden && /\d/.test(tip.textContent) };
    }
    await app.onClick(s.x, s.y, { shiftKey: false, ctrlKey: false, altKey: false }, vp.pick(s.x, s.y));
  } else {
    await app.consoleRun(`focus ${spec}`);
  }
  await new Promise((r) => setTimeout(r, FLY_MS + 150));
  const st = rf.state;
  if (!st) { log('focus smoke: no focus'); return { ok: false }; }
  const revealed = [...st.shown].filter((i) => vp.atomVisible(i)).length;
  log(`focus smoke: ${focusLabel(st)}; centre ${st.center.length} atoms, shown ${st.shown.size} (${revealed} drawn), contacts ${st.contacts.map((c) => `${c.a + 1}-${c.b + 1} ${c.d.toFixed(2)}`).join(', ')}`);
  const far = atoms.findIndex((_, i) => !st.shown.has(i) && vp.atomVisible(i));
  if (far >= 0) log(`focus smoke: colour outside ${vp.colors[far].getHexString()} (atom ${far + 1}), cartoon dim ${!!rf.cartoonDim(vp.cartoon.data)}, bg ${vp.backgroundColor().getHexString()}`);
  ok = ok && st.shown.size > st.center.length && revealed > 0 && st.contacts.every((c) => c.d >= CONTACT_MIN && c.d <= CONTACT_MAX);
  return { ok };
}
