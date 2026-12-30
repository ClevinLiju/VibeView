// three.js molecule viewport: styles, picking, selection overlays, labels, measurements,
// isosurfaces, vibrations and image export.
import * as THREE from 'three';
import { EffectComposer } from 'three/addons/postprocessing/EffectComposer.js';
import { RenderPass } from 'three/addons/postprocessing/RenderPass.js';
import { GTAOPass } from 'three/addons/postprocessing/GTAOPass.js';
import { OutputPass } from 'three/addons/postprocessing/OutputPass.js';
import { Pass, FullScreenQuad } from 'three/addons/postprocessing/Pass.js';
import { SMAAPass } from 'three/addons/postprocessing/SMAAPass.js';
import { element, cssColor, isotopeSymbol } from './elements.js';
import { CartoonLayer } from './cartoon.js';
import { MeasureOverlay } from './measure-overlay.js';
import { InteractionLayer } from './interactions.js';
import { EllipsoidLayer } from './ellipsoid-layer.js';
import { fadeMinor } from './disorder.js';
import { ResidueFocus } from './residue-focus.js';
import { cellCorners } from './unit-cell.js'; // periodic cell box in fit()
import { applyImpostors, aoToggle } from './impostors.js'; // GPU sphere impostors for big structures
import { aromaticRings, aromaticBondLines, drawsCircles, ringCircle, bondKey, CIRCLE_PIECES } from './aromatic-rings.js';
import { LookEffects } from './look-effects.js'; // fog, shadows, depth blur, outline (Display ▸ Effects)
import { LOOK_DEFAULTS, aoMapping, lookOf } from './look-settings.js';
import { surfaceMaterial, tintSurface } from './orbital-look.js'; // orbital and density lobes
import { decodeArray } from './dom.js';
import { ClipPlane } from './clip-plane.js'; // Display ▸ Clipping plane

// macOS RenderTheme.background (Sources/MolRender/RenderTypes.swift), sRGB:
// light (0.93, 0.94, 0.96), dark (0.12, 0.13, 0.15), black, white. On screen macOS shows these
// truncated to 8 bits (dark measured as #1E2126 in a Mac screenshot), so the hex values are floored.
const srgbHex = (r, g, b) => (Math.floor(r * 255) << 16) | (Math.floor(g * 255) << 8) | Math.floor(b * 255);
export const THEMES = {
  light: { bg: srgbHex(0.93, 0.94, 0.96), fg: '#1a1a1f' }, // #EDEFF4
  dark: { bg: srgbHex(0.12, 0.13, 0.15), fg: '#f2f2f2' }, // #1E2126
  black: { bg: 0x000000, fg: '#f2f2f2' },
  white: { bg: 0xffffff, fg: '#1a1a1f' },
};

/**
 * The scene pass: draws into its own 4× MSAA half-float target (flagged as an XR target so three.js tone maps the
 * scene per sample) and copies the resolved image into the composer's single-sample buffer. Depth is not resolved
 * (nothing reads it), and the key light's shadow map is drawn here once per frame: with three's autoUpdate every
 * renderer.render (the AO G-buffer, the look depth pre-pass) drew it again.
 */
class MSAAScenePass extends Pass {
  constructor(renderPass) {
    super();
    this.renderPass = renderPass;
    this.target = new THREE.WebGLRenderTarget(1, 1, { type: THREE.HalfFloatType, samples: 4, colorSpace: THREE.LinearSRGBColorSpace, resolveDepthBuffer: false });
    this.target.isXRRenderTarget = true;
    this.copy = new FullScreenQuad(new THREE.ShaderMaterial({
      uniforms: { tDiffuse: { value: null } },
      vertexShader: 'varying vec2 vUv; void main() { vUv = uv; gl_Position = projectionMatrix * modelViewMatrix * vec4(position, 1.0); }',
      fragmentShader: 'uniform sampler2D tDiffuse; varying vec2 vUv; void main() { gl_FragColor = texture2D(tDiffuse, vUv); }',
      blending: THREE.NoBlending, depthTest: false, depthWrite: false,
    }));
  }
  setSize(w, h) { this.target.setSize(w, h); }
  render(renderer, writeBuffer, readBuffer, deltaTime, maskActive) {
    const sm = renderer.shadowMap;
    sm.autoUpdate = false;
    sm.needsUpdate = true;
    this.renderPass.render(renderer, null, this.target, deltaTime, maskActive);
    sm.needsUpdate = false;
    this.copy.material.uniforms.tDiffuse.value = this.target.texture;
    renderer.setRenderTarget(this.renderToScreen ? null : writeBuffer);
    this.copy.render(renderer);
  }
  dispose() { this.target.dispose(); this.copy.material.dispose(); this.copy.dispose(); }
}

/** Tessellation by atom count (macOS SceneQuality idea): smooth for small molecules, cheap for proteins. */
function lodSegments(n) {
  if (n <= 400) return { sw: 64, sh: 40, cyl: 40 };
  if (n <= 3000) return { sw: 40, sh: 26, cyl: 28 };
  if (n <= 20000) return { sw: 24, sh: 16, cyl: 16 };
  return { sw: 14, sh: 10, cyl: 10 };
}

/** macOS LightingRig.studioEnvironment: procedural equirectangular "photo studio" (overhead softbox, warm key
 *  softbox upper left, cool strip right, neutral floor), 256×128, 8-bit like the NSImage it builds. */
function studioEnvironment(dark) {
  const w = 256, hh = 128;
  const data = new Uint8Array(w * hh * 4);
  const box = (u, v, cu, cv, su, sv) => {
    const du = Math.min(Math.abs(u - cu), 1 - Math.abs(u - cu)) / su, dv = (v - cv) / sv;
    return Math.exp(-Math.pow(du * du + dv * dv, 2));
  };
  for (let y = 0; y < hh; y++) {
    const v = y / (hh - 1);
    for (let x = 0; x < w; x++) {
      const u = x / w;
      const base = dark ? (v < 0.5 ? 0.10 + 0.12 * (0.5 - v) : 0.03) : (v < 0.5 ? 0.62 + 0.3 * (0.5 - v) : 0.30 - 0.12 * (v - 0.5));
      const top = box(u, v, 0.5, 0.0, 2, 0.16) * (dark ? 1.6 : 1.4);
      const key = box(u, v, 0.37, 0.3, 0.07, 0.1) * 2.4;
      const strip = box(u, v, 0.72, 0.42, 0.025, 0.2) * 1.4;
      const r = base + top + key * 1.0 + strip * 0.8, g = base + top + key * 0.96 + strip * 0.9, b = base + top + key * 0.9 + strip * 1.05;
      // NSImage rows run top to bottom; DataTexture rows bottom to top (flipY is false for data textures).
      const o = ((hh - 1 - y) * w + x) * 4;
      data[o] = Math.min(255, r * 255); data[o + 1] = Math.min(255, g * 255); data[o + 2] = Math.min(255, b * 255); data[o + 3] = 255;
    }
  }
  const tex = new THREE.DataTexture(data, w, hh, THREE.RGBAFormat);
  tex.colorSpace = THREE.SRGBColorSpace;
  tex.mapping = THREE.EquirectangularReflectionMapping;
  tex.magFilter = THREE.LinearFilter; tex.minFilter = THREE.LinearFilter;
  tex.needsUpdate = true;
  return tex;
}

export const DEFAULT_OPTIONS = {
  style: 'ballAndStick', // ballAndStick | tube | wireframe | spaceFilling | cartoon
  cartoonColoring: 'auto', // auto | chain | ss | rainbow | bfactor | plddt | uniform (cartoon.js; auto = RCSB look, pLDDT for predicted models)
  colourSafe: false, // palettes for colour-vision deficiency: cartoon and surface chains, status and chart colours (colour-palette.js)
  cartoonAssembly: 'assembly', // assembly (biological assembly 1 of a PDB file) | asymmetric (every chain in the file)
  cartoonHidesWater: false, // cartoon: waters hidden instead of drawn as blue oxygen spheres
  glycanSymbols: true, // cartoon: sugars as 3D-SNFG symbols (glycan-layer.js; macOS RenderOptions.glycanSymbols)
  atomScale: 0.25, bondRadius: 0.12, tubeRadius: 0.18, wireWidth: 1.5,
  showBondOrders: true, showHydrogens: true, splitBondColors: true,
  aromaticStyle: 'kekule', // kekule | dashed | circle | circleDashed (macOS RenderOptions.aromaticStyle)
  ellipsoids: 0, // thermal ellipsoids: probability in %, 0 = off (ellipsoid-layer.js; ball and stick)
  colorScheme: 'element', // element | charge | uniform
  chargeRange: 0, // colour by charge: |q| drawn fully red / blue; 0 = the largest |q| of the structure (charges.js)
  uniformColor: '#9aa0a8',
  labelMode: 'none', // none | element | index | elementIndex | charge | custom
  // Scene background: macOS light gray (#EDEFF4) by default, whatever the interface theme ('auto' follows it).
  theme: 'light', background: null,
  material: 'glossy', // matte | glossy | satin | metallic | flat
  ambientOcclusion: true, projection: 'perspective', showAxes: true,
  showScaleBar: false, scaleBarUnit: 'Å', // live-view overlay (bottom right), like the axes; unit: Å | nm | pm | bohr
  dihedralPlanes: false, // measure-overlay.js: show the two planes of dihedral monitors (per-monitor override m.planes)
  showHydrogenBonds: true, // interactions.js: dashed D–H···A contacts (macOS RenderOptions.showHydrogenBonds)
  // The tunable look (look-settings.js; macOS LookSettings): AO strength/radius, shadows, fog strength/start, depth
  // blur, outline. depthCueing is the fog switch (macOS RenderOptions.depthCueing).
  depthCueing: false,
  ...LOOK_DEFAULTS,
};
/** Options that only change effects: setOptions skips the geometry rebuild for them (sliders stay smooth). */
const EFFECT_ONLY_KEYS = new Set(['depthCueing', 'ambientOcclusion', 'ambientOcclusionIntensity', 'ambientOcclusionRadius', 'shadows',
  'fogStrength', 'fogPosition', 'depthOfField', 'depthBlurStrength', 'outline', 'outlineWidth', 'outlineColor']);

// macOS MaterialLibrary.pbrParameters: roughness, metalness, clear coat, clear-coat roughness.
const MATERIALS = {
  glossy: { roughness: 0.34, metalness: 0.0, clearcoat: 0.55, clearcoatRoughness: 0.07 },
  satin: { roughness: 0.5, metalness: 0.0, clearcoat: 0.2, clearcoatRoughness: 0.28 },
  matte: { roughness: 0.82, metalness: 0.0, clearcoat: 0, clearcoatRoughness: 0 },
  ceramic: { roughness: 0.42, metalness: 0.0, clearcoat: 1.0, clearcoatRoughness: 0.03 },
  metallic: { roughness: 0.3, metalness: 0.5, clearcoat: 0.3, clearcoatRoughness: 0.1 },
};
// Scale bar units: Å per unit (bohr = CODATA 2018 a0).
export const SCALE_BAR_UNITS = { 'Å': 1, nm: 10, pm: 0.01, bohr: 0.529177210903 };
/** macOS ScaleBarMath.niceLength: the 1, 2 or 5 × 10^k length (in the unit) closest in log scale to targetPx pixels. */
export function scaleBarNiceLength(unitsPerPx, targetPx = 90) {
  if (!(unitsPerPx > 0) || !Number.isFinite(unitsPerPx)) return { value: 1, px: 0 };
  const want = unitsPerPx * targetPx, e = Math.floor(Math.log10(want));
  let best = 1, err = Infinity;
  for (const k of [e - 1, e, e + 1]) for (const m of [1, 2, 5]) {
    const v = m * 10 ** k, d = Math.abs(Math.log(v / want));
    if (d < err) { best = v; err = d; }
  }
  return { value: best, px: best / unitsPerPx };
}
/** "5 Å", "0.5 nm", "500 pm", "10 bohr". */
export function scaleBarLabel(v, unit) {
  return `${v >= 1 ? Math.round(v) : Number(v.toPrecision(1))} ${unit}`;
}
// SceneKit light intensity (lumen-like, 1000 = unit) → three.js physically based intensity (π = unit radiance).
const SCN = (x) => (x / 1000) * Math.PI;

const tmpM = new THREE.Matrix4();
const tmpQ = new THREE.Quaternion();
const tmpS = new THREE.Vector3();
const tmpP = new THREE.Vector3();
const UP = new THREE.Vector3(0, 1, 0);
const tmpColor = new THREE.Color();
// Scratch vectors for the allocation-free per-frame paths (updateMatrices, bondPlaneDirInto, camera steps).
const sA = new THREE.Vector3(), sB = new THREE.Vector3(), sC = new THREE.Vector3();
const sE = new THREE.Vector3(), sF = new THREE.Vector3();
const sQ = new THREE.Quaternion();

function v3(a) { return new THREE.Vector3(a[0], a[1], a[2]); }

// Adaptive quality: while the camera moves or atoms animate, frames use a cheaper ambient occlusion (fewer
// samples; geometry, MSAA and SMAA stay at full resolution); IDLE_MS after the last motion one full-quality frame
// is drawn.
const IDLE_MS = 150;
const FAST_AO_MIN_ATOMS = 400; // small molecules are cheap enough to keep full quality while moving
// Camera feel: wheel/keyboard zoom eases toward its goal (time constant, s); orbit/pan glide after release.
const ZOOM_TAU = 0.065;
const INERTIA_TAU = 0.18, INERTIA_MIN_SPEED = 60, INERTIA_STOP = 10, INERTIA_MAX_SPEED = 2500; // s, px/s
const DRAG_SAMPLE_MS = 80; // release velocity = pointer motion over the last 80 ms

