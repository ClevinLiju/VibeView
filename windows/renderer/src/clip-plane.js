// Clipping plane of the 3D view (Display ▸ Clipping plane, console `clip`): everything on one side of a plane is cut away, so
// that the inside of a surface, a pocket or a packed crystal can be seen. The plane faces the viewer (and turns with the view)
// or stands across X, Y or Z, at a distance from the middle of the structure.
//
// The materials of the scene get the plane (three.js local clipping, which the shadows follow too); the sphere impostors test
// the point of the sphere they draw (impostors.js). Cut atoms and bonds are closed with flat caps, worked out exactly from
// the spheres and cylinders; ribbons, surfaces and layers stay open. Picking, labels and pictures follow, and the ray tracer
// gets the same plane (raytrace.js). While it is off, nothing here runs.
import * as THREE from 'three';

const AXES = { x: [1, 0, 0], y: [0, 1, 0], z: [0, 0, 1] };
/** The caps of atoms lie this much (Å) over those of the bonds that end in them, so that the two don't flicker. */
export const LIFT = 0.003;

/**
 * Caps for the spheres and cylinders that the plane a·p = c cuts (`a` a unit vector towards the side cut away).
 * spheres, cylinders: {matrices: Float32Array (16 per instance, column major), colors: Float32Array (3 per instance) | null, count};
 * a sphere is the unit sphere under its matrix (also an ellipsoid with orthogonal axes), a cylinder has radius 1 and height 1 along y.
 * Returns {positions, colors, indices}, triangles counter-clockwise seen from the side cut away.
 */
