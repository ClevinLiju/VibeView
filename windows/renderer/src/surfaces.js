// Molecular surfaces (macOS Interaction/SurfaceActions.swift + the Inspector's SurfaceSection): solvent excluded,
// solvent accessible and van der Waals surfaces from the engine (analysis.molecularSurface, Methods+Surface.swift),
// coloured by element, chain / molecule, hydrophobicity, the Coulomb potential of the atomic charges, or one colour;
// drawn solid, transparent, as a mesh or as dots.
//
// Per document: d.molSurface = {kind, colouring, mode, opacity, probe, atoms|null} (null = no surface), the last engine
// answer in d.molSurfaceData and the info line in d.molSurfaceInfo. New surfaces start from Settings ▸ Results
// (result-defaults.js). The engine answer carries, per vertex, the atom underneath and (for chain, hydrophobicity and
// charge) a value; colours are made here, so look and element/uniform colour changes need no new computation.
// The console `surface …` (MolCommand/SurfaceCommand.swift) arrives as a view change (app.applyViewChange →
// 'surface-command'). Also wires Settings ▸ Viewer ▸ Fast sphere drawing to the viewport (impostors.js).
import * as THREE from 'three';
import * as API from './api.js';
import { h, clear, select, toast } from './dom.js';
import { element } from './elements.js';
import { sliderValueField } from './slider-value.js';
import { activeCharges, chargeSchemes, loadResult } from './charges.js';
import { resultDefaults, SURFACE_KINDS, SURFACE_COLOURINGS, SURFACE_MODES } from './result-defaults.js';

const { request, api } = API;

const TITLES = Object.fromEntries(SURFACE_KINDS);
const COLOUR_HELP = {
  uniform: 'One soft colour for the whole surface.',
  element: 'Each patch takes the colour of the atom underneath it.',
  chain: 'One colour per protein chain, or per separate molecule when there are no chains.',
  hydrophobicity: 'Kyte–Doolittle hydropathy of the residue underneath: orange hydrophobic, teal hydrophilic. Needs a PDB/mmCIF file.',
  charge: 'Coulomb potential of the atomic charges on the surface: red negative, blue positive. Uses the charge scheme picked under Atomic charges.',
};
const KIND_HELP = 'Solvent excluded: what a water molecule (1.4 Å probe) touches. Solvent accessible: where its centre can go. Van der Waals: the atoms\' spheres.';
// Chain colours of the protein cartoon (cartoon.js CHAIN_COLORS), so a chain keeps its colour on the surface.
const CHAIN_COLORS = [0x7570b3, 0x1b9e77, 0xd95f02, 0xe7298a, 0x66a61e, 0xe6ab02, 0xa6761d, 0x1f78b4, 0xb2df8a, 0xfb9a99, 0x6a3d9a, 0x33a02c];
const NEEDS_VALUES = new Set(['chain', 'hydrophobicity', 'charge']);

const srgb = (r, g, b) => new THREE.Color().setRGB(r, g, b, THREE.SRGBColorSpace);
const UNIFORM = srgb(0.74, 0.78, 0.86);
const WHITE_H = srgb(0.96, 0.96, 0.96), PHILIC = srgb(0.15, 0.62, 0.66), PHOBIC = srgb(0.93, 0.55, 0.16), GREY = srgb(0.92, 0.92, 0.92);
const WHITE_Q = srgb(0.97, 0.97, 0.97), NEG = srgb(0.84, 0.10, 0.11), POS = srgb(0.13, 0.30, 0.86);

function decode(b64, Type) {
  const bin = atob(b64); const buf = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) buf[i] = bin.charCodeAt(i);
  return new Type(buf.buffer);
}

