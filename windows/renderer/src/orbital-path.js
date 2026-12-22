// Orbitals followed along an IRC, scan or optimisation (macOS PathOrbitalsStrip.swift): a strip under the Trajectory
// tab's chart. A single point per frame (xtb, or ORCA / Gaussian as a job) gives localised orbitals that the engine
// matches from frame to frame (Methods+OrbitalPath.swift); the ones that change most are kept on the view and follow
// the point slider.
//
// Per document: d.pathOrbitals = the reply of analysis.pathOrbitals, plus defaultFrame; d.pathOnView: the tab shows it.
import { h, clear, modal } from './dom.js';
import { api, request, requestWithProgress } from './api.js';
import { whenClosed } from './densities.js';
import { keptOf, keepReacting, toggleTrack, removeKept, refreshKept } from './orbitals.js';

const PROGRAMS = { xtb: 'xtb', orca: 'ORCA', gaussian: 'Gaussian' };
const running = new Map(); // doc -> cancel token of its run
const problems = new WeakMap();

const about = 'Intrinsic bond orbitals at every point, matched from point to point. The ones that change most take part in the reaction; they are kept on the view and follow the point slider. After Knizia and Klein, Angew. Chem. Int. Ed. 54, 5518 (2015).';

/** Runs the single points and keeps the reacting orbitals. Resolves to an error message or null. */
async function follow(app, d, program, options = {}) {
  if (running.has(d)) return null;
  running.set(d, null); problems.delete(d);
  app.emit('path-orbitals', d);
  let error = null;
  try {
    const r = await requestWithProgress('analysis.pathOrbitals', { docId: d.docId, program, ...options },
      { label: `Orbitals along the path (${PROGRAMS[program]})…`, app, onToken: (t) => running.set(d, t) });
    removeKept(app, d, (k) => k.track != null);
    d.pathOrbitals = r;
    keepReacting(app, d);
  } catch (e) { if (e.code !== 'cancelled') { error = e.message; problems.set(d, error); } }
  running.delete(d);
  app.emit('path-orbitals', d);
  return error;
}

function jobDialog(app, d, program, settings) {
  const title = PROGRAMS[program], n = settings.frameCount;
  const method = h('input', { type: 'text', value: settings.method, spellcheck: false });
  const basis = h('input', { type: 'text', value: settings.basis, spellcheck: false });
  const maxPoints = Math.max(2, Math.min(n, 60));
  const points = h('input', { type: 'number', min: 2, max: maxPoints, step: 1, value: Math.min(settings.maxPoints, maxPoints), style: { width: '70px' } });
  const cores = h('input', { type: 'number', min: 1, max: navigator.hardwareConcurrency || 64, step: 1, value: settings.nprocs, style: { width: '70px' } });
  const count = () => Math.max(2, Math.min(maxPoints, Math.round(Number(points.value) || 2)));
  const run = h('button.btn.primary', { onclick: () => {
    dlg.close();
    follow(app, d, program, { method: method.value.trim(), basis: basis.value.trim(), maxPoints: count(), nprocs: Math.max(1, Math.round(Number(cores.value) || 1)) });
  } });
  const update = () => { run.textContent = `Run ${count()} Single Points`; run.disabled = !method.value.trim(); };
  points.addEventListener('input', update); method.addEventListener('input', update);
  update();
  const row = (label, ...els) => h('div.row', {}, h('label', { style: { width: '80px', flex: 'none' } }, label), ...els);
  const dlg = modal(`Follow Orbitals with ${title}`, h('div.path-dialog', {},
    row('Method', method), row('Basis set', basis), row('Points', points, h('span.dim', {}, ` of ${n}`)), row('Cores', cores),
    h('p.dim', {}, 'One single point per point, run one after the other as a single job (watch or cancel it in Jobs); the orbitals are converted after each run and matched once all are done. Started from the document’s own level of theory when it states one.')),
  { width: 420, footer: [h('button.btn', { onclick: () => dlg.close() }, 'Cancel'), run] });
}

/** Menu with ticks, tooltips and disabled entries (the context menu has none of the latter two). */
function openMenu(anchor, items) {
  document.querySelector('.path-menu')?.remove();
  const done = () => { menu.remove(); document.removeEventListener('mousedown', outside, true); document.removeEventListener('keydown', onKey, true); };
  const outside = (e) => { if (!menu.contains(e.target)) done(); };
  const onKey = (e) => { if (e.key === 'Escape') { e.stopPropagation(); done(); } };
  const menu = h('div.ctxmenu.path-menu', { role: 'menu' }, items.map((it) => (it.sep ? h('div.sep')
    : h('button' + (it.disabled ? '.off' : ''), { type: 'button', role: 'menuitem', title: it.title || '', 'aria-disabled': String(!!it.disabled), onclick: () => { if (it.disabled) return; done(); it.run(); } },
      h('span.check', {}, it.checked ? '✓' : ''), it.label))));
  document.body.append(menu);
  const a = anchor.getBoundingClientRect(), r = menu.getBoundingClientRect();
  menu.style.left = `${Math.max(4, Math.min(a.left, window.innerWidth - r.width - 4))}px`;
  menu.style.top = `${a.top - r.height - 4 > 4 ? a.top - r.height - 4 : Math.min(a.bottom + 4, window.innerHeight - r.height - 4)}px`;
  document.addEventListener('mousedown', outside, true);
  document.addEventListener('keydown', onKey, true);
}