/** Drawing-buffer pixel ratio: the screen's, capped at 2 (4× MSAA + SMAA at 2× is already beyond visible). */
function viewPixelRatio() { return Math.min(window.devicePixelRatio || 1, 2); }

/** LightingRig.apply's test: mean sRGB component below 0.5 (THREE.Color stores linear components). */
function isDarkBackground(c) {
  const s = c.getRGB({ r: 0, g: 0, b: 0 }, THREE.SRGBColorSpace);
  return (s.r + s.g + s.b) / 3 < 0.5;
}

/** Ray (origin o, unit dir d) to sphere hit distance, or -1. */
function raySphere(o, d, c, r) {
  const ox = o.x - c.x, oy = o.y - c.y, oz = o.z - c.z;
  const b = ox * d.x + oy * d.y + oz * d.z;
  const cc = ox * ox + oy * oy + oz * oz - r * r;
  const disc = b * b - cc;
  if (disc < 0) return -1;
  const t = -b - Math.sqrt(disc);
  return t > 0 ? t : (-b + Math.sqrt(disc) > 0 ? 0 : -1);
}
/** Closest distance between a ray and a segment, plus the ray parameter at closest approach. */
function raySegment(o, d, a, b) {
  const u = new THREE.Vector3().subVectors(b, a);
  const w = new THREE.Vector3().subVectors(o, a);
  const B = d.dot(u), C = u.dot(u) || 1e-12, D = d.dot(w), E = u.dot(w);
  const den = C - B * B;
  let t = den > 1e-12 ? (E - B * D) / den : 0;
  t = Math.max(0, Math.min(1, t));
  let s = Math.max(0, t * B - D);
  t = Math.max(0, Math.min(1, (s * B + E) / C));
  s = Math.max(0, t * B - D);
  const p = o.clone().addScaledVector(d, s);
  const q = a.clone().addScaledVector(u, t);
  return { dist: p.distanceTo(q), s };
}

/** Eigen-decomposition of a symmetric 3×3 matrix (cyclic Jacobi). vectors[i][k] = component i of eigenvector k. */
function jacobiEigen(M) {
  const a = M.map((r) => r.slice());
  const v = [[1, 0, 0], [0, 1, 0], [0, 0, 1]];
  for (let sweep = 0; sweep < 50; sweep++) {
    let off = 0;
    for (let i = 0; i < 3; i++) for (let j = i + 1; j < 3; j++) off += a[i][j] * a[i][j];
    if (off < 1e-18) break;
    for (let p = 0; p < 3; p++) for (let q = p + 1; q < 3; q++) {
      if (Math.abs(a[p][q]) < 1e-15) continue;
      const theta = (a[q][q] - a[p][p]) / (2 * a[p][q]);
      const t = Math.sign(theta || 1) / (Math.abs(theta) + Math.sqrt(theta * theta + 1));
      const cs = 1 / Math.sqrt(t * t + 1), sn = t * cs;
      for (let k = 0; k < 3; k++) { const akp = a[k][p], akq = a[k][q]; a[k][p] = cs * akp - sn * akq; a[k][q] = sn * akp + cs * akq; }
      for (let k = 0; k < 3; k++) { const apk = a[p][k], aqk = a[q][k]; a[p][k] = cs * apk - sn * aqk; a[q][k] = sn * apk + cs * aqk; }
      for (let k = 0; k < 3; k++) { const vkp = v[k][p], vkq = v[k][q]; v[k][p] = cs * vkp - sn * vkq; v[k][q] = sn * vkp + cs * vkq; }
    }
  }
  return { values: [a[0][0], a[1][1], a[2][2]], vectors: v };
}

/** Maximum matching in a general graph (Edmonds' blossom algorithm). adj: neighbour lists. Returns match[]. */
function maxMatching(n, adj) {
  const match = new Int32Array(n).fill(-1);
  // Greedy start, then augment from every unmatched vertex.
  for (let v = 0; v < n; v++) if (match[v] < 0) for (const u of adj[v]) if (match[u] < 0) { match[v] = u; match[u] = v; break; }
  const p = new Int32Array(n), base = new Int32Array(n), used = new Uint8Array(n), blossom = new Uint8Array(n), mark = new Uint8Array(n);
  const lca = (a, b) => {
    mark.fill(0);
    for (;;) { a = base[a]; mark[a] = 1; if (match[a] < 0) break; a = p[match[a]]; }
    for (;;) { b = base[b]; if (mark[b]) return b; b = p[match[b]]; }
  };
  const markPath = (v, b, child) => {
    while (base[v] !== b) { blossom[base[v]] = blossom[base[match[v]]] = 1; p[v] = child; child = match[v]; v = p[match[v]]; }
  };
  const findPath = (root) => {
    used.fill(0); p.fill(-1);
    for (let i = 0; i < n; i++) base[i] = i;
    used[root] = 1;
    const q = [root];
    for (let qh = 0; qh < q.length; qh++) {
      const v = q[qh];
      for (const to of adj[v]) {
        if (base[v] === base[to] || match[v] === to) continue;
        if (to === root || (match[to] >= 0 && p[match[to]] >= 0)) {
          const cb = lca(v, to);
          blossom.fill(0);
          markPath(v, cb, to); markPath(to, cb, v);
          for (let i = 0; i < n; i++) if (blossom[base[i]]) { base[i] = cb; if (!used[i]) { used[i] = 1; q.push(i); } }
        } else if (p[to] < 0) {
          p[to] = v;
          if (match[to] < 0) return to;
          used[match[to]] = 1; q.push(match[to]);
        }
      }
    }
    return -1;
  };
  for (let v = 0; v < n; v++) {
    if (match[v] >= 0) continue;
    let u = findPath(v);
    while (u >= 0) { const pv = p[u], ppv = match[pv]; match[u] = pv; match[pv] = u; u = ppv; }
  }
  return match;
}

const circle = { c: [0, 0, 0], u: [1, 0, 0], v: [0, 1, 0], r: 0 }; // updateMatrices scratch (ring circles)
const kekuleCache = new WeakMap();
/**
 * Port of MolCore Molecule.kekuleDisplayOrders(): bond orders for display with every aromatic (1.5) bond shown
 * as single or double in one alternating Kekulé structure. C/Si/B (and 2-connected N/P, cationic 3-connected N/P)
 * without an exocyclic double bond need a double bond; a 2-connected N/P only in five-membered rings may be the
 * pyrrole-type donor when no perfect structure exists; failing that, a maximum partial assignment is used.
 * Each connected aromatic system is matched separately.
 */
export function kekuleDisplayOrders(mol) {
  const hit = kekuleCache.get(mol);
  if (hit && hit.bonds === mol.bonds && hit.count === mol.bonds.length) return hit.orders;
  const n = mol.atoms.length, bonds = mol.bonds;
  const arom = [];
  bonds.forEach((b, k) => { if (b.order === 1.5 && b.a < n && b.b < n) arom.push(k); });
  const deg = new Int32Array(n), exo = new Uint8Array(n), inArom = new Uint8Array(n);
  const aromAdj = Array.from({ length: n }, () => []);
  for (const b of bonds) {
    if (b.a >= n || b.b >= n) continue;
    deg[b.a]++; deg[b.b]++;
    if (b.order === 2 || b.order === 3) exo[b.a] = exo[b.b] = 1;
  }
  for (const k of arom) { const b = bonds[k]; inArom[b.a] = inArom[b.b] = 1; aromAdj[b.a].push(b.b); aromAdj[b.b].push(b.a); }
  // Smallest aromatic ring through a 2-connected atom: shortest path between its two neighbours avoiding it.
  const ringSize = (i) => {
    const [s, t] = aromAdj[i]; if (t == null) return 0;
    const dist = new Map([[s, 0]]); const q = [s];
    for (let h = 0; h < q.length; h++) {
      const v = q[h]; if (v === t) return dist.get(v) + 2;
      if (dist.get(v) > 8) break;
      for (const w of aromAdj[v]) if (w !== i && !dist.has(w)) { dist.set(w, dist.get(v) + 1); q.push(w); }
    }
    return 0;
  };
  const attempt = (relax, partial) => {
    const need = new Uint8Array(n);
    for (let i = 0; i < n; i++) {
      if (!inArom[i] || exo[i]) continue;
      const z = mol.atoms[i].z;
      if (z === 6 || z === 14 || z === 5) need[i] = 1;
      else if (z === 7 || z === 15) {
        const donor = relax && deg[i] === 2 && ringSize(i) === 5;
        need[i] = (deg[i] === 2 && !donor) || (deg[i] === 3 && (mol.atoms[i].charge || 0) > 0.5) ? 1 : 0;
      }
    }
    const sid = new Int32Array(n).fill(-1); let cnt = 0;
    for (let i = 0; i < n; i++) if (need[i]) sid[i] = cnt++;
    const g = Array.from({ length: cnt }, () => []);
    for (const k of arom) { const { a, b } = bonds[k]; if (sid[a] >= 0 && sid[b] >= 0) { g[sid[a]].push(sid[b]); g[sid[b]].push(sid[a]); } }
    // Connected components keep the O(V^3) matcher cheap on proteins (many small rings).
    const comp = new Int32Array(cnt).fill(-1), match = new Int32Array(cnt).fill(-1);
    for (let s = 0; s < cnt; s++) {
      if (comp[s] >= 0) continue;
      const members = [s]; comp[s] = s;
      for (let h = 0; h < members.length; h++) for (const w of g[members[h]]) if (comp[w] < 0) { comp[w] = s; members.push(w); }
      const local = new Map(members.map((v, i) => [v, i]));
      const m = maxMatching(members.length, members.map((v) => g[v].map((w) => local.get(w))));
      members.forEach((v, i) => { match[v] = m[i] >= 0 ? members[m[i]] : -1; });
    }
    if (!partial && match.includes(-1)) return null;
    const out = bonds.map((b) => b.order);
    for (const k of arom) { const { a, b } = bonds[k]; out[k] = sid[a] >= 0 && sid[b] >= 0 && match[sid[a]] === sid[b] ? 2 : 1; }
    return out;
  };
  const orders = attempt(false, false) || attempt(true, false) || attempt(true, true);
  kekuleCache.set(mol, { bonds, count: bonds.length, orders });
  return orders;
}

/** Windows ▸ Accessibility ▸ Visual effects ▸ Animation effects is off: no glide after a drag, no eased zoom. */
const reducedMotion = () => window.matchMedia('(prefers-reduced-motion: reduce)').matches;

