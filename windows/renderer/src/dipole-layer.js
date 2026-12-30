// The dipole moment as an arrow in the 3D view (Summary ▸ Dipole arrow, console `dipole show`): from the negative to the
// positive side, 1 Å per debye, through the centre of nuclear charge, with its size in debye. The engine turns the vector
// from the orientation of the file to the one shown (analysis.dipole, Methods+Dipole.swift) or says why it can't; the arrow
// is asked for again when the structure changes, and put away while a trajectory shows another geometry.
import * as THREE from 'three';
import { h } from './dom.js';
import { request } from './api.js';

const COLOR = '#d6409f', ON_LIGHT = '#a81e74';
const UP = new THREE.Vector3(0, 1, 0);
const v3 = (a) => new THREE.Vector3(a[0], a[1], a[2]);

class DipoleLayer {
  constructor(vp) {
    this.vp = vp;
    this.group = new THREE.Group(); this.group.name = 'vibeview.dipole';
    vp.scene.add(this.group);
    (vp.aoExcluded ||= []).push(this.group);
    (vp.overlayDrawers ||= []).push((ctx) => this.drawLabel(ctx));
    // Over the atoms, which would hide most of the arrow of a small molecule.
    this.mat = new THREE.MeshStandardMaterial({ color: new THREE.Color(COLOR), roughness: 0.45, depthTest: false, transparent: true });
    this.shaft = new THREE.Mesh(new THREE.CylinderGeometry(1, 1, 1, 24), this.mat);
    this.head = new THREE.Mesh(new THREE.ConeGeometry(1, 1, 32), this.mat);
    this.shaft.renderOrder = 998; this.head.renderOrder = 999;
    this.group.add(this.shaft, this.head);
    this.set(null);
    vp.onFrame(() => this.follow());
  }
  set(data) {
    this.data = data; this.version = -1;
    this.group.visible = !!data;
    if (data) {
      this.at = this.vp.positions.map((p) => p.clone());
      const v = v3(data.vector), L = v.length(), u = v.clone().normalize(), c = v3(data.centre);
      const head = Math.min(0.45, 0.45 * L), r = Math.min(0.07, 0.12 * L);
      this.tip = c.clone().addScaledVector(u, L / 2); this.middle = c;
      this.shaft.quaternion.setFromUnitVectors(UP, u); this.head.quaternion.copy(this.shaft.quaternion);
      this.shaft.position.copy(c).addScaledVector(u, -head / 2); this.shaft.scale.set(r, L - head, r);
      this.head.position.copy(c).addScaledVector(u, (L - head) / 2); this.head.scale.set(2.6 * r, head, 2.6 * r);
    }
    this.vp.dirty = true;
  }
  /** Another geometry on the view (a frame of a trajectory) than the one the arrow is for: no arrow. A vibration keeps it. */
  follow() {
    const vp = this.vp;
    if (!this.data || vp.positionsVersion === this.version) return;
    this.version = vp.positionsVersion;
    const on = !!vp.vibration || (vp.positions.length === this.at.length && vp.positions.every((p, i) => p.distanceToSquared(this.at[i]) < 0.0025));
    if (on !== this.group.visible) { this.group.visible = on; vp.dirty = true; }
  }
  drawLabel(ctx) {
    this.box = null;   // where the label is: the values of esp-extrema.js keep clear of it
    if (!this.data || !this.group.visible || this.vp.clip.cuts(this.tip)) return;
    const s = this.vp.project(this.tip);
    if (s.z >= 1) return;
    const dark = this.vp.foreground() === '#f2f2f2', t = `${this.data.magnitude.toFixed(2)} D`;
    ctx.font = '600 12px "Segoe UI", system-ui, sans-serif'; ctx.textAlign = 'left'; ctx.textBaseline = 'middle';
    const w = ctx.measureText(t).width, x = s.x < this.vp.project(this.middle).x ? s.x - w - 16 : s.x + 8;   // beyond the tip
    this.box = [x, s.y - 8, x + w + 8, s.y + 8];
    ctx.fillStyle = dark ? 'rgba(20,22,26,0.72)' : 'rgba(255,255,255,0.82)';
    ctx.beginPath(); ctx.roundRect(x, s.y - 8, w + 8, 16, 4); ctx.fill();
    ctx.fillStyle = dark ? '#ff8fd0' : ON_LIGHT; ctx.fillText(t, x + 4, s.y);
  }
}

/** Shows or hides the arrow of `d` (d.dipole: {data | reason, molecule}). */
export async function showDipole(app, d, on) {
  if (!d) return;
  d.dipoleShown = on;
  if (!on) { if (d === app.active) app.dipoleLayer.set(null); app.emit('dipole-changed', d); return; }
  const mol = d.molecule;
  if (d.dipole?.molecule !== mol) {
    if (d === app.active) app.dipoleLayer.set(null);
    let r;
    try { r = await request('analysis.dipole', { docId: d.docId }); } catch (e) { r = { available: false, reason: e.message }; }
    if (d.molecule !== mol || !d.dipoleShown) return;   // a newer structure asks again
    if (r.available && r.magnitude < 0.005) r = { available: false, reason: 'The dipole moment is zero.' };
    d.dipole = { ...r, molecule: mol };
    if (!r.available) app.status(`No dipole arrow: ${r.reason}`);
  }
  if (d === app.active) app.dipoleLayer.set(d.dipole.available ? d.dipole : null);
  app.emit('dipole-changed', d);
}

/** Summary tab: the switch, with the convention, the origin of a charged molecule, or why there is no arrow. */
export function buildDipoleRow(app, d) {
  const box = h('input', { type: 'checkbox', onchange: () => showDipole(app, d, box.checked) });
  const note = h('span.dipole-note');
  const el = h('div.dipole-row', {}, h('label.check', { title: 'From the negative to the positive side (chemists’ arrows point the other way), 1 Å per debye' }, box, 'Dipole arrow'), note);
  const render = () => {
    box.checked = !!d.dipoleShown;
    const x = d.dipoleShown ? d.dipole : null;
    note.textContent = !x ? '' : !x.available ? x.reason : `From − to +, 1 Å per debye.${x.originNote ? ' ' + x.originNote : ''}`;
  };
  render();
  const off = app.on('dipole-changed', (doc) => { if (!el.isConnected) off(); else if (doc === d) render(); });   // the tab was built again
  return el;
}

export function installDipole(app) {
  app.dipoleLayer = new DipoleLayer(app.viewport);
  app.on('dipole-command', (v) => showDipole(app, app.active, v.show !== false));
  let timer = 0;
  const again = () => {
    const d = app.active;
    clearTimeout(timer);
    if (!d?.dipoleShown) { if (app.dipoleLayer.data) app.dipoleLayer.set(null); return; }
    if (d.dipole?.molecule === d.molecule) { app.dipoleLayer.set(d.dipole.available ? d.dipole : null); return; }
    app.dipoleLayer.set(null);
    timer = setTimeout(() => showDipole(app, d, true), 200);
  };
  app.on('doc', again); app.on('molecule', again);
}
