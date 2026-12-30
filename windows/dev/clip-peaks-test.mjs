// Checks of the clipping caps and the peak labels (renderer/src/clip-plane.js, peak-labels.js) against plain geometry and
// curves with known tops. Run from windows/: node dev/clip-peaks-test.mjs
import { planeCaps } from '../renderer/src/clip-plane.js';
import { findPeaks } from '../renderer/src/peak-labels.js';

let failed = 0;
const check = (name, ok, text = '') => { if (!ok) failed++; console.log(`${ok ? 'ok  ' : 'FAIL'} ${name}${ok ? '' : `: ${text}`}`); };
const near = (a, b, tol) => Math.abs(a - b) <= tol;

/** Area of the caps along `a` (positive: counter-clockwise from the side cut away) and the largest distance from the plane. */
function measure(caps, a, c) {
  let area = 0, off = 0;
  const p = (i) => [0, 1, 2].map((k) => caps.positions[3 * i + k]);
  for (let t = 0; t < caps.indices.length; t += 3) {
    const [u, v, w] = [0, 1, 2].map((k) => p(caps.indices[t + k])), e = v.map((x, k) => x - u[k]), f = w.map((x, k) => x - u[k]);
    area += (a[0] * (e[1] * f[2] - e[2] * f[1]) + a[1] * (e[2] * f[0] - e[0] * f[2]) + a[2] * (e[0] * f[1] - e[1] * f[0])) / 2;
  }
  for (let i = 0; i < caps.positions.length / 3; i++) off = Math.max(off, Math.abs(p(i).reduce((s, x, k) => s + x * a[k], 0) - c));
  return { area, off };
}
const matrix = (sx, sy, sz, x = 0, y = 0, z = 0) => ({ matrices: new Float32Array([sx, 0, 0, 0, 0, sy, 0, 0, 0, 0, sz, 0, x, y, z, 1]), colors: null, count: 1 });

const ball = measure(planeCaps(matrix(1, 1, 1), null, [1, 0, 0], 0.6), [1, 0, 0], 0.6);
check('sphere cut at 0.6 r: circle of radius 0.8', near(ball.area, Math.PI * 0.64, 0.02) && ball.off < 0.004, JSON.stringify(ball));
// Two circles of radius 1, 1.2 apart: together 2π less the lens 2 acos(0.6) − 0.6 √(4 − 1.44), and neither covers the other.
const two = { matrices: new Float32Array([...matrix(1, 1, 1).matrices, ...matrix(1, 1, 1, 0, 1.2).matrices]), colors: null, count: 2 };
const pair = measure(planeCaps(two, null, [1, 0, 0], 0), [1, 0, 0], 0);
check('overlapping atoms share the cut', near(pair.area, 2 * Math.PI - (2 * Math.acos(0.6) - 0.6 * Math.sqrt(4 - 1.44)), 0.02), JSON.stringify(pair));
check('sphere beside the plane: no cap', planeCaps(matrix(1, 1, 1, 5), null, [1, 0, 0], 0).indices.length === 0);
const along = measure(planeCaps(null, matrix(0.3, 2, 0.3), [0, 0, 1], 0), [0, 0, 1], 0);
check('bond cut along its axis: a rectangle', near(along.area, 1.2, 0.02) && along.off < 1e-6, JSON.stringify(along));
const across = measure(planeCaps(null, matrix(0.3, 2, 0.3), [0, 1, 0], 0.4), [0, 1, 0], 0.4);
check('bond cut across: a circle', near(across.area, Math.PI * 0.09, 0.01) && across.off < 1e-6, JSON.stringify(across));
const s = Math.SQRT1_2, slant = measure(planeCaps(null, matrix(0.3, 4, 0.3), [0, s, s], 0), [0, s, s], 0);
check('bond cut at 45°: an ellipse', near(slant.area, Math.PI * 0.09 * Math.SQRT2, 0.015), JSON.stringify(slant));

const x = Array.from({ length: 401 }, (_, i) => i / 2), band = (h, m) => (v) => h * Math.exp(-((v - m) ** 2) / 20);
const curve = (...bands) => x.map((v) => bands.reduce((t, b) => t + b(v), 0));
const show = (l) => l.map((p) => p.text).join(' ');
const three = findPeaks({ x, y: curve(band(10, 50.2), band(4, 100), band(0.3, 150)) }, 5, (v) => v.toFixed(1));
check('bands above the threshold, tallest first', show(three) === '50.2 100.0', show(three));
const cd = findPeaks({ x, y: curve(band(5, 50), band(-8, 100)) }, 5, (v) => v.toFixed(0));
check('bands of both signs', show(cd) === '100 50', show(cd));
const percent = findPeaks({ x, y: curve(band(-60, 80)).map((v) => 100 + v), baseline: 100 }, 5, (v) => v.toFixed(0));
check('transmittance', show(percent) === '80', show(percent));
check('sticks without a curve', show(findPeaks({ sticks: [{ x: 1, height: 1 }, { x: 2, height: 100 }] }, 5, String)) === '2');
check('nothing in a flat curve', findPeaks({ x, y: x.map(() => 0) }, 5, String).length === 0);
if (failed) process.exitCode = 1;
