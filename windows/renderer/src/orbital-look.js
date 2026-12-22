// Colours and materials of orbital surfaces (macOS OrbitalLook.swift, MolRender/Isosurface.swift): the glass look, the
// pale/dark pair a single hue becomes, the colours of orbitals kept on the view, and which colours a surface takes in
// the current look. The look itself is app.settings.orbitalLook (result-defaults.js ORBITAL_LOOK_FACTORY).
import * as THREE from 'three';

/** Range of the glass opacity, and of the share of the density lobes can enclose. */
export const GLASS_OPACITY = [0.15, 0.9];
export const ENCLOSED = [0.3, 0.98];
/** What the glass look starts at when no share was chosen before. */
export const GLASS_ENCLOSED = 0.8;

/** Hues of kept orbitals; each becomes a pale + lobe and a dark − lobe. */
export const KEPT_COLORS = ['#e69424', '#38a357', '#d64242', '#2699a8', '#945cd1', '#cc4d9e', '#4d73d1', '#8c942e'];

const rgb = (hex) => { const n = parseInt(String(hex).replace('#', ''), 16) || 0; return [(n >> 16 & 255) / 255, (n >> 8 & 255) / 255, (n & 255) / 255]; };
const toHex = (c) => '#' + c.map((x) => Math.round(Math.max(0, Math.min(1, x)) * 255).toString(16).padStart(2, '0')).join('');

/** The two lobes of one hue: a pale tint (+) and a dark shade (−). */
export function glassPair(hex) {
  const c = rgb(hex);
  return { positive: toHex(c.map((x) => x * 0.45 + 0.55)), negative: toHex(c.map((x) => x * 0.38)) };
}

/** The first kept colour that is neither used nor close to one of `avoid`; cycles when all are taken. */
export function nextKeptColor(used, avoid = []) {
  const near = (a, b) => { const x = rgb(a), y = rgb(b); return Math.abs(x[0] - y[0]) + Math.abs(x[1] - y[1]) + Math.abs(x[2] - y[2]) < 0.12; };
  return KEPT_COLORS.find((c) => ![...used, ...avoid].some((u) => near(u, c))) || KEPT_COLORS[used.length % KEPT_COLORS.length];
}

/**
 * Colours, opacity and display mode of a surface. `s`: {occupied} for an orbital, {color} for a kept one (its hue),
 * {colors: {positive, negative}} for a density with its own colours.
 */
export function surfaceLook(app, s) {
  const look = app.settings.orbitalLook, glass = look.mode === 'glass', virtual = s.occupied === false;
  const colors = s.color ? glassPair(s.color) : s.colors ? s.colors
    : glass ? glassPair(virtual ? look.glassVirtual : look.glassOccupied) : look[virtual ? 'virtual' : 'occupied'];
  return { ...colors, opacity: glass ? look.glassOpacity : look.opacity, mode: look.mode };
}

/** Parameters of analysis.orbitalSurface for the current look: a fixed isovalue or a share of the density, grid, smoothing. */
export function surfaceParams(app) {
  const look = app.settings.orbitalLook;
  return { isovalue: look.isovalue, ...(look.enclosed ? { enclosed: look.enclosed } : {}), quality: look.quality, smoothing: 4 };
}

/** Switches the display mode; glass starts at 80 % of the density unless a share is already set. */
export function setLookMode(look, mode) {
  if (mode === 'glass' && look.mode !== 'glass' && look.enclosed == null) look.enclosed = GLASS_ENCLOSED;
  look.mode = mode;
}

/** On a dark background the dark − lobe is lifted so that it stays visible. */
function lobeColor(hex, sign, look, dark) {
  const c = new THREE.Color(hex);
  if (look.mode !== 'glass' || sign >= 0 || !dark) return c;
  const s = c.getRGB({}, THREE.SRGBColorSpace);
  const lift = (x) => Math.min(1, x * 1.7 + 0.06);
  return c.setRGB(lift(s.r), lift(s.g), lift(s.b), THREE.SRGBColorSpace);
}

/** Rims: seen edge-on a lobe is more opaque; glass also darkens there, or lightens on a dark background. */
function addRim(mat, glass) {
  const rim = { uRimDark: { value: 0 } };
  mat.userData.rim = rim;
  mat.onBeforeCompile = (shader) => {
    shader.uniforms.uRimDark = rim.uRimDark;
    shader.fragmentShader = `uniform float uRimDark;\n${shader.fragmentShader}`.replace('#include <opaque_fragment>', glass ? `
      if ( gl_FrontFacing ) {
        float rim = pow( 1.0 - abs( dot( normalize( normal ), normalize( vViewPosition ) ) ), 2.2 );
        diffuseColor.a = mix( diffuseColor.a, 0.96, rim );
        outgoingLight = mix( outgoingLight * mix( 1.0, 0.3, rim ), mix( outgoingLight, vec3( 1.0 ), rim * 0.55 ), uRimDark );
      }
      #include <opaque_fragment>` : `
      if ( gl_FrontFacing ) {
        float rim = pow( 1.0 - abs( dot( normalize( normal ), normalize( vViewPosition ) ) ), 3.0 );
        diffuseColor.a = min( 1.0, diffuseColor.a * mix( 1.0, 1.0 / max( diffuseColor.a, 0.001 ), rim * 0.85 ) );
      }
      #include <opaque_fragment>`);
  };
  mat.customProgramCacheKey = () => (glass ? 'surface-glass' : 'surface-rim');
}

/** Material of one lobe. `look`: {positive, negative, opacity, mode}; `dark`: the view's background is dark. */
export function surfaceMaterial(look, sign, { vertexColors = false, dark = false } = {}) {
  const mode = look.mode || 'transparent';
  if (mode === 'points') {
    return new THREE.PointsMaterial({ color: vertexColors ? 0xffffff : lobeColor(sign < 0 ? look.negative : look.positive, sign, look, dark), vertexColors, size: 2, sizeAttenuation: false });
  }
  // Solid lobes are drawn at 95 %: atoms inside show a little (look.solidOpacity overrides). Nearly opaque ones still
  // write depth, so the front lobe always hides the one behind whatever order they are drawn in; see-through ones
  // don't (three draws their back faces first, then the front ones).
  const glass = mode === 'glass';
  const opacity = mode === 'solid' ? Math.max(0.05, Math.min(1, look.solidOpacity ?? 0.95)) : (look.opacity ?? 0.6);
  const p = {
    vertexColors, side: THREE.DoubleSide, metalness: 0, transparent: opacity < 1, opacity,
    depthWrite: mode === 'solid' ? opacity >= 0.9 : opacity >= 1, wireframe: mode === 'wireframe', envMapIntensity: 0.6,
  };
  const mat = glass ? new THREE.MeshPhysicalMaterial({ ...p, roughness: 0.12, clearcoat: 1, clearcoatRoughness: 0.05 })
    : new THREE.MeshStandardMaterial({ ...p, roughness: 0.35 });
  if (glass || (mode === 'transparent' && opacity < 1)) addRim(mat, glass);
  tintSurface(mat, look, sign, dark);
  return mat;
}

/** New colours (or a background that turned dark or light) on an existing material. */
export function tintSurface(mat, look, sign, dark) {
  if (!mat.vertexColors) mat.color.copy(lobeColor(sign < 0 ? look.negative : look.positive, sign, look, dark));
  if (mat.userData.rim) mat.userData.rim.uRimDark.value = dark ? 1 : 0;
}
