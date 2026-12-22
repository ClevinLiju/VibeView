// Non-covalent interactions drawn as dashed lines, never as full bonds (port of macOS MolRender:
// InteractionMath.swift HydrogenBonds.find and RendererFeatures.swift HydrogenBondLayerBuilder).
//
// 1. Hydrogen bonds D–H···A (D, A ∈ N, O, F, S, Cl): computed from the displayed coordinates, not stored as
//    bonds; thin light-blue dashed cylinders from H to A, trimmed at the atom surfaces (option
//    showHydrogenBonds). One instance per contact; the dashes are cut in the fragment shader, so a protein
//    costs one instance per hydrogen bond. The contacts follow vibrations, trajectory frames and live previews.
// 2. Weak bonds in the molecule's bond list (a hydrogen bonded twice, or a bond much longer than the sum of the
//    covalent radii, e.g. H···O or metal···ligand contacts from a file's connectivity): Viewport.buildBondSegments
//    draws them as thin dashed bonds (weakBondFlags) instead of full cylinders.
import * as THREE from 'three';
import { element } from './elements.js';

/** macOS RenderOptions defaults: H···A ≤ 2.5 Å, angle D–H···A ≥ 120°, colour (0.25, 0.65, 1.0). */
export const HBOND_DEFAULTS = { maxDistance: 2.5, minAngle: 120 };
/** Donor / acceptor elements (HydrogenBonds.polar). */
export const POLAR = new Set([7, 8, 9, 16, 17]);
/** A bond this much longer than the covalent-radius sum is a contact, not a covalent bond (perception uses +0.45 Å). */
export const WEAK_BOND_MARGIN = 0.5;
/** Above this many atoms the contacts are re-detected at most every HEAVY_REFRESH_MS while atoms move. */
const HEAVY_ATOMS = 3000, HEAVY_REFRESH_MS = 400, MAX_ATOMS = 300000;

const dist = (p, q) => Math.hypot(p.x - q.x, p.y - q.y, p.z - q.z);
function angleAt(a, b, c) { // degrees at b
  const ux = a.x - b.x, uy = a.y - b.y, uz = a.z - b.z, vx = c.x - b.x, vy = c.y - b.y, vz = c.z - b.z;
  const l = Math.hypot(ux, uy, uz) * Math.hypot(vx, vy, vz);
  return l < 1e-12 ? 0 : Math.acos(Math.max(-1, Math.min(1, (ux * vx + uy * vy + uz * vz) / l))) * 180 / Math.PI;
}

/**
 * HydrogenBonds.find. `z[i]` atomic numbers, `bonds` [{a, b}], `P[i]` {x, y, z}. H is bonded (by the bond list,
 * or to the nearest polar atom within 1.25 Å when it has no bond) to a polar donor D; the acceptor A is polar,
 * not D, not bonded to H; 1.2 < H···A ≤ maxDistance; angle D–H···A ≥ minAngle. Sorted by (hydrogen, acceptor).
 * Spatial hash over the polar atoms only, so proteins stay linear in the atom count.
 */
export function findHydrogenBonds(z, bonds, P, { maxDistance = HBOND_DEFAULTS.maxDistance, minAngle = HBOND_DEFAULTS.minAngle } = {}) {
  const n = z.length, out = [];
  if (n < 3) return out;
  const adj = Array.from({ length: n }, () => []);
  for (const b of bonds) if (b.a < n && b.b < n) { adj[b.a].push(b.b); adj[b.b].push(b.a); }
  const cell = Math.max(maxDistance, 1.25);
  const key = (x, y, zz) => `${x},${y},${zz}`;
  const grid = new Map();
  for (let i = 0; i < n; i++) {
    if (!POLAR.has(z[i]) || !P[i]) continue;
    const k = key(Math.floor(P[i].x / cell), Math.floor(P[i].y / cell), Math.floor(P[i].z / cell));
    let list = grid.get(k); if (!list) grid.set(k, (list = [])); list.push(i);
  }
  if (!grid.size) return out;
  const near = (p, r) => {
    const res = [], cx = Math.floor(p.x / cell), cy = Math.floor(p.y / cell), cz = Math.floor(p.z / cell);
    for (let dx = -1; dx <= 1; dx++) for (let dy = -1; dy <= 1; dy++) for (let dz = -1; dz <= 1; dz++) {
      const list = grid.get(key(cx + dx, cy + dy, cz + dz));
      if (list) for (const j of list) if (dist(P[j], p) <= r) res.push(j);
    }
    return res;
  };
  for (let h = 0; h < n; h++) {
    if (z[h] !== 1 || !P[h]) continue;
    // The covalent partner: the nearest bonded polar atom (a file may also bond H to its acceptor).
    let donor = null, best = Infinity;
    for (const j of adj[h]) if (POLAR.has(z[j]) && dist(P[j], P[h]) < best) { best = dist(P[j], P[h]); donor = j; }
    if (donor == null && !adj[h].length) for (const j of near(P[h], 1.25)) if (dist(P[j], P[h]) < best) { best = dist(P[j], P[h]); donor = j; }
    if (donor == null) continue;
    for (const a of near(P[h], maxDistance)) {
      if (a === donor || adj[h].includes(a)) continue;
      const d = dist(P[h], P[a]);
      if (d <= 1.2 || d > maxDistance) continue;
      const ang = angleAt(P[donor], P[h], P[a]);
      if (ang < minAngle) continue;
      out.push({ donor, hydrogen: h, acceptor: a, distance: d, angle: ang });
    }
  }
  return out.sort((p, q) => p.hydrogen - q.hydrogen || p.acceptor - q.acceptor);
}

