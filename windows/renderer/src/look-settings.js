// The tunable look (Display ▸ Look and Effects sliders; macOS f38512a / 3d2952e / fd5a9b1 / 930de47,
// Sources/MolRender/LookSettings.swift): atom size, bond thickness, ambient occlusion strength and radius, shadows,
// fog strength and start, depth blur strength, outline width and colour. Pure functions (no three.js), so
// dev/look-settings-test.mjs can check them under plain Node.
//
// The values live in the viewport options under the macOS RenderOptions key names, so they are remembered for new
// windows with the rest of settings.view and travel in .vibeview sessions (renderOptions) both ways.

/** macOS RenderOptions defaults for the look (LookSettings.default). */
export const LOOK_DEFAULTS = Object.freeze({
  atomScale: 0.25,
  bondRadius: 0.12,
  ambientOcclusionIntensity: 1.6,
  ambientOcclusionRadius: 1.4,
  shadows: true,
  fogStrength: 1.0,
  fogPosition: 0.35,
  depthOfField: false,
  depthBlurStrength: 0.5,
  outline: false,
  outlineWidth: 1.2,
  outlineColor: null, // null = auto (near black, from the background); otherwise "#rrggbb"
});
export const LOOK_KEYS = Object.keys(LOOK_DEFAULTS);

/** Slider ranges of the macOS ⋯ Display popover. */
export const LOOK_RANGES = Object.freeze({
  atomScale: [0.12, 0.5],
  bondRadius: [0.05, 0.3],
  ambientOcclusionIntensity: [0, 3],
  ambientOcclusionRadius: [0.5, 3],
  fogStrength: [0.1, 1],
  fogPosition: [0, 1],
  depthBlurStrength: [0, 1],
  outlineWidth: [0.5, 4],
});

const clamp = (x, lo, hi) => Math.min(Math.max(x, lo), hi);

/**
 * macOS FogRange.range: fog (depth cueing) range in scene units for a camera at distance d from the centre of a
 * scene of radius r. Position 0.35 and strength 1 give the original fixed range (d − 0.3r … d + 1.2r); a later
 * position starts the fog further back, a lower strength stretches it so the back of the molecule only partly fades.
 */
export function fogRange(d, r0, strength, position) {
  const r = Math.max(r0, 0.1);
  const s0 = d - r + 2 * r * clamp(position, 0, 1);
  const end = s0 + (1.5 * r) / clamp(strength, 0.1, 1);
  const start = Math.max(0, s0);
  return { start, end: Math.max(end, start + 0.01) };
}

/** macOS DepthBlur.fStop: strength 0…1 → camera f-stop 0.5…0.015 (geometric; smaller = stronger). */
export function depthBlurFStop(strength) {
  return 0.5 * Math.pow(0.015 / 0.5, clamp(strength, 0, 1));
}

/**
 * Circle-of-confusion coefficient for the viewport's depth-blur pass: blur radius (fraction of the image height) per
 * Å away from the focus plane, for the camera `distance` (Å) from it. It follows SceneKit's thin-lens model with its
 * default 50 mm lens on a 24 mm sensor, scene units as metres (which is why macOS needs such small f-stops):
 * CoC / sensor = f² |Δz| / (N · S · (S − f) · sensor), halved for a radius.
 */
export function depthBlurCoefficient(strength, distance) {
  const f = 0.05, sensor = 0.024;
  const S = Math.max(distance, 0.5);
  return (f * f) / (depthBlurFStop(strength) * S * (S - f) * sensor) / 2;
}

/**
 * Ambient-occlusion strength (macOS SSAO intensity 0…3, default 1.6) → GTAOPass blend intensity and AO exponent.
 * The default gives the blend the viewport always used (0.85); below it the blend fades to 0, above it the blend
 * reaches 1 and the occlusion is deepened by the exponent (up to 2 at strength 3).
 */
export function aoMapping(intensity) {
  const I = clamp(Number.isFinite(intensity) ? intensity : 1.6, 0, 3);
  if (I <= 1.6) return { blend: (0.85 * I) / 1.6, scale: 1 };
  const t = (I - 1.6) / 1.4;
  return { blend: 0.85 + 0.15 * t, scale: 1 + t };
}

/** macOS RenderOptions.resolvedOutlineColor (sRGB 0…1): the chosen colour, or near black on any background. */
export function resolvedOutlineColor(outlineColor, backgroundDark) {
  const hex = typeof outlineColor === 'string' && /^#[0-9a-f]{6}$/i.test(outlineColor) ? outlineColor : null;
  if (hex) return [1, 3, 5].map((i) => parseInt(hex.slice(i, i + 2), 16) / 255);
  return backgroundDark ? [0.02, 0.02, 0.03] : [0.08, 0.08, 0.10];
}

/** macOS RGBA {r,g,b,a} (sessions from the Mac) or "#rrggbb" → "#rrggbb"; anything else → null (auto). */
export function outlineColorHex(v) {
  if (typeof v === 'string') return /^#[0-9a-f]{6}$/i.test(v) ? v.toLowerCase() : null;
  if (v && typeof v === 'object' && ['r', 'g', 'b'].every((k) => Number.isFinite(v[k]))) {
    return '#' + ['r', 'g', 'b'].map((k) => Math.round(clamp(v[k], 0, 1) * 255).toString(16).padStart(2, '0')).join('');
  }
  return null;
}

/**
 * The look keys of a stored or session object, each validated, missing or invalid ones from `fallback` (macOS
 * LookSettings decoding fills a missing key from the default, so a look saved by an older build still loads).
 */
export function decodeLook(obj, fallback = LOOK_DEFAULTS) {
  const out = {};
  for (const k of LOOK_KEYS) {
    const v = obj ? obj[k] : undefined, d = fallback[k];
    if (k === 'outlineColor') out[k] = obj && k in obj ? outlineColorHex(v) : d;
    else if (typeof d === 'boolean') out[k] = typeof v === 'boolean' ? v : d;
    else out[k] = Number.isFinite(v) ? v : d;
  }
  return out;
}

/** The look part of viewport options. */
export function lookOf(options) { return decodeLook(options); }

/** Whether the options' look equals the defaults (Reset Look is disabled then). */
export function isDefaultLook(options) {
  const l = lookOf(options);
  return LOOK_KEYS.every((k) => (typeof l[k] === 'number' ? Math.abs(l[k] - LOOK_DEFAULTS[k]) < 1e-9 : l[k] === LOOK_DEFAULTS[k]));
}

/** "#rrggbb" → macOS RGBA {r,g,b,a} for .vibeview sessions (null stays null = auto). */
export function sessionOutlineColor(hex) {
  const h = outlineColorHex(hex);
  if (!h) return null;
  const [r, g, b] = [1, 3, 5].map((i) => parseInt(h.slice(i, i + 2), 16) / 255);
  return { r, g, b, a: 1 };
}