/** Teal (−4.5, hydrophilic) – white – orange (+4.5, hydrophobic); grey off amino acids. */
function hydropathyColour(v, out) {
  if (!Number.isFinite(v)) return out.copy(GREY);
  const t = Math.max(-1, Math.min(1, v / 4.5));
  return out.copy(WHITE_H).lerp(t < 0 ? PHILIC : PHOBIC, Math.abs(t));
}
/** Red (negative) – white – blue (positive), t in −1…1. */
function potentialColour(t, out) {
  t = Math.max(-1, Math.min(1, t));
  return out.copy(WHITE_Q).lerp(t < 0 ? NEG : POS, Math.abs(t));
}

function hasCharges(d) {
  return !!d && (activeCharges(d).length > 0 || d.molecule.atoms.some((a) => a.charge));
}

export class SurfaceLayer {
  constructor(app) {
    this.app = app;
    this.vp = app.viewport;
    // Solid surfaces take part in ambient occlusion; see-through ones stay out of the AO G-buffer like orbitals.
    this.solid = new THREE.Group();
    this.glass = new THREE.Group();
    this.vp.scene.add(this.solid, this.glass);
    (this.vp.aoExcluded ||= []).push(this.glass);
    this.object = null;
  }

  /** Settings for a new surface: the window's current one, else Settings ▸ Results. */
  defaults(d) {
    const base = d?.molSurface || resultDefaults(this.app).surface;
    return { kind: base.kind, colouring: base.colouring, mode: base.mode, opacity: base.opacity, probe: base.probe, atoms: d?.molSurface?.atoms ?? null };
  }

  /** Shows (or changes) the surface of the active document. `patch` keys: kind, colouring, mode, opacity, probe, atoms. */
  show(patch = {}) {
    const d = this.app.active;
    if (!d || !d.molecule.atoms.length) return false;
    const prev = d.molSurface;
    const s = { ...this.defaults(d), ...patch };
    if (s.colouring === 'charge' && !hasCharges(d)) s.colouring = 'element';
    d.molSurface = s;
    const needs = !prev || !d.molSurfaceData || prev.kind !== s.kind || prev.probe !== s.probe
      || JSON.stringify(prev.atoms) !== JSON.stringify(s.atoms)
      || (s.colouring !== d.molSurfaceData.colouring && NEEDS_VALUES.has(s.colouring));
    if (needs) this.compute(d);
    else this.draw();
    this.app.emit('mol-surface', d);
    return true;
  }

  hide(d = this.app.active) {
    if (!d) return;
    d.molSurface = null;
    d.molSurfaceData = null;
    d.molSurfaceInfo = '';
    d.molSurfaceGen = (d.molSurfaceGen || 0) + 1;
    this.cancel(d);
    if (d === this.app.active) this.clear();
    this.app.emit('mol-surface', d);
  }

  cancel(d) {
    if (d.molSurfaceToken != null) { try { api.cancel(d.molSurfaceToken); } catch { /* already done */ } d.molSurfaceToken = null; }
  }

  /** Asks the engine for the surface of `d` (newest request wins; the previous one is cancelled). */
  async compute(d) {
    const s = d.molSurface;
    if (!s) return;
    const gen = d.molSurfaceGen = (d.molSurfaceGen || 0) + 1;
    this.cancel(d);
    const vp = this.vp;
    const params = { docId: d.docId, kind: s.kind, probe: s.probe, colouring: s.colouring, hydrogens: vp.options.showHydrogens !== false };
    if (s.atoms) params.atoms = s.atoms;
    if (s.colouring === 'charge') {
      await loadResult(d);
      if (gen !== d.molSurfaceGen || !d.molSurface) return;   // changed or hidden meanwhile
      const q = activeCharges(d);
      if (q.length === d.molecule.atoms.length) params.charges = q;
    }
    const n = s.atoms ? s.atoms.length : d.molecule.atoms.length;
    const label = `Computing the ${TITLES[s.kind].toLowerCase()} surface (${n} atoms)…`;
    d.molSurfaceInfo = label;
    d.molSurfaceFor = d.molecule;
    this.app.emit('mol-surface', d);
    const onToken = (t) => { if (gen === d.molSurfaceGen) d.molSurfaceToken = t; };
    try {
      const res = API.requestWithProgress
        ? await API.requestWithProgress('analysis.molecularSurface', params, { label, app: this.app, onToken })
        : await request('analysis.molecularSurface', params, { cancellable: true, onToken });
      if (gen !== d.molSurfaceGen || !d.molSurface) return;
      d.molSurfaceToken = null;
      d.molSurfaceData = res;
      d.molSurfaceInfo = `${res.title} · ${Math.round(res.area).toLocaleString('en-US')} Å² · ${Math.round(res.volume).toLocaleString('en-US')} Å³`;
      if (d === this.app.active) this.draw();
    } catch (e) {
      if (gen !== d.molSurfaceGen) return;
      d.molSurfaceToken = null;
      if (e.code === 'cancelled') { d.molSurfaceInfo = 'Cancelled.'; }
      else { d.molSurfaceInfo = e.message; toast(`Surface: ${e.message}`, { kind: 'warn' }); }
    }
    this.app.emit('mol-surface', d);
  }

