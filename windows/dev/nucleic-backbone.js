// Regenerates the sugar–phosphate table of B-DNA in Sources/MolBuild/NucleicAcid.swift: node dev/nucleic-backbone.js
//
// One nucleotide of a regular helix is fitted by least squares to standard geometry: bond lengths and angles of Gelbin et al. (J. Am. Chem.
// Soc. 1996, 118, 519) and Parkinson et al. (Acta Cryst. D 1996, 52, 57), the sugar pucker (pseudorotation, Altona & Sundaralingam 1972) and,
// loosely, the mean backbone torsions of crystal structures (Schneider et al., Biopolymers 1997, 42, 113). It must join onto
// its own copy one step (twist, rise) up the helix. The base lies in the standard reference frame (Olson et al., J. Mol. Biol. 2001, 313, 229),
// displaced along x and inclined about x. Twist and rise are the fibre values; no coordinates of a published model are used.
'use strict';
const D = 180 / Math.PI;
const sub = (a, b) => [a[0] - b[0], a[1] - b[1], a[2] - b[2]], add = (a, b) => [a[0] + b[0], a[1] + b[1], a[2] + b[2]], mul = (a, s) => a.map((x) => x * s);
const dot = (a, b) => a[0] * b[0] + a[1] * b[1] + a[2] * b[2], cross = (a, b) => [a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0]];
const len = (a) => Math.sqrt(dot(a, a)), unit = (a) => mul(a, 1 / len(a));
const angle = (a, b, c) => { const u = unit(sub(a, b)), v = unit(sub(c, b)); return Math.acos(Math.max(-1, Math.min(1, dot(u, v)))) * D; };
const torsion = (a, b, c, d) => { const p = sub(b, a), q = sub(c, b), r = sub(d, c), m = cross(p, q), n = cross(q, r); return Math.atan2(dot(cross(m, n), q) / len(q), dot(m, n)) * D; };
const wrap = (x) => ((x % 360) + 540) % 360 - 180;
/** Atom at `dist` from a, angle to b, torsion to c. */
function place(a, b, c, dist, ang, tor) {
  const bc = unit(sub(a, b)), n = unit(cross(sub(b, c), bc)), m = cross(n, bc), t = ang / D, p = tor / D;
  return add(a, add(mul(bc, -dist * Math.cos(t)), add(mul(m, dist * Math.sin(t) * Math.cos(p)), mul(n, dist * Math.sin(t) * Math.sin(p)))));
}
const NAMES = ['P', 'OP1', 'OP2', "O5'", "C5'", "C4'", "O4'", "C3'", "O3'", "C2'"];
const FORMS = {
  'B-DNA': { twist: 36, rise: 3.38, P: 160, vm: 38, dx: [0, 0.7], incl: [0, 5], t: { a: -62, b: 176, g: 48, d: 138, e: -176, z: -95, x: -102 } },
};
// N1/N9, C1' and C2/C4 of a base in the reference frame (the mean of the four).
const N = [-1.287, 4.523, 0], C1 = [-2.479, 5.375, 0], C2 = [-1.47, 3.15, 0];