export class Viewport {
  constructor(container, overlayCanvas) {
    this.container = container;
    this.overlay = overlayCanvas;
    this.octx = overlayCanvas.getContext('2d');
    this.options = { ...DEFAULT_OPTIONS };
    this.molecule = null;
    this.positions = []; // displayed positions (Vector3), may differ from molecule during animation
    this.selection = new Set();
    this.hover = null; // {kind:'atom'|'bond', index}
    this.measurements = []; // {atoms:[...], value, kind}
    this.pendingPicks = []; // atoms picked by Link/Gauge tools
    this.surfaces = new THREE.Group();
    this.hidden = new Set(); // atoms hidden by console commands
    this.cartoon = new CartoonLayer(this); // protein cartoon (style 'cartoon')
    this.interactions = new InteractionLayer(this); // dashed hydrogen bonds and weak bonds (interactions.js)
    this.ellipsoids = new EllipsoidLayer(this); // thermal ellipsoids (ellipsoid-layer.js)
    this.residueFocus = new ResidueFocus(this); // focused residue: neighbours, polar contacts (residue-focus.js)
    this.colorOverrides = new Map(); // atom index -> css colour (console "color")
    this.arrows = null;
    this.vibration = null;
    this.listeners = {};
    this.dirty = true;
    // No default-framebuffer MSAA: every frame goes through the composer (its own MSAA target + SMAA), and the
    // canvas only receives the final full-screen pass, so a multisampled backbuffer would just cost memory.
    this.renderer = new THREE.WebGLRenderer({ antialias: false, preserveDrawingBuffer: false, alpha: true, powerPreference: 'high-performance' });
    this.renderer.setPixelRatio(viewPixelRatio());
    this.renderer.setClearColor(0x000000, 0);
    this.renderer.outputColorSpace = THREE.SRGBColorSpace;
    // macOS renders HDR with a soft highlight shoulder (whitePoint 1.5) so white H atoms don't clip.
    // Khronos PBR Neutral leaves colours below ~0.8 untouched and only compresses highlights. The theme
    // background is not part of the WebGL image (the canvas is transparent over the container's CSS
    // background), so it stays exactly the macOS colour.
    this.renderer.toneMapping = THREE.NeutralToneMapping;
    this.renderer.toneMappingExposure = 1.0;
    container.appendChild(this.renderer.domElement);
    this.renderer.domElement.tabIndex = 0;
    this.renderer.domElement.className = 'gl';

    this.scene = new THREE.Scene();
    this.pmrem = new THREE.PMREMGenerator(this.renderer);
    this.envMaps = {}; // dark|light -> PMREM texture of the macOS studio environment
    this.scene.environment = this.studioEnvMap(false);
    // The graphics driver was reset (an update, waking up): three.js sends everything to the card again, except what had
    // been drawn there, the studio environment.
    this.renderer.domElement.addEventListener('webglcontextrestored', () => {
      this.pmrem = new THREE.PMREMGenerator(this.renderer);
      this.envMaps = {};
      this.applyLook();
    });

    this.persp = new THREE.PerspectiveCamera(35, 1, 0.05, 2000);
    this.ortho = new THREE.OrthographicCamera(-1, 1, 1, -1, -1000, 1000);
    this.camera = this.persp;
    this.target = new THREE.Vector3();
    this.distance = 12;
    this.orientation = new THREE.Quaternion();
    this.scene.add(this.persp); this.scene.add(this.ortho);

    // Lights follow the camera: the macOS LightingRig (Sources/MolRender/Lighting.swift). Its directional
    // lights shine along their local -z after eulerAngles (x, y) in camera space; a three.js directional
    // light shines from its position toward the target, so the position is the rotated +z axis.
    this.lightRig = new THREE.Group();
    const rigLight = (ex, ey) => {
      const l = new THREE.DirectionalLight(0xffffff, 1);
      l.position.copy(new THREE.Vector3(0, 0, 1).applyEuler(new THREE.Euler(ex, ey, 0, 'XYZ')).multiplyScalar(10));
      this.lightRig.add(l, l.target); // target at the rig origin (the camera)
      return l;
    };
    const key = rigLight(-0.45, -0.55), fill = rigLight(0.25, 0.7), rim = rigLight(0.2, Math.PI * 0.95);
    this.lights = { key, fill, rim };
    this.hemi = new THREE.AmbientLight(0xffffff, 0.4); // the rig's ambient node (name kept for callers)
    this.scene.add(this.hemi);
    this.scene.add(this.lightRig);

    this.molGroup = new THREE.Group();
    this.scene.add(this.molGroup);
    this.scene.add(this.surfaces);
    this.overlayGroup = new THREE.Group();
    this.measureOverlay = new MeasureOverlay(this); // geometry monitors (measure-overlay.js)
    this.scene.add(this.overlayGroup);
    // Overlay layers (layer-overlay.js): translucent molecules drawn over the structure; kept out of AO like overlays.
    // `layerBounds` (a THREE.Box3 or null) is set by the layer overlay so fit() frames the layers too.
    this.layerGroup = new THREE.Group();
    this.layerBounds = null;
    this.scene.add(this.layerGroup);

    // Overlay geometry (selection halos, hover, arrows); atoms and bonds use the LOD geometry below.
    this.sphereGeo = new THREE.SphereGeometry(1, 40, 28);
    this.cylGeo = new THREE.CylinderGeometry(1, 1, 1, 20, 1, true);
    this.coneGeo = new THREE.ConeGeometry(1, 1, 24, 1);
    this.lodKey = null;
    this.setLOD(0);
    // macOS glossy preset: physically based with a clear coat (MaterialLibrary.pbrParameters).
    this.material = new THREE.MeshPhysicalMaterial({ color: 0xffffff, roughness: 0.34, metalness: 0, clearcoat: 0.55, clearcoatRoughness: 0.07 });
    this.flatMaterial = new THREE.MeshBasicMaterial({ color: 0xffffff });
    this.highlightMat = new THREE.MeshBasicMaterial({ color: 0xffd21a, transparent: true, opacity: 0.45, depthWrite: false });
    this.hoverMat = new THREE.MeshBasicMaterial({ color: 0x4dccff, transparent: true, opacity: 0.4, depthWrite: false });
    this.pickMat = new THREE.MeshBasicMaterial({ color: 0x3dd68c, transparent: true, opacity: 0.5, depthWrite: false });

    // Antialiasing. The scene renders into a 4× MSAA half-float target (EffectComposer targets are not
    // antialiased by the renderer's `antialias` flag). Two things used to defeat that MSAA:
    //  1. HDR resolve: the samples were averaged before tone mapping, so a pixel half covered by a specular or
    //     rim highlight (values far above 1) still resolved above 1 and came out pure white: hard, stair-stepped
    //     sparkles along every atom and bond silhouette that crawled while rotating. The scene is now tone
    //     mapped per sample (flagged targets below) and OutputPass only encodes sRGB, so the resolve averages
    //     displayable values.
    //  2. Ambient occlusion is computed from a single-sample G-buffer and multiplied over the resolved image, which
    //     re-introduces aliased steps wherever AO differs across an edge (an atom in front of a shadowed one).
    //     A final SMAA pass (on the sRGB image, where its edge thresholds are tuned) smooths those steps.
    // Only the scene pass is multisampled (MSAAScenePass, its own target); the composer's ping-pong targets are
    // single-sample, without depth: with the MSAA target as a ping-pong buffer every later full-screen pass (AO
    // copy and blend, OutputPass) also wrote 4 samples per pixel and paid another colour + depth resolve, which
    // cost several ms per frame at 1–2 Mpx on integrated GPUs.
    const rt = new THREE.WebGLRenderTarget(1, 1, { type: THREE.HalfFloatType, depthBuffer: false, colorSpace: THREE.LinearSRGBColorSpace });
    this.composer = new EffectComposer(this.renderer, rt);
    // three.js tone maps only when drawing to the canvas or to an XR target (see MSAAScenePass); the flag has no
    // other effect on half-float linear targets, so the ping-pong targets keep it for anything drawn into them.
    for (const t of [this.composer.renderTarget1, this.composer.renderTarget2]) t.isXRRenderTarget = true;
    this.renderPass = new RenderPass(this.scene, this.camera);
    this.scenePass = new MSAAScenePass(this.renderPass);
    this.composer.addPass(this.scenePass);
    // Ground-truth AO with a depth-aware Poisson denoise: smooth contact shadows (macOS SSAO radius 1.4 Å).
    const makeAO = (samples) => {
      // (The AO passes' own G-buffer targets are not flagged: normals and depth must not be tone mapped.)
      const p = new GTAOPass(this.scene, this.camera, 1, 1);
      p.output = GTAOPass.OUTPUT.Default;
      p.blendIntensity = 0.85;
      p.updateGtaoMaterial({ radius: 1.4, distanceExponent: 1.5, thickness: 1.5, scale: 1.0, samples, distanceFallOff: 1.0 });
      p.updatePdMaterial({ lumaPhi: 10, depthPhi: 2, normalPhi: 3, radius: 6, radiusExponent: 1, rings: 2, samples });
      return p;
    };
    this.sao = makeAO(16);
    // Cheaper AO for frames drawn while the view is moving: half the samples, same resolution and denoise. (It
    // used to run at half resolution; the bilinear upsample of a half-size AO image across silhouettes produced
    // 2-pixel steps and halos that shimmered during rotation and popped when the full frame replaced them.)
    this.saoFast = makeAO(8);
    this.saoFast.enabled = false;
    this.aoPasses = [this.sao, this.saoFast];
    this.fastFrame = false; // the last frame drawn used the cheap path (a full-quality frame is owed)
    this.motionAt = -1e9; // performance.now() of the last camera move / animated position update
    this.perf = { full: 0, fast: 0, lastMs: 0, quality: 'auto' }; // devtools: __vibeview.viewport.perf
    // Keep translucent overlays and surfaces out of the AO G-buffer.
    let putAway = [];   // [object, whether it was visible]: what is hidden already stays hidden
    const toggle = (visible) => { const p = new Pass(); p.needsSwap = false; p.render = () => {
      if (!visible) { putAway = [this.overlayGroup, this.surfaces, this.layerGroup, ...(this.aoExcluded || [])].map((g) => [g, g.visible]); for (const [g] of putAway) g.visible = false; }
      else { for (const [g, was] of putAway) g.visible = was; putAway = []; }
      aoToggle(this, visible);
    }; return p; };
    this.composer.addPass(toggle(false));
    this.composer.addPass(this.sao);
    this.composer.addPass(this.saoFast);
    this.composer.addPass(toggle(true));
    // Depth cueing, shadows, depth blur and outline (look-effects.js): depth pre-pass + outline + blur, off until used.
    this.lookFx = new LookEffects(this);
    for (const p of this.lookFx.passes) this.composer.addPass(p);
    // Tone mapping already happened per sample in the scene pass: OutputPass must only convert to sRGB.
    const output = new OutputPass();
    // The image is premultiplied (transparent clear; the resolve averages colour and coverage), and the canvas is
    // composited as premultiplied over the CSS background. Encoding premultiplied values, sRGB(c·a), brightens every
    // partly covered edge pixel (sRGB is concave): a light fringe along each silhouette. Encode sRGB(c)·a instead.
    const encode = 'gl_FragColor = sRGBTransferOETF( gl_FragColor );';
    if (!output.material.fragmentShader.includes(encode)) console.warn('viewport: OutputShader changed; edge encoding not patched');
    output.material.fragmentShader = output.material.fragmentShader.replace(encode,
      'float cov = gl_FragColor.a; if ( cov > 0.0 && cov < 1.0 ) gl_FragColor.rgb = sRGBTransferOETF( vec4( gl_FragColor.rgb / cov, 1.0 ) ).rgb * cov; else gl_FragColor = sRGBTransferOETF( gl_FragColor );');
    const outputRender = output.render.bind(output);
    output.render = (renderer, ...rest) => {
      const tm = renderer.toneMapping;
      renderer.toneMapping = THREE.NoToneMapping;
      try { outputRender(renderer, ...rest); } finally { renderer.toneMapping = tm; }
    };
    this.composer.addPass(output);
    this.smaa = new SMAAPass(1, 1);
    this.composer.addPass(this.smaa);
    this.clip = new ClipPlane(this);
    // Camera motion: pointer deltas queued by the drag* methods (applied once per frame), eased zoom, inertia.
    this.cam = { orbit: [0, 0], pan: [0, 0], roll: 0, zoom: 1, zoomGoal: null, vel: null, samples: [], lastT: 0 };
    this.frameCallbacks = new Set();
    this.positionsVersion = 0; // bumped whenever displayed positions change (cartoon.sync follows it)

    // Coalesce resize events to one per frame: each size change reallocates the composer's MSAA targets and
    // both GTAO passes' G-buffer/AO/denoise targets, so a window drag that fired per pixel churned through GPU
    // memory (the macOS fix for the same growth: evict intermediate-size render targets).
    this.resizeObserver = new ResizeObserver(() => {
      if (this.resizePending) return;
      this.resizePending = true;
      requestAnimationFrame(() => { this.resizePending = false; this.resize(); });
    });
    this.resizeObserver.observe(container);
    // A devicePixelRatio change without a CSS size change (window dragged to another monitor) fires no resize.
    const watchDpr = () => {
      const mq = window.matchMedia(`(resolution: ${window.devicePixelRatio || 1}dppx)`);
      mq.addEventListener('change', () => { watchDpr(); this.resize(); }, { once: true });
    };
    watchDpr();
    this.resize();
    this.applyLook();
    this.loop = this.loop.bind(this);
    requestAnimationFrame(this.loop);
  }

  on(name, fn) { (this.listeners[name] ||= []).push(fn); }
  emit(name, ...a) { for (const f of this.listeners[name] || []) f(...a); }
  /** The tunable look (look-settings.js): atomScale, bondRadius, AO, shadows, fog, depth blur, outline (ray tracer, exports). */
  get look() { return { ...lookOf(this.options), ambientOcclusion: !!this.options.ambientOcclusion, depthCueing: !!this.options.depthCueing }; }

  /** PMREM of the macOS procedural studio environment (cached per dark/light). */
  studioEnvMap(dark) {
    const k = dark ? 'dark' : 'light';
    if (!this.envMaps[k]) { const eq = studioEnvironment(dark); this.envMaps[k] = this.pmrem.fromEquirectangular(eq).texture; eq.dispose(); }
    return this.envMaps[k];
  }

  /** Atom sphere / bond cylinder tessellation for `n` atoms (instanced, so only the vertex count changes). */
  setLOD(n) {
    const s = lodSegments(n);
    // Fewer AO samples for very large structures keeps rotation interactive.
    this.sao?.updateGtaoMaterial({ samples: n > 20000 ? 8 : 16 });
    this.saoFast?.updateGtaoMaterial({ samples: n > 20000 ? 4 : 8 });
    this.atomCountForLOD = n;
    const key = `${s.sw}/${s.sh}/${s.cyl}`;
    if (key === this.lodKey) return;
    this.lodKey = key;
    this.atomGeo?.dispose(); this.bondGeo?.dispose();
    this.atomGeo = new THREE.SphereGeometry(1, s.sw, s.sh);
    this.bondGeo = new THREE.CylinderGeometry(1, 1, 1, s.cyl, 1, true);
  }

  /** Camera state for per-document views. */
  getCameraState() {
    return { target: this.target.toArray(), distance: this.distance, orientation: this.orientation.toArray() };
  }
  setCameraState(s) {
    if (!s) return false;
    this.cancelMotion();
    this.target.fromArray(s.target); this.distance = s.distance; this.orientation.fromArray(s.orientation).normalize();
    this.updateCamera();
    return true;
  }

  // ---------- sizing / camera ----------
  resize(force = false) {
    if (this.exportHold) return; // an animation export owns the drawing buffer size (endExportHold restores it)
    const w = Math.max(1, this.container.clientWidth), h = Math.max(1, this.container.clientHeight);
    const dpr = window.devicePixelRatio || 1;
    // The drawing buffer follows devicePixelRatio, which changes with Larger/Smaller Interface (Ctrl +/-) and when
    // the window moves to a monitor with another scale; a stale ratio left the image upscaled, soft and jagged.
    const pr = viewPixelRatio();
    // Unchanged size (ResizeObserver also fires for layout-only changes): keep every render target.
    const key = `${w}x${h}@${dpr}/${pr}`;
    if (!force && key === this.sizeKey && this.width === w && this.height === h) return;
    this.sizeKey = key;
    this.width = w; this.height = h;
    if (this.renderer.getPixelRatio() !== pr) { this.renderer.setPixelRatio(pr); this.composer.setPixelRatio(pr); }
    this.renderer.setSize(w, h, false);
    this.renderer.domElement.style.width = w + 'px';
    this.renderer.domElement.style.height = h + 'px';
    this.composer.setSize(w, h);
    this.overlay.width = Math.round(w * dpr); this.overlay.height = Math.round(h * dpr);
    this.overlay.style.width = w + 'px'; this.overlay.style.height = h + 'px';
    this.updateCamera();
    this.dirty = true;
  }