/** Non-metals (metalloids included): an over-long bond between two of them is only a contact when it joins
 *  H or two donor/acceptor atoms. Over-long C–C or C–N bonds are covalent bonds with poor coordinates (e.g.
 *  disordered heme groups in old PDB entries) and stay solid. */
const NON_METALS = new Set([1, 2, 5, 6, 7, 8, 9, 10, 14, 15, 16, 17, 18, 33, 34, 35, 36, 52, 53, 54, 85, 86]);
export function contactPair(za, zb) {
  if (!NON_METALS.has(za) || !NON_METALS.has(zb)) return true; // metal–ligand
  return za === 1 || zb === 1 || (POLAR.has(za) && POLAR.has(zb));
}

/**
 * Bonds of the molecule's bond list that are contacts rather than covalent bonds (drawn dashed): every bond of a
 * hydrogen except its shortest one, and bonds longer than covalent radius sum + WEAK_BOND_MARGIN that involve a
 * metal, a hydrogen or two polar atoms (contactPair).
 * `mol` = {atoms: [{z, pos}], bonds: [{a, b}]}. Returns a Uint8Array (1 = weak) or null when there are none.
 */
export function weakBondFlags(mol) {
  const atoms = mol?.atoms || [], bonds = mol?.bonds || [];
  if (!bonds.length) return null;
  const flags = new Uint8Array(bonds.length);
  const len = (b) => { const p = atoms[b.a]?.pos, q = atoms[b.b]?.pos; return p && q ? Math.hypot(p[0] - q[0], p[1] - q[1], p[2] - q[2]) : 0; };
  const shortestH = new Map(); // hydrogen -> [bond index, length]
  let any = false;
  bonds.forEach((b, k) => {
    const za = atoms[b.a]?.z, zb = atoms[b.b]?.z;
    if (!(za > 0) || !(zb > 0)) return;
    const d = len(b);
    if (contactPair(za, zb) && d > element(za).covalent + element(zb).covalent + WEAK_BOND_MARGIN) { flags[k] = 1; any = true; }
    for (const h of [za === 1 ? b.a : -1, zb === 1 ? b.b : -1]) {
      if (h < 0) continue;
      const cur = shortestH.get(h);
      if (!cur) shortestH.set(h, [k, d]);
      else if (d < cur[1]) { flags[cur[0]] = 1; any = true; shortestH.set(h, [k, d]); }
      else { flags[k] = 1; any = true; }
    }
  });
  return any ? flags : null;
}

// Scratch objects for sync (called every animation frame).
const T = { M: new THREE.Matrix4(), q: new THREE.Quaternion(), s: new THREE.Vector3(), up: new THREE.Vector3(0, 1, 0), u: new THREE.Vector3(), a: new THREE.Vector3(), mid: new THREE.Vector3() };
const RADIUS = 0.04, DASH_PERIOD = 0.13; // macOS: radius 0.035, period max(3.6 r, 0.05), dash 10–68 %

/** Unlit material for dashed cylinders: CylinderGeometry(1, 1, 1, 8, 1, true) instances with a per-instance
 *  'dashCount' attribute (dash from 10 % to 68 % of each period, cut in the fragment shader). Also used by
 *  residue-focus.js for polar contacts. */
export function dashedMaterial(color) {
  const mat = new THREE.MeshBasicMaterial({ color, toneMapped: false });
  mat.onBeforeCompile = (sh) => {
    sh.vertexShader = 'attribute float dashCount;\nvarying float vDash;\n'
      + sh.vertexShader.replace('#include <begin_vertex>', '#include <begin_vertex>\n  vDash = uv.y * dashCount;');
    sh.fragmentShader = 'varying float vDash;\n'
      + sh.fragmentShader.replace('void main() {', 'void main() {\n  float dashF = fract(vDash);\n  if (dashF < 0.1 || dashF > 0.68) discard;');
  };
  mat.customProgramCacheKey = () => 'vv-dashed-hbond';
  return mat;
}