  clear() {
    for (const g of [this.solid, this.glass]) for (const c of [...g.children]) { g.remove(c); c.geometry?.dispose(); c.material?.dispose(); }
    this.object = null;
    this.vp.dirty = true;
  }

  /** Per-vertex colours (linear RGB) for the active document's surface. */
  colours(d, res, nv) {
    const s = d.molSurface;
    const out = new Float32Array(nv * 3);
    const c = new THREE.Color();
    const owners = res.ownersB64 ? decode(res.ownersB64, Uint32Array) : null;
    const values = res.valuesB64 ? decode(res.valuesB64, Float32Array) : null;
    const colouring = s.colouring === res.colouring || !NEEDS_VALUES.has(s.colouring) ? s.colouring : 'uniform';
    let atomColour = null;
    if (colouring === 'element') {
      const vp = this.vp;
      atomColour = d.molecule.atoms.map((a, i) => {
        const o = vp.colorOverrides?.get(i);
        if (o) return new THREE.Color(o);
        if (Array.isArray(a.color)) return srgb(a.color[0], a.color[1], a.color[2]);
        return new THREE.Color(element(a.z).color);
      });
    }
    const chainColours = CHAIN_COLORS.map((x) => new THREE.Color(x));
    const range = res.valueRange || 1;
    for (let v = 0; v < nv; v++) {
      switch (colouring) {
        case 'element': c.copy((owners && atomColour[owners[v]]) || GREY); break;
        case 'chain': c.copy(chainColours[(values ? values[v] : 0) % chainColours.length] || UNIFORM); break;
        case 'hydrophobicity': hydropathyColour(values ? values[v] : NaN, c); break;
        case 'charge': potentialColour(values ? values[v] / range : 0, c); break;
        default: c.copy(UNIFORM);
      }
      out[3 * v] = c.r; out[3 * v + 1] = c.g; out[3 * v + 2] = c.b;
    }
    return out;
  }

  /** Builds the three.js object for the active document's surface (look and colours from its settings). */
  draw() {
    this.clear();
    const d = this.app.active;
    const s = d?.molSurface, res = d?.molSurfaceData;
    if (!s || !res?.mesh?.positionsB64) return;
    const m = res.mesh;
    const g = new THREE.BufferGeometry();
    g.setAttribute('position', new THREE.BufferAttribute(decode(m.positionsB64, Float32Array), 3));
    if (m.normalsB64) g.setAttribute('normal', new THREE.BufferAttribute(decode(m.normalsB64, Float32Array), 3));
    g.setIndex(new THREE.BufferAttribute(decode(m.indicesB64, Uint32Array), 1));
    if (!m.normalsB64) g.computeVertexNormals();
    g.setAttribute('color', new THREE.BufferAttribute(this.colours(d, res, m.vertexCount), 3));
    const mode = s.mode || 'solid';
    let obj;
    if (mode === 'points') {
      obj = new THREE.Points(g, new THREE.PointsMaterial({ vertexColors: true, size: 2, sizeAttenuation: false }));
    } else {
      const opacity = mode === 'transparent' ? Math.max(0.05, Math.min(1, s.opacity ?? 0.55)) : 1;
      obj = new THREE.Mesh(g, new THREE.MeshStandardMaterial({
        vertexColors: true, roughness: 0.55, metalness: 0, side: mode === 'wireframe' ? THREE.DoubleSide : THREE.FrontSide,
        transparent: opacity < 1, opacity, depthWrite: opacity >= 1, wireframe: mode === 'wireframe', envMapIntensity: 0.6,
      }));
      obj.renderOrder = opacity < 1 ? 3 : 0;
    }
    obj.userData = { tag: 'molsurface' };
    (mode === 'solid' ? this.solid : this.glass).add(obj);
    this.object = obj;
    this.vp.dirty = true;
  }

