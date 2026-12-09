// Symmetry elements in 3D (port of macOS MolRender/SymmetryLayer.swift + the InspectorView symmetry list):
// rotation axes as rods through the centre with their order label, improper axes as dashed rods with a small
// disc, mirror planes as translucent discs with a crisp rim, the inversion centre as a sphere. The elements come
// from the engine (analysis.symmetryElements), refined to the atoms by least squares so they sit right on nearly
// symmetric structures. The inspector shows them as a checklist under the point group; the console `symmetry
// show|hide` command drives the same state (app 'symmetry-command' event).
import * as THREE from 'three';
import { h, clear, select } from './dom.js';
import { request } from './api.js';

// macOS SymmetryOverlay colours (sRGB): axisColor, planeColor, improperColor, inversionColor.
export const SYMMETRY_COLORS = {
  rotation: '#fa9e2e', reflection: '#549efa', improper: '#bf73f2', inversion: '#f2598c',
};
// Darker text for labels on light backgrounds (the bright colours above are too pale on #EDEFF4).
const LABEL_ON_LIGHT = { rotation: '#b45f00', reflection: '#1e64c8', improper: '#8337c2', inversion: '#c42660' };
const MAX_ATOMS = 400; // as on macOS: no automatic symmetry analysis above this
export const SYMMETRY_TOLERANCES = [{ value: '0.01', label: 'Tight 0.01 Å' }, { value: '0.1', label: 'Normal 0.1 Å' }, { value: '0.3', label: 'Loose 0.3 Å' }];

const Y = new THREE.Vector3(0, 1, 0), Z = new THREE.Vector3(0, 0, 1);
const v3 = (a) => new THREE.Vector3(a[0], a[1], a[2]);

export class SymmetryLayer {
  constructor(vp) {
    this.vp = vp;
    this.group = new THREE.Group();
    this.group.name = 'vibeview.symmetry';
    vp.scene.add(this.group);
    (vp.aoExcluded ||= []).push(this.group); // translucent discs stay out of the AO G-buffer
    (vp.overlayDrawers ||= []).push((ctx) => this.drawLabels(ctx));
    this.data = null;
    this.shown = new Set();
    this.mats = new Map();
    this.sphere = new THREE.SphereGeometry(1, 32, 20);
  }

  /** data: analysis.symmetryElements result (or null); shown: element indices to draw. */
  set(data, shown) {
    this.data = data;
    this.shown = new Set(shown || []);
    this.rebuild();
  }
  clear() { this.set(null, []); }

  mat(color, opacity) {
    const key = color + opacity;
    if (!this.mats.has(key)) {
      this.mats.set(key, new THREE.MeshBasicMaterial({
        color: new THREE.Color(color), transparent: opacity < 1, opacity, side: THREE.DoubleSide,
        depthWrite: opacity >= 0.9, toneMapped: false,
      }));
    }
    return this.mats.get(key);
  }

  rebuild() {
    for (const c of [...this.group.children]) {
      this.group.remove(c);
      c.traverse((o) => { if (o.geometry && o.geometry !== this.sphere) o.geometry.dispose(); });
    }
    const s = this.data;
    this.vp.dirty = true;
    if (!s || !s.elements?.length || !this.shown.size) return;
    const c = v3(s.center), R = s.radius;
    for (const e of s.elements) {
      if (!this.shown.has(e.index)) continue;
      const u = e.direction ? v3(e.direction).normalize() : null;
      switch (e.kind) {
        case 'inversion': {
          const m = new THREE.Mesh(this.sphere, this.mat(SYMMETRY_COLORS.inversion, 1));
          m.position.copy(c); m.scale.setScalar(0.18);
          this.group.add(m);
          break;
        }
        case 'rotation':
          this.group.add(this.rod(c, u, 2 * R + 1.0, (e.order || 0) >= 3 || e.order === 0 ? 0.07 : 0.05, this.mat(SYMMETRY_COLORS.rotation, 1), false));
          break;
        case 'improper': {
          this.group.add(this.rod(c, u, 2 * R + 1.6, 0.045, this.mat(SYMMETRY_COLORS.improper, 1), true));
          const disc = new THREE.Mesh(new THREE.CircleGeometry(0.6, 48), this.mat(SYMMETRY_COLORS.improper, 0.35));
          disc.position.copy(c); disc.quaternion.setFromUnitVectors(Z, u); disc.renderOrder = 50;
          this.group.add(disc);
          break;
        }
        case 'reflection': {
          // A round disc (the plane through the centre) with a crisp rim so it reads at any angle.
          const r = R + 0.4;
          const disc = new THREE.Mesh(new THREE.CircleGeometry(r, 96), this.mat(SYMMETRY_COLORS.reflection, 0.22));
          disc.position.copy(c); disc.quaternion.setFromUnitVectors(Z, u); disc.renderOrder = 50;
          const rim = new THREE.Mesh(new THREE.TorusGeometry(r, 0.025, 8, 96), this.mat(SYMMETRY_COLORS.reflection, 0.9));
          rim.position.copy(c); rim.quaternion.copy(disc.quaternion); rim.renderOrder = 51;
          this.group.add(disc, rim);
          break;
        }
        default: break;
      }
    }
  }

