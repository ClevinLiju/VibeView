// Aromatic rings for the "Ring" and "Ring + dashes" aromatic styles (port of MolCore Rings.swift
// smallestSetOfSmallestRings and BondOrders.swift aromaticRings, and MolRender BondGeometry.aromaticRingCircles).
// Works on the viewport's molecule ({atoms: [{z, pos}], bonds: [{a, b, order}]}, order 1.5 = aromatic); no DOM, no
// three.js, so dev/look-settings-test.mjs checks it under Node.

/** How one aromatic bond is drawn: a single line under a ring circle, else one solid and one dashed line. */
export function aromaticBondLines(style, circled) {
  return style === 'circle' && circled ? [[0, false]] : [[-1, false], [1, true]];
}
/** Whether the aromatic style draws circles (macOS AromaticBondStyle.drawsCircles). */
export const drawsCircles = (style) => style === 'circle' || style === 'circleDashed';
export const bondKey = (a, b) => (a < b ? a * 1e7 + b : b * 1e7 + a);

/** Smallest set of smallest rings: each ring a cycle of atom indices in traversal order, smallest first. */
export function smallestRings(mol) {
  const n = mol.atoms.length;
  const edgeIndex = new Map(), edges = [];
  for (const b of mol.bonds) {
    const a = Math.min(b.a, b.b), c = Math.max(b.a, b.b);
    if (a === c || a < 0 || c >= n || edgeIndex.has(bondKey(a, c))) continue;
    edgeIndex.set(bondKey(a, c), edges.length); edges.push([a, c]);
  }
  if (edges.length < 3) return [];
  const adj = Array.from({ length: n }, () => []), deg = new Int32Array(n);
  edges.forEach(([a, b], e) => { adj[a].push([b, e]); adj[b].push([a, e]); deg[a]++; deg[b]++; });
  // 2-core: ring atoms only
  const alive = new Uint8Array(n).fill(1), stack = [];
  for (let i = 0; i < n; i++) if (deg[i] <= 1) { alive[i] = 0; stack.push(i); }
  while (stack.length) {
    const v = stack.pop();
    for (const [w] of adj[v]) if (alive[w] && --deg[w] <= 1) { alive[w] = 0; stack.push(w); }
  }
  const seenAtom = new Uint8Array(n), depth = new Int32Array(n).fill(-1), parent = new Int32Array(n).fill(-1), branch = new Int32Array(n).fill(-1);
  const result = [];
  for (let s = 0; s < n; s++) {
    if (!alive[s] || seenAtom[s]) continue;
    const members = [s]; seenAtom[s] = 1;
    for (let k = 0; k < members.length; k++) for (const [w] of adj[members[k]]) if (alive[w] && !seenAtom[w]) { seenAtom[w] = 1; members.push(w); }
    const localEdge = new Map();
    for (const v of members) for (const [w, e] of adj[v]) if (alive[w] && v < w && !localEdge.has(e)) localEdge.set(e, localEdge.size);
    const target = localEdge.size - members.length + 1;
    if (target <= 0) continue;
    const maxDepth = members.length > 400 ? 6 : Infinity;
    const seen = new Set(), cands = [];
    for (const v of members) {
      const visited = [v];
      depth[v] = 0; parent[v] = -1; branch[v] = -1;
      for (let k = 0; k < visited.length; k++) {
        const x = visited[k];
        if (depth[x] >= maxDepth) continue;
        for (const [w] of adj[x]) {
          if (!alive[w] || depth[w] >= 0) continue;
          depth[w] = depth[x] + 1; parent[w] = x; branch[w] = x === v ? w : branch[x];
          visited.push(w);
        }
      }
      for (const x of visited) {
        if (x === v) continue;
        for (const [y] of adj[x]) {
          if (!(alive[y] && x < y && depth[y] >= 0 && y !== v && parent[y] !== x && parent[x] !== y && branch[x] !== branch[y])) continue;
          const px = [];
          for (let t = x; t !== v; t = parent[t]) px.push(t);
          const ring = [v, ...px.reverse()];
          for (let t = y; t !== v; t = parent[t]) ring.push(t);
          const key = ring.map((a, i) => edgeIndex.get(bondKey(a, ring[(i + 1) % ring.length]))).sort((p, q) => p - q).join(',');
          if (!seen.has(key)) { seen.add(key); cands.push(ring); }
        }
      }
      for (const u of visited) { depth[u] = -1; parent[u] = -1; branch[u] = -1; }
    }
    cands.sort((a, b) => a.length - b.length); // stable: discovery order within a size
    const pivots = new Map();
    let found = 0;
    for (const ring of cands) {
      let vec = 0n;
      for (let i = 0; i < ring.length; i++) vec ^= 1n << BigInt(localEdge.get(edgeIndex.get(bondKey(ring[i], ring[(i + 1) % ring.length]))));
      while (vec) {
        const p = (vec & -vec).toString(2).length;
        const basis = pivots.get(p);
        if (basis === undefined) { pivots.set(p, vec); result.push(ring); found++; break; }
        vec ^= basis;
      }
      if (found === target) break;
    }
  }
  const lowest = (r) => r.reduce((m, i) => Math.min(m, i), Infinity);
  return result.sort((a, b) => a.length - b.length || lowest(a) - lowest(b));
}