  /**
   * Animation export: frames rendered with `exportPNG(w, h, {hold: true})` keep the export-sized targets between
   * frames instead of reallocating the MSAA and AO targets twice per frame; the on-screen loop pauses meanwhile.
   * Always pair with endExportHold() (in a finally).
   */
  endExportHold() {
    if (!this.exportHold) return;
    const p = this.exportHold;
    this.exportHold = null;
    this.scene.background = p.bg;
    this.renderer.setPixelRatio(p.pr);
    this.composer.setPixelRatio(p.pr);
    this.resize(true);
    this.renderNow();
  }

  updateCamera() {
    const aspect = this.width / this.height;
    const dir = sE.set(0, 0, 1).applyQuaternion(this.orientation);
    const pos = sF.copy(this.target).addScaledVector(dir, this.distance);
    for (const cam of [this.persp, this.ortho]) {
      cam.position.copy(pos);
      cam.quaternion.copy(this.orientation);
    }
    this.persp.aspect = aspect;
    this.persp.near = Math.max(0.05, this.distance / 200);
    this.persp.far = this.distance * 20 + 200;
    this.persp.updateProjectionMatrix();
    const halfH = this.distance * Math.tan(THREE.MathUtils.degToRad(this.persp.fov / 2));
    this.ortho.left = -halfH * aspect; this.ortho.right = halfH * aspect;
    this.ortho.top = halfH; this.ortho.bottom = -halfH;
    this.ortho.near = -this.distance * 20 - 200; this.ortho.far = this.distance * 20 + 200;
    this.ortho.updateProjectionMatrix();
    this.lightRig.position.copy(pos);
    this.lightRig.quaternion.copy(this.orientation);
    this.lookFx?.update(); // fog range and shadow box follow the camera
    this.dirty = true;
  }

  setProjection(mode) {
    this.options.projection = mode;
    this.camera = mode === 'orthographic' ? this.ortho : this.persp;
    this.renderPass.camera = this.camera;
    const persp = this.camera.isPerspectiveCamera ? 1 : 0;
    for (const ao of this.aoPasses) {
      ao.camera = this.camera;
      for (const m of [ao.gtaoMaterial, ao.pdMaterial, ao.depthRenderMaterial]) {
        if (m && m.defines && m.defines.PERSPECTIVE_CAMERA !== persp) { m.defines.PERSPECTIVE_CAMERA = persp; m.needsUpdate = true; }
      }
    }
    this.updateCamera();
    this.emit('options', this.options);
  }

  // Immediate camera moves (keyboard, console, other modules). Interactive input goes through the queued
  // drag*/zoomBy methods below, which are applied once per frame in stepCamera().
  rotate(dx, dy) { this.rotateImpl(dx, dy); this.noteMotion(); this.updateCamera(); }
  roll(angle) { this.rollImpl(angle); this.noteMotion(); this.updateCamera(); }
  pan(dx, dy) { this.panImpl(dx, dy); this.noteMotion(); this.updateCamera(); }
  zoom(factor) {
    this.cam.zoomGoal = null;
    this.distance = this.clampDistance(this.distance * factor);
    this.noteMotion();
    this.updateCamera();
  }
  rotateImpl(dx, dy) {
    const speed = 0.008;
    const right = sA.set(1, 0, 0).applyQuaternion(this.orientation);
    const up = sB.set(0, 1, 0).applyQuaternion(this.orientation);
    this.orientation.premultiply(sQ.setFromAxisAngle(up, -dx * speed));
    this.orientation.premultiply(sQ.setFromAxisAngle(right, -dy * speed)).normalize();
  }
  rollImpl(angle) {
    const fwd = sA.set(0, 0, 1).applyQuaternion(this.orientation);
    this.orientation.premultiply(sQ.setFromAxisAngle(fwd, angle)).normalize();
  }
  panImpl(dx, dy) {
    const halfH = this.distance * Math.tan(THREE.MathUtils.degToRad(this.persp.fov / 2));
    const k = (2 * halfH) / this.height;
    const right = sA.set(1, 0, 0).applyQuaternion(this.orientation);
    const up = sB.set(0, 1, 0).applyQuaternion(this.orientation);
    this.target.addScaledVector(right, -dx * k).addScaledVector(up, dy * k);
  }
  clampDistance(d) { return Math.min(2000, Math.max(0.8, d)); }

  /** Marks the view as moving: frames use the cheap AO path until IDLE_MS after the last call. */
  noteMotion() { this.motionAt = performance.now(); }

  // ---------- interactive camera (coalesced per frame, eased zoom, inertia) ----------
  /** Pointer drag deltas in CSS pixels; accumulated and applied once per animation frame. */
  dragOrbit(dx, dy) { this.cam.orbit[0] += dx; this.cam.orbit[1] += dy; this.dragSample('orbit', dx, dy); this.dirty = true; }
  dragPan(dx, dy) { this.cam.pan[0] += dx; this.cam.pan[1] += dy; this.dragSample('pan', dx, dy); this.dirty = true; }
  dragRoll(angle) { this.cam.roll += angle; this.dirty = true; }
  dragZoom(factor) { this.cam.zoom *= factor; this.dirty = true; }
  dragSample(kind, dx, dy) {
    const t = performance.now(), S = this.cam.samples;
    if (S.length && S[0].kind !== kind) S.length = 0;
    S.push({ kind, t, dx, dy });
    while (S.length > 1 && t - S[0].t > DRAG_SAMPLE_MS) S.shift();
  }
  /** Pointer pressed: stops an orbit/pan glide where it is. */
  beginDrag() { this.cam.vel = null; this.cam.samples.length = 0; }
  /** Pointer released: a quick flick keeps orbiting/panning and slows down (INERTIA_TAU). */
  endDrag() {
    const S = this.cam.samples, now = performance.now();
    this.cam.samples = [];
    if (!S.length || now - S[S.length - 1].t > 50) return; // the pointer had stopped before release
    if (reducedMotion()) return;
    let dx = 0, dy = 0;
    for (const s of S) { dx += s.dx; dy += s.dy; }
    const span = Math.max(16, now - S[0].t) / 1000;
    const speed = Math.hypot(dx, dy) / span;
    if (speed < INERTIA_MIN_SPEED) return;
    const k = Math.min(1, INERTIA_MAX_SPEED / speed) / span;
    const vx = dx * k, vy = dy * k;
    this.cam.vel = { kind: S[0].kind, x: vx, y: vy };
    this.dirty = true;
  }
  /** Eased zoom (mouse wheel, touchpad, +/- keys): factor < 1 zooms in. Successive calls compound the goal. */
  zoomBy(factor) {
    if (!(factor > 0) || !Number.isFinite(factor)) return;
    if (reducedMotion()) { this.zoom(factor); return; }
    this.cam.zoomGoal = this.clampDistance((this.cam.zoomGoal ?? this.distance) * factor);
    this.dirty = true;
  }
  /** Stops inertia and eased zoom where they are (programmatic camera changes call this). */
  cancelMotion() {
    const c = this.cam;
    c.vel = null; c.zoomGoal = null; c.orbit[0] = c.orbit[1] = 0; c.pan[0] = c.pan[1] = 0; c.roll = 0; c.zoom = 1;
  }
  /** Applies queued input and finishes the eased zoom immediately, stops inertia (exports call it). */
  settleCamera() {
    const goal = this.cam.zoomGoal;
    this.stepCamera(0);
    if (goal != null) this.distance = goal;
    this.cancelMotion();
    this.updateCamera();
  }
  /** One frame of camera motion (dt in seconds). Returns true when the camera changed. */
  stepCamera(dt) {
    const c = this.cam;
    let moved = false;
    if (c.orbit[0] || c.orbit[1]) { this.rotateImpl(c.orbit[0], c.orbit[1]); c.orbit[0] = c.orbit[1] = 0; moved = true; }
    if (c.pan[0] || c.pan[1]) { this.panImpl(c.pan[0], c.pan[1]); c.pan[0] = c.pan[1] = 0; moved = true; }
    if (c.roll) { this.rollImpl(c.roll); c.roll = 0; moved = true; }
    if (c.zoom !== 1) { c.zoomGoal = null; this.distance = this.clampDistance(this.distance * c.zoom); c.zoom = 1; moved = true; }
    if (c.zoomGoal != null && dt > 0) {
      const r = c.zoomGoal / this.distance;
      if (Math.abs(Math.log(r)) < 1e-3) { this.distance = c.zoomGoal; c.zoomGoal = null; }
      else this.distance *= Math.pow(r, 1 - Math.exp(-dt / ZOOM_TAU)); // geometric easing: same feel at any distance
      moved = true;
    }
    if (c.vel && dt > 0) {
      const v = c.vel;
      if (v.kind === 'pan') this.panImpl(v.x * dt, v.y * dt); else this.rotateImpl(v.x * dt, v.y * dt);
      const k = Math.exp(-dt / INERTIA_TAU);
      v.x *= k; v.y *= k;
      if (Math.hypot(v.x, v.y) < INERTIA_STOP) c.vel = null;
      moved = true;
    }
    if (moved) { this.noteMotion(); this.updateCamera(); }
    return moved;
  }

  boundingSphere() {
    if (!this.positions.length) return { center: new THREE.Vector3(), radius: 3 };
    const box = new THREE.Box3();
    this.positions.forEach((p, i) => { if (!this.cartoon.excludesFromFit(i)) box.expandByPoint(p); });
    if (box.isEmpty()) for (const p of this.positions) box.expandByPoint(p);
    // Visible surfaces (orbitals, densities, volumes) and non-atom geometry in molGroup (protein cartoon)
    // count too, so big diffuse orbitals are not clipped.
    const meshes = [];
    const extra = this.extraBounds(meshes);
    const center = box.union(extra).getCenter(new THREE.Vector3());
    let r = 0;
    this.positions.forEach((p, i) => {
      if (this.cartoon.excludesFromFit(i)) return;
      const z = this.molecule.atoms[i].z;
      r = Math.max(r, p.distanceTo(center) + (this.options.style === 'spaceFilling' ? element(z).vdw : 0.6));
    });
    // Their points rather than their box, whose corners are empty: a globular protein would come out much too small.
    const v = new THREE.Vector3();
    for (const o of meshes) {
      const at = o.geometry.getAttribute('position');
      const step = Math.max(1, Math.floor(at.count / 20000));
      for (let i = 0; i < at.count; i += step) r = Math.max(r, v.fromBufferAttribute(at, i).applyMatrix4(o.matrixWorld).distanceTo(center));
    }
    const boxed = this.boxedBounds();
    if (!boxed.isEmpty()) r = Math.max(r, v.set(Math.max(boxed.max.x - center.x, center.x - boxed.min.x), Math.max(boxed.max.y - center.y, center.y - boxed.min.y), Math.max(boxed.max.z - center.z, center.z - boxed.min.z)).length());
    return { center, radius: Math.max(r, 1.5) };
  }

  /** Bounding box of the layers and of the unit cell. */
  boxedBounds() {
    const box = new THREE.Box3();
    if (this.layerBounds && !this.layerBounds.isEmpty()) box.union(this.layerBounds);
    if (this.molecule?.cell && this.options.showUnitCell !== false) box.union(new THREE.Box3().setFromPoints(cellCorners(this.molecule.cell))); // unit-cell.js
    return box;
  }

  /** Bounding box of visible surfaces and of molGroup children other than the atom/bond instances (also listed in `meshes`). */
  extraBounds(meshes = []) {
    const box = new THREE.Box3();
    const add = (o) => {
      if (!o.visible || o === this.atomMesh || o === this.bondMesh || o.isInstancedMesh) return;
      if (o.geometry) {
        if (!o.geometry.boundingBox) o.geometry.computeBoundingBox();
        o.updateWorldMatrix(true, false);
        box.union(o.geometry.boundingBox.clone().applyMatrix4(o.matrixWorld));
        if (o.geometry.getAttribute('position')?.count) meshes.push(o);
      }
      for (const c of o.children) add(c);
    };
    if (this.surfaces.visible) for (const c of this.surfaces.children) add(c);
    for (const c of this.molGroup.children) add(c);
    return box.union(this.boxedBounds());
  }

  /** Zooms out (keeping the target and orientation) until the bounds above are fully in view. */
  ensureVisible() {
    const { center, radius } = this.boundingSphere();
    const fov = THREE.MathUtils.degToRad(this.persp.fov);
    const aspect = this.width / this.height;
    const half = Math.min(fov / 2, Math.atan(Math.tan(fov / 2) * aspect));
    const need = ((center.distanceTo(this.target) + radius) / Math.sin(half)) * 1.05;
    if (need > this.distance) { this.cancelMotion(); this.distance = need; this.updateCamera(); }
  }

  fit() {
    this.cancelMotion();
    const { center, radius } = this.boundingSphere();
    this.target.copy(center);
    const fov = THREE.MathUtils.degToRad(this.persp.fov);
    const aspect = this.width / this.height;
    const fitH = radius / Math.sin(fov / 2);
    const fitW = radius / Math.sin(Math.atan(Math.tan(fov / 2) * aspect));
    this.distance = Math.max(fitH, fitW) * 1.08;
    this.updateCamera();
  }