export function planeCaps(spheres, cylinders, a, c) {
  const P = [], C = [], I = [];
  const cross = (u, v) => [u[1] * v[2] - u[2] * v[1], u[2] * v[0] - u[0] * v[2], u[0] * v[1] - u[1] * v[0]];
  const dot = (u, v) => u[0] * v[0] + u[1] * v[1] + u[2] * v[2];
  const unit = (u) => { const l = Math.hypot(...u); return [u[0] / l, u[1] / l, u[2] / l]; };
  const E1 = unit(cross(Math.abs(a[1]) < 0.9 ? [0, 1, 0] : [1, 0, 0], a)), E2 = cross(a, E1);
  const colour = (src, k) => (src.colors ? [src.colors[3 * k], src.colors[3 * k + 1], src.colors[3 * k + 2]] : [1, 1, 1]);
  // Where cut atoms overlap, their circles meet on the line that belongs to both (the radical line), as their surfaces do:
  // each circle is a polygon, trimmed by the lines to its neighbours.
  const S = spheres?.matrices, SEG = 64, discs = [];
  // A thermal ellipsoid: in the frame of the unit sphere its section is a circle around −d/h·n, which the matrix brings back.
  // shortcut: where ellipsoids overlap, their caps are not trimmed and may flicker; trim along the conic they share if it shows.
  const ellipse = (k, q, d) => {
    const m = (v) => [0, 1, 2].map((i) => S[16 * k + i] * v[0] + S[16 * k + 4 + i] * v[1] + S[16 * k + 8 + i] * v[2]);
    const w = [0, 4, 8].map((i) => S[16 * k + i] * a[0] + S[16 * k + i + 1] * a[1] + S[16 * k + i + 2] * a[2]), h = Math.hypot(...w);   // h: its reach along a
    if (Math.abs(d) >= h) return;
    const n = unit(w), b = unit(cross(Math.abs(n[1]) < 0.9 ? [0, 1, 0] : [1, 0, 0], n)), rho = Math.sqrt(1 - (d * d) / (h * h));
    const mid = m(n), U = m(b), V = m(cross(n, b)), col = colour(spheres, k), base = P.length / 3;
    for (let s = 0; s < SEG; s++) {
      const t = (2 * Math.PI * s) / SEG, x = rho * Math.cos(t), y = rho * Math.sin(t);
      P.push(...[0, 1, 2].map((i) => q[i] - (d / h) * mid[i] + x * U[i] + y * V[i] + LIFT * a[i])); C.push(...col);
      if (s > 1) I.push(base, base + s - 1, base + s);
    }
  };
  for (let k = 0; k < (spheres?.count || 0); k++) {
    const o = 16 * k, r = Math.hypot(S[o], S[o + 1], S[o + 2]), q = [S[o + 12], S[o + 13], S[o + 14]], d = dot(a, q) - c;
    if (Math.abs(Math.hypot(S[o + 4], S[o + 5], S[o + 6]) - r) + Math.abs(Math.hypot(S[o + 8], S[o + 9], S[o + 10]) - r) > 1e-5 * r) { ellipse(k, q, d); continue; }
    if (r > 0 && Math.abs(d) < r) discs.push({ x: dot(q, E1), y: dot(q, E2), r: Math.sqrt(r * r - d * d), k });
  }
  discs.sort((p, q) => p.x - q.x);
  const most = discs.reduce((m, p) => Math.max(m, p.r), 0);
  discs.forEach((p, i) => {
    let poly = Array.from({ length: SEG }, (_, s) => { const t = (2 * Math.PI * s) / SEG; return [p.x + p.r * Math.cos(t), p.y + p.r * Math.sin(t)]; });
    const trim = (q) => {
      if (Math.hypot(q.x - p.x, q.y - p.y) >= p.r + q.r) return;
      const nx = 2 * (q.x - p.x), ny = 2 * (q.y - p.y), e = q.x * q.x + q.y * q.y - q.r * q.r - p.x * p.x - p.y * p.y + p.r * p.r, out = [];
      for (let s = 0; s < poly.length; s++) {
        const u = poly[s], v = poly[(s + 1) % poly.length], du = nx * u[0] + ny * u[1] - e, dv = nx * v[0] + ny * v[1] - e;
        if (du <= 0) out.push(u);
        if ((du < 0 && dv > 0) || (du > 0 && dv < 0)) { const t = du / (du - dv); out.push([u[0] + t * (v[0] - u[0]), u[1] + t * (v[1] - u[1])]); }
      }
      poly = out;
    };
    for (let j = i - 1; j >= 0 && p.x - discs[j].x < p.r + most; j--) trim(discs[j]);
    for (let j = i + 1; j < discs.length && discs[j].x - p.x < p.r + most; j++) trim(discs[j]);
    if (poly.length < 3) return;
    const col = colour(spheres, p.k), base = P.length / 3;
    for (const [x, y] of poly) { P.push(...[0, 1, 2].map((n) => x * E1[n] + y * E2[n] + (c + LIFT) * a[n])); C.push(...col); }
    for (let s = 2; s < poly.length; s++) I.push(base, base + s - 1, base + s);
  });
  const B = cylinders?.matrices, STEPS = 12;
  for (let k = 0; k < (cylinders?.count || 0); k++) {
    const o = 16 * k, r = Math.hypot(B[o], B[o + 1], B[o + 2]), L = Math.hypot(B[o + 4], B[o + 5], B[o + 6]);
    if (!(r > 0) || !(L > 0)) continue;
    const u = [B[o + 4] / L, B[o + 5] / L, B[o + 6] / L];
    const A = [0, 1, 2].map((i) => B[o + 12 + i] - (u[i] * L) / 2), h = dot(a, A) - c;
    // A point of the section: O + w·f2 + v·f1, with O the foot of A on the plane and f2 across the axis.
    let f2 = cross(a, u);
    f2 = Math.hypot(...f2) > 1e-6 ? unit(f2) : E1;
    const f1 = cross(a, f2), f3 = cross(u, f2);
    // Along v the height on the axis (t) and the depth across it (s) change linearly: 0 ≤ t ≤ L and s² + w² ≤ r².
    const t0 = -h * dot(a, u), t1 = dot(f1, u), s0 = -h * dot(a, f3), s1 = dot(f1, f3);
    let lo = -Infinity, hi = Infinity;
    if (Math.abs(t1) > 1e-9) { const p = -t0 / t1, q = (L - t0) / t1; lo = Math.min(p, q); hi = Math.max(p, q); } else if (t0 < 0 || t0 > L) continue;
    let near = Math.abs(s0);   // the smallest depth the section reaches
    if (Math.abs(s1) > 1e-9) { const v = Math.min(hi, Math.max(lo, -s0 / s1)); near = Math.abs(s0 + v * s1); }
    if (near >= r) continue;
    const wide = Math.sqrt(r * r - near * near), col = colour(cylinders, k), base = P.length / 3;
    for (let i = 0; i <= STEPS; i++) {
      const w = wide * Math.sin(Math.PI * (i / STEPS - 0.5)), depth = Math.sqrt(Math.max(0, r * r - w * w));
      let x = lo, y = hi;
      if (Math.abs(s1) > 1e-9) { const p = (-depth - s0) / s1, q = (depth - s0) / s1; x = Math.max(x, Math.min(p, q)); y = Math.min(y, Math.max(p, q)); }
      if (y < x) x = y = (x + y) / 2;
      for (const v of [x, y]) { P.push(...[0, 1, 2].map((n) => A[n] - h * a[n] + w * f2[n] + v * f1[n])); C.push(...col); }
      if (i) { const n = base + 2 * i; I.push(n - 2, n, n + 1, n - 2, n + 1, n - 1); }
    }
  }
  return { positions: Float32Array.from(P), colors: Float32Array.from(C), indices: Uint32Array.from(I) };
}