function solve(f) {
  const nu = (j) => f.vm * Math.cos((f.P + 144 * (j - 2)) / D);
  const inFrame = (p, dx, incl) => { const c = Math.cos(incl / D), s = Math.sin(incl / D); return [p[0] + dx, c * p[1] - s * p[2], s * p[1] + c * p[2]]; };
  const step = (p, k) => { const c = Math.cos(k * f.twist / D), s = Math.sin(k * f.twist / D); return [c * p[0] - s * p[1], s * p[0] + c * p[1], p[2] + k * f.rise]; };
  const count = NAMES.length;
  const residuals = (v) => {
    const a = {}; NAMES.slice(0, count).forEach((n, i) => { a[n] = v.slice(3 * i, 3 * i + 3); });
    const [dx, incl] = v.slice(3 * count);
    a.N = inFrame(N, dx, incl); a["C1'"] = inFrame(C1, dx, incl); a.C2 = inFrame(C2, dx, incl);
    a.O3p = step(a["O3'"], -1); a.Pn = step(a.P, 1); a.O5n = step(a["O5'"], 1);
    const r = [];
    const B = (s, d) => { const [x, y] = s.split(' '); r.push((len(sub(a[x], a[y])) - d) / 0.01); };
    const A = (s, d) => { const [x, y, z] = s.split(' '); r.push((angle(a[x], a[y], a[z]) - d) / 1.2); };
    const T = (s, d, w) => { const [x, y, z, q] = s.split(' '); r.push(wrap(torsion(a[x], a[y], a[z], a[q]) - d) / w); };
    B('P OP1', 1.485); B('P OP2', 1.485); B("P O5'", 1.593); B("O5' C5'", 1.435); B("C5' C4'", 1.510); B("C4' C3'", 1.524); B("C3' C2'", 1.524); B("C2' C1'", 1.525);
    B("C1' O4'", 1.415); B("O4' C4'", 1.449); B("C3' O3'", 1.425); B('O3p P', 1.607);
    A('OP1 P OP2', 119.6); A("OP1 P O5'", 109); A("OP2 P O5'", 108); A("O3p P O5'", 104); A('O3p P OP1', 107.5); A('O3p P OP2', 108); A("P O5' C5'", 120.9); A("O5' C5' C4'", 110.5);
    A("C5' C4' C3'", 115.3); A("C5' C4' O4'", 109.3); A("C4' C3' O3'", 110.5); A("C2' C3' O3'", 111.5); A("C3' O3' Pn", 119.7); A("C1' O4' C4'", 109.8); A("O4' C4' C3'", 105.5);
    A("C4' C3' C2'", 102.9); A("C3' C2' C1'", 102); A("C2' C1' O4'", 106); A("N C1' C2'", 113.7); A("N C1' O4'", 108.2);
    T("C4' O4' C1' C2'", nu(0), 2); T("O4' C1' C2' C3'", nu(1), 2); T("C1' C2' C3' C4'", nu(2), 2); T("C2' C3' C4' O4'", nu(3), 2); T("C3' C4' O4' C1'", nu(4), 2);
    T("O3p P O5' C5'", f.t.a, 12); T("P O5' C5' C4'", f.t.b, 12); T("O5' C5' C4' C3'", f.t.g, 8); T("C5' C4' C3' O3'", f.t.d, 8); T("C4' C3' O3' Pn", f.t.e, 12);
    T("C3' O3' Pn O5n", f.t.z, 12); T("O4' C1' N C2", f.t.x, 12);
    r.push((dx - f.dx[0]) / f.dx[1], (incl - f.incl[0]) / f.incl[1]);
    return r;
  };
  const start = () => {
    const [dx, incl] = [f.dx[0], f.incl[0]], n = inFrame(N, dx, incl), c1 = inFrame(C1, dx, incl), c2 = inFrame(C2, dx, incl), a = {};
    a["O4'"] = place(c1, n, c2, 1.415, 108, f.t.x);
    a["C2'"] = place(c1, a["O4'"], n, 1.525, 106, 120);
    a["C4'"] = place(a["O4'"], c1, a["C2'"], 1.449, 110, nu(0));
    a["C3'"] = place(a["C2'"], c1, a["O4'"], 1.524, 102, nu(1));
    a["C5'"] = place(a["C4'"], a["C3'"], a["C2'"], 1.51, 115, nu(3) - 118);
    a["O3'"] = place(a["C3'"], a["C4'"], a["C5'"], 1.425, 110, f.t.d);
    a["O5'"] = place(a["C5'"], a["C4'"], a["C3'"], 1.435, 110, f.t.g);
    a.P = place(a["O5'"], a["C5'"], a["C4'"], 1.593, 120, f.t.b);
    a.OP1 = place(a.P, a["O5'"], a["C5'"], 1.485, 109, f.t.a + 115); a.OP2 = place(a.P, a["O5'"], a["C5'"], 1.485, 108, f.t.a - 116);   // OP2 is pro-R, on the major groove's side
    return [...NAMES.slice(0, count).flatMap((k) => a[k]), dx, incl];
  };
  // Levenberg–Marquardt with a numerical Jacobian.
  let v = start(), r = residuals(v), cost = r.reduce((s, x) => s + x * x, 0), lambda = 1;
  for (let it = 0; it < 400 && lambda < 1e12; it++) {
    const J = v.map((x, k) => { const w = v.slice(); w[k] += 1e-6; const q = residuals(w); return q.map((y, i) => (y - r[i]) / 1e-6); });
    const n = v.length, M = J.map((a) => J.map((b) => a.reduce((s, x, i) => s + x * b[i], 0))), g = J.map((a) => -a.reduce((s, x, i) => s + x * r[i], 0));
    const m = M.map((row, i) => [...row.map((x, j) => (i === j ? x * (1 + lambda) + 1e-9 : x)), g[i]]);
    for (let i = 0; i < n; i++) { let p = i; for (let k = i; k < n; k++) if (Math.abs(m[k][i]) > Math.abs(m[p][i])) p = k; [m[i], m[p]] = [m[p], m[i]]; for (let k = i + 1; k < n; k++) { const q = m[k][i] / m[i][i]; for (let j = i; j <= n; j++) m[k][j] -= q * m[i][j]; } }
    const d = new Array(n); for (let i = n - 1; i >= 0; i--) { d[i] = m[i][n]; for (let j = i + 1; j < n; j++) d[i] -= m[i][j] * d[j]; d[i] /= m[i][i]; }
    const w = v.map((x, i) => x + d[i]), q = residuals(w), c = q.reduce((s, x) => s + x * x, 0);
    if (c < cost) { const gain = cost - c; v = w; r = q; cost = c; lambda /= 5; if (gain < 1e-10) break; } else lambda *= 4;
  }
  const a = {}; NAMES.slice(0, count).forEach((n, i) => { a[n] = v.slice(3 * i, 3 * i + 3); });
  const [dx, incl] = v.slice(3 * count);
  a["C1'"] = inFrame(C1, dx, incl); a.N = inFrame(N, dx, incl); a.C2 = inFrame(C2, dx, incl);
  return { a, dx, incl, cost, step };
}

