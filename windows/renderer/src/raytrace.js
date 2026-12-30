// Ray-traced image export (macOS 6c6b59a: MolRender/RayTraceExport.swift, Interaction/RayTraceActions.swift):
// File ▸ Export ▸ Image ▸ Ray-traced, and the console's `export image <file> … raytrace [samples N]`.
//
// The scene is what the 3D view shows, read from the three.js scene graph: atoms (instanced spheres and the GPU
// impostors) become exact spheres, bonds and dashed contacts exact capped cylinders, everything else with triangles
// (the protein cartoon, orbital, density and molecular surfaces, layers, symmetry elements) triangles, lines (the unit
// cell) thin cylinders, all with the colours on screen (custom atom colours, schemes, tints, opacity). The camera,
// background and material follow the view. The engine traces it on all cores (render.rayTrace,
// Sources/VibeViewEngine/RayTracer.swift: soft shadows, ambient occlusion, transparency, jittered antialiasing) with
// progress and Cancel in the status bar; labels and measurements are then drawn over the picture exactly as in the
// GPU export (macOS leaves them out). Points (dot surfaces) and wireframe meshes are not traced.
import * as THREE from 'three';
import { requestWithProgress } from './api.js';
import { impostorGeometry } from './impostors.js';
import { LIFT } from './clip-plane.js';

/** Samples per pixel (macOS RayTraceQuality). */
export const RT_QUALITY = [
  { value: 4, label: 'Draft (fast)' },
  { value: 16, label: 'Good' },
  { value: 64, label: 'Best (slow)' },
];

// macOS RayTraceExport: specular strength and shininess per material.
const MATERIAL_LOOK = { matte: [0.06, 12], satin: [0.2, 24], glossy: [0.35, 48], ceramic: [0.55, 90], metallic: [0.5, 30] };
const LINE_RADIUS = 0.035; // unit cell edges (macOS)

const toSRGB = (c) => (c <= 0.0031308 ? c * 12.92 : 1.055 * Math.pow(Math.max(0, c), 1 / 2.4) - 0.055);

function b64(typed) {
  const bytes = new Uint8Array(typed.buffer, typed.byteOffset, typed.byteLength);
  let s = '';
  for (let i = 0; i < bytes.length; i += 0x8000) s += String.fromCharCode.apply(null, bytes.subarray(i, i + 0x8000));
  return btoa(s);
}

/** Growable Float32 buffer. */
class FloatList {
  constructor(n = 1024) { this.a = new Float32Array(n); this.n = 0; }
  push(...v) {
    if (this.n + v.length > this.a.length) { const b = new Float32Array(Math.max(this.a.length * 2, this.n + v.length)); b.set(this.a); this.a = b; }
    for (const x of v) this.a[this.n++] = x;
  }
  get array() { return this.a.subarray(0, this.n); }
}

const mA = new THREE.Matrix4(), mW = new THREE.Matrix4(), vA = new THREE.Vector3(), vB = new THREE.Vector3(), vC = new THREE.Vector3();
const cTmp = new THREE.Color(), cBase = new THREE.Color();

function materialOf(o) { return Array.isArray(o.material) ? o.material[0] : o.material; }
function alphaOf(mat) { return mat && mat.transparent ? Math.max(0, Math.min(1, mat.opacity ?? 1)) : 1; }
function isSphereGeo(g) { return g === impostorGeometry() || g?.type === 'SphereGeometry' || g?.type === 'IcosahedronGeometry'; }
function isCylGeo(g) { return g?.type === 'CylinderGeometry' && Math.abs((g.parameters?.radiusTop ?? 1) - (g.parameters?.radiusBottom ?? 1)) < 1e-6; }
function srgbArr(c) { return [toSRGB(c.r), toSRGB(c.g), toSRGB(c.b)]; }

/**
 * The ray-tracing scene of what `vp` shows: {spheres: Float32Array (8 per sphere), cylinders (11 per cylinder),
 * meshes: [{positions, normals?, colors?, indices?, color, alpha}], omitted: [what isn't traced]}.
 */
