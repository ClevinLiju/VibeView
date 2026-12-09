// Checks of the look mappings (renderer/src/look-settings.js), the same cases as macOS
// Sources/MolChecks/RenderChecks+Look.swift (render.look.*). Run from windows/: node dev/look-settings-test.mjs
import {
  LOOK_DEFAULTS, fogRange, depthBlurFStop, depthBlurCoefficient, aoMapping, decodeLook, isDefaultLook,
  outlineColorHex, sessionOutlineColor, resolvedOutlineColor,
} from '../renderer/src/look-settings.js';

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

console.log(`${passed} passed, ${failed} failed`);
process.exit(failed ? 1 : 0);
