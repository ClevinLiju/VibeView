// What the structure is, worked out on this computer (engine analysis.identity): InChI and InChIKey for the inspector's Name
// section, CIP labels (R/S, E/Z) for its Stereo row, the 3D view and the 2D drawing, and "Invert centre".
// The result is kept in d.cache.local, which every edit empties.
import * as THREE from 'three';
import { h, toast } from './dom.js';
import { request } from './api.js';

/** The InChI library's limit; larger structures are left to the console (`stereo`). */
const ATOM_LIMIT = 1023;

/** The identity of `d`, asked for once per structure; null while it is worked out (then 'local-identity' is emitted). */
export function localIdentity(app, d) {
  if (!d?.molecule.atoms.length || d.molecule.cell || d.molecule.atoms.length > ATOM_LIMIT) return null;
  const c = d.cache;
  if (c.local) return c.local;
  if (!c.localPending) {
    c.localPending = true;
    // A drag sends many edits: only the structure it ends with is looked at.
    setTimeout(async () => {
      if (d.cache !== c || !app.docs.includes(d)) return;
      let r;
      try { r = await request('analysis.identity', { docId: d.docId }); } catch (e) { r = { inchiError: e.message, stereo: { centers: [], doubleBonds: [] } }; }
      if (d.cache !== c) return;
      c.local = r;
      app.emit('local-identity', d);
    }, 250);
  }
  return null;
}

const name = (m, i) => `${m.atoms[i].symbol}${i + 1}`;

/** The inspector's "Stereo" row: "C2 R, C3 S" with a switch for the labels; null without stereocentres. */
export function stereoRow(app, d) {
  const s = localIdentity(app, d)?.stereo;
  if (!s || !(s.centers.length + s.doubleBonds.length)) return null;
  const m = d.molecule;
  const all = [...s.centers.map((c) => `${name(m, c.atom)} ${c.label || '?'}`), ...s.doubleBonds.map((b) => `${name(m, b.a)}=${name(m, b.b)} ${b.label || '?'}`)];
  const text = all.slice(0, 20).join(', ') + (all.length > 20 ? ` and ${all.length - 20} more` : '');
  const unknown = all.some((t) => t.endsWith('?')) ? '\n?: the CIP rules VibeView has don’t decide' : '';
  return h('div.ins-row.ins-stereo', {}, h('span.ins-k', {}, 'Stereo'), h('span.ins-v.selectable', { title: (all.length > 20 ? 'All of them: console `stereo`' : all.join('\n')) + unknown }, text),
    h('button.link.ins-keep', { title: 'Write R/S and E/Z in the 3D view and the 2D structure', 'aria-pressed': String(!!app.stereoLabels), onclick: () => showStereoLabels(app, !app.stereoLabels) }, app.stereoLabels ? 'Hide' : 'Show'));
}

export function showStereoLabels(app, on) {
  app.stereoLabels = !!on;
  localIdentity(app, app.active);
  app.viewport.dirty = true;
  app.emit('stereo-labels');
}

const invert = (app, i) => app.edit({ type: 'invertCenter', atom: i }, { keepSelection: true, message: `Inverted atom ${i + 1}` });

/** Context-menu rows for atom `i`. */
export function identityMenuItems(app, d, i) {
  return d.cache.local?.stereo.centers.some((c) => c.atom === i) ? [{ label: 'Invert centre', run: () => invert(app, i) }] : [];
}

/** Build ▸ Invert Stereocentre: the selected one. */
export function invertSelected(app) {
  const sel = [...(app.active?.selection || [])];
  return sel.length === 1 ? invert(app, sel[0]) : toast('Select one stereocentre first.', { kind: 'warn' });
}

/** The inspector's "Isotope" field for atoms of one element: a mass number, or empty for the natural mixture. */
export function isotopeRow(app, d, atoms) {
  const m = d.molecule, z = m.atoms[atoms[0]].z;
  if (!z || atoms.some((i) => m.atoms[i].z !== z)) return null;
  const now = m.atoms[atoms[0]].isotope, same = atoms.every((i) => m.atoms[i].isotope === now);
  const value = same && now ? String(now) : '';
  const input = h('input.ins-num', { type: 'text', inputmode: 'numeric', spellcheck: false, value, placeholder: same ? 'natural' : 'mixed', 'aria-label': 'Isotope (mass number)' });
  input.addEventListener('keydown', (e) => { e.stopPropagation(); if (e.key === 'Enter') input.blur(); });
  input.addEventListener('change', () => {
    const t = input.value.trim();
    if (/^\d{0,3}$/.test(t)) app.edit({ type: 'setIsotope', atoms, isotope: t ? Number(t) : null }, { keepSelection: true }); else input.value = value;
  });
  return h('div.ins-row', { title: 'Mass number, for example 2 for deuterium or 13 for carbon-13. Empty: the natural mixture.\nIt counts for the mass, InChI, SMILES, files and inputs. Frequencies and thermochemistry read from an output keep the masses of that calculation.' }, h('span.ins-k', {}, 'Isotope'), input);
}

/** R/S beside the centres and E/Z on the double bonds. */
function drawLabels(app, ctx) {
  const d = app.active, s = app.stereoLabels && d ? localIdentity(app, d)?.stereo : null, vp = app.viewport;
  if (!s || vp.molecule !== d.molecule) return;
  const dark = vp.foreground() === '#f2f2f2', p = vp.positions;
  const items = [
    ...s.centers.filter((c) => c.label && vp.atomVisible(c.atom)).map((c) => ({ text: c.label, at: p[c.atom], dx: 14, dy: -12 })),
    ...s.doubleBonds.filter((b) => b.label && vp.atomVisible(b.a) && vp.atomVisible(b.b)).map((b) => ({ text: b.label, at: new THREE.Vector3().addVectors(p[b.a], p[b.b]).multiplyScalar(0.5), dx: 0, dy: 0 })),
  ];
  ctx.font = '600 12px "Segoe UI", system-ui, sans-serif'; ctx.textAlign = 'center'; ctx.textBaseline = 'middle';
  for (const { text, at, dx, dy } of items) {
    const q = vp.project(at);
    if (q.z >= 1 || vp.clip.cuts(at)) continue;
    const w = ctx.measureText(text).width + 8, x = q.x + dx, y = q.y + dy;
    ctx.fillStyle = dark ? 'rgba(20,22,26,0.78)' : 'rgba(255,255,255,0.86)';
    ctx.beginPath(); ctx.roundRect(x - w / 2, y - 8, w, 16, 4); ctx.fill();
    ctx.fillStyle = dark ? '#8ab4ff' : '#1d4fbf'; ctx.fillText(text, x, y);
  }
}

/** Call once. Console `stereo labels on|off` arrives as the view change `stereoLabels`. */
export function installIdentity(app) {
  (app.viewport.overlayDrawers ||= []).push((ctx) => drawLabels(app, ctx));
  app.on('stereo-command', (on) => showStereoLabels(app, on));
  app.on('local-identity', () => { app.viewport.dirty = true; });
}