export function buildRayTraceScene(vp) {
  vp.scene.updateMatrixWorld(true);
  const spheres = new FloatList(), cyls = new FloatList(), meshes = [], omitted = new Set();
  const skip = new Set([vp.overlayGroup, vp.lightRig, vp.persp, vp.ortho].filter(Boolean));

  const addMesh = (g, M, mat, tint) => {
    const pos = g.attributes?.position;
    if (!pos || pos.count < 3) return;
    const n = pos.count;
    const P = new Float32Array(n * 3);
    const identity = M.equals(mA.identity());
    for (let i = 0; i < n; i++) {
      vA.fromBufferAttribute(pos, i); if (!identity) vA.applyMatrix4(M);
      P[3 * i] = vA.x; P[3 * i + 1] = vA.y; P[3 * i + 2] = vA.z;
    }
    let N = null;
    const nrm = g.attributes.normal;
    if (nrm && nrm.count === n) {
      N = new Float32Array(n * 3);
      const nm = new THREE.Matrix3().getNormalMatrix(M);
      for (let i = 0; i < n; i++) {
        vA.fromBufferAttribute(nrm, i).applyMatrix3(nm).normalize();
        N[3 * i] = vA.x; N[3 * i + 1] = vA.y; N[3 * i + 2] = vA.z;
      }
    }
    cBase.copy(mat?.color || cTmp.setRGB(1, 1, 1));
    if (tint) cBase.multiply(tint);
    let C = null;
    const col = g.attributes.color;
    if (mat?.vertexColors && col && col.count === n) {
      C = new Float32Array(n * 3);
      for (let i = 0; i < n; i++) {
        C[3 * i] = toSRGB(col.getX(i) * cBase.r); C[3 * i + 1] = toSRGB(col.getY(i) * cBase.g); C[3 * i + 2] = toSRGB(col.getZ(i) * cBase.b);
      }
    }
    let I = null;
    const start = Math.max(0, g.drawRange?.start || 0), count = g.drawRange?.count ?? Infinity;
    if (g.index) {
      const end = Math.min(g.index.count, start + count);
      I = new Uint32Array(Math.max(0, end - start));
      for (let k = start; k < end; k++) I[k - start] = g.index.getX(k);
    } else if (start > 0 || count < n) {
      const end = Math.min(n, start + count);
      I = new Uint32Array(Math.max(0, end - start));
      for (let k = start; k < end; k++) I[k - start] = k;
    }
    if (I && I.length < 3) return;
    meshes.push({ positions: P, normals: N, colors: C, indices: I, color: srgbArr(cBase), alpha: alphaOf(mat) });
  };

  const addLines = (o, mat) => {
    const g = o.geometry, pos = g.attributes?.position;
    if (!pos) return;
    const a = alphaOf(mat), base = mat?.color || cTmp.setRGB(1, 1, 1);
    const col = mat?.vertexColors ? g.attributes.color : null;
    const idx = g.index ? Array.from({ length: g.index.count }, (_, k) => g.index.getX(k)) : Array.from({ length: pos.count }, (_, k) => k);
    const step = o.isLineSegments ? 2 : 1;
    for (let k = 0; k + 1 < idx.length; k += step) {
      const i = idx[k], j = idx[k + 1];
      vA.fromBufferAttribute(pos, i).applyMatrix4(o.matrixWorld);
      vB.fromBufferAttribute(pos, j).applyMatrix4(o.matrixWorld);
      if (vA.distanceToSquared(vB) < 1e-12) continue;
      const c = col ? cTmp.setRGB(col.getX(i), col.getY(i), col.getZ(i)).multiply(base) : base;
      const [r, gg, b] = srgbArr(c);
      cyls.push(vA.x, vA.y, vA.z, vB.x, vB.y, vB.z, LINE_RADIUS, r, gg, b, a);
    }
    if (o.isLineLoop && idx.length > 2) {
      vA.fromBufferAttribute(pos, idx[idx.length - 1]).applyMatrix4(o.matrixWorld);
      vB.fromBufferAttribute(pos, idx[0]).applyMatrix4(o.matrixWorld);
      const [r, gg, b] = srgbArr(base);
      cyls.push(vA.x, vA.y, vA.z, vB.x, vB.y, vB.z, LINE_RADIUS, r, gg, b, a);
    }
    // Round joints where edges meet (each vertex once).
    const [r, gg, b] = srgbArr(base);
    for (const k of new Set(idx)) { vA.fromBufferAttribute(pos, k).applyMatrix4(o.matrixWorld); spheres.push(vA.x, vA.y, vA.z, LINE_RADIUS, r, gg, b, a); }
  };

  const visit = (o) => {
    if (!o.visible || skip.has(o)) return;
    const mat = materialOf(o);
    if (mat && mat.visible === false) { /* hidden material: children may still draw */ }
    else if (o.isInstancedMesh) {
      if (mat?.wireframe) omitted.add('wireframe meshes');
      else {
        const g = o.geometry, a = alphaOf(mat), sph = isSphereGeo(g), cyl = !sph && isCylGeo(g);
        const r0 = sph ? (g.parameters?.radius ?? 1) : cyl ? (g.parameters?.radiusTop ?? 1) : 1, hh = cyl ? (g.parameters?.height ?? 1) / 2 : 0;
        const base = mat?.color || cTmp.setRGB(1, 1, 1);
        const ellipsoids = sph && o === vp.atomMesh && !!vp.ellipsoids.columns;
        if (ellipsoids) omitted.add('ellipse lines');
        for (let k = 0; k < o.count; k++) {
          o.getMatrixAt(k, mA); mW.multiplyMatrices(o.matrixWorld, mA);
          const c = new THREE.Color().copy(base);
          if (o.instanceColor) { o.getColorAt(k, cTmp); c.multiply(cTmp); }
          if (sph || cyl) {
            const sx = vC.setFromMatrixColumn(mW, 0).length() * r0;
            if (!(sx > 1e-6)) continue;
            // Thermal ellipsoids go as meshes: the ray tracer knows spheres of one radius only.
            if (ellipsoids && Math.abs(vC.setFromMatrixColumn(mW, 1).length() - vC.setFromMatrixColumn(mW, 2).length()) + Math.abs(vC.length() - sx) > 1e-5) { addMesh(g, mW.clone(), mat, c); continue; }
            const [r, gg, b] = srgbArr(c);
            if (sph) { vA.setFromMatrixPosition(mW); spheres.push(vA.x, vA.y, vA.z, sx, r, gg, b, a); }
            else {
              vA.set(0, -hh, 0).applyMatrix4(mW); vB.set(0, hh, 0).applyMatrix4(mW);
              if (vA.distanceToSquared(vB) < 1e-12) continue;
              cyls.push(vA.x, vA.y, vA.z, vB.x, vB.y, vB.z, sx, r, gg, b, a);
            }
          } else addMesh(g, mW.clone(), mat, c);
        }
      }
    } else if (o.isMesh) {
      if (mat?.wireframe) omitted.add('wireframe meshes');
      else addMesh(o.geometry, o.matrixWorld, mat, null);
    } else if (o.isLine) addLines(o, mat);
    else if (o.isPoints) omitted.add('dot surfaces');
    else if (o.isSprite) omitted.add('sprites');
    for (const c of o.children) visit(c);
  };
  visit(vp.scene);
  return { spheres: spheres.array, cylinders: cyls.array, meshes, omitted: [...omitted].sort() };
}

