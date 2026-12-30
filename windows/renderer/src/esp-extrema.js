// Minima and maxima of the electrostatic potential on the density surface (Orbitals ▸ ESP on the density ▸ Extrema, console
// `esp extrema`): lone pairs, acidic hydrogens, σ-holes. The engine finds them on the surface itself (analysis.espExtrema,
// MolAnalysis/SurfaceExtrema.swift); here are the markers, their values on the view and the list. They belong to the
// wavefunction of the file, so an edit of the structure puts them away, as it does the surface.
import * as THREE from 'three';
import { h } from './dom.js';
import { requestWithProgress } from './api.js';

const COLOR = { max: '#2f6fe0', min: '#e5484d' };              // as the surface: blue positive, red negative
const TEXT = { max: ['#1f55bd', '#8db4ff'], min: ['#b4282d', '#ff9a9d'] };   // on light, on dark
export const kcalText = (v) => `${v < 0 ? '−' : '+'}${Math.abs(v).toFixed(1)}`;

class ExtremaLayer {
  constructor(vp, dipole) {
    this.vp = vp; this.dipole = dipole; this.points = [];
    this.group = new THREE.Group(); this.group.name = 'vibeview.espExtrema';
    vp.scene.add(this.group);
    (vp.aoExcluded ||= []).push(this.group);
    (vp.overlayDrawers ||= []).push((ctx) => this.drawLabels(ctx));
    this.sphere = new THREE.SphereGeometry(0.09, 20, 14);
    this.mats = Object.fromEntries(Object.entries(COLOR).map(([k, c]) => [k, new THREE.MeshBasicMaterial({ color: new THREE.Color(c), toneMapped: false })]));
  }
  set(points) {
    this.points = points || [];
    this.group.clear();
    for (const p of this.points) { const m = new THREE.Mesh(this.sphere, this.mats[p.kind]); m.position.set(...p.position); this.group.add(m); }
    this.vp.dirty = true;
  }
  /** Values beside the markers; those on the far side of the structure are fainter. */
  drawLabels(ctx) {
    if (!this.points.length) return;
    const vp = this.vp, dark = vp.foreground() === '#f2f2f2', placed = this.dipole.box ? [this.dipole.box] : [];
    ctx.font = '600 11px "Segoe UI", system-ui, sans-serif'; ctx.textAlign = 'left'; ctx.textBaseline = 'middle';
    const centre = vp.project(vp.target).z;
    const items = this.points.map((p) => ({ p, at: new THREE.Vector3(...p.position) })).filter((x) => !vp.clip.cuts(x.at))
      .map((x) => ({ ...x, s: vp.project(x.at) })).filter((x) => x.s.z < 1).sort((a, b) => a.s.z - b.s.z);
    for (const { p, s } of items) {
      const t = kcalText(p.kcal), w = ctx.measureText(t).width + 6;
      const box = [7, -7 - w].map((dx) => [s.x + dx, s.y - 8, s.x + dx + w, s.y + 8]).find((b) => !placed.some((o) => b[0] < o[2] && b[2] > o[0] && b[1] < o[3] && b[3] > o[1]));
      if (!box) continue;   // the list has them all
      placed.push(box);
      ctx.globalAlpha = s.z > centre ? 0.55 : 1;
      ctx.fillStyle = dark ? 'rgba(20,22,26,0.72)' : 'rgba(255,255,255,0.85)';
      ctx.beginPath(); ctx.roundRect(box[0], box[1], w, 16, 4); ctx.fill();
      ctx.fillStyle = TEXT[p.kind][dark ? 1 : 0]; ctx.fillText(t, box[0] + 3, s.y);
    }
    ctx.globalAlpha = 1;
  }
}

/** Shows or hides the extrema of `d` (d.espExtrema: {isovalue, points | error, busy, molecule}). */
export async function showESPExtrema(app, d, on, isovalue) {
  if (!d) return;
  if (!on) { d.espExtrema = null; if (d === app.active) app.espExtremaLayer.set([]); app.emit('esp-extrema', d); return; }
  const iso = isovalue || (d.density?.view?.kind === 'esp' && d.density.isovalue) || d.espExtrema?.isovalue || 0.002;
  if (d.espExtrema && !d.espExtrema.error && d.espExtrema.isovalue === iso) return;
  const mine = d.espExtrema = { isovalue: iso, busy: true, points: [], molecule: d.molecule };
  app.emit('esp-extrema', d);
  try {
    mine.points = (await requestWithProgress('analysis.espExtrema', { docId: d.docId, isovalue: iso }, { label: 'Looking for the extrema of the potential…', app })).points;
  } catch (e) { if (e.code === 'cancelled') { if (d.espExtrema === mine) showESPExtrema(app, d, false); return; } mine.error = e.message; }
  mine.busy = false;
  if (d.espExtrema !== mine) return;
  if (d === app.active) app.espExtremaLayer.set(mine.points);
  app.emit('esp-extrema', d);
}

/** The switch and the list, for the density row of the Orbitals tab. */
export function buildExtremaList(app, d) {
  const x = d.espExtrema;
  const box = h('input', { type: 'checkbox', checked: !!x, onchange: () => showESPExtrema(app, d, box.checked) });
  const el = h('div.esp-extrema', {}, h('label.check', { title: 'Mark the minima (red: where electrophiles go) and the maxima (blue: acidic hydrogens, σ-holes) of the potential on this surface' }, box, 'Minima and maxima'));
  if (!x) return el;
  if (x.busy) el.append(h('div.dens-info', {}, 'Computing…'));
  else if (x.error) el.append(h('div.dens-info', {}, x.error));
  else {
    const name = (i) => (d.molecule.atoms[i] ? `${d.molecule.atoms[i].symbol}${i + 1}` : '');
    const table = h('table.list.esp-list', {}, h('tr', {}, h('th', {}, ''), h('th.num', {}, 'kcal/mol'), h('th.num', {}, 'a.u.'), h('th', {}, 'Near')));
    for (const p of x.points) {
      table.append(h('tr', { onclick: () => app.setSelection([p.atom]), title: p.ring ? 'A ring around the axis of the molecule has this value' : 'Select the nearest atom' },
        h('td', {}, h('span.orb-dot.kept', { style: { background: COLOR[p.kind] } }), p.kind === 'max' ? 'max' : 'min'), h('td.num', {}, kcalText(p.kcal)),
        h('td.num', {}, p.value.toFixed(4).replace('-', '−')), h('td', {}, name(p.atom) + (p.ring ? ' (ring)' : ''))));
    }
    el.append(x.points.length ? table : h('div.dens-info', {}, 'None found.'), h('div.dens-info', {}, `On the surface at ${x.isovalue} e/bohr³`));
  }
  return el;
}

export function installESPExtrema(app) {
  app.espExtremaLayer = new ExtremaLayer(app.viewport, app.dipoleLayer);
  app.on('esp-extrema-command', (v) => showESPExtrema(app, app.active, v.show !== false, v.isovalue));
  const sync = () => {
    const d = app.active, x = d?.espExtrema;
    if (x && x.molecule !== d.molecule) { showESPExtrema(app, d, false); return; }
    app.espExtremaLayer.set(x?.points);
  };
  app.on('doc', sync); app.on('molecule', sync);
  // The surface was drawn at another isovalue: the extrema follow it.
  app.on('density-changed', (d) => { if (d.espExtrema && !d.density?.busy && d.density?.view?.kind === 'esp') showESPExtrema(app, d, true); });
}