  /** Look-only change (mode, opacity): no new computation. */
  restyle(patch) {
    const d = this.app.active;
    if (!d?.molSurface) return;
    Object.assign(d.molSurface, patch);
    if (this.object && patch.opacity != null && Object.keys(patch).length === 1 && d.molSurface.mode === 'transparent' && this.object.material) {
      this.object.material.opacity = d.molSurface.opacity;
      this.vp.dirty = true;
    } else this.draw();
    this.app.emit('mol-surface', d);
  }
}

/** Inspector section "Surface" (macOS InspectorView SurfaceSection). */
export function buildSurfaceSection(app) {
  const layer = () => app.surfaceLayer;
  const root = h('div.section.surface-section', { hidden: true });
  const onBox = h('input.vv-switch', { type: 'checkbox', title: 'Show a molecular surface', 'aria-label': 'Surface', onchange: () => (onBox.checked ? layer()?.show({}) : layer()?.hide()) });
  const kind = select(SURFACE_KINDS.map(([value, label]) => ({ value, label })), 'ses', (v) => layer()?.show({ kind: v }));
  kind.title = KIND_HELP;
  const colour = select(SURFACE_COLOURINGS.map(([value, label]) => ({ value, label })), 'element', (v) => layer()?.show({ colouring: v }));
  const look = select(SURFACE_MODES.map(([value, label]) => ({ value, label })), 'solid', (v) => layer()?.restyle({ mode: v }));
  const opacity = h('input', { type: 'range', min: 0.15, max: 0.9, step: 0.01, oninput: () => { opacityOut.show(Number(opacity.value)); layer()?.restyle({ opacity: Number(opacity.value) }); } });
  const opacityOut = sliderValueField({ value: 0.55, min: 0.15, max: 0.9, digits: 0, scale: 100, suffix: '%', label: 'Surface opacity', width: 48,
    commit: (v) => { opacity.value = v; layer()?.restyle({ opacity: v }); } });
  const opacityRow = h('div.row', {}, h('label', { style: { width: '74px' } }, 'Opacity'), h('div.grow', {}, opacity), opacityOut);
  const probe = h('input', { type: 'number', min: 0, max: 5, step: 0.1, style: { width: '64px' }, dataset: { decimal: '1' },
    title: 'Radius of the solvent probe (water: 1.4 Å)',
    onchange: () => { const p = Number(probe.value); if (Number.isFinite(p) && p >= 0 && p <= 5) layer()?.show({ probe: p }); } });
  const probeRow = h('div.row', {}, h('label', { style: { width: '74px' } }, 'Probe'), probe, h('span', {}, 'Å'));
  const legendBox = h('div');
  const atomsRow = h('div.row', { style: { marginTop: '4px' } });
  const info = h('div.surface-info', { style: { fontSize: '11px', color: 'var(--text-2)', fontVariantNumeric: 'tabular-nums', marginTop: '4px' } });
  const body = h('div', {},
    h('div.row', {}, h('label', { style: { width: '74px' } }, 'Type'), h('div.grow', {}, kind)),
    h('div.row', {}, h('label', { style: { width: '74px' } }, 'Colour'), h('div.grow', {}, colour)),
    h('div.row', {}, h('label', { style: { width: '74px' } }, 'Look'), h('div.grow', {}, look)),
    opacityRow, probeRow, legendBox, atomsRow, info);
  root.append(h('h3', {}, h('span', {}, 'Surface'), h('span.grow'), onBox), body);

  const legend = (left, right, stops) => {
    const bar = h('div.charge-legend-bar');
    bar.style.background = `linear-gradient(to right in srgb-linear, ${stops.join(', ')})`;
    return h('div.charge-legend', {}, bar, h('div.charge-legend-ticks', {}, h('span', {}, left), h('span', {}, right)));
  };
  const render = () => {
    const d = app.active;
    root.hidden = !d || !d.molecule.atoms.length;
    if (root.hidden) return;
    const s = d.molSurface;
    onBox.checked = !!s;
    body.hidden = !s;
    if (!s) return;
    kind.value = s.kind; colour.value = s.colouring; look.value = s.mode;
    colour.title = COLOUR_HELP[s.colouring] || '';
    const chargeOpt = [...colour.options].find((o) => o.value === 'charge');
    if (chargeOpt) chargeOpt.disabled = !hasCharges(d);
    opacityRow.hidden = s.mode !== 'transparent';
    if (document.activeElement !== opacity) opacity.value = s.opacity;
    opacityOut.show(s.opacity);
    probeRow.hidden = s.kind === 'vdw';
    if (document.activeElement !== probe) probe.value = s.probe;
    clear(legendBox);
    if (s.colouring === 'charge') legendBox.append(legend('−', '+', ['rgb(214,26,28)', '#ffffff', 'rgb(33,77,219)']));
    if (s.colouring === 'hydrophobicity') legendBox.append(legend('hydrophilic', 'hydrophobic', ['rgb(38,158,168)', '#ffffff', 'rgb(237,140,41)']));
    clear(atomsRow);
    if (s.atoms) {
      atomsRow.append(h('span.grow', { style: { fontSize: '11px', color: 'var(--text-2)' } }, `${s.atoms.length} selected atom${s.atoms.length === 1 ? '' : 's'}`),
        h('button.btn.small', { onclick: () => layer()?.show({ atoms: null }) }, 'Whole structure'));
    } else {
      atomsRow.append(h('span.grow'), h('button.btn.small', {
        disabled: !d.selection.size, title: 'Make the surface around the selected atoms only',
        onclick: () => layer()?.show({ atoms: [...d.selection].sort((a, b) => a - b) }),
      }, 'Selection only'));
    }
    info.textContent = d.molSurfaceInfo || '';
  };
  app.on('mol-surface', render);
  app.on('doc', render);
  app.on('selection', render);
  app.on('charges', render);
  return root;
}

