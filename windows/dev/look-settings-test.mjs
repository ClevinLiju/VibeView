// Checks of the look mappings (renderer/src/look-settings.js), the same cases as macOS
// Sources/MolChecks/RenderChecks+Look.swift (render.look.*). Run from windows/: node dev/look-settings-test.mjs
import {
  LOOK_DEFAULTS, fogRange, depthBlurFStop, depthBlurCoefficient, aoMapping, decodeLook, isDefaultLook,
  outlineColorHex, sessionOutlineColor, resolvedOutlineColor,
} from '../renderer/src/look-settings.js';
import { parseSliderValue, formatSliderValue, clampSliderValue } from '../renderer/src/slider-value.js';
import { smallestRings, aromaticRings, aromaticBondLines, ringCircle, bondKey } from '../renderer/src/aromatic-rings.js';

let failed = 0, passed = 0;
const check = (name, fn) => {
  try { fn(); passed++; console.log(`ok   ${name}`); } catch (e) { failed++; console.log(`FAIL ${name}: ${e.message}`); }
};
const expect = (c, msg = 'expectation failed') => { if (!c) throw new Error(msg); };
const close = (a, b, tol = 1e-9) => expect(Math.abs(a - b) <= tol, `${a} != ${b}`);

check('render.look.fogDefaultsMatchOld', () => {
  const r = fogRange(20, 5, LOOK_DEFAULTS.fogStrength, LOOK_DEFAULTS.fogPosition);
  close(r.start, 20 - 5 * 0.3); close(r.end, 20 + 5 * 1.2);
});
check('render.look.fogRangeOrdered', () => {
  for (const s of [0, 0.1, 0.5, 1, 2]) for (const p of [0, 0.35, 1, 1.5]) {
    const r = fogRange(2, 5, s, p);
    expect(r.end > r.start && r.start >= 0, `s ${s} p ${p}: ${JSON.stringify(r)}`);
  }
});
check('render.look.fogPositionMovesStart', () => {
  const a = fogRange(20, 5, 1, 0), b = fogRange(20, 5, 1, 1);
  expect(a.start < b.start, 'later position starts later');
  expect(fogRange(20, 5, 0.3, 0.35).end > a.end, 'weaker fog reaches full colour further back');
});
check('render.look.fStopMonotonic', () => {
  close(depthBlurFStop(0), 0.5); close(depthBlurFStop(1), 0.015);
  let last = Infinity;
  for (let k = 0; k <= 10; k++) { const f = depthBlurFStop(k / 10); expect(f < last, 'decreasing'); last = f; }
  expect(depthBlurFStop(-1) === 0.5 && depthBlurFStop(3) === depthBlurFStop(1), 'clamped');
});
check('look.depthBlurCoefficient', () => {
  // Stronger blur and a closer camera blur more; a few pixels per Å at the default strength and a small molecule.
  expect(depthBlurCoefficient(1, 15) > depthBlurCoefficient(0.5, 15) && depthBlurCoefficient(0.5, 15) > depthBlurCoefficient(0, 15));
  expect(depthBlurCoefficient(0.5, 10) > depthBlurCoefficient(0.5, 40));
  const px = depthBlurCoefficient(0.5, 15) * 900;
  expect(px > 1 && px < 10, `px/Å ${px}`);
});
check('look.aoMapping', () => {
  const d = aoMapping(1.6); close(d.blend, 0.85); close(d.scale, 1); // default = the blend the viewport always used
  close(aoMapping(0).blend, 0);
  const m = aoMapping(3); close(m.blend, 1); close(m.scale, 2);
  expect(aoMapping(99).blend === 1 && aoMapping(NaN).blend === 0.85, 'clamped');
});
check('render.look.decodesPartialJSON', () => {
  const l = decodeLook({ atomScale: 0.3 });
  expect(JSON.stringify(l) === JSON.stringify({ ...LOOK_DEFAULTS, atomScale: 0.3 }), JSON.stringify(l));
  expect(isDefaultLook(LOOK_DEFAULTS) && !isDefaultLook({ ...LOOK_DEFAULTS, outline: true }), 'isDefaultLook');
  expect(decodeLook({ shadows: 'yes', fogStrength: 'x' }).shadows === true, 'invalid values fall back');
});
check('render.look.roundTrip (session outline colour)', () => {
  // macOS sessions store RGBA objects; ours store the same, and read both.
  const rgba = sessionOutlineColor('#ff0000');
  expect(rgba.r === 1 && rgba.g === 0 && rgba.b === 0 && rgba.a === 1, JSON.stringify(rgba));
  expect(outlineColorHex(rgba) === '#ff0000' && outlineColorHex('#FF0000') === '#ff0000');
  expect(sessionOutlineColor(null) === null && outlineColorHex({}) === null && outlineColorHex('red') === null);
  const look = decodeLook(JSON.parse(JSON.stringify({ ...LOOK_DEFAULTS, outlineColor: sessionOutlineColor('#336699'), depthBlurStrength: 0.7 })));
  expect(look.outlineColor === '#336699' && look.depthBlurStrength === 0.7, JSON.stringify(look));
});
check('look.resolvedOutlineColor', () => {
  expect(JSON.stringify(resolvedOutlineColor(null, true)) === JSON.stringify([0.02, 0.02, 0.03]));
  expect(JSON.stringify(resolvedOutlineColor(null, false)) === JSON.stringify([0.08, 0.08, 0.10]));
  expect(resolvedOutlineColor('#ff0000', false)[0] === 1);
});