  /** Turn the camera so the molecule's widest extent lies across the screen and its thinnest along the view. */
  orientToPrincipalAxes() {
    const P = this.positions;
    if (P.length < 2) { this.orientation.identity(); this.fit(); return; }
    const c = new THREE.Vector3(); for (const p of P) c.add(p); c.multiplyScalar(1 / P.length);
    const C = [[0, 0, 0], [0, 0, 0], [0, 0, 0]];
    for (const p of P) { const d = [p.x - c.x, p.y - c.y, p.z - c.z]; for (let i = 0; i < 3; i++) for (let j = 0; j < 3; j++) C[i][j] += d[i] * d[j]; }
    const { values, vectors } = jacobiEigen(C);
    const order = [0, 1, 2].sort((a, b) => values[b] - values[a]);
    const ex = new THREE.Vector3(...vectors.map((r) => r[order[0]])).normalize();
    let ey = new THREE.Vector3(...vectors.map((r) => r[order[1]])).normalize();
    if (values[order[1]] < 1e-6) { ey = new THREE.Vector3(0, 1, 0); if (Math.abs(ey.dot(ex)) > 0.9) ey.set(0, 0, 1); ey.sub(ex.clone().multiplyScalar(ey.dot(ex))).normalize(); }
    // Keep a consistent handedness and a "y up" bias so files written with y up stay upright.
    if (ey.y < 0) ey.negate();
    const ez = new THREE.Vector3().crossVectors(ex, ey).normalize();
    this.orientation.setFromRotationMatrix(new THREE.Matrix4().makeBasis(ex, ey, ez));
    this.fit();
  }

  /** Look along an axis: 'x', '-y', ... */
  viewAlong(axis) {
    const neg = axis.startsWith('-');
    const a = axis.replace('-', '');
    const dirs = { x: [1, 0, 0], y: [0, 1, 0], z: [0, 0, 1] };
    const d = new THREE.Vector3(...dirs[a]).multiplyScalar(neg ? -1 : 1); // camera sits on +d side
    const up = a === 'y' ? new THREE.Vector3(0, 0, neg ? 1 : -1) : new THREE.Vector3(0, 1, 0);
    const m = new THREE.Matrix4().lookAt(d, new THREE.Vector3(), up);
    this.orientation.setFromRotationMatrix(m);
    this.fit();
  }

  // ---------- options ----------
  setOptions(patch) {
    const prevStyle = this.options.style;
    const prevDark = isDarkBackground(this.backgroundColor());
    Object.assign(this.options, patch);
    if ('projection' in patch) this.setProjection(patch.projection);
    this.applyLook();
    // A background change (colour well drag) rebuilds only when geometry depends on it: the dark/light switch
    // (measurement plane opacity) or a residue focus fading atoms toward the background.
    const bgOnly = Object.keys(patch).length > 0 && Object.keys(patch).every((k) => k === 'background' || k === 'theme')
      && isDarkBackground(this.backgroundColor()) === prevDark && !this.residueFocus.state;
    if (!bgOnly && !Object.keys(patch).every((k) => EFFECT_ONLY_KEYS.has(k))) this.rebuild();
    if (patch.style && patch.style !== prevStyle && this.options.style === 'spaceFilling') this.dirty = true;
    this.emit('options', this.options);
  }

  /** 'auto' follows the interface theme (set by the app through `systemDark`). */
  resolvedTheme() {
    const t = this.options.theme;
    return t === 'auto' ? (this.systemDark ? 'dark' : 'light') : (THEMES[t] ? t : 'light');
  }
  setSystemDark(dark) { this.systemDark = dark; this.applyLook(); }

  backgroundColor() {
    return this.options.background ? new THREE.Color(this.options.background) : new THREE.Color(THEMES[this.resolvedTheme()].bg);
  }
  /** "#rrggbb" of the background on screen (inspector colour well). */
  backgroundHex() { return '#' + this.backgroundColor().getHexString(THREE.SRGBColorSpace); }
  foreground() {
    const bg = this.backgroundColor();
    return isDarkBackground(bg) ? '#f2f2f2' : '#1a1a1f';
  }

  /** macOS LightingRig.apply: background, rig intensities, studio environment and AO per material. */
  applyLook() {
    const bg = this.backgroundColor();
    // The background is the container's CSS colour behind a transparent canvas, so tone mapping and AO
    // never touch it (exact macOS RenderTheme colour). Image export paints it in (exportPNG).
    this.scene.background = null;
    this.container.style.background = '#' + bg.getHexString(THREE.SRGBColorSpace);
    const dark = isDarkBackground(bg); // macOS compares sRGB components
    for (const o of this.surfaces.children) if (o.userData.look) tintSurface(o.material, o.userData.look, o.userData.sign, dark);   // glass rims
    // Text drawn over the scene by CSS (empty-view hint) follows the scene, not the interface theme.
    if (this.container.parentElement) this.container.parentElement.dataset.scene = dark ? 'dark' : 'light';
    const name = this.options.material;
    const m = MATERIALS[name] || MATERIALS.glossy;
    Object.assign(this.material, { roughness: m.roughness, metalness: m.metalness, clearcoat: m.clearcoat, clearcoatRoughness: m.clearcoatRoughness });
    this.scene.environment = name === 'flat' ? null : this.studioEnvMap(dark);
    // lightingEnvironment.intensity: metallic 1.4, else 0.7 (dark) / 0.9 (light).
    this.material.envMapIntensity = name === 'metallic' ? 1.4 : (dark ? 0.7 : 0.9);
    this.material.needsUpdate = true;
    const L = this.lights;
    if (name === 'metallic') { L.key.intensity = SCN(1100); L.fill.intensity = SCN(250); L.rim.intensity = SCN(dark ? 500 : 300); this.hemi.intensity = SCN(dark ? 250 : 320); }
    else { L.key.intensity = SCN(820); L.fill.intensity = SCN(180); L.rim.intensity = SCN(dark ? 420 : 160); this.hemi.intensity = SCN(dark ? 380 : 480); }
    this.aoOn = !!this.options.ambientOcclusion && name !== 'flat';
    this.setAOQuality(false);
    // Cartoons get a wider, softer occlusion (Mol*-like depth between helices and sheets); atoms keep the macOS 1.4 Å.
    // Display ▸ Ambient occlusion ▸ Radius scales both; Strength sets the blend and depth (look-settings.js aoMapping).
    const r = Number.isFinite(this.options.ambientOcclusionRadius) ? this.options.ambientOcclusionRadius : LOOK_DEFAULTS.ambientOcclusionRadius;
    const aoRadius = (this.options.style === 'cartoon' ? 4.0 / 1.4 : 1) * Math.max(0.2, r);
    if (this.aoRadius !== aoRadius) { this.aoRadius = aoRadius; for (const ao of this.aoPasses) ao.updateGtaoMaterial({ radius: aoRadius }); }
    const aoMix = aoMapping(this.options.ambientOcclusionIntensity);
    if (this.aoScale !== aoMix.scale) { this.aoScale = aoMix.scale; for (const ao of this.aoPasses) ao.updateGtaoMaterial({ scale: aoMix.scale }); }
    for (const ao of this.aoPasses) ao.blendIntensity = aoMix.blend;
    this.lookFx.apply(); // fog, shadows, depth blur, outline
    this.dirty = true;
  }

  // ---------- molecule ----------
  /** atomView: {hidden: Set, colors: Map} of the document (console `hide`, `color`), used and changed in place. */
  setMolecule(mol, { fit = false, keepSelection = false, atomView = null } = {}) {
    const shown = this.molecule;
    this.molecule = mol;
    this.positions = (mol?.atoms || []).map((a) => v3(a.pos));
    this.positionsVersion++;
    if (atomView) { this.hidden = atomView.hidden; this.colorOverrides = atomView.colors; }
    else if (!keepSelection) { this.hidden = new Set(); this.colorOverrides = new Map(); }
    if (!keepSelection) this.selection = new Set();
    else this.selection = new Set([...this.selection].filter((i) => i < this.positions.length));
    this.hover = null;
    this.measurements = this.measurements.filter((m) => m.atoms.every((i) => i < this.positions.length));
    this.vibration = null;
    if (atomView && mol !== shown) this.residueFocus.moleculeChanged();   // an edit or another document
    this.rebuild();
    if (fit) this.fit();
  }

  atomRadius(z) {
    const o = this.options;
    switch (o.style) {
      case 'spaceFilling': return element(z).vdw;
      case 'tube': return o.tubeRadius;
      case 'wireframe': return 0.06;
      default: return Math.max(o.atomScale * element(z).vdw, o.bondRadius * 1.15);
    }
  }
  bondRadius() {
    const o = this.options;
    if (this.ellipsoids.columns) return Math.min(o.bondRadius, 0.05); // thin sticks, as small ellipsoids would vanish in them
    switch (o.style) {
      case 'tube': return o.tubeRadius;
      case 'wireframe': return 0.02 * o.wireWidth;
      case 'spaceFilling': return 0;
      default: return o.bondRadius;
    }
  }
  atomVisible(i) {
    if (this.hidden.has(i)) return false;
    if (this.cartoon.hides(i)) return false;
    return this.options.showHydrogens || this.molecule.atoms[i].z !== 1;
  }

  atomColors() {
    const base = this.schemeColors();
    // Cartoon mode: ligand carbons take a tint of their chain colour (RCSB/Mol* look); water oxygens blue.
    if (this.cartoon.active()) {
      const atoms = this.molecule.atoms;
      for (let i = 0; i < atoms.length; i++) {
        if (!base[i] || atoms[i].color) continue; // a user colour wins over the tint
        const t = this.cartoon.ligandCarbonColor(i, base[i]);
        if (t) base[i] = t;
      }
    }
    for (const [i, c] of this.colorOverrides) if (base[i]) base[i] = new THREE.Color(c);
    fadeMinor(this, base); // minor components of a disordered crystal (disorder.js)
    this.residueFocus.dimColors(base); // atoms outside a residue focus fade toward the background
    return base;
  }

  schemeColors() {
    const atoms = this.molecule?.atoms || [];
    const o = this.options;
    // A colour the user gave an atom (atom.color, engine Atom.customColor) wins over the element and uniform schemes.
    const custom = (a) => (Array.isArray(a.color) ? new THREE.Color().setRGB(a.color[0], a.color[1], a.color[2], THREE.SRGBColorSpace) : null);
    if (o.colorScheme === 'uniform') return atoms.map((a) => custom(a) || new THREE.Color(o.uniformColor));
    if (o.colorScheme === 'charge') {
      const range = o.chargeRange > 0 ? o.chargeRange : atoms.reduce((m, a) => Math.max(m, Math.abs(a.charge || 0)), 1e-9);
      const neg = new THREE.Color(0.84, 0.1, 0.11), pos = new THREE.Color(0.13, 0.3, 0.86), white = new THREE.Color(1, 1, 1);
      return atoms.map((a) => { const t = Math.max(-1, Math.min(1, (a.charge || 0) / range)); return white.clone().lerp(t < 0 ? neg : pos, Math.abs(t)); });
    }
    return atoms.map((a) => custom(a) || new THREE.Color(element(a.z).color));
  }

  /** Rebuild instanced meshes from the molecule and current displayed positions. */
  rebuild() {
    for (const c of [...this.molGroup.children]) { this.molGroup.remove(c); if (c.dispose) c.dispose(); }
    this.atomMesh = null; this.bondMesh = null;
    const mol = this.molecule;
    if (!mol || !mol.atoms.length) { this.updateHighlights(); this.dirty = true; return; }
    const mat = this.options.material === 'flat' ? this.flatMaterial : this.material;
    const n = mol.atoms.length;
    this.setLOD(n > 1200 && this.ellipsoids.active() ? Math.max(n, 20001) : n); // big structures: ellipsoids are meshes, not impostors, so the coarsest ones
    // Only visible atoms get an instance (in cartoon mode most atoms are hidden: zero-size instances still cost
    // their full vertex work in every pass). atomInstances[k] = atom drawn by instance k.
    const radii = this.atomRadii = new Float32Array(n);
    const ellipsoids = this.ellipsoids.radii(); // null unless they are on
    let visible = 0;
    for (let i = 0; i < n; i++) { radii[i] = this.atomVisible(i) ? ellipsoids?.[i] ?? this.atomRadius(mol.atoms[i].z) : 0; if (radii[i] > 0) visible++; }
    const inst = this.atomInstances = new Int32Array(visible);
    for (let i = 0, k = 0; i < n; i++) if (radii[i] > 0) inst[k++] = i;
    this.atomMesh = new THREE.InstancedMesh(this.atomGeo, mat, Math.max(1, visible));
    this.atomMesh.count = visible;
    this.atomMesh.instanceMatrix.setUsage(THREE.DynamicDrawUsage);
    this.atomMesh.frustumCulled = false; // bounds change every animation frame; molecules are on screen anyway
    const colors = this.colors = this.atomColors();
    for (let k = 0; k < visible; k++) this.atomMesh.setColorAt(k, colors[inst[k]]);
    if (!visible) this.atomMesh.setColorAt(0, tmpColor.set(0xffffff));
    this.molGroup.add(this.atomMesh);
    if (ellipsoids) { this.ellipsoids.apply(this.atomMesh, mat); this.impostorAO = null; }
    else applyImpostors(this, mat); // impostors.js: quads + exact spheres in the shader above 1,200 atoms
    // bond segments: each segment = {i, j, from(0..1), to, offset vector index, color atom}
    this.buildBondSegments();
    const segCount = this.bondSegs.length;
    if (segCount) {
      this.bondMesh = new THREE.InstancedMesh(this.bondGeo, mat, segCount);
      this.bondMesh.instanceMatrix.setUsage(THREE.DynamicDrawUsage);
      this.bondMesh.frustumCulled = false;
      this.bondSegs.forEach((s, k) => {
        const c = s.color != null ? colors[s.color] : new THREE.Color(0x999999);
        this.bondMesh.setColorAt(k, c);
      });
      this.molGroup.add(this.bondMesh);
    }
    // Per-bond plane directions for multiple-bond lines (filled by updateMatrices, no per-frame allocation).
    this.bondDirs = new Float32Array(mol.bonds.length * 3);
    this.bondDirStamp = new Uint32Array(mol.bonds.length);
    this.matrixStamp = 0;
    this.cartoon.build(this.molGroup);
    this.interactions.build(this.molGroup);
    this.residueFocus.build(this.molGroup);
    this.updateMatrices();
    this.lookFx.structureChanged(); // fog/shadow bounds; new meshes cast and receive shadows
  }