export class ClipPlane {
  constructor(vp) {
    this.vp = vp;
    this.on = false; this.axis = 'view'; this.position = 0; this.flip = false;
    this.plane = new THREE.Plane();          // keeps distance ≥ 0
    this.auxPlane = new THREE.Plane();       // for the occlusion and depth passes: spares the caps
    this.planes = [this.plane]; this.auxPlanes = [this.auxPlane];
    this.group = new THREE.Group(); this.group.name = 'vibeview.clip';
    vp.scene.add(this.group);
    this.opened = new Map();                 // one-sided materials drawn from both sides meanwhile
    this.middle = new THREE.Vector3(); this.reach = 1; this.of = null;
  }

  get state() { return { on: this.on, axis: this.axis, position: this.position, flip: this.flip }; }
  set(patch) {
    for (const k of ['on', 'axis', 'position', 'flip']) if (patch[k] !== undefined && patch[k] !== null) this[k] = patch[k];
    this.measure();
    this.position = Math.max(-this.reach, Math.min(this.reach, this.position));
    this.vp.renderer.localClippingEnabled = this.on;
    if (!this.on) {
      this.removeCaps();
      for (const [m, side] of this.opened) { m.side = side; m.needsUpdate = true; }
      this.opened.clear();
    }
    this.vp.applyLook();
    this.vp.emit('clip', this.state);
  }

  /** The middle of the structure and how far it reaches: the atoms as they were built, so that a vibration doesn't move the plane. */
  measure() {
    const vp = this.vp;
    if (this.of === vp.molecule) return;
    this.of = vp.molecule;
    const box = new THREE.Box3().setFromPoints(vp.positions);
    if (box.isEmpty()) { this.middle.set(0, 0, 0); this.reach = 1; return; }
    box.getCenter(this.middle);
    this.reach = Math.ceil(vp.positions.reduce((m, p) => Math.max(m, p.distanceTo(this.middle)), 0) + 3);
  }

  update() {
    this.measure();
    const a = this.axis === 'view' ? new THREE.Vector3(0, 0, 1).applyQuaternion(this.vp.orientation) : new THREE.Vector3(...AXES[this.axis]);
    const c = a.dot(this.middle) + this.position, s = this.flip ? 1 : -1;
    this.plane.normal.copy(a).multiplyScalar(s); this.plane.constant = -s * c;
    this.auxPlane.copy(this.plane); this.auxPlane.constant += 0.05;
  }