// ---------- the number beside a slider (slider-value.js; macOS SliderValueField.parse) ----------
check('slider.parse', () => {
  const eq = (text, want, scale) => expect(parseSliderValue(text, scale) === want, `${text} -> ${parseSliderValue(text, scale)}, want ${want}`);
  eq('0.25', 0.25); eq(' 0,25 ', 0.25); eq('.5', 0.5); eq('2.', 2); eq('-1.5e1', -15); eq('\u22122', -2);
  eq('55 %', 0.55, 100); eq('55%', 0.55, 100); eq('1.4 Å', 1.4);
  eq('', null); eq('abc', null); eq('%', null); eq('1e999', null);
});
check('slider.formatAndClamp', () => {
  expect(formatSliderValue(0.55, { digits: 0, scale: 100, suffix: '%' }) === '55%');
  expect(formatSliderValue(1.4, { digits: 1, suffix: 'Å' }) === '1.4 Å');
  const iso = (v) => (v < 0.01 ? 4 : 3);
  expect(formatSliderValue(0.002, { digits: iso }) === '0.0020' && formatSliderValue(0.05, { digits: iso }) === '0.050');
  expect(formatSliderValue(NaN) === '' && clampSliderValue(9, 0.05, 1) === 1 && clampSliderValue(-9, 0.05, 1) === 0.05 && clampSliderValue(7) === 7);
});

