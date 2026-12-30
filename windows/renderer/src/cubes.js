// Cube files of what the view shows, and sums and differences of volumes (Orbitals tab ▸ Volume, console `cube`). The engine
// computes and writes them (cube.save, cube.combine; Methods+Cube.swift); a combined volume joins the document's volumes and is
// drawn like those of a cube file that was opened.
import { h, modal, select, toast } from './dom.js';
import { api, requestWithProgress } from './api.js';
import { saveFileDialog } from './save-dialog.js';

const fileOf = (p) => String(p).split(/[\\/]/).pop();

/** What the view shows, as cube.save takes it: {what, name}, or {reason} when that is not one volume; null when nothing is shown. */
export function shownField(d) {
  const o = d.shownOrbital, v = d.density?.busy || d.density?.failed ? null : d.density?.view;
  if (o) return { what: { orbital: o.index, spin: o.spin, ...(o.localized ? { localized: true, method: o.method } : {}) }, name: `${o.localized ? 'lmo' : 'mo'}${o.index + 1}${o.spin === 'beta' ? 'b' : ''}` };
  if (v?.kind === 'nci' || v?.kind === 'holeElectron') return { reason: 'This picture is made of two fields. Show one of them (for example the difference density, or the hole NTO) to save a cube file.' };
  if (v?.state != null) return { what: { state: v.state, kind: v.kind }, name: `s${v.state + 1}-${v.kind}` };
  if (v) return { what: { density: v.kind }, name: v.kind === 'total' ? 'density' : v.kind };
  const vol = d.surfaces.find((s) => s.volume)?.volume;
  return vol ? { what: { volume: vol }, name: vol.replace(/[^\w.-]+/g, '_') } : null;
}

async function saveCube(app, d) {
  const f = shownField(d);
  if (!f?.what) { app.status(f?.reason || 'Show an orbital, a density or a volume first.'); return; }
  const p = await saveFileDialog({ title: 'Save cube file', defaultPath: `${d.name.replace(/\.[^.]+$/, '')}-${f.name}.cube`, filters: [{ name: 'Gaussian cube file', extensions: ['cube', 'cub'] }] });
  if (!p) return;
  try {
    // The potential has no short cuts: every point sums over all the orbital pairs, so it goes on the coarse grid.
    const r = await requestWithProgress('cube.save', { docId: d.docId, path: p, what: f.what, quality: f.what.density === 'esp' ? 'draft' : app.settings.orbitalLook.quality || 'normal' }, { label: `Saving ${fileOf(p)}…`, app });
    toast(`Saved ${fileOf(r.path)} (${r.info})`, { kind: 'ok' });
  } catch (e) { if (e.code !== 'cancelled') app.error('Couldn’t save the cube file', e); }
}

function combineDialog(app, d) {
  const vols = d.summary.volumeNames || [], OTHER = '\u0000file';
  const side = (k) => {
    const s = { path: null };
    const pick = select([...vols.map((v) => ({ value: v, label: v })), { value: OTHER, label: 'Cube file…' }], vols[k] ?? vols[0] ?? OTHER, () => refresh());
    const button = h('button.btn', { onclick: async () => { const p = (await api.openFileDialog({ title: 'Cube file', defaultPath: d.path || undefined, filters: [{ name: 'Gaussian cube file', extensions: ['cube', 'cub'] }] }))?.[0]; if (p) { s.path = p; refresh(); } } });
    const scale = h('input', { type: 'number', step: 'any', value: 1, 'aria-label': 'Scale factor', style: { width: '64px' } });
    const refresh = () => { button.hidden = pick.value !== OTHER; button.textContent = s.path ? fileOf(s.path) : 'Choose…'; };
    pick.ariaLabel = k ? 'Second volume' : 'First volume';
    refresh();
    s.el = [scale, h('span', {}, '×'), pick, button];
    s.scale = () => Number(scale.value);
    s.of = () => (pick.value === OTHER ? s.path && { path: s.path } : { volume: pick.value });
    return s;
  };
  const a = side(0), b = side(1), msg = h('div.nmr-warn');
  const op = select([{ value: '-1', label: '−' }, { value: '1', label: '+' }, { value: '0', label: '(alone)' }], '-1', () => { rowB.hidden = op.value === '0'; });
  op.ariaLabel = 'Add or subtract';
  const rowB = h('span.cube-side', {}, b.el);
  const go = h('button.btn.primary', { onclick: async () => {
    const A = a.of(), two = op.value !== '0', B = two ? b.of() : null;
    if (!A || (two && !B)) { msg.textContent = 'Choose the cube file.'; return; }
    if (!a.scale() || (two && !b.scale())) { msg.textContent = 'The scale factors must be numbers other than 0.'; return; }
    go.disabled = true; msg.textContent = '';
    try {
      const r = await requestWithProgress('cube.combine', { docId: d.docId, a: A, scaleA: a.scale(), ...(two ? { b: B, scaleB: Number(op.value) * b.scale() } : {}) }, { label: 'Combining volumes…', app });
      d.summary = r.summary; dlg.close();
      app.emit('volumes-changed', d); app.emit('show-volume', d, r.name);
      app.status(`${r.name}: ${r.info}`);
    } catch (e) { msg.textContent = e.message; go.disabled = false; }
  } }, 'Combine');
  const dlg = modal('Combine volumes', h('div.cube-combine', {}, h('span.cube-side', {}, a.el), op, rowB, msg,
    h('p.orb-popup-note', {}, 'Both volumes must be on the same grid. The result joins the volumes of this document; Save Cube… writes it to a file.')),
  { width: 640, footer: [h('button.btn', { onclick: () => dlg.close() }, 'Cancel'), go] });
}

/** The volume picker of the Orbitals tab with Save Cube… and Combine…; `draw(name)` shows a volume. */
export function buildVolumeRow(app, d, draw) {
  const el = h('div.cube-row');
  const render = (chosen) => {
    const vols = d.summary.volumeNames || [];
    const sel = vols.length ? select(vols, chosen ?? vols[0], () => {}) : null;
    if (sel) sel.ariaLabel = 'Volume';
    el.replaceChildren(...[
      sel ? h('div.row', {}, h('label', {}, 'Volume'), sel, h('button.btn.small', { onclick: () => draw(sel.value) }, 'Show')) : null,
      h('div.btn-row', {}, save, h('button.btn.small', { title: 'Add, subtract or scale volumes on the same grid: two cube files, or volumes of this document', onclick: () => combineDialog(app, d) }, 'Combine Volumes…')),
    ].filter(Boolean));
    sync();
  };
  const save = h('button.btn.small', { onclick: () => saveCube(app, d) }, 'Save Cube…');
  const sync = () => { const f = shownField(d); save.disabled = !f?.what; save.title = f?.reason || (f ? 'Save what is shown as a Gaussian cube file' : 'Show an orbital, a density or a volume to save it as a cube file'); };
  render();
  const offs = [app.on('volumes-changed', (doc) => { if (doc === d) render(d.summary.volumeNames.at(-1)); }),
    ...['orbitals-shown', 'density-changed', 'volume-shown'].map((ev) => app.on(ev, (doc) => { if (doc === d) sync(); })),
    app.on('show-volume', (doc, name) => { if (doc === d) { render(name); draw(name); } })];
  el.dispose = () => { for (const f of offs) f(); };
  return el;
}

export function installCubes(app) {
  app.on('volume-command', (v) => {
    const d = app.active;
    if (!d || !v.show) return;
    app.emit('results-tab', 'orbitals');   // builds the tab, whose volume row draws it
    app.emit('show-volume', d, v.show);
  });
}
