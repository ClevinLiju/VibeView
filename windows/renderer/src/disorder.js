// Inspector ▸ Crystal Sites, below Unit Cell: which alternative positions of a disordered structure are shown (engine
// crystal.setDisorder; the molecule holds the atoms shown, so formula and exports follow), and thermal ellipsoids
// (ellipsoid-layer.js). Also the notice for XYZ files whose coordinates look like nm or bohr (doc.unitHint).
import * as THREE from 'three';
import { h, clear, select, toast } from './dom.js';
import { request } from './api.js';
import { siteShape } from './ellipsoid-layer.js';

/** Atoms of a minor component fade toward the background while the major one is shown too. */
export function fadeMinor(vp, colors) {
  const parts = vp.molecule?.disorder?.assemblies;
  if (!parts) return;
  const bg = vp.backgroundColor();
  vp.molecule.atoms.forEach((a, i) => {
    const g = a.alt && parts[a.alt[0]];
    if (g && colors[i] && a.alt[1] !== g.major && g.components[g.major]?.shown) colors[i] = new THREE.Color().copy(colors[i]).lerp(bg, 0.62);
  });
}

async function setDisorder(app, params) {
  const d = app.active; if (!d) return;
  try {
    const r = await request('crystal.setDisorder', { docId: d.docId, ...params });
    app.applyMolecule(d, r.molecule, r.summary, { keepSelection: false });
    d.dirty = true; app.updateTitle();
    app.status(r.message);
  } catch (e) { app.error('Could not change the components shown', e); }
}

export function toggleEllipsoids(app, percent) {
  const vp = app.viewport;
  if (!vp.molecule?.atoms.some((a) => a.u)) { toast('This structure has no displacement parameters (a CIF with Uij, a PDB file with ANISOU).', { kind: 'warn' }); return; }
  // Off, on at 50 %, or at the percentage given.
  const on = percent ?? (vp.ellipsoids.active() ? 0 : vp.options.ellipsoids || 50);
  vp.setOptions(on ? { ellipsoids: on, style: 'ballAndStick' } : { ellipsoids: 0 });
}

export function buildSitesSection(app) {
  const vp = app.viewport;
  const rows = h('div', { style: { maxHeight: '190px', overflowY: 'auto' } });
  const text = h('div.cell-note.selectable');
  const all = h('div.row', {}, h('span.grow', {}, 'Alternative positions'),
    h('button.btn.small', { title: 'Show the component with the highest occupancy of each assembly', onclick: () => setDisorder(app, { show: 'major' }) }, 'Major'),
    h('button.btn.small', { title: 'Show every component; minor ones are faded', onclick: () => setDisorder(app, { show: 'all' }) }, 'All'));
  const parts = h('div', {}, all, rows, text);
  const show = h('input.vv-switch', { type: 'checkbox', 'aria-label': 'Thermal ellipsoids', onchange: () => toggleEllipsoids(app, show.checked ? Number(percent.value) || 50 : 0) });
  const percent = h('input.cell-n', { type: 'number', min: 1, max: 99, step: 1, value: 50, 'aria-label': 'Probability in per cent', title: 'Probability that the atom is inside its ellipsoid (often 30, 50 or 90 %)',
    onchange: () => { percent.value = Math.min(99, Math.max(1, Number(percent.value) || 50)); if (vp.ellipsoids.active()) toggleEllipsoids(app, Number(percent.value)); } });
  const note = h('div.cell-note');
  const thermal = h('div', {}, h('label.tc-switch-row', { title: 'Draw atoms as displacement ellipsoids, in ball and stick' }, h('span', {}, 'Thermal ellipsoids'), show),
    h('div.row.cell-super', {}, h('span.grow', {}, 'Probability'), percent, h('span.cell-x', {}, '%')), note);
  const section = h('div.section', {}, h('h3', {}, 'Crystal Sites'), parts, thermal);

  const refreshEllipsoids = () => {
    show.checked = vp.ellipsoids.active();
    if (vp.options.ellipsoids > 0) percent.value = vp.options.ellipsoids;
  };
  const refresh = () => {
    const m = app.active?.molecule, groups = m?.disorder?.assemblies || [], hasU = !!m?.atoms.some((a) => a.u);
    section.hidden = !groups.length && !hasU;
    parts.hidden = !groups.length; thermal.hidden = !hasU;
    clear(rows);
    groups.forEach((g, k) => {
      const shown = g.components.map((c, i) => (c.shown ? i : -1)).filter((i) => i >= 0);
      const options = [...g.components.map((c, i) => ({ value: String(i), label: c.name + (c.occupancy == null ? '' : ` · ${Math.round(c.occupancy * 100)} %`) })), { value: 'all', label: 'All' }];
      const pick = select(options, shown.length === 1 ? String(shown[0]) : 'all', (v) => setDisorder(app, v === 'all' ? { show: 'all', assembly: k } : { show: 'component', component: Number(v), assembly: k }));
      pick.setAttribute('aria-label', `Component of ${g.name}`);
      rows.append(h('div.row', {}, h('span.grow', { title: g.sites || g.name, style: { overflow: 'hidden', textOverflow: 'ellipsis', whiteSpace: 'nowrap' } }, g.sites ? `${g.name} (${g.sites})` : g.name), pick));
    });
    text.textContent = groups.length ? `${m.disorder.text[0].toUpperCase()}${m.disorder.text.slice(1)}. Formula and exports cover the atoms shown.` : '';
    if (hasU) {
      const n = { fixed: 0, npd: 0, sphere: 0, ellipsoid: 0 };
      for (const a of m.atoms) n[siteShape(a)]++;
      note.textContent = `${n.ellipsoid} ellipsoids, ${n.sphere} isotropic spheres, ${n.fixed} small spheres (hydrogen or no data)${n.npd ? `; ${n.npd} not positive definite, marked NPD` : ''}`;
      note.classList.toggle('warn', n.npd > 0);
    }
    refreshEllipsoids();
  };
  app.on('doc', refresh);
  app.on('molecule', refresh);
  app.on('options', refreshEllipsoids);
  app.on('ellipsoids-command', (v) => toggleEllipsoids(app, v.on ? (v.probability ? v.probability * 100 : vp.options.ellipsoids || 50) : 0));
  app.on('doc', () => unitNotice(app));
  refresh();
  return section;
}

/** Once per document: an XYZ file states no unit, and this one looks like nm or bohr. Nothing changes unless asked for. */
async function unitNotice(app) {
  const d = app.active;
  if (!d || d.unitAsked || d.summary?.format !== 'xyz') return;
  d.unitAsked = true;
  let hint;
  try { hint = await request('doc.unitHint', { docId: d.docId }); } catch { return; }   // a hint only: no answer, no notice
  if (!hint?.unit || app.active !== d) return;
  const nm = hint.unit === 'nm';
  toast(`The coordinates of ${d.name} look like ${nm ? 'nanometres' : 'bohr'}, but XYZ files are read as Å.`, {
    kind: 'warn', timeout: 0,
    action: { label: nm ? 'Scale ×10' : 'Convert from bohr', run: async () => {
      try {
        const r = await request('doc.convertUnits', { docId: d.docId, from: hint.unit });
        app.applyMolecule(d, r.molecule, r.summary, { fit: true });
        d.dirty = true; app.updateTitle();
        app.status(`Converted from ${hint.unit} to Å (Undo takes it back)`);
      } catch (e) { app.error('Could not convert the coordinates', e); }
    } },
  });
}