// ---------- aromatic ring styles (aromatic-rings.js; macOS render.kekule.ring.styles) ----------
/** Regular polygon of `n` atoms (or the given points), bonded in a ring. */
const ringMol = (n, order = 1.5, z = []) => {
  const R = 1.4 / (2 * Math.sin(Math.PI / n));
  return {
    atoms: Array.from({ length: n }, (_, i) => ({ z: z[i] || 6, pos: [R * Math.cos((2 * Math.PI * i) / n), R * Math.sin((2 * Math.PI * i) / n), 0] })),
    bonds: Array.from({ length: n }, (_, i) => ({ a: i, b: (i + 1) % n, order: Array.isArray(order) ? order[i] : order })),
  };
};
check('aromatic.benzeneAromaticAndKekule', () => {
  expect(aromaticRings(ringMol(6)).length === 1, 'aromatic bonds');
  expect(aromaticRings(ringMol(6, [2, 1, 2, 1, 2, 1])).length === 1, 'Kekulé drawn');
  expect(aromaticRings(ringMol(6, 1)).length === 0, 'cyclohexane (flat) is not');
  expect(aromaticRings(ringMol(4, [2, 1, 2, 1])).length === 0, 'four-ring');
});
check('aromatic.heteroRingsAndPuckered', () => {
  expect(aromaticRings(ringMol(5, [1, 2, 1, 2, 1], [7])).length === 1, 'pyrrole: the N lone pair counts');
  expect(aromaticRings(ringMol(5, [1, 2, 1, 2, 1], [8])).length === 1, 'furan');
  expect(aromaticRings(ringMol(5, [1, 2, 1, 2, 1])).length === 1, 'cyclopentadienyl with one flexible carbon (anion)');
  const boat = ringMol(6); boat.atoms[0].pos[2] = 0.8; boat.atoms[3].pos[2] = 0.8;
  expect(aromaticRings(boat).length === 0, 'non-planar ring');
});
check('aromatic.lonePairRingsWithAromaticBonds', () => {
  // As loaded or built from SMILES every ring bond is 1.5: pyrrole (N–H), furan, thiophene and imidazole still circle.
  const pyrrole = ringMol(5, 1.5, [7]);
  pyrrole.atoms.push({ z: 1, pos: [2.2, 0, 0] }); pyrrole.bonds.push({ a: 0, b: 5, order: 1 });
  expect(aromaticRings(pyrrole).length === 1, 'pyrrole');
  expect(aromaticRings(ringMol(5, 1.5, [8])).length === 1, 'furan');
  expect(aromaticRings(ringMol(5, 1.5, [16])).length === 1, 'thiophene');
  expect(aromaticRings(ringMol(6, 1.5, [7])).length === 1, 'pyridine');
  expect(aromaticRings(ringMol(7, 1.5)).length === 0, 'seven aromatic carbons are not 4n+2');
});
check('aromatic.fusedRings', () => {
  // naphthalene: two hexagons sharing the bond 4-5
  const h = 1.4 * Math.sqrt(3) / 2;
  const P = [[0, 1.4], [-h * 1, 0.7], [-h, -0.7], [0, -1.4], [h, -0.7], [h, 0.7], [2 * h, 1.4], [3 * h, 0.7], [3 * h, -0.7], [2 * h, -1.4]];
  const E = [[0, 1], [1, 2], [2, 3], [3, 4], [4, 5], [5, 0], [5, 6], [6, 7], [7, 8], [8, 9], [9, 4]];
  const m = { atoms: P.map(([x, y]) => ({ z: 6, pos: [x, y, 0] })), bonds: E.map(([a, b]) => ({ a, b, order: 1.5 })) };
  const rings = smallestRings(m);
  expect(rings.length === 2 && rings.every((r) => r.length === 6), JSON.stringify(rings));
  for (const r of rings) r.forEach((a, i) => expect(m.bonds.some((b) => bondKey(b.a, b.b) === bondKey(a, r[(i + 1) % r.length])), 'ring is in traversal order'));
  expect(aromaticRings(m).length === 2);
});
check('aromatic.ssspCube', () => {
  const E = [[0, 1], [1, 2], [2, 3], [3, 0], [4, 5], [5, 6], [6, 7], [7, 4], [0, 4], [1, 5], [2, 6], [3, 7]];
  const m = { atoms: Array.from({ length: 8 }, (_, i) => ({ z: 6, pos: [i % 2, (i >> 1) % 2, i >> 2] })), bonds: E.map(([a, b]) => ({ a, b, order: 1 })) };
  expect(smallestRings(m).length === 5, 'cubane: B - N + 1 = 5 rings');
});
check('aromatic.ringStyleLines', () => {
  // Ring: circled bonds become one plain line; Ring + dashes keeps the dashes; an uncircled aromatic bond is dashed.
  const dashed = (l) => l.filter((x) => x[1]).length;
  expect(aromaticBondLines('circle', true).length === 1 && dashed(aromaticBondLines('circle', true)) === 0);
  for (const [style, circled] of [['circle', false], ['circleDashed', true], ['dashed', true]]) {
    const l = aromaticBondLines(style, circled);
    expect(l.length === 2 && dashed(l) === 1, `${style} ${circled}`);
  }
});
check('aromatic.ringCircle', () => {
  const m = ringMol(6), c = ringCircle(m.atoms.map((a) => a.pos), [0, 1, 2, 3, 4, 5]);
  close(c.r, 0.6 * 1.4); c.c.forEach((x) => close(x, 0));
  close(Math.abs(c.u[2]) + Math.abs(c.v[2]), 0); close(c.u[0] * c.v[0] + c.u[1] * c.v[1], 0); close(Math.hypot(...c.v), 1);
});

console.log(`${passed} passed, ${failed} failed`);
process.exit(failed ? 1 : 0);