  buildBondSegments() {
    const mol = this.molecule, o = this.options;
    const segs = [];
    this.bondSegs = segs;
    if (o.style === 'spaceFilling') return;
    // Cartoon mode draws its ligands and other non-polymer atoms as ball and stick, bond orders included.
    const orders = o.showBondOrders && (o.style === 'ballAndStick' || o.style === 'wireframe' || o.style === 'cartoon');
    // neighbour lists for choosing the plane of multiple bonds
    const nbrs = mol.atoms.map(() => []);
    this.bondOrders = new Map();
    for (const b of mol.bonds) { nbrs[b.a]?.push(b.b); nbrs[b.b]?.push(b.a); this.bondOrders.set(Math.min(b.a, b.b) * 1e6 + Math.max(b.a, b.b), b.order); }
    this.neighbors = nbrs;
    // macOS BondGeometry: multiple-bond lines have half the bond radius; double-bond lines sit at ±1.0 and
    // triple-bond lines at 0, ±1.3 bond radii (offsets below are in bond radii, see updateMatrices).
    // Aromatic bonds follow RenderOptions.aromaticStyle (default kekule: one alternating Kekulé structure).
    const aromatic = o.aromaticStyle || 'kekule';
    const kek = orders && aromatic === 'kekule' && mol.bonds.some((b) => b.order === 1.5) ? kekuleDisplayOrders(mol) : null;
    const MULTI = 0.5;
    // Ring and Ring + dashes: a circle inside each aromatic ring (macOS draws them in ball and stick and cartoon).
    const rings = orders && drawsCircles(aromatic) && o.style !== 'wireframe' ? aromaticRings(mol) : [];
    const circled = new Set();
    for (const r of rings) r.forEach((a, i) => circled.add(bondKey(a, r[(i + 1) % r.length])));
    const weakFlags = this.interactions.weakBonds();
    mol.bonds.forEach((b, bi) => {
      if (!this.atomVisible(b.a) || !this.atomVisible(b.b)) return;
      let lines; // [offset in bond radii, dashed]
      const ord = kek ? kek[bi] : b.order;
      if (!orders || ord === 1 || ord == null) lines = [[0, false]];
      else if (ord === 2) lines = [[-1, false], [1, false]];
      else if (ord === 3) lines = [[-1.3, false], [0, false], [1.3, false]];
      else if (ord === 1.5) lines = aromaticBondLines(aromatic, circled.has(bondKey(b.a, b.b)));
      else lines = [[0, false]];
      // Contacts in the bond list (H bonded twice, over-long bonds) are thin dashed lines, never full bonds.
      const weak = weakFlags?.[bi] === 1;
      if (weak) lines = [[0, true]];
      const thin = weak ? 0.45 : lines.length > 1 ? MULTI : 1;
      const halves = o.splitBondColors ? [[0, 0.5, b.a], [0.5, 1, b.b]] : [[0, 1, null]];
      for (const [off, dashed] of lines) {
        for (const [h0, h1, color] of halves) {
          if (!dashed) { segs.push({ bond: bi, a: b.a, b: b.b, f0: h0, f1: h1, off, color, thin }); continue; }
          // BondGeometry.expandDashes: period max(3.6 r, 0.05 Å), dash from 10 % to 68 % of each period.
          const pa = this.positions[b.a], pb = this.positions[b.b];
          const len = (pa && pb ? pa.distanceTo(pb) : 1) * (h1 - h0);
          const period = Math.max(this.bondRadius() * thin * 3.6, 0.05);
          const n = Math.max(2, Math.round(len / period));
          const step = (h1 - h0) / n;
          for (let k = 0; k < n; k++) segs.push({ bond: bi, a: b.a, b: b.b, f0: h0 + step * (k + 0.1), f1: h0 + step * (k + 0.68), off, color, thin });
        }
      }
    });
    // Ring circles as short pieces of the bond mesh (pipe radius 0.45 bond radii), so they follow playback and
    // vibrations and appear in assembly copies and ray-traced pictures like the bonds.
    for (const ring of rings) {
      if (!ring.every((i) => this.atomVisible(i))) continue;
      for (let k = 0; k < CIRCLE_PIECES; k++) segs.push({ ring, k, off: 0, color: null, thin: 0.45 });
    }
  }

  orderOf(a, b) { return this.bondOrders?.get(Math.min(a, b) * 1e6 + Math.max(a, b)); }

  /** Perpendicular offset direction for bond a-b (in the plane of a neighbour when possible). */
  bondPlaneDir(a, b) { return this.bondPlaneDirInto(a, b, new THREE.Vector3()); }
  /** bondPlaneDir writing into `out` (no allocation; uses the module scratch vector sC). */
  bondPlaneDirInto(a, b, out) {
    const P = this.positions, pa = P[a], pb = P[b];
    const axis = sC.subVectors(pb, pa).normalize();
    // Prefer a neighbour joined by an aromatic bond (so the inner aromatic line points into the ring),
    // then a heavy atom, then anything.
    let best = -1, bx = a, bn = -1;
    for (let pass = 0; pass < 2; pass++) {
      const x = pass ? b : a, y = pass ? a : b;
      const nb = this.neighbors[x];
      if (!nb) continue;
      for (let j = 0; j < nb.length; j++) {
        const n = nb[j];
        if (n === y) continue;
        const score = (this.orderOf(x, n) === 1.5 ? 4 : 0) + (this.molecule.atoms[n].z !== 1 ? 2 : 0) + (x === a ? 1 : 0);
        if (score > best) { best = score; bx = x; bn = n; }
      }
    }
    const ref = out;
    if (bn >= 0) ref.subVectors(P[bn], P[bx]);
    else ref.set(0, 0, 1).applyQuaternion(this.orientation).cross(axis);
    ref.addScaledVector(axis, -ref.dot(axis));
    // Collinear neighbours (H–C≡C–H, CO2): offset across the screen instead of along the view direction.
    if (ref.lengthSq() < 1e-6) ref.set(0, 0, 1).applyQuaternion(this.orientation).cross(axis);
    if (ref.lengthSq() < 1e-6) { if (Math.abs(axis.x) < 0.9) ref.set(1, 0, 0).cross(axis); else ref.set(0, 1, 0).cross(axis); }
    return ref.normalize();
  }

  /** Writes the atom and bond instance matrices (and the cartoon vertices) for the displayed positions.
   *  Allocation-free. `animated` marks a per-frame update (trajectory / vibration playback): overlays are only
   *  refreshed when something is highlighted, and the frame counts as motion for the adaptive quality. */
  updateMatrices(animated = false) {
    const mol = this.molecule;
    if (!mol || !this.atomMesh) { this.dirty = true; return; }
    const P = this.positions, R = this.atomRadii, inst = this.atomInstances;
    const A = this.atomMesh.instanceMatrix.array;
    for (let k = 0; k < inst.length; k++) {
      const i = inst[k], r = R[i], p = P[i], o = k * 16;
      A[o] = r; A[o + 1] = 0; A[o + 2] = 0; A[o + 3] = 0;
      A[o + 4] = 0; A[o + 5] = r; A[o + 6] = 0; A[o + 7] = 0;
      A[o + 8] = 0; A[o + 9] = 0; A[o + 10] = r; A[o + 11] = 0;
      A[o + 12] = p.x; A[o + 13] = p.y; A[o + 14] = p.z; A[o + 15] = 1;
    }
    this.ellipsoids.write(A, inst);
    this.atomMesh.instanceMatrix.needsUpdate = true;
    if (this.bondMesh) {
      const br = this.bondRadius();
      const spacing = this.options.style === 'wireframe' ? 0.045 : br; // s.off is in bond radii
      const segs = this.bondSegs, dirs = this.bondDirs, stamp = this.bondDirStamp;
      const B = this.bondMesh.instanceMatrix.array;
      this.matrixStamp = (this.matrixStamp + 1) >>> 0 || 1;
      const st = this.matrixStamp;
      const pA = sA, pB = sB, d = sE, mid = tmpP, dir = sF;
      for (let k = 0; k < segs.length; k++) {
        const s = segs[k];
        if (s.ring) {
          // the k-th piece of a ring circle (pieces of one ring are consecutive)
          if (s.k === 0) ringCircle(P, s.ring, circle);
          const { c, u, v, r } = circle;
          const t0 = (s.k / CIRCLE_PIECES) * 2 * Math.PI, t1 = ((s.k + 1) / CIRCLE_PIECES) * 2 * Math.PI;
          pA.set(c[0] + r * (Math.cos(t0) * u[0] + Math.sin(t0) * v[0]), c[1] + r * (Math.cos(t0) * u[1] + Math.sin(t0) * v[1]), c[2] + r * (Math.cos(t0) * u[2] + Math.sin(t0) * v[2]));
          pB.set(c[0] + r * (Math.cos(t1) * u[0] + Math.sin(t1) * v[0]), c[1] + r * (Math.cos(t1) * u[1] + Math.sin(t1) * v[1]), c[2] + r * (Math.cos(t1) * u[2] + Math.sin(t1) * v[2]));
        } else { pA.copy(P[s.a]); pB.copy(P[s.b]); }
        if (s.off) {
          const j = s.bond * 3;
          if (stamp[s.bond] !== st) { this.bondPlaneDirInto(s.a, s.b, dir); dirs[j] = dir.x; dirs[j + 1] = dir.y; dirs[j + 2] = dir.z; stamp[s.bond] = st; }
          const f = s.off * spacing;
          pA.x += dirs[j] * f; pA.y += dirs[j + 1] * f; pA.z += dirs[j + 2] * f;
          pB.x += dirs[j] * f; pB.y += dirs[j + 1] * f; pB.z += dirs[j + 2] * f;
        }
        // Segment from A + (B-A) f0 to A + (B-A) f1 (a circle piece is the whole of A-B, a little longer to close the joints).
        d.subVectors(pB, pA);
        mid.copy(pA).addScaledVector(d, s.ring ? 0.5 : (s.f0 + s.f1) / 2);
        d.multiplyScalar(s.ring ? 1.08 : s.f1 - s.f0);
        const len = d.length();
        if (len > 1e-9) d.divideScalar(len); else d.copy(UP);
        tmpQ.setFromUnitVectors(UP, d);
        const r = br * (s.thin || 1);
        tmpS.set(r, len, r);
        tmpM.compose(mid, tmpQ, tmpS);
        tmpM.toArray(B, k * 16);
      }
      this.bondMesh.instanceMatrix.needsUpdate = true;
    }
    this.cartoon.sync();
    this.interactions.sync();
    this.residueFocus.sync();
    if (!animated || this.selection.size || this.pendingPicks.length || this.hover || this.measurements.length) this.updateHighlights();
    if (animated) this.noteMotion();
    this.dirty = true;
  }

  // ---------- selection / hover overlays ----------
  setSelection(set) { this.selection = new Set(set); this.updateHighlights(); this.emit('selection', this.selection); }

  updateHighlights() {
    const shared = new Set([this.sphereGeo, this.cylGeo, this.coneGeo]);
    for (const c of [...this.overlayGroup.children]) {
      this.overlayGroup.remove(c);
      if (c.geometry && !shared.has(c.geometry)) c.geometry.dispose();
      if (c.isLine) c.material.dispose();
      if (c.isInstancedMesh) c.dispose();
    }
    const mol = this.molecule;
    if (!mol) { this.dirty = true; return; }
    this.cartoon.highlight(); // the ribbon of selected residues (cartoon.js)
    const addSpheres = (indices, mat, scale) => {
      const list = indices.filter((i) => i < this.positions.length && (this.atomVisible(i) || this.cartoon.isPickable(i)));
      if (!list.length) return;
      const m = new THREE.InstancedMesh(this.sphereGeo, mat, list.length);
      list.forEach((i, k) => {
        const r = Math.max(this.atomRadius(mol.atoms[i].z) * scale, this.atomRadius(mol.atoms[i].z) + 0.12);
        tmpS.set(r, r, r); tmpM.compose(this.positions[i], tmpQ.identity(), tmpS); m.setMatrixAt(k, tmpM);
      });
      m.renderOrder = 5;
      this.overlayGroup.add(m);
    };
    addSpheres([...this.selection], this.highlightMat, 1.25);
    addSpheres(this.pendingPicks, this.pickMat, 1.35);
    if (this.hover?.kind === 'atom') addSpheres(this.hover.atoms || [this.hover.index], this.hoverMat, 1.3);
    if (this.hover?.kind === 'bond') {
      const b = mol.bonds[this.hover.index];
      if (b) {
        const p0 = this.positions[b.a], p1 = this.positions[b.b];
        const d = new THREE.Vector3().subVectors(p1, p0); const len = d.length();
        const r = Math.max(this.bondRadius(), 0.05) * 1.6 + 0.04;
        const m = new THREE.Mesh(this.cylGeo, this.hoverMat);
        m.position.addVectors(p0, p1).multiplyScalar(0.5);
        m.quaternion.setFromUnitVectors(UP, d.normalize()); m.scale.set(r, len, r);
        m.renderOrder = 5;
        this.overlayGroup.add(m);
      }
    }
    // measurement monitors: dihedral planes in 3D; lines, arcs and values on the 2D overlay (drawOverlay)
    this.measureOverlay.sync(this.overlayGroup);
    if (this.arrows) this.overlayGroup.add(this.arrows);
    this.dirty = true;
  }