/** Runs the `surface` view change from the console (MolCommand/SurfaceCommand.swift). */
export function applySurfaceCommand(app, v) {
  const layer = app.surfaceLayer;
  if (!layer || !v) return;
  if (v.off) { layer.hide(); return; }
  const patch = {};
  for (const k of ['kind', 'colouring', 'mode', 'probe']) if (v[k] != null) patch[k] = v[k];
  if (Array.isArray(v.atoms)) patch.atoms = v.atoms;
  if (v.all) patch.atoms = null;
  const d = app.active;
  const lookOnly = d?.molSurface && Object.keys(patch).every((k) => k === 'mode');
  if (lookOnly) layer.restyle(patch); else layer.show(patch);
}

export function installSurfaces(app) {
  const layer = app.surfaceLayer = new SurfaceLayer(app);
  const vp = app.viewport;
  // Settings ▸ Viewer ▸ Fast sphere drawing (settings-dialog.js) → impostors.js through the viewport option.
  const applyFast = (on) => { if (vp.options.fastSpheres !== on) { vp.options.fastSpheres = on; vp.rebuild(); } };
  applyFast(app.settings.fastSpheres !== false);
  app.on('fast-spheres', (on) => applyFast(on !== false));
  // Another document: its own surface (or none).
  app.on('doc', (d) => {
    if (!d?.molSurface) { layer.clear(); return; }
    // The last surface stays on screen until a rebuilt one (after an edit) replaces it.
    if (d.molSurfaceData) layer.draw(); else layer.clear();
    if (d.molSurfaceFor !== d.molecule) layer.compute(d);
  });
  // The structure changed (edit, undo, new frame read from the engine): rebuild, debounced.
  let timer = null;
  app.on('molecule', () => {
    const d = app.active;
    if (!d?.molSurface || d.molSurfaceFor === d.molecule) return;
    clearTimeout(timer);
    timer = setTimeout(() => { if (app.active === d && d.molSurface && d.molSurfaceFor !== d.molecule) layer.compute(d); }, 250);
  });
  // Hydrogens shown or hidden: the whole-structure surface follows (macOS leaves hidden H out).
  let lastH = vp.options.showHydrogens;
  let lastColours = null;
  app.on('options', (o) => {
    const d = app.active;
    if (o.showHydrogens !== lastH) { lastH = o.showHydrogens; if (d?.molSurface && !d.molSurface.atoms) layer.compute(d); }
    // Atom colours (console `color`, custom colours) feed the element colouring.
    const key = `${o.colorScheme}|${o.uniformColor}`;
    if (key !== lastColours) { lastColours = key; if (d?.molSurface?.colouring === 'element' && d.molSurfaceData) layer.draw(); }
  });
  // A new charge scheme recolours an electrostatics surface.
  app.on('charges', (d) => { if (d === app.active && d?.molSurface?.colouring === 'charge') layer.compute(d); });
  app.on('surface-command', (v) => applySurfaceCommand(app, v));
}