  rod(c, u, length, radius, material, dashed) {
    const g = new THREE.Group();
    const q = new THREE.Quaternion().setFromUnitVectors(Y, u);
    const piece = (center, len) => {
      const m = new THREE.Mesh(new THREE.CylinderGeometry(radius, radius, len, 16, 1), material);
      m.position.copy(center); m.quaternion.copy(q);
      g.add(m);
    };
    if (!dashed) {
      piece(c, length);
      for (const sg of [-1, 1]) { // end caps
        const cap = new THREE.Mesh(this.sphere, material);
        cap.position.copy(c).addScaledVector(u, (sg * length) / 2); cap.scale.setScalar(radius * 1.8);
        g.add(cap);
      }
    } else {
      const dash = 0.3, gap = 0.2;
      for (let t = -length / 2; t < length / 2; t += dash + gap) {
        const l = Math.min(dash, length / 2 - t);
        piece(c.clone().addScaledVector(u, t + l / 2), l);
      }
    }
    return g;
  }

  /** Element symbols ("C6", "σv", "i") next to the drawn elements, on the 2D overlay (included in image export). */
  drawLabels(ctx) {
    const s = this.data;
    if (!s || !this.shown.size) return;
    const vp = this.vp;
    const darkBg = vp.foreground() === '#f2f2f2';
    const c = v3(s.center), R = s.radius;
    const camUp = new THREE.Vector3(0, 1, 0).applyQuaternion(vp.orientation);
    const camRight = new THREE.Vector3(1, 0, 0).applyQuaternion(vp.orientation);
    ctx.font = '600 12px "Segoe UI", system-ui, sans-serif';
    ctx.textAlign = 'center'; ctx.textBaseline = 'middle';
    const placed = [];
    for (const e of s.elements) {
      if (!this.shown.has(e.index)) continue;
      let p;
      if (e.kind === 'inversion') p = c.clone().addScaledVector(camRight, 0.42).addScaledVector(camUp, 0.3);
      else if (e.kind === 'reflection') {
        // on the rim, at the point highest on screen
        const n = v3(e.direction).normalize();
        let d = camUp.clone().addScaledVector(n, -n.dot(camUp));
        if (d.lengthSq() < 1e-4) d = camRight.clone().addScaledVector(n, -n.dot(camRight));
        p = c.clone().addScaledVector(d.normalize(), R + 0.4);
      } else {
        // beyond the end of the axis that is higher on screen
        const u = v3(e.direction).normalize();
        const half = (e.kind === 'improper' ? 2 * R + 1.6 : 2 * R + 1.0) / 2 + 0.45;
        const a = c.clone().addScaledVector(u, half), b = c.clone().addScaledVector(u, -half);
        p = vp.project(a).y <= vp.project(b).y ? a : b;
      }
      const sp = vp.project(p);
      if (sp.z >= 1) continue;
      const t = e.symbol;
      const tw = ctx.measureText(t).width;
      let y = sp.y;
      // nudge labels that land on one another (e.g. the six C2 axes of benzene meet in pairs at the rim)
      for (let k = 0; k < 6 && placed.some((o) => Math.abs(o.x - sp.x) < (o.w + tw) / 2 + 2 && Math.abs(o.y - y) < 15); k++) y += 16;
      placed.push({ x: sp.x, y, w: tw + 8 });
      ctx.fillStyle = darkBg ? 'rgba(20,22,26,0.72)' : 'rgba(255,255,255,0.82)';
      ctx.beginPath(); ctx.roundRect(sp.x - tw / 2 - 4, y - 8, tw + 8, 16, 4); ctx.fill();
      ctx.fillStyle = darkBg ? SYMMETRY_COLORS[e.kind] : LABEL_ON_LIGHT[e.kind];
      ctx.fillText(t, sp.x, y);
    }
  }
}