/** Camera for a W×H export framed like Viewport.exportPNG (same vertical extent, the width follows the aspect). */
export function rayTraceCamera(vp) {
  vp.settleCamera?.();
  const q = vp.orientation;
  const back = new THREE.Vector3(0, 0, 1).applyQuaternion(q);
  const up = new THREE.Vector3(0, 1, 0).applyQuaternion(q);
  const fov = vp.persp.fov;
  const ortho = !!vp.camera?.isOrthographicCamera;
  // Orthographic rays start well behind the scene (three.js draws what lies behind the eye point too).
  const dist = ortho ? vp.distance * 20 + 200 : vp.distance;
  const origin = vp.target.clone().addScaledVector(back, dist);
  return {
    origin: origin.toArray(), forward: back.clone().negate().toArray(), up: up.toArray(), fovY: fov,
    orthographic: ortho, orthoHalfHeight: vp.distance * Math.tan(THREE.MathUtils.degToRad(fov / 2)),
  };
}

/** render.rayTrace parameters for the current view at W×H. */
export function rayTraceParams(vp, { width, height, samples = 16, transparent = false }) {
  vp.clip.prepare();
  const s = buildRayTraceScene(vp);
  const o = vp.options;
  const bg = vp.backgroundColor();
  const [spec, shin] = MATERIAL_LOOK[o.material] || MATERIAL_LOOK.glossy;
  const n = Math.max(1, Math.min(256, Math.round(samples)));
  const params = {
    width, height, samples: n,
    aoRays: o.ambientOcclusion !== false && o.material !== 'flat' ? Math.max(16, n * 2) : 0,
    aoDistance: 3.5, shadows: o.material !== 'flat',
    background: transparent ? [0, 0, 0, 0] : [...srgbArr(bg), 1],
    specular: o.material === 'flat' ? 0 : spec, shininess: shin, flat: o.material === 'flat',
    camera: rayTraceCamera(vp),
    // Just beyond the plane, so that the caps stay, but no walls of bonds stand out of those of the atoms (clip-plane.js).
    clip: vp.clip.on ? { normal: vp.clip.plane.normal.toArray(), constant: vp.clip.plane.constant + LIFT + 0.001 } : undefined,
    spheresB64: s.spheres.length ? b64(s.spheres) : undefined,
    cylindersB64: s.cylinders.length ? b64(s.cylinders) : undefined,
    meshes: s.meshes.map((m) => ({
      positionsB64: b64(m.positions), normalsB64: m.normals ? b64(m.normals) : undefined, colorsB64: m.colors ? b64(m.colors) : undefined,
      indicesB64: m.indices ? b64(m.indices) : undefined, color: m.color, alpha: m.alpha,
    })),
  };
  return { params, omitted: s.omitted, primitives: s.spheres.length / 8 + s.cylinders.length / 11 + s.meshes.length };
}

