// Checks of the thermal ellipsoids (renderer/src/ellipsoid-layer.js) against tabulated chi-square values and plain geometry.
// Run from windows/: node dev/ellipsoid-test.mjs
import { ellipsoidScale, siteShape, EllipsoidLayer } from '../renderer/src/ellipsoid-layer.js';
import { planeCaps } from '../renderer/src/clip-plane.js';

let failed = 0;
const check = (name, ok, text = '') => { if (!ok) failed++; console.log(`${ok ? 'ok  ' : 'FAIL'} ${name}${ok ? '' : `: ${text}`}`); };

// Square roots of the chi-square quantiles for 3 degrees of freedom: 1.4237, 2.3660, 6.2514, 11.3449 (statistical tables).
for (const [p, q] of [[30, 1.4237], [50, 2.3660], [90, 6.2514], [99, 11.3449]]) check(`${p} %`, Math.abs(ellipsoidScale(p) - Math.sqrt(q)) < 2e-4, ellipsoidScale(p));

const U = [0.04, 0.01, 0.01, 0, 0, 0];
const atoms = [
  { z: 6, u: U, axes: [0.2, 0, 0, 0, 0.1, 0, 0, 0, -0.1] },   // a left-handed triple
  { z: 8, u: [0.04] }, { z: 1, u: [0.05] }, { z: 6 }, { z: 6, u: [0.01, 0.01, 0.01, 0.02, 0, 0], axes: null }, { z: 6, u: [-0.01] },
];
check('shapes', atoms.map(siteShape).join() === 'ellipsoid,sphere,fixed,fixed,npd,npd', atoms.map(siteShape).join());
const vp = { options: { ellipsoids: 50, style: 'ballAndStick' }, molecule: { atoms } };
const layer = new EllipsoidLayer(vp), r = layer.radii();
check('radii', [0.30764, 0.30764, 0.1, 0.1, 0.1, 0.1].every((x, i) => Math.abs(r[i] - x) < 1e-4), r.join());
const M = new Float32Array(32); layer.write(M, [1, 0]);
check('only the ellipsoid is written', M.slice(0, 16).every((x) => x === 0));
const [a, b, c] = [16, 20, 24].map((o) => [...M.slice(o, o + 3)]);
const det = a[0] * (b[1] * c[2] - b[2] * c[1]) - a[1] * (b[0] * c[2] - b[2] * c[0]) + a[2] * (b[0] * c[1] - b[1] * c[0]);
check('axes × 1.5382, right-handed', Math.abs(det - 1.53817 ** 3 * 0.002) < 1e-5, det);
vp.options.ellipsoids = 0; check('off', layer.radii() === null && layer.columns === null);

// Section of an ellipsoid with semi-axes 1, 2, 3 by a·p = d: area π·abc·(1 − d²/h²)/h with h² = a₁² + 4a₂² + 9a₃².
const n = [2 / 3, 1 / 3, 2 / 3], h = Math.sqrt(4 / 9 + 4 / 9 + 4), d = 0.7;
const caps = planeCaps({ matrices: new Float32Array([1, 0, 0, 0, 0, 2, 0, 0, 0, 0, 3, 0, 0, 0, 0, 1]), colors: null, count: 1 }, null, n, d);
const p = (i) => [0, 1, 2].map((k) => caps.positions[3 * i + k]);
let area = 0;
for (let t = 0; t < caps.indices.length; t += 3) {
  const [u, v, w] = [0, 1, 2].map((k) => p(caps.indices[t + k])), e = v.map((x, k) => x - u[k]), f = w.map((x, k) => x - u[k]);
  area += (n[0] * (e[1] * f[2] - e[2] * f[1]) + n[1] * (e[2] * f[0] - e[0] * f[2]) + n[2] * (e[0] * f[1] - e[1] * f[0])) / 2;
}
const want = Math.PI * 6 * (1 - (d * d) / (h * h)) / h;
check('clipped ellipsoid', Math.abs(area - want) < 0.01 * want, `${area} instead of ${want}`);
if (failed) process.exitCode = 1;