const ICONS = {
  // small glyphs in the element colour: rod, disc (edge-on plane), dashed rod, dot
  rotation: '<svg viewBox="0 0 16 16" width="14" height="14"><line x1="8" y1="1.5" x2="8" y2="14.5" stroke="currentColor" stroke-width="2.2" stroke-linecap="round"/><path d="M3.2 6.2a5 2 0 1 0 9.6 0" fill="none" stroke="currentColor" stroke-width="1.2"/></svg>',
  reflection: '<svg viewBox="0 0 16 16" width="14" height="14"><ellipse cx="8" cy="8" rx="6.5" ry="3.2" fill="currentColor" fill-opacity="0.3" stroke="currentColor" stroke-width="1.2"/></svg>',
  improper: '<svg viewBox="0 0 16 16" width="14" height="14"><line x1="8" y1="1.5" x2="8" y2="14.5" stroke="currentColor" stroke-width="2" stroke-dasharray="2.4 1.8"/><ellipse cx="8" cy="8" rx="4.5" ry="1.7" fill="currentColor" fill-opacity="0.35"/></svg>',
  inversion: '<svg viewBox="0 0 16 16" width="14" height="14"><circle cx="8" cy="8" r="3.6" fill="currentColor"/></svg>',
};

/**
 * The inspector's Symmetry section (macOS SymmetrySection): point group (found automatically up to MAX_ATOMS atoms),
 * tolerance, Symmetrize, then the element checklist. Owns the 3D layer and the
 * per-document state d.cache.symmetry = { data, shown:Set, molecule } (molecule = the structure it was computed for).
 */