  // ---------- picking ----------
  rayFromEvent(x, y) {
    const ndc = new THREE.Vector2((x / this.width) * 2 - 1, -(y / this.height) * 2 + 1);
    const rc = new THREE.Raycaster();
    rc.setFromCamera(ndc, this.camera);
    // Orthographic: the view also shows what lies behind the camera's plane, so the ray starts well before it.
    if (this.camera.isOrthographicCamera) rc.ray.origin.addScaledVector(rc.ray.direction, -(this.distance * 20 + 200));
    return rc.ray;
  }

  pick(x, y) {
    const mol = this.molecule;
    if (!mol || !mol.atoms.length) return null;
    const ray = this.rayFromEvent(x, y);
    const end = this.clip.trim(ray);   // what is cut away can't be picked
    let best = null;
    mol.atoms.forEach((a, i) => {
      if (!this.atomVisible(i)) return;
      const r = Math.max(this.atomRadius(a.z), this.options.style === 'wireframe' ? 0.22 : 0.15);
      const t = raySphere(ray.origin, ray.direction, this.positions[i], r);
      if (t >= 0 && t <= end && (!best || t < best.t)) best = { kind: 'atom', index: i, t };
    });
    const ribbon = this.cartoon.pick(ray, best);
    if (ribbon && ribbon.t <= end) best = ribbon;
    const br = Math.max(this.bondRadius(), 0.12);
    if (this.options.style !== 'spaceFilling') {
      mol.bonds.forEach((b, bi) => {
        if (!this.atomVisible(b.a) || !this.atomVisible(b.b)) return;
        const r = raySegment(ray.origin, ray.direction, this.positions[b.a], this.positions[b.b]);
        if (r.s <= end && r.dist < br * (b.order > 1 ? 2.2 : 1.3) && (!best || r.s < best.t - 0.05)) best = { kind: 'bond', index: bi, t: r.s };
      });
    }
    return best;
  }

  /** Atoms whose projected centres lie inside a screen rectangle. */
  atomsInRect(x0, y0, x1, y1) {
    const [ax, bx] = [Math.min(x0, x1), Math.max(x0, x1)], [ay, by] = [Math.min(y0, y1), Math.max(y0, y1)];
    const out = [];
    this.positions.forEach((p, i) => {
      if (!this.atomVisible(i) || this.clip.cuts(p)) return;
      const s = this.project(p);
      if (s.x >= ax && s.x <= bx && s.y >= ay && s.y <= by && s.z < 1) out.push(i);
    });
    return out;
  }

  project(p) {
    const v = p.clone().project(this.camera);
    return { x: (v.x + 1) * 0.5 * this.width, y: (1 - v.y) * 0.5 * this.height, z: v.z };
  }

  /** World point under the cursor on the plane through the target facing the camera. */
  unprojectOnTargetPlane(x, y, through = this.target) {
    const ray = this.rayFromEvent(x, y);
    const normal = new THREE.Vector3(0, 0, 1).applyQuaternion(this.orientation);
    const plane = new THREE.Plane().setFromNormalAndCoplanarPoint(normal, through);
    const out = new THREE.Vector3();
    return ray.intersectPlane(plane, out) || through.clone();
  }

  setHover(h) {
    const same = (h?.kind === this.hover?.kind) && (h?.index === this.hover?.index);
    if (same) return;
    this.hover = h ? { kind: h.kind, index: h.index, atoms: h.atoms } : null;   // atoms: a whole residue (sequence-viewer.js)
    this.updateHighlights();
  }

  // ---------- measurements ----------
  setMeasurements(list) { this.measurements = list; this.updateHighlights(); }
  setPendingPicks(list) { this.pendingPicks = list; this.updateHighlights(); }

  // ---------- surfaces ----------
  /** Removes the surfaces: those without an id (an orbital, a density, a molecular surface) or the ones of `id`; '*': all. */
  clearSurfaces(id = null) {
    for (const c of [...this.surfaces.children]) {
      if (id !== '*' && (c.userData.id ?? null) !== id) continue;
      this.surfaces.remove(c); c.geometry?.dispose();
      if (c.material) this.keepSurfaceShader(c.material);
    }
    this.dirty = true;
  }
  /** Disposes a surface's material when the next one goes: three.js drops a shader program with the last material that
   *  uses it, so that every new surface would compile its shader again. */
  keepSurfaceShader(material) { this.lastSurfaceMaterial?.dispose(); this.lastSurfaceMaterial = material; }
  /** Compiles the shader of surfaces in `look` before the first one is asked for (about half a second, in the background). */
  warmSurfaces(look) {
    if (this.surfaces.children.length || this.lastSurfaceMaterial) return;
    const g = new THREE.BufferGeometry();
    g.setAttribute('position', new THREE.BufferAttribute(new Float32Array(9), 3));
    g.setAttribute('normal', new THREE.BufferAttribute(new Float32Array(9), 3));
    const mat = surfaceMaterial(look, 1, { dark: isDarkBackground(this.backgroundColor()) });
    const before = this.renderer.getRenderTarget();
    this.renderer.setRenderTarget(this.scenePass.target);   // the shader depends on what it draws into
    this.renderer.compile(mat.isPointsMaterial ? new THREE.Points(g, mat) : new THREE.Mesh(g, mat), this.camera, this.scene);
    this.renderer.setRenderTarget(before);
    this.keepSurfaceShader(mat);
  }
  /** Ids of the surfaces kept beside the current one (orbitals.js). */
  keptSurfaceIds() { return new Set(this.surfaces.children.map((c) => c.userData.id).filter((id) => id != null)); }
  /**
   * meshes: protocol Mesh objects. look: {positive, negative, opacity, mode: solid|transparent|glass|wireframe|points}
   * (materials: orbital-look.js). `id`: a surface that stays when the current one is replaced (kept orbitals).
   */
  addSurfaces(meshes, look, tag = 'surface', id = null) {
    const dark = isDarkBackground(this.backgroundColor());
    for (const m of meshes) {
      if (!m.positionsB64 || !m.vertexCount) continue;
      const g = new THREE.BufferGeometry();
      g.setAttribute('position', new THREE.BufferAttribute(decodeArray(m.positionsB64, Float32Array), 3));
      if (m.normalsB64) g.setAttribute('normal', new THREE.BufferAttribute(decodeArray(m.normalsB64, Float32Array), 3));
      if (m.indicesB64) g.setIndex(new THREE.BufferAttribute(decodeArray(m.indicesB64, Uint32Array), 1));
      if (!m.normalsB64) g.computeVertexNormals();
      let vc = false;
      if (m.colorsB64) { g.setAttribute('color', new THREE.BufferAttribute(decodeArray(m.colorsB64, Float32Array), 4)); vc = true; }
      const mat = surfaceMaterial(look, m.sign, { vertexColors: vc, dark });
      const obj = mat.isPointsMaterial ? new THREE.Points(g, mat) : new THREE.Mesh(g, mat);
      if (mat.transparent) obj.renderOrder = 3;
      obj.userData = { tag, sign: m.sign, id, look };
      this.surfaces.add(obj);
    }
    if (this.surfaces.children.length) this.ensureVisible();
    this.dirty = true;
  }
  /** Cheap path for colour and opacity changes; mode changes need addSurfaces again. */
  restyleSurfaces(look, id = null) {
    const dark = isDarkBackground(this.backgroundColor());
    for (const o of this.surfaces.children) {
      if ((o.userData.id ?? null) !== id) continue;
      const mat = o.material;
      o.userData.look = look;
      tintSurface(mat, look, o.userData.sign, dark);
      if (!o.isPoints && look.mode !== 'solid') { mat.opacity = look.opacity; mat.transparent = look.opacity < 1; mat.depthWrite = look.opacity >= 1; }
    }
    this.dirty = true;
  }

  // ---------- vibrations ----------
  /** displacements: [[x,y,z]] per atom; amplitude in Å scaling the normalised mode. */
  startVibration(displacements, { amplitude = 0.6, speed = 1, base = null } = {}) {
    if (!this.molecule || displacements.length !== this.molecule.atoms.length) return;
    let maxLen = 0;
    for (const d of displacements) maxLen = Math.max(maxLen, Math.hypot(...d));
    const norm = maxLen > 1e-9 ? 1 / maxLen : 0;
    const b = base && base.length === this.molecule.atoms.length ? base : this.molecule.atoms.map((a) => a.pos);
    // Packed coordinates: the per-frame update is base + s·disp into the displayed positions, in place.
    this.vibration = { disp: Viewport.packPositions(displacements.map((d) => [d[0] * norm, d[1] * norm, d[2] * norm])), amplitude, speed, t0: performance.now(), base: Viewport.packPositions(b) };
  }
  setVibrationParams({ amplitude, speed }) {
    if (!this.vibration) return;
    if (amplitude != null) this.vibration.amplitude = amplitude;
    if (speed != null) this.vibration.speed = speed;
  }
  stopVibration() {
    if (!this.vibration) return;
    this.vibration = null;
    if (this.molecule) this.setDisplayedPositions(this.molecule.atoms.map((a) => a.pos));
  }
  showArrows(displacements, scale = 1.6, base = null) {
    if (this.arrows) {
      this.overlayGroup.remove(this.arrows);
      for (const m of this.arrows.children) m.dispose();   // instance buffers; both share one material
      this.arrows.children[0]?.material.dispose();
      this.arrows = null;
    }
    // (vibrations of another molecule: the file's last job can be about a different one)
    if (!displacements || displacements.length !== this.molecule?.atoms.length) { this.updateHighlights(); return; }
    let maxLen = 0; for (const d of displacements) maxLen = Math.max(maxLen, Math.hypot(...d));
    const k = maxLen > 1e-9 ? scale / maxLen : 0;
    const items = displacements.map((d, i) => ({ i, v: v3(d).multiplyScalar(k) })).filter((x) => x.v.length() > 0.08 && this.atomVisible(x.i));
    const g = new THREE.Group();
    const mat = new THREE.MeshStandardMaterial({ color: 0x1f8fff, roughness: 0.4 });
    const shafts = new THREE.InstancedMesh(this.cylGeo, mat, Math.max(1, items.length));
    const heads = new THREE.InstancedMesh(this.coneGeo, mat, Math.max(1, items.length));
    items.forEach(({ i, v }, n) => {
      const start = base?.[i] ? v3(base[i]) : this.molecule.atoms[i] ? v3(this.molecule.atoms[i].pos) : new THREE.Vector3();
      const len = v.length(); const dir = v.clone().normalize();
      const headLen = Math.min(0.3, len * 0.4);
      tmpQ.setFromUnitVectors(UP, dir);
      tmpM.compose(start.clone().addScaledVector(dir, (len - headLen) / 2), tmpQ, tmpS.set(0.045, len - headLen, 0.045)); shafts.setMatrixAt(n, tmpM);
      tmpM.compose(start.clone().addScaledVector(dir, len - headLen / 2), tmpQ, tmpS.set(0.11, headLen, 0.11)); heads.setMatrixAt(n, tmpM);
    });
    shafts.count = items.length; heads.count = items.length;
    g.add(shafts, heads);
    this.arrows = g;
    this.updateHighlights();
  }

  /** Display a precomputed geometry (trajectory frame) without changing topology. `posArray`: one [x,y,z] per
   *  atom (e.g. `m.atoms.map((a) => a.pos)`). Same fast in-place path as setPositionsFast. */
  setDisplayedPositions(posArray) {
    if (!this.molecule || !posArray || posArray.length !== this.molecule.atoms.length) return false;
    const P = this.positions;
    if (P.length !== posArray.length) this.positions = posArray.map(v3);
    else for (let i = 0; i < P.length; i++) { const q = posArray[i]; P[i].set(q[0], q[1], q[2]); }
    this.positionsVersion++;
    this.updateMatrices(true);
    return true;
  }

  /**
   * FAST ENTRY POINT for animated geometry (trajectory playback with interpolation, morphs): call it every
   * requestAnimationFrame. `coords` is a Float32Array/Float64Array of 3·N numbers (x0, y0, z0, x1, ...) or an
   * array of N [x, y, z]; N must equal the current molecule's atom count (returns false otherwise, nothing
   * changes). The displayed positions are overwritten in place (no allocation); the atom/bond instance matrices
   * and the protein cartoon vertices follow (topology, colours, bonds and selection stay as they are), and the
   * frame is drawn on the next animation frame with the cheap "moving" quality, refined IDLE_MS after the last
   * update. The document's molecule is not modified (setMolecule / app edits restore it). Pack frames once with
   * Viewport.packPositions(m.atoms.map((a) => a.pos)); setInterpolatedPositions(a, b, t) lerps two packed frames.
   */
  setPositionsFast(coords) {
    const mol = this.molecule;
    if (!mol || !coords) return false;
    const n = mol.atoms.length, P = this.positions;
    if (P.length !== n) return false;
    if (coords.length === 3 * n && typeof coords[0] === 'number') {
      for (let i = 0, j = 0; i < n; i++, j += 3) P[i].set(coords[j], coords[j + 1], coords[j + 2]);
    } else if (coords.length === n) {
      for (let i = 0; i < n; i++) { const q = coords[i]; P[i].set(q[0], q[1], q[2]); }
    } else return false;
    this.positionsVersion++;
    this.updateMatrices(true);
    return true;
  }