  /** Before a frame: the plane where the view has it now, on every material, and the caps. */
  prepare() {
    if (!this.on) return;
    const vp = this.vp;
    this.update();
    vp.scene.traverse((o) => {
      if (!o.material || o.parent === this.group) return;
      for (const m of Array.isArray(o.material) ? o.material : [o.material]) {
        m.clippingPlanes = this.planes; m.clipShadows = true;
        // Ribbons and surfaces are drawn from outside only: cut open, their inside shows.
        if (o.isMesh && !o.isInstancedMesh && m.side === THREE.FrontSide) { this.opened.set(m, m.side); m.side = THREE.DoubleSide; m.needsUpdate = true; }
      }
    });
    for (const m of [...vp.aoPasses.map((p) => p.normalMaterial), vp.lookFx.depthPass.material]) {
      m.clippingPlanes = this.auxPlanes;
      if (m.side !== THREE.DoubleSide) { this.opened.set(m, m.side); m.side = THREE.DoubleSide; m.needsUpdate = true; }
    }
    this.buildCaps();
  }

  buildCaps() {
    const vp = this.vp, n = this.plane.normal, key = [vp.atomMesh?.uuid, vp.atomMesh?.count, vp.positionsVersion, n.x, n.y, n.z, this.plane.constant, vp.material.version].join();
    if (key === this.key) return;
    this.removeCaps(); this.key = key;
    const of = (m) => (m && m.visible ? { matrices: m.instanceMatrix.array, colors: m.instanceColor?.array || null, count: m.count } : null);
    // Thermal ellipsoids stay open: their matrices are not those of spheres.
    const g = planeCaps(vp.ellipsoids.columns ? null : of(vp.atomMesh), of(vp.bondMesh), [-n.x, -n.y, -n.z], this.plane.constant);
    if (!g.indices.length) return;
    const geo = new THREE.BufferGeometry(), normals = new Float32Array(g.positions.length);
    for (let i = 0; i < normals.length; i += 3) { normals[i] = -n.x; normals[i + 1] = -n.y; normals[i + 2] = -n.z; }
    geo.setAttribute('position', new THREE.BufferAttribute(g.positions, 3));
    geo.setAttribute('normal', new THREE.BufferAttribute(normals, 3));
    geo.setAttribute('color', new THREE.BufferAttribute(g.colors, 3));
    geo.setIndex(new THREE.BufferAttribute(g.indices, 1));
    this.group.add(new THREE.Mesh(geo, vp.options.material === 'flat' ? this.flat ||= new THREE.MeshBasicMaterial({ vertexColors: true })
      : this.lit ||= new THREE.MeshStandardMaterial({ vertexColors: true, roughness: 0.85 })));
  }
  removeCaps() { for (const m of [...this.group.children]) { this.group.remove(m); m.geometry.dispose(); } this.key = null; }

  /** Whether a point is cut away. */
  cuts(p) { return this.on && this.plane.distanceToPoint(p) < 0; }
  /** Moves the start of a picking ray to the plane when it starts on the side cut away; returns how far along it things still count. */
  trim(ray) {
    if (!this.on) return Infinity;
    this.update();
    const d = this.plane.distanceToPoint(ray.origin), slope = this.plane.normal.dot(ray.direction);
    if (d < 0) { if (slope <= 1e-9) return -1; ray.origin.addScaledVector(ray.direction, -d / slope); return Infinity; }
    return slope < -1e-9 ? -d / slope : Infinity;
  }
}

/** Display popover section, the console's `clip`, and the plane of each document (it doesn't carry over to other files). */
export function installClipPlane(app) {
  const vp = app.viewport, clip = vp.clip;
  app.on('clip-command', (v) => clip.set({ on: v.on ?? true, axis: v.axis, position: v.position, ...(v.flip ? { flip: !clip.flip } : {}) }));
  let shown = null;
  app.on('doc', (d) => {
    if (d === shown) return;
    if (shown) shown.clip = clip.state;
    shown = d;
    if (clip.on || d?.clip) clip.set(d?.clip || { on: false, axis: 'view', position: 0, flip: false });
  });
}