export function buildSymmetrySection(app) {
  const layer = app.symmetryLayer || (app.symmetryLayer = new SymmetryLayer(app.viewport));
  if (app.symmetryTolerance == null) app.symmetryTolerance = 0.1;
  const list = h('div.sym-list');
  const note = h('div.sym-note');
  const tol = select(SYMMETRY_TOLERANCES, String(app.symmetryTolerance), (v) => {
    app.symmetryTolerance = Number(v);
    const d = app.active; if (d) refresh(d);
  });
  tol.classList.add('ins-pop');
  const pgValue = h('span.ins-v.sym-pg');
  const symBtn = h('button.btn.small', { title: 'Snap the coordinates to the exact point group found at this tolerance', onclick: () => app.command('build.symmetrize') }, 'Symmetrize');
  tol.title = 'How far atoms may be from exact symmetry (Detect, Symmetrize and the elements)';
  const allBtn = h('button.btn.small', { title: 'Draw every symmetry element', onclick: () => setShown((s) => new Set(s.data.elements.map((e) => e.index))) }, 'All');
  const noneBtn = h('button.btn.small', { title: 'Hide all elements', onclick: () => setShown(() => new Set()) }, 'None');
  const head = h('div.row.sym-head', {}, h('span.sym-head-title', {}, 'Elements'), h('span.grow'), allBtn, noneBtn);
  const root = h('div.section.sym-section', {}, h('h3', {}, 'Symmetry'),
    h('div.ins-row', {}, h('span.ins-k', {}, 'Point group'), pgValue),
    h('div.ins-row', { title: tol.title }, h('span.ins-k', {}, 'Tolerance'), tol),
    h('div.ins-row', {}, symBtn), head, list, note);

  let timer = 0, seq = 0;
  function setShown(fn) {
    const d = app.active, s = d?.cache.symmetry;
    if (!s?.data) return;
    s.shown = fn(s);
    render();
  }

  /** Ask the engine for the active document's elements. show: 'keep' | 'all' | 'none' | [indices]. */
  async function refresh(d, show = 'keep') {
    if (!d) return;
    const my = ++seq;
    const prev = d.cache.symmetry;
    const mol = d.molecule;
    if (mol.atoms.length > MAX_ATOMS) {
      d.cache.symmetry = { data: { tooLarge: true, atomCount: mol.atoms.length, elements: [] }, shown: new Set(), molecule: mol };
      if (d === app.active) render();
      return;
    }
    try {
      const r = await request('analysis.symmetryElements', { docId: d.docId, tolerance: app.symmetryTolerance });
      if (my !== seq || d.molecule !== mol) return; // superseded
      const sig = (x) => (x?.elements || []).map((e) => e.symbol).join(' ');
      let shown;
      if (show === 'all') shown = new Set(r.elements.map((e) => e.index));
      else if (show === 'none') shown = new Set();
      else if (Array.isArray(show)) shown = new Set([...(prev && sig(prev.data) === sig(r) ? prev.shown : []), ...show.filter((i) => i < r.elements.length)]);
      // A different point group or element set: the old ticks no longer mean anything.
      else shown = prev && sig(prev.data) === sig(r) ? prev.shown : new Set();
      d.cache.symmetry = { data: r, shown, molecule: mol };
      d.cache.pointGroup = r.pointGroup;
      app.emit('pointgroup', { pointGroup: r.pointGroup, elements: r.elements.map((e) => e.symbol), fromSymmetryElements: true });
      if (d === app.active) render();
    } catch (e) {
      if (my === seq) { d.cache.symmetry = null; if (d === app.active) render(); }
      console.warn('symmetry elements', e);
    }
  }

  function render() {
    const d = app.active, s = d?.cache.symmetry;
    clear(list); note.textContent = '';
    const data = s?.data;
    // Molecules only (a crystal shows its Unit Cell instead), as on macOS.
    root.hidden = !d || !d.molecule.atoms.length || !!d.molecule.cell;
    symBtn.disabled = !d || !d.molecule.atoms.length;
    clear(pgValue);
    if (data?.tooLarge || (d && d.molecule.atoms.length > MAX_ATOMS)) pgValue.append(h('span.dim', {}, 'large structure'));
    else if (data?.pointGroup && s.molecule === d.molecule) pgValue.append(h('b', {}, data.pointGroup), h('span.dim', {}, data.order ? `  order ${data.order}` : ''));
    else pgValue.append(h('span.dim', {}, '…'));
    if (!data || data.tooLarge || !data.elements.length) {
      layer.clear();
      head.hidden = true;
      return;
    }
    head.hidden = false;
    noneBtn.disabled = !s.shown.size;
    allBtn.disabled = s.shown.size === data.elements.length;
    for (const e of data.elements) {
      const on = s.shown.has(e.index);
      const cb = h('input', { type: 'checkbox', checked: on, onchange: () => setShown((st) => { const n = new Set(st.shown); if (cb.checked) n.add(e.index); else n.delete(e.index); return n; }) });
      list.append(h('label.sym-item' + (on ? '.on' : ''), { title: on ? 'Hide this element' : 'Show this element in the view (tick several to compare)' },
        cb, h('span.sym-icon', { style: { color: SYMMETRY_COLORS[e.kind] }, innerHTML: ICONS[e.kind] || '' }), h('span.sym-label', {}, e.label)));
    }
    layer.set(data, s.shown);
  }

  app.on('pointgroup', (r) => { if (!r?.fromSymmetryElements) refresh(app.active, 'keep'); });
  // Detected automatically (macOS): when a document shows up or its structure changes, once the edits settle.
  const auto = (d) => !!d && d.molecule.atoms.length > 0 && d.molecule.atoms.length <= MAX_ATOMS && !d.molecule.cell;
  app.on('doc', () => {
    const d = app.active;
    if (d?.cache.symmetry && d.cache.symmetry.molecule !== d.molecule) { layer.clear(); clearTimeout(timer); timer = setTimeout(() => refresh(d), 250); }
    else if (!d?.cache.symmetry && auto(d)) { clearTimeout(timer); timer = setTimeout(() => refresh(d), 150); }
    render();
  });
  app.on('molecule', () => {
    // Elements follow the structure: hide the stale ones at once, re-detect when the edits settle.
    const d = app.active;
    if (d?.cache.symmetry && d.cache.symmetry.molecule === d.molecule) return;
    if (d?.cache.symmetry) layer.clear();
    render();
    if (!d?.cache.symmetry && !auto(d)) return;
    clearTimeout(timer);
    timer = setTimeout(() => refresh(d), 250);
  });
  app.on('symmetry-command', (v) => {
    const d = app.active; if (!d || !v) return;
    if (typeof v.tolerance === 'number' && v.tolerance > 0) {
      app.symmetryTolerance = v.tolerance;
      if (![...tol.options].some((o) => o.value === String(v.tolerance))) tol.append(h('option', { value: String(v.tolerance) }, `${v.tolerance} Å`));
      tol.value = String(v.tolerance);
    }
    if (v.action === 'hide') { if (d.cache.symmetry) { d.cache.symmetry.shown = new Set(); render(); } return; }
    refresh(d, Array.isArray(v.elements) ? v.elements : 'all')
      .then(() => { if (app.noPersist) root.scrollIntoView({ block: 'center' }); }); // smoke screenshots: show the list
  });
  render();
  return root;
}