/** Normal of the best-fit plane through points relative to their centroid: smallest eigenvector (Jacobi rotations). */
function planeNormal(d) {
  const A = [[0, 0, 0], [0, 0, 0], [0, 0, 0]], V = [[1, 0, 0], [0, 1, 0], [0, 0, 1]];
  for (const p of d) for (let i = 0; i < 3; i++) for (let j = 0; j < 3; j++) A[i][j] += p[i] * p[j];
  for (let sweep = 0; sweep < 30; sweep++) {
    for (const [p, q] of [[0, 1], [0, 2], [1, 2]]) {
      if (Math.abs(A[p][q]) < 1e-14) continue;
      const th = (A[q][q] - A[p][p]) / (2 * A[p][q]);
      const t = Math.sign(th || 1) / (Math.abs(th) + Math.sqrt(th * th + 1)), c = 1 / Math.sqrt(t * t + 1), s = t * c;
      for (let k = 0; k < 3; k++) {
        const akp = A[k][p], akq = A[k][q]; A[k][p] = c * akp - s * akq; A[k][q] = s * akp + c * akq;
        const vkp = V[k][p], vkq = V[k][q]; V[k][p] = c * vkp - s * vkq; V[k][q] = s * vkp + c * vkq;
      }
      for (let k = 0; k < 3; k++) { const apk = A[p][k], aqk = A[q][k]; A[p][k] = c * apk - s * aqk; A[q][k] = s * apk + c * aqk; }
    }
  }
  let m = 0;
  for (let i = 1; i < 3; i++) if (A[i][i] < A[m][m]) m = i;
  return [V[0][m], V[1][m], V[2][m]];
}

const cache = new WeakMap();
/**
 * Planar 5–7-membered rings with 4n+2 π electrons counted from the current bond orders, and pairs of rings sharing a
 * bond with ten around both (azulene; indolizine, whose six-ring counts 7 in its only Kekulé structure).
 */
export function aromaticRings(mol) {
  const hit = cache.get(mol);
  if (hit && hit.bonds === mol.bonds && hit.count === mol.bonds.length && hit.atoms === mol.atoms) return hit.rings;
  const all = smallestRings(mol);
  const n = mol.atoms.length;
  const adj = Array.from({ length: n }, () => []), ringAtom = new Uint8Array(n), orderOf = new Map();
  for (const b of mol.bonds) {
    if (b.a === b.b || b.a < 0 || b.b < 0 || b.a >= n || b.b >= n) continue;
    adj[b.a].push(b.b); adj[b.b].push(b.a); orderOf.set(bondKey(b.a, b.b), b.order);
  }
  for (const r of all) for (const i of r) ringAtom[i] = 1;
  const counted = [];   // planar rings without sp3 atoms: electrons of each atom, and the atoms that may give one more
  const alone = all.filter((ring) => {
    if (ring.length < 5 || ring.length > 7) return false;
    const inRing = new Set(ring), c = [0, 1, 2].map((k) => ring.reduce((s, i) => s + mol.atoms[i].pos[k], 0) / ring.length);
    const d = ring.map((i) => mol.atoms[i].pos.map((x, k) => x - c[k]));
    const nrm = planeNormal(d);
    if (d.some((p) => Math.abs(p[0] * nrm[0] + p[1] * nrm[1] + p[2] * nrm[2]) > 0.25)) return false;
    let sum = 0, flex = 0;
    const electrons = new Map(), givers = new Set();
    for (const i of ring) {
      electrons.set(i, 0);
      const z = mol.atoms[i].z, degree = adj[i].length;
      let pi = false, exo = false, fixed = false;
      for (const j of adj[i]) {
        const o = orderOf.get(bondKey(i, j));
        if (o === 2 || o === 3) fixed = true;
        if (o !== 2 && o !== 1.5 && o !== 3) continue;
        if (inRing.has(j) || (ringAtom[j] && o !== 3)) pi = true; else exo = true;
      }
      if (pi) {
        sum += 1; electrons.set(i, 1);
        // Bonds already marked aromatic don't say whether this atom gives one π electron (pyridinium, pyrylium) or
        // its lone pair (pyrrole, furan, thiophene): allow either, or those rings would never get their circle.
        if (!fixed && (z === 8 || z === 16 || z === 34 || ((z === 7 || z === 15) && (degree === 3 || ring.length === 5)))) givers.add(i);
        continue;
      }
      if (exo) continue;
      if (z === 6 || z === 14) { if (degree >= 4) return false; flex++; }
      else if (z === 7 || z === 15) { if (degree >= 4) return false; sum += 2; electrons.set(i, 2); }
      else if (z === 8 || z === 16 || z === 34) { if (degree >= 3) return false; sum += 2; electrons.set(i, 2); }
      else if (z !== 5) return false;
    }
    if (flex > 1) return false;
    if (!flex) counted.push({ ring, electrons, givers });
    const donors = givers.size;
    for (let s = 0; s <= donors + 2 * flex; s++) {
      if ((s <= donors || (flex && s >= 2)) && sum + s >= 2 && (sum + s - 2) % 4 === 0) return true;
    }
    return false;
  });
  const found = new Set(alone);
  const ringsOf = new Map();
  for (const c of counted) for (const i of c.ring) { if (!ringsOf.has(i)) ringsOf.set(i, new Set()); ringsOf.get(i).add(c); }
  for (const a of counted) {
    if (found.has(a.ring)) continue;
    for (const b of new Set(a.ring.flatMap((i) => [...ringsOf.get(i)]))) {
      const shared = a.ring.filter((i) => b.electrons.has(i));
      if (b === a || shared.length !== 2 || !orderOf.has(bondKey(shared[0], shared[1]))) continue;
      const sum = [...new Map([...b.electrons, ...a.electrons]).values()].reduce((s, v) => s + v, 0);
      const more = 10 - sum;
      if (more >= 0 && more <= new Set([...a.givers, ...b.givers]).size) { found.add(a.ring); found.add(b.ring); }
    }
  }
  const rings = all.filter((r) => found.has(r));
  cache.set(mol, { bonds: mol.bonds, count: mol.bonds.length, atoms: mol.atoms, rings });
  return rings;
}