/** Viewport layer: the dashed hydrogen-bond instances (in molGroup; built by rebuild, moved by updateMatrices). */
export class InteractionLayer {
  constructor(vp) {
    this.vp = vp;
    this.weakFor = null; this.weak = null;
    this.mesh = null; this.list = []; this.cap = 0;
    this.detectedVersion = -1; this.detectedAt = 0;
    this.geo = new THREE.CylinderGeometry(1, 1, 1, 8, 1, true); // uv.y runs along the axis (0 bottom, 1 top)
    this.mat = dashedMaterial(new THREE.Color().setRGB(0.25, 0.65, 1.0, THREE.SRGBColorSpace));
  }

  /** Weak-bond flags of the current molecule (cached per molecule object). */
  weakBonds() {
    const mol = this.vp.molecule;
    if (this.weakFor !== mol) { this.weakFor = mol; this.weak = weakBondFlags(mol); }
    return this.weak;
  }

  enabled() {
    const vp = this.vp, n = vp.molecule?.atoms.length || 0;
    return !!vp.options.showHydrogenBonds && n > 2 && n <= MAX_ATOMS;
  }

  /** Re-detects the contacts from the displayed positions. */
  detect() {
    const vp = this.vp, mol = vp.molecule;
    this.detectedVersion = vp.positionsVersion; this.detectedAt = performance.now();
    const z = mol.atoms.map((a) => a.z);
    this.list = findHydrogenBonds(z, mol.bonds, vp.positions)
      .filter((b) => vp.atomVisible(b.hydrogen) && vp.atomVisible(b.acceptor));
  }

  ensureCapacity(group) {
    const need = this.list.length;
    if (this.mesh && need <= this.cap) return;
    if (this.mesh) { group.remove(this.mesh); this.mesh.dispose(); }
    this.cap = Math.max(16, need * 2);
    this.dash = new THREE.InstancedBufferAttribute(new Float32Array(this.cap), 1);
    this.dash.setUsage(THREE.DynamicDrawUsage);
    this.geo.dispose();   // frees the old dashCount buffer; the rest is uploaded again
    this.geo.setAttribute('dashCount', this.dash);
    this.mesh = new THREE.InstancedMesh(this.geo, this.mat, this.cap);
    this.mesh.instanceMatrix.setUsage(THREE.DynamicDrawUsage);
    this.mesh.frustumCulled = false;
    this.mesh.renderOrder = 1;
    group.add(this.mesh);
  }

  /** Viewport.rebuild: molGroup was just emptied. */
  build(group) {
    this.group = group; this.mesh = null; this.cap = 0; this.list = []; this.count = 0;
    if (!this.enabled()) return;
    this.detect();
    this.ensureCapacity(group);
    this.sync(true);
  }

  /** Viewport.updateMatrices: follow the displayed positions (re-detecting, throttled for big structures). */
  sync(fresh = false) {
    const vp = this.vp;
    if (!this.group || !vp.molecule) return;
    if (!this.mesh && !this.enabled()) return;
    if (!fresh && this.enabled() && vp.positionsVersion !== this.detectedVersion) {
      const n = vp.molecule.atoms.length;
      // MD playback sets minDetectMs (md.js, macOS ee0434b): the contacts are found again at most that often while the
      // lines themselves follow every frame; pausing clears it and re-detects.
      const every = Math.max(n > HEAVY_ATOMS ? HEAVY_REFRESH_MS : 0, this.minDetectMs || 0);
      if (!every || performance.now() - this.detectedAt > every) { this.detect(); this.ensureCapacity(this.group); }
    }
    if (!this.mesh) return;
    const P = vp.positions, { M, q, s, up, u, a, mid } = T;
    let k = 0;
    for (const b of this.list) {
      const p = P[b.hydrogen], c = P[b.acceptor];
      if (!p || !c) continue;
      // Trim at the atom surfaces, as macOS does.
      const ra = vp.atomRadius(1) * 0.9, rc = vp.atomRadius(vp.molecule.atoms[b.acceptor].z) * 0.9;
      u.subVectors(c, p); const len = u.length();
      if (len <= ra + rc + 0.1) continue;
      u.divideScalar(len);
      a.copy(p).addScaledVector(u, ra);
      const l = len - ra - rc;
      mid.copy(a).addScaledVector(u, l / 2);
      q.setFromUnitVectors(up, u); s.set(RADIUS, l, RADIUS);
      M.compose(mid, q, s); this.mesh.setMatrixAt(k, M);
      this.dash.setX(k, Math.max(3, Math.round(l / DASH_PERIOD)));
      k++;
    }
    this.mesh.count = k;
    this.mesh.instanceMatrix.needsUpdate = true;
    this.dash.needsUpdate = true;
    this.count = k;
  }
}