for (const [name, f] of Object.entries(FORMS)) {
  const { a, dx, incl, cost, step } = solve(f);
  const O3p = step(a["O3'"], -1), Pn = step(a.P, 1), O5n = step(a["O5'"], 1), T = (...x) => torsion(...x).toFixed(1);
  console.log(`\n${name}: cost ${cost.toFixed(1)}, x-displacement ${dx.toFixed(2)}, inclination ${incl.toFixed(1)}`);
  console.log(`  α ${T(O3p, a.P, a["O5'"], a["C5'"])} β ${T(a.P, a["O5'"], a["C5'"], a["C4'"])} γ ${T(a["O5'"], a["C5'"], a["C4'"], a["C3'"])} δ ${T(a["C5'"], a["C4'"], a["C3'"], a["O3'"])} ε ${T(a["C4'"], a["C3'"], a["O3'"], Pn)} ζ ${T(a["C3'"], a["O3'"], Pn, O5n)} χ ${T(a["O4'"], a["C1'"], a.N, a.C2)}`);
  // The base and O5' side of the sugar (β): N and C5' on one side of the ring, O3' on the other.
  const c = mul([a["C1'"], a["C2'"], a["C3'"], a["C4'"], a["O4'"]].reduce(add), 0.2), n = cross(sub(a["C1'"], c), sub(a["C3'"], c)), side = (p, q) => Math.sign(dot(sub(p, q), n));
  console.log(`  radius of P ${Math.hypot(a.P[0], a.P[1]).toFixed(2)}, P–P ${len(sub(a.P, Pn)).toFixed(2)}, O3'–P ${len(sub(O3p, a.P)).toFixed(3)}, sides N ${side(a.N, a["C1'"])} C5' ${side(a["C5'"], a["C4'"])} O3' ${side(a["O3'"], a["C3'"])}`);
  // Back in the base's own frame, as the engine wants them.
  const back = (p) => { const co = Math.cos(incl / D), s = Math.sin(incl / D), x = p[0] - dx; return [x, co * p[1] + s * p[2], -s * p[1] + co * p[2]]; };
  for (const k of [...NAMES, "C1'"]) if (a[k]) console.log(`  ("${k}", ${back(a[k]).map((x) => x.toFixed(3)).join(', ')}),`);
}