/** Labels, measurements and other 2D overlays at W×H, positioned as in Viewport.exportPNG. */
function overlayCanvas(vp, W, H) {
  const prev = { w: vp.width, h: vp.height };
  const s = Math.max(1, Math.min(W / prev.w, H / prev.h));
  const { showAxes, showScaleBar } = vp.options;
  vp.options.showAxes = false; vp.options.showScaleBar = false;
  vp.width = W; vp.height = H; vp.updateCamera();
  vp.width = W / s; vp.height = H / s;
  const lay = document.createElement('canvas'); lay.width = W; lay.height = H;
  try { vp.drawOverlay(lay.getContext('2d'), W / s, H / s, s); } finally {
    vp.options.showAxes = showAxes; vp.options.showScaleBar = showScaleBar;
    vp.width = prev.w; vp.height = prev.h; vp.updateCamera();
  }
  return lay;
}

/**
 * Ray-traces the view of `app` at W×H (status-bar progress with Cancel). Resolves to {canvas, seconds, samples,
 * omitted}; rejects with code 'cancelled' when cancelled.
 */
export async function rayTraceView(app, { width, height, samples = 16, transparent = false, label = 'image' }) {
  const vp = app.viewport;
  const W = Math.max(1, Math.min(16384, Math.round(width))), H = Math.max(1, Math.min(16384, Math.round(height)));
  const { params, omitted } = rayTraceParams(vp, { width: W, height: H, samples, transparent });
  // Drawn now: by the time the picture is ready the view may have turned or show another document.
  const overlay = overlayCanvas(vp, W, H);
  const t0 = performance.now();
  const r = await requestWithProgress('render.rayTrace', params, { label: `Ray tracing ${label} (${W}×${H})…`, app });
  const bin = atob(r.rgbaB64);
  const px = new Uint8ClampedArray(bin.length);
  for (let i = 0; i < bin.length; i++) px[i] = bin.charCodeAt(i);
  const canvas = document.createElement('canvas');
  canvas.width = r.width; canvas.height = r.height;
  const g = canvas.getContext('2d', { willReadFrequently: true });
  g.putImageData(new ImageData(px, r.width, r.height), 0, 0);
  g.drawImage(overlay, 0, 0, r.width, r.height);
  return { canvas, seconds: (performance.now() - t0) / 1000, engineSeconds: r.seconds, samples: r.samples, primitives: r.primitives, omitted };
}