/** VIBEVIEW_SMOKE_SURFACE: JSON {kind, colouring, mode, opacity, probe, select: [atoms], selectionOnly, impostorMin,
 *  style, wait}. Shows the surface, waits for the engine, logs area / volume / vertices. */
export async function smokeSurface(app, spec, log) {
  const o = typeof spec === 'string' ? JSON.parse(spec) : spec;
  const wait = (ms) => new Promise((r) => setTimeout(r, ms));
  const d = app.active;
  if (o.impostorMin != null) { window.__vibeviewImpostorMin = Number(o.impostorMin); app.viewport.rebuild(); }
  if (o.style) app.viewport.setOptions({ style: o.style });
  if (Array.isArray(o.select)) app.setSelection(o.select);
  if (o.charges) { await loadResult(d); log(`surface: charge schemes ${chargeSchemes(d).map((s) => s.name).join(', ')}`); }
  const patch = {};
  for (const k of ['kind', 'colouring', 'mode', 'opacity', 'probe']) if (o[k] != null) patch[k] = o[k];
  if (o.selectionOnly) patch.atoms = [...d.selection].sort((a, b) => a - b);
  if (o.off) { app.surfaceLayer.hide(); return { ok: !d.molSurface }; }
  app.surfaceLayer.show(patch);
  const t0 = performance.now();
  while (d.molSurfaceToken != null || (d.molSurface && !d.molSurfaceData && /^Computing/.test(d.molSurfaceInfo || ''))) {
    if (performance.now() - t0 > (o.wait || 60000)) break;
    await wait(100);
  }
  document.querySelector('.surface-section')?.scrollIntoView({ block: 'center' });
  const r = d.molSurfaceData;
  const imp = app.viewport.impostorAO ? 'impostors' : 'meshes';
  log(`surface: ${d.molSurfaceInfo}; ${r?.mesh?.vertexCount ?? 0} vertices, ${r?.mesh?.triangleCount ?? 0} triangles, spacing ${r?.spacing?.toFixed?.(2)}, ${r?.seconds}s; atoms drawn as ${imp}`);
  return { ok: !!r && r.mesh.vertexCount > 0 && !!app.surfaceLayer.object };
}