/** Straight pieces one ring circle is drawn with. */
export const CIRCLE_PIECES = 32;

/**
 * The ring circle of `ring` at positions P ([x, y, z] or {x, y, z} per atom), written into `out`: centre c, two unit
 * vectors u and v spanning the ring plane (Newell normal) and radius r = 0.6 × mean centre–atom distance.
 */
export function ringCircle(P, ring, out = { c: [0, 0, 0], u: [1, 0, 0], v: [0, 1, 0], r: 0 }) {
  const X = (i) => P[i].x ?? P[i][0], Y = (i) => P[i].y ?? P[i][1], Z = (i) => P[i].z ?? P[i][2];
  const n = ring.length;
  let cx = 0, cy = 0, cz = 0;
  for (const i of ring) { cx += X(i); cy += Y(i); cz += Z(i); }
  cx /= n; cy /= n; cz /= n;
  let nx = 0, ny = 0, nz = 0, mean = 0;
  for (let k = 0; k < n; k++) {
    const i = ring[k], j = ring[(k + 1) % n];
    const px = X(i) - cx, py = Y(i) - cy, pz = Z(i) - cz, qx = X(j) - cx, qy = Y(j) - cy, qz = Z(j) - cz;
    nx += py * qz - pz * qy; ny += pz * qx - px * qz; nz += px * qy - py * qx;
    mean += Math.hypot(px, py, pz);
  }
  const nl = Math.hypot(nx, ny, nz);
  if (nl > 1e-9) { nx /= nl; ny /= nl; nz /= nl; } else { nx = 0; ny = 0; nz = 1; }
  // u: toward the first atom, in the plane
  let ux = X(ring[0]) - cx, uy = Y(ring[0]) - cy, uz = Z(ring[0]) - cz;
  const dot = ux * nx + uy * ny + uz * nz;
  ux -= dot * nx; uy -= dot * ny; uz -= dot * nz;
  let ul = Math.hypot(ux, uy, uz);
  if (ul < 1e-9) { [ux, uy, uz] = Math.abs(nx) < 0.9 ? [0, nz, -ny] : [-nz, 0, nx]; ul = Math.hypot(ux, uy, uz); }
  ux /= ul; uy /= ul; uz /= ul;
  out.c[0] = cx; out.c[1] = cy; out.c[2] = cz;
  out.u[0] = ux; out.u[1] = uy; out.u[2] = uz;
  out.v[0] = ny * uz - nz * uy; out.v[1] = nz * ux - nx * uz; out.v[2] = nx * uy - ny * ux;
  out.r = (0.6 * mean) / n;
  return out;
}