  /** Alias of setPositionsFast for a flat Float32Array; `count` (optional) is the atom count the caller packed. */
  setDisplayedPositionsFast(flat, count) {
    if (count != null && (!this.molecule || count !== this.molecule.atoms.length)) return false;
    if (!flat || flat.length < 3 * (this.molecule?.atoms.length ?? 0)) return false;
    return this.setPositionsFast(flat.length === 3 * this.molecule.atoms.length ? flat : flat.subarray(0, 3 * this.molecule.atoms.length));
  }

  /** Displays a + (b − a)·t for two packed frames (Float32Array 3·N each, see packPositions); fast path. */
  setInterpolatedPositions(a, b, t) {
    const mol = this.molecule;
    const n = mol ? mol.atoms.length : -1, P = this.positions;
    if (!mol || P.length !== n || !a || !b || a.length !== 3 * n || b.length !== 3 * n) return false;
    for (let i = 0, j = 0; i < n; i++, j += 3) {
      P[i].set(a[j] + (b[j] - a[j]) * t, a[j + 1] + (b[j + 1] - a[j + 1]) * t, a[j + 2] + (b[j + 2] - a[j + 2]) * t);
    }
    this.positionsVersion++;
    this.updateMatrices(true);
    return true;
  }

  /** [[x,y,z], ...] (or atoms with .pos) → Float32Array of 3·N coordinates for the fast entry points. */
  static packPositions(list) {
    const out = new Float32Array(list.length * 3);
    for (let i = 0; i < list.length; i++) { const q = list[i].pos || list[i]; out[3 * i] = q[0]; out[3 * i + 1] = q[1]; out[3 * i + 2] = q[2]; }
    return out;
  }

  /** fn(now, dt) runs every animation frame before drawing (e.g. a trajectory player); returns an unsubscribe. */
  onFrame(fn) { this.frameCallbacks.add(fn); return () => this.frameCallbacks.delete(fn); }

  // ---------- render loop ----------
  loop(now) {
    requestAnimationFrame(this.loop);
    const dt = this.lastLoopAt ? Math.min(0.1, Math.max(0, (now - this.lastLoopAt) / 1000)) : 1 / 60;
    this.lastLoopAt = now;
    this.stepCamera(dt);
    for (const fn of this.frameCallbacks) { try { fn(now, dt); } catch (e) { console.error(e); } }
    const v = this.vibration;
    if (v && this.molecule && v.base.length === 3 * this.positions.length) {
      const s = Math.sin(((now - v.t0) / 1000) * Math.PI * 2 * 0.9 * v.speed) * v.amplitude;
      const P = this.positions, B = v.base, D = v.disp;
      for (let i = 0, j = 0; i < P.length; i++, j += 3) P[i].set(B[j] + D[j] * s, B[j + 1] + D[j + 1] * s, B[j + 2] + D[j + 2] * s);
      this.positionsVersion++;
      this.updateMatrices(true);
    }
    const moving = performance.now() - this.motionAt < IDLE_MS;
    // Draw only when something changed, plus one full-quality frame once motion has stopped.
    if (!this.dirty && !(this.fastFrame && !moving)) return;
    if (this.exportHold) return; // export-sized buffers: the export draws its own frames
    this.dirty = false;
    this.renderNow(moving);
  }

  /** Whether frames drawn while moving use the cheap AO path (perf.quality: 'auto' | 'full' | 'fast'). */
  useFastPath() {
    const q = this.perf.quality;
    if (q === 'full') return false;
    if (q === 'fast') return true;
    return !!this.aoOn && ((this.atomCountForLOD || 0) >= FAST_AO_MIN_ATOMS || !!this.cartoon.mesh);
  }

  /** Enables the full or the cheap AO pass (both off when AO is disabled). */
  setAOQuality(fast) {
    this.sao.enabled = !!this.aoOn && !fast;
    this.saoFast.enabled = !!this.aoOn && fast;
  }

  /** Draws the scene now. `moving` selects the cheap path (when useFastPath()); exports always draw full quality. */
  renderNow(moving = false) {
    this.clip.prepare();
    const fast = moving && this.useFastPath();
    if (!fast && !this.fastWarm && this.useFastPath()) {
      // Compile the cheap AO shaders now (overdrawn by the full frame below), not on the first drag.
      this.fastWarm = true;
      this.setAOQuality(true);
      this.composer.render();
    }
    this.setAOQuality(fast);
    const t0 = performance.now();
    this.composer.render();
    this.drawOverlay(this.octx, this.width, this.height, window.devicePixelRatio || 1);
    if (fast) this.perf.fast++; else this.perf.full++;
    this.perf.lastMs = performance.now() - t0;
    this.fastFrame = fast;
    if (fast) this.setAOQuality(false);
  }
  /** Perf harness helpers (devtools): one frame with the given path. */
  renderFull() { this.renderNow(false); }
  renderFast() { const q = this.perf.quality; this.perf.quality = 'fast'; this.renderNow(true); this.perf.quality = q; }

  labelText(i) {
    const a = this.molecule.atoms[i];
    switch (this.options.labelMode) {
      case 'element': return a.pseudoLabel || isotopeSymbol(a);
      case 'index': return String(i + 1);
      case 'elementIndex': return `${isotopeSymbol(a)}${i + 1}`;
      case 'charge': return (a.charge >= 0 ? '+' : '') + Number(a.charge || 0).toFixed(2);
      case 'custom': return this.labelOverrides?.[i] ?? (a.pseudoLabel || a.label || ''); // labelOverrides: NMR δ labels (nmr.js)
      default: return '';
    }
  }

  drawOverlay(ctx, w, h, scale) {
    ctx.setTransform(1, 0, 0, 1, 0, 0);
    ctx.clearRect(0, 0, ctx.canvas.width, ctx.canvas.height);
    ctx.setTransform(scale, 0, 0, scale, 0, 0);
    const mol = this.molecule;
    const fg = this.foreground();
    if (mol && this.options.labelMode !== 'none') {
      ctx.font = '600 12px "Segoe UI", system-ui, sans-serif';
      ctx.textAlign = 'center'; ctx.textBaseline = 'middle';
      const order = this.positions.map((p, i) => ({ i, s: this.project(p) })).filter((x) => x.s.z < 1 && this.atomVisible(x.i) && !this.clip.cuts(this.positions[x.i])).sort((a, b) => b.s.z - a.s.z);
      for (const { i, s } of order) {
        const t = this.labelText(i); if (!t) continue;
        const tw = ctx.measureText(t).width;
        ctx.fillStyle = fg === '#f2f2f2' ? 'rgba(20,22,26,0.72)' : 'rgba(255,255,255,0.78)';
        ctx.beginPath(); ctx.roundRect(s.x - tw / 2 - 4, s.y - 8, tw + 8, 16, 4); ctx.fill();
        ctx.fillStyle = fg; ctx.fillText(t, s.x, s.y);
      }
    }
    if (mol) this.measureOverlay.draw2D(ctx); // distance lines, angle/dihedral arcs and values
    if (mol) for (const f of this.overlayDrawers || []) f(ctx, w, h); // extra 2D layers (modify.js badges)
    if (this.options.showAxes) this.drawAxes(ctx, 44, h - 44, 26);
    if (this.options.showScaleBar) this.drawScaleBar(ctx, w, h, fg);
    if (this.boxRect) {
      const r = this.boxRect;
      ctx.strokeStyle = '#2f7cf6'; ctx.fillStyle = 'rgba(47,124,246,0.12)'; ctx.lineWidth = 1;
      ctx.fillRect(r.x, r.y, r.w, r.h); ctx.strokeRect(r.x + 0.5, r.y + 0.5, r.w, r.h);
    }
  }

  drawAxes(ctx, cx, cy, len) {
    const inv = this.orientation.clone().invert();
    const axes = [['x', [1, 0, 0], '#e5484d'], ['y', [0, 1, 0], '#30a46c'], ['z', [0, 0, 1], '#3e7bfa']]
      .map(([n, d, c]) => ({ n, c, v: new THREE.Vector3(...d).applyQuaternion(inv) }))
      .sort((a, b) => a.v.z - b.v.z);
    ctx.lineWidth = 2; ctx.font = '600 10px "Segoe UI", sans-serif'; ctx.textAlign = 'center'; ctx.textBaseline = 'middle';
    for (const a of axes) {
      ctx.strokeStyle = a.c; ctx.fillStyle = a.c;
      ctx.beginPath(); ctx.moveTo(cx, cy); ctx.lineTo(cx + a.v.x * len, cy - a.v.y * len); ctx.stroke();
      ctx.fillText(a.n, cx + a.v.x * (len + 9), cy - a.v.y * (len + 9));
    }
  }

  /** Å per overlay (CSS) pixel at the camera target depth; the orthographic frustum matches the perspective one there. */
  worldPerPixelAtTarget() {
    const halfH = this.distance * Math.tan(THREE.MathUtils.degToRad(this.persp.fov / 2));
    return (2 * halfH) / this.height;
  }

  /** macOS refreshAnnotations scale bar: a 1/2/5×10^n length of the chosen unit, ~90 px, bottom right. */
  drawScaleBar(ctx, w, h, fg) {
    const unit = SCALE_BAR_UNITS[this.options.scaleBarUnit] ? this.options.scaleBarUnit : 'Å';
    const { value, px } = scaleBarNiceLength(this.worldPerPixelAtTarget() / SCALE_BAR_UNITS[unit], 90);
    if (!(px > 4 && px < w)) return;
    const x0 = w - 24 - px, y0 = h - 22;
    ctx.strokeStyle = fg; ctx.fillStyle = fg; ctx.lineWidth = 1.5; ctx.lineCap = 'butt'; ctx.lineJoin = 'miter';
    ctx.beginPath();
    ctx.moveTo(x0, y0 - 4); ctx.lineTo(x0, y0); ctx.lineTo(x0 + px, y0); ctx.lineTo(x0 + px, y0 - 4);
    ctx.stroke();
    ctx.font = '10.5px "Segoe UI", system-ui, sans-serif'; ctx.textAlign = 'center'; ctx.textBaseline = 'alphabetic';
    ctx.fillText(scaleBarLabel(value, unit), x0 + px / 2, y0 - 6);
  }

  // ---------- export ----------
  /** Renders at width×height and returns a PNG data URL (labels and measurements included). */
  exportPNG(width, height, { transparent = false, hold = false } = {}) {
    // Deterministic: queued input and the eased zoom are settled, inertia stops, full-quality AO.
    this.settleCamera();
    this.setAOQuality(false);
    const maxSize = this.renderer.capabilities.maxTextureSize || 8192;
    const f = Math.min(1, maxSize / Math.max(width, height));
    width = Math.round(width * f); height = Math.round(height * f);
    const held = this.exportHold;
    const prev = held ? held.prev : { w: this.width, h: this.height, pr: this.renderer.getPixelRatio(), bg: this.scene.background };
    if (!held || held.w !== width || held.h !== height) {
      this.renderer.setPixelRatio(1);
      this.renderer.setSize(width, height, false);
      this.composer.setPixelRatio(1);
      this.composer.setSize(width, height);
    }
    this.width = width; this.height = height;
    this.lookExportScale = Math.max(1, Math.min(width / prev.w, height / prev.h)); // outline width scales with the export
    this.updateCamera();
    if (transparent) { this.scene.background = null; this.renderer.setClearColor(0x000000, 0); }
    this.clip.prepare();
    // scale the camera so the framing matches the on-screen view at a different aspect ratio
    this.composer.render();
    const out = document.createElement('canvas');
    out.width = width; out.height = height;
    const ctx = out.getContext('2d');
    // The on-screen background is CSS behind a transparent canvas: paint it into the image.
    if (!transparent) { ctx.fillStyle = '#' + this.backgroundColor().getHexString(THREE.SRGBColorSpace); ctx.fillRect(0, 0, width, height); }
    ctx.drawImage(this.renderer.domElement, 0, 0);
    this.lookExportScale = null;
    const lay = document.createElement('canvas'); lay.width = width; lay.height = height;
    // Axes and scale bar are live-view overlays only (as on macOS): not drawn into exported images.
    const { showAxes, showScaleBar } = this.options; this.options.showAxes = false; this.options.showScaleBar = false;
    const s = Math.max(1, Math.min(width / prev.w, height / prev.h));
    // Draw overlay in a logical coordinate system of the export size divided by s, scaled by s.
    this.width = width / s; this.height = height / s;
    this.drawOverlay(lay.getContext('2d'), width / s, height / s, s);
    this.options.showAxes = showAxes; this.options.showScaleBar = showScaleBar;
    ctx.drawImage(lay, 0, 0);
    // restore
    this.scene.background = prev.bg;
    if (hold) {
      // Keep the export-sized targets for the next frame; the logical size goes back for overlay/camera math.
      this.exportHold = { w: width, h: height, prev, pr: prev.pr, bg: prev.bg };
      this.width = prev.w; this.height = prev.h;
      this.updateCamera();
      return out.toDataURL('image/png');
    }
    this.exportHold = null;
    this.renderer.setPixelRatio(prev.pr);
    this.composer.setPixelRatio(prev.pr);
    this.resize(true);
    this.renderNow();
    return out.toDataURL('image/png');
  }
}

export { cssColor };