/** The strip for the player showing the profile (`prof`) or the steps. Returns {el, frame(), dispose()}. */
export function buildPathStrip(app, d, prof) {
  const el = h('div.path-strip', { hidden: true });
  let settings = null, programs = {}, disposed = false;
  function render() {
    clear(el);
    el.append(h('span.path-ico', { innerHTML: '<svg viewBox="0 0 24 24" width="16" height="16" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round"><circle cx="5" cy="6" r="2"/><circle cx="19" cy="18" r="2"/><path d="M7 6c9 0 1 12 10 12"/></svg>' }));
    const p = d.pathOrbitals;
    if (!p) {
      const busy = running.has(d);
      const btn = h('button.btn.small', { disabled: busy, title: about, onclick: () => openMenu(btn, ['xtb', 'orca', 'gaussian'].map((id) => ({
        label: !programs[id] ? `With ${PROGRAMS[id]} (not installed)` : id === 'xtb' ? 'With xtb (fast)' : `With ${PROGRAMS[id]}…`,
        disabled: !programs[id],
        title: !programs[id] ? `${PROGRAMS[id]} not installed` : id === 'xtb' ? 'A GFN2-xTB single point at each point (up to 60): seconds for small molecules.'
          : `A DFT single point with ${PROGRAMS[id]} at each point, run as a job (orbitals converted with ${id === 'orca' ? 'orca_2mkl' : 'formchk'}).`,
        run: () => (id === 'xtb' ? follow(app, d, id) : jobDialog(app, d, id, settings)),
      }))) }, busy ? 'Following Orbitals…' : 'Follow Orbitals Along the Path');
      el.append(btn);
      if (problems.has(d)) el.append(h('span.path-error', { title: problems.get(d) }, problems.get(d)));
      return;
    }
    const keptBy = new Map(keptOf(d).filter((k) => k.track != null).map((k) => [k.track, k]));
    el.append(h('span.dim', {}, 'Orbitals'), h('div.path-chips', {}, p.tracks.slice(0, 8).map((t, i) => {
      const k = keptBy.get(i);
      return h('button.path-chip' + (k ? '.on' : ''), { type: 'button', onclick: () => toggleTrack(app, d, i),
        title: `Changes by ${t.change.toFixed(2)} of an electron pair along the path. Click to ${k ? 'remove it from' : 'keep it on'} the view.` },
      h('i', { style: k ? { background: k.color } : {} }), t.title);
    })));
    const more = h('button.icon-btn', { title: 'Every orbital along the path, with how much it changes', innerHTML: '&#x22EF;', onclick: () => openMenu(more, [
      ...p.tracks.map((t, i) => ({ label: `${t.title}  (${t.change.toFixed(2)})`, checked: keptBy.has(i), run: () => toggleTrack(app, d, i) })),
      { sep: true }, { label: 'Show Reacting', run: () => keepReacting(app, d) }, { label: 'Clear', run: () => removeKept(app, d, (k) => k.track != null) },
      { label: 'Compute Again…', run: () => { removeKept(app, d, (k) => k.track != null); d.pathOrbitals = null; request('analysis.clearPathOrbitals', { docId: d.docId }).catch(() => {}); render(); } },
    ]) });
    el.append(more);
  }
  const mine = (doc) => { if (doc === d && settings) render(); };
  const offs = ['path-orbitals', 'kept-changed', 'kept-color'].map((ev) => app.on(ev, mine));
  (async () => {
    try { [settings, programs] = await Promise.all([request('analysis.pathOrbitalSettings', { docId: d.docId }), request('calc.programs')]); } catch { return; }
    // The path is the profile's points when they all have a geometry, else the steps: only that player shows the strip.
    if (disposed || settings.frameCount < 2 || settings.fromProfile !== prof) return;
    el.hidden = false; d.pathOnView = true;
    render(); refreshKept(app, d); app.emit('kept-changed', d);
  })();
  return {
    el,
    frame() { app.emit('path-frame', d); },
    dispose() {
      disposed = true; for (const f of offs) f();
      if (d.pathOnView) { d.pathOnView = false; refreshKept(app, d); app.emit('kept-changed', d); }
    },
  };
}

/** Console `orbital path [xtb|orca|gaussian|off|on]`. Call once. */
export function installPathOrbitals(app) {
  whenClosed(app, (d) => { const t = running.get(d); if (t != null) api.cancel(t); });
  app.on('path-command', async (d, mode) => {
    if (mode === 'off') { removeKept(app, d, (k) => k.track != null); return; }
    const pathTab = d.cache.traj || (d.cache.traj = {});
    pathTab.source = 'profile';   // falls back to the steps when there is no profile
    app.emit('results-tab', 'trajectory');
    if (d.pathOrbitals && (mode === 'on' || mode === 'reacting')) { keepReacting(app, d); return; }
    const error = await follow(app, d, PROGRAMS[mode] ? mode : 'xtb');
    if (error) app.consolePrint?.(error, 'error');
  });
}
