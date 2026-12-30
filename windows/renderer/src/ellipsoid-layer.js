// Thermal ellipsoids (view option `ellipsoids`: probability in %, 0 = off; Inspector ▸ Crystal Sites, console `ellipsoids`).
// The atoms of the view are one InstancedMesh of unit spheres; here their instance matrices take the principal axes of the
// displacement tensor instead of one radius, so shadows, occlusion, assembly copies, the ray tracer and pictures follow.
// An atom comes with `u` (Å²; 1 value isotropic, 6 anisotropic) and `axes` (three principal axes, each as long as the r.m.s.
// displacement along it; null: the tensor is not positive definite). Hydrogens and atoms without data are small spheres.

const FIXED = 0.1;   // Å: hydrogens and atoms without a drawable displacement

/** Probability that a three-dimensional normal displacement stays within `c` standard deviations (χ², 3 degrees of freedom). */
function within(c) {
  // ∫₀ᶜ √(2/π) t² e^(−t²/2) dt, Simpson.
  const n = 200, d = c / n, f = (t) => t * t * Math.exp(-t * t / 2);
  let s = f(c);
  for (let i = 1; i < n; i++) s += (i % 2 ? 4 : 2) * f(i * d);
  return Math.sqrt(2 / Math.PI) * s * d / 3;
}
/** Semi-axis of the ellipsoid that holds `percent` % of the displacement, in r.m.s. displacements (50 % → 1.5382). */
export function ellipsoidScale(percent) {
  const p = Math.min(99, Math.max(1, percent)) / 100;
  let lo = 0, hi = 5;
  for (let i = 0; i < 50; i++) { const c = (lo + hi) / 2; if (within(c) < p) lo = c; else hi = c; }
  return (lo + hi) / 2;
}

/** 'fixed' | 'npd' | 'sphere' | 'ellipsoid' */
export function siteShape(a) {
  if (!a.u) return 'fixed';
  if (a.u.length === 6 ? !a.axes : !(a.u[0] > 0)) return 'npd';
  if (a.z === 1) return 'fixed';
  return a.u.length === 6 ? 'ellipsoid' : 'sphere';
}

// The three principal ellipses as dark lines, about two pixels wide; only on instances with unequal axes.
function patch(shader) {
  shader.vertexShader = shader.vertexShader.replace('void main() {', 'varying vec3 vEll;\nvarying float vEllOn;\nvoid main() {')
    .replace('#include <begin_vertex>', `#include <begin_vertex>
      vEll = position;
      vec3 ell = vec3( length( instanceMatrix[0] ), length( instanceMatrix[1] ), length( instanceMatrix[2] ) );
      vEllOn = distance( ell, ell.yzx ) > 1e-5 ? 1.0 : 0.0;`);
  shader.fragmentShader = shader.fragmentShader.replace('void main() {', 'varying vec3 vEll;\nvarying float vEllOn;\nvoid main() {')
    .replace('#include <color_fragment>', `#include <color_fragment>
      vec3 ellP = normalize( vEll ), ellW = fwidth( ellP );
      vec3 ellD = smoothstep( ellW * 0.5 + 0.012, ellW * 1.5 + 0.012, abs( ellP ) );
      // A few pixels across, an atom would be all lines.
      float ellFar = 1.0 - smoothstep( 0.1, 0.3, max( ellW.x, max( ellW.y, ellW.z ) ) );
      diffuseColor.rgb *= 1.0 - 0.75 * vEllOn * ellFar * ( 1.0 - min( ellD.x, min( ellD.y, ellD.z ) ) );`);
}

export class EllipsoidLayer {
  constructor(vp) {
    this.vp = vp;
    this.twins = new Map();   // view material -> its copy with the lines
    (vp.overlayDrawers ||= []).push((ctx) => this.drawLabels(ctx));
  }

  /** Drawn in ball and stick only, and only when the structure has displacements. */
  active() {
    const o = this.vp.options;
    return o.ellipsoids > 0 && o.style === 'ballAndStick' && !!this.vp.molecule?.atoms.some((a) => a.u);
  }

  /** Viewport.rebuild: the radius of each atom (the longest semi-axis), and the columns of the ellipsoids. */
  radii() {
    this.columns = null;
    if (!this.active()) return null;
    const scale = ellipsoidScale(this.vp.options.ellipsoids);
    this.columns = new Map();
    return this.vp.molecule.atoms.map((a, i) => {
      const shape = siteShape(a);
      if (shape === 'sphere') return Math.sqrt(a.u[0]) * scale;
      if (shape !== 'ellipsoid') return FIXED;
      const m = a.axes.map((x) => x * scale), [x, y, z, p, q, r, s, t, u] = m;
      if (x * (q * u - r * t) - y * (p * u - r * s) + z * (p * t - q * s) < 0) for (const k of [6, 7, 8]) m[k] = -m[k];   // no mirror image: faces would turn inside out
      this.columns.set(i, m);
      return Math.max(Math.hypot(x, y, z), Math.hypot(p, q, r), Math.hypot(s, t, u));
    });
  }

  /** Viewport.updateMatrices, after the spheres were written. */
  write(A, instances) {
    if (!this.columns) return;
    for (let k = 0; k < instances.length; k++) {
      const m = this.columns.get(instances[k]);
      if (m) for (let c = 0; c < 3; c++) for (let j = 0; j < 3; j++) A[16 * k + 4 * c + j] = m[3 * c + j];
    }
  }

  /** The view material with the ellipse lines, kept in step with it (as impostors.js). */
  material(base) {
    let m = this.twins.get(base);
    if (!m) { m = base.clone(); m.customProgramCacheKey = () => 'vibeview-ellipsoid'; this.twins.set(base, m); }
    if (m.userData.baseVersion !== base.version) { m.copy(base); m.onBeforeCompile = patch; m.userData = { baseVersion: base.version }; m.needsUpdate = true; }
    return m;
  }
  apply(mesh, base) {
    mesh.material = this.material(base);
    mesh.onBeforeRender = () => { this.material(base); };   // the look can change without a rebuild
  }

  /** "NPD" on atoms whose tensor is not positive definite. */
  drawLabels(ctx) {
    if (!this.active()) return;
    const vp = this.vp;
    ctx.font = '700 11px "Segoe UI", system-ui, sans-serif'; ctx.textAlign = 'center'; ctx.textBaseline = 'middle';
    vp.molecule.atoms.forEach((a, i) => {
      if (siteShape(a) !== 'npd' || !vp.atomVisible(i)) return;
      const p = vp.project(vp.positions[i]);
      if (p.z >= 1) return;
      ctx.fillStyle = '#b3261e'; ctx.beginPath(); ctx.roundRect(p.x - 15, p.y - 24, 30, 15, 4); ctx.fill();
      ctx.fillStyle = '#ffffff'; ctx.fillText('NPD', p.x, p.y - 16);
    });
  }
}
