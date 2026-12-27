// Colours that stay apart for people with colour-vision deficiency (Settings ▸ Appearance, View menu). The view option
// `colourSafe` switches the cartoon's palettes (cartoon.js, surfaces.js); data-palette="safe" on the page switches the
// status and chart colours (styles.css), which carry pass/fail as blue/orange instead of green/red.
import * as THREE from 'three';

// Mol* "chain-id" look (ColorBrewer Dark2, then Paired-like extras).
const CHAINS = [0x7570b3, 0x1b9e77, 0xd95f02, 0xe7298a, 0x66a61e, 0xe6ab02, 0xa6761d, 0x1f78b4, 0xb2df8a, 0xfb9a99, 0x6a3d9a, 0x33a02c];
// Okabe and Ito's set (without its black), then three darker or lighter ones from Tol's "muted" set.
const CHAINS_SAFE = [0x0072b2, 0xe69f00, 0x009e73, 0xcc79a7, 0x56b4e9, 0xd55e00, 0xf0e442, 0x332288, 0x882255, 0xddcc77];
// Rainbow stops (blue → cyan → green → yellow → orange → red), as in the RCSB sequence-id previews; safe: viridis.
const RAINBOW = [0x3a4cc0, 0x3b8bd0, 0x35b6b0, 0x5cc35a, 0xb7cf3a, 0xf2c230, 0xf28a2a, 0xd7301f];
const VIRIDIS = [0x440154, 0x46327e, 0x365c8d, 0x277f8e, 0x1fa187, 0x4ac16d, 0xa0da39, 0xfde725];
const BFACTOR = [0x2b50c8, 0xf0f0f0, 0xc8281e];           // low → high
const BFACTOR_SAFE = [0x0072b2, 0xf0f0f0, 0xd55e00];
const SS = { helix: 0xe0457b, strand: 0xf2c230, loop: 0xc8ccd2, nucleic: 0x7aa6d8 };
const SS_SAFE = { helix: 0xd55e00, strand: 0x0072b2, loop: 0xc8ccd2, nucleic: 0xf0c75e };

const colours = (list) => list.map((c) => new THREE.Color(c));
const cache = new Map(), of = (list) => { let c = cache.get(list); if (!c) cache.set(list, c = colours(list)); return c; };

export const chainPalette = (options) => of(options?.colourSafe ? CHAINS_SAFE : CHAINS);
export const chainColour = (index, options) => { const p = chainPalette(options); return p[((index % p.length) + p.length) % p.length].clone(); };
export const ssColour = (kind, options) => new THREE.Color((options?.colourSafe ? SS_SAFE : SS)[kind] ?? SS.loop);

function ramp(stops, t) {
  const x = Math.max(0, Math.min(1, t)) * (stops.length - 1);
  const i = Math.min(stops.length - 2, Math.floor(x));
  return stops[i].clone().lerp(stops[i + 1], x - i);
}
export const rainbowColour = (t, options) => ramp(of(options?.colourSafe ? VIRIDIS : RAINBOW), t);
export const bFactorColour = (t, options) => ramp(of(options?.colourSafe ? BFACTOR_SAFE : BFACTOR), t);

/** AlphaFold DB's confidence bands (its blue–yellow–orange scale is told apart with any colour vision). */
export const PLDDT_BANDS = [
  { min: 90, colour: 0x0053d6, label: 'Very high (over 90)' }, { min: 70, colour: 0x65cbf3, label: 'High (70–90)' },
  { min: 50, colour: 0xffdb13, label: 'Low (50–70)' }, { min: -Infinity, colour: 0xff7d45, label: 'Very low (under 50)' },
];
export const plddtColour = (v) => new THREE.Color(PLDDT_BANDS.find((b) => v > b.min || b.min === -Infinity).colour);

/** The value of a CSS colour variable as a canvas can use it: in Windows high contrast the variables hold system colour
 *  names, which are resolved here to the contrast theme's own colours. */
let probe = null;
const contrast = typeof matchMedia === 'function' ? matchMedia('(forced-colors: active)') : null;
export function cssColour(name) {
  const v = getComputedStyle(document.documentElement).getPropertyValue(name).trim();
  if (!contrast?.matches || !v) return v;
  if (!probe) { probe = document.createElement('span'); probe.style.display = 'none'; document.body.append(probe); }
  probe.style.color = v;
  return getComputedStyle(probe).color || v;
}

/** Applies the option to the page and keeps it applied. Charts watch these attributes (chart.js) and draw themselves again. */
export function installColourPalette(app) {
  const root = document.documentElement;
  const sync = () => {
    const value = app.viewport.options.colourSafe ? 'safe' : 'standard';
    if (root.dataset.palette !== value) root.dataset.palette = value;
  };
  app.on('options', sync);
  sync();
  const contrastSync = () => { root.dataset.contrast = contrast?.matches ? 'high' : 'normal'; };
  contrast?.addEventListener('change', contrastSync);
  contrastSync();
}
