// Auto-optimise while editing (macOS AutoOptimize.swift, 6dae04d/18e2754). After each edit of the active document the
// structure relaxes: with ORCA 7, one SURFF run per edit (engine autoopt.surff, options in Settings ▸ Auto-Optimise);
// otherwise, or when SURFF is switched off, UFF in short bursts (autoopt.uff) so the atoms visibly settle. The engine
// merges every relaxation step into one "Auto-Optimise" undo step. A new edit stops a running SURFF run (the engine
// watches the document) and starts again from the edited structure. A SURFF failure falls back to UFF for that
// structure; after three failures in a row UFF is used for the rest of the session's auto-optimise run.
// Turned on from Build ▸ Auto-Optimise While Editing, the Place card, the palette, or the console (`autoopt`).
import { request } from './api.js';
import { toast } from './dom.js';

export const AUTO_OPT_DEFAULTS = { forceField: 'surff', optimizer: 'L-Opt', convergence: 'normal', maxIterations: 1000, folder: '', deleteConverged: true };
export const ATOM_LIMIT = 500;   // MolCommand CommandRegistry.autoOptimizeAtomLimit
const UFF_BURST_STEPS = 8;
const UFF_MAX_BURSTS = 150;
const SURFF_FAILURE_LIMIT = 3;   // MolCompute SURFFRetry.limit

export function autoOptSettings(app) { return { ...AUTO_OPT_DEFAULTS, ...(app.settings.autoOptimise || {}) }; }

export function installAutoOptimise(app) {
  const st = {
    on: false, gen: 0, running: false, orcaMajor: null,
    failures: 0, uffForRest: false, failedTopologies: new Set(),
  };
  /** Ends the current relaxation (a new gen: its next result is dropped). */
  const stop = () => {
    st.gen++;
    if (st.running) { st.running = false; app.emit('auto-optimise-running', false); }
  };
  const topologyKey = (m) => `${m.atoms.map((a) => a.z).join(',')}|${(m.bonds || []).map((b) => `${b.a}-${b.b}`).join(',')}`;
  const surffWanted = () => autoOptSettings(app).forceField !== 'uff';

  async function orcaMajor() {
    if (st.orcaMajor != null) return st.orcaMajor;
    try { st.orcaMajor = (await request('calc.orcaVersion'))?.major ?? 0; } catch { st.orcaMajor = 0; }
    return st.orcaMajor;
  }

  function set(on, forceField) {
    if (forceField === 'uff' || forceField === 'surff') {
      app.settings.autoOptimise = { ...autoOptSettings(app), forceField };
      app.saveSettingsSoon();
    }
    const now = on ?? !st.on;
    const d = app.active;
    if (now && d && d.molecule.atoms.length > ATOM_LIMIT) { toast(`Auto-optimise runs for up to ${ATOM_LIMIT} atoms.`, { kind: 'warn' }); return; }
    st.on = now;
    st.failures = 0; st.uffForRest = false; st.failedTopologies.clear();
    st.orcaMajor = null;   // the ORCA path may have been set since
    stop();
    app.status(now ? `Auto-optimise on (${surffWanted() ? 'SURFF with ORCA 7, else UFF' : 'UFF'})` : 'Auto-optimise off');
    app.emit('auto-optimise', now);
    if (now) relax();
  }

  async function relax() {
    const d = app.active;
    if (!st.on || !d || d.molecule.atoms.length < 2 || d.molecule.atoms.length > ATOM_LIMIT) return;
    const gen = ++st.gen;
    const m = d.molecule;
    const useSurff = surffWanted() && !st.uffForRest && !st.failedTopologies.has(topologyKey(m)) && (await orcaMajor()) >= 7;
    if (gen !== st.gen || !st.on) return;
    st.running = true; app.emit('auto-optimise-running', true);
    try {
      if (useSurff) await relaxSURFF(d, gen, m); else await relaxUFF(d, gen);
    } finally {
      if (gen === st.gen) { st.running = false; app.emit('auto-optimise-running', false); }
    }
  }

  async function relaxUFF(d, gen) {
    for (let i = 0; i < UFF_MAX_BURSTS; i++) {
      if (gen !== st.gen || !st.on || app.active !== d) return;
      let r;
      try { r = await request('autoopt.uff', { docId: d.docId, steps: UFF_BURST_STEPS }); } catch (e) { app.status(`Auto-optimise (UFF) stopped: ${e.message}`); return; }
      if (gen !== st.gen) return;   // an edit came in meanwhile: the next relaxation takes over
      if (r.molecule) { app.applyMolecule(d, r.molecule, r.summary, { keepSelection: true }); d.dirty = true; app.updateTitle(); }
      if (r.converged || !r.moved) { if (r.energy != null) app.status(`Auto-optimised (UFF), E = ${r.energy.toFixed(2)} kcal/mol`); return; }
      await new Promise((res) => requestAnimationFrame(res));
    }
  }

  async function relaxSURFF(d, gen, m) {
    const o = autoOptSettings(app);
    app.status('Auto-optimising with SURFF (ORCA 7)…');
    let r;
    try {
      r = await request('autoopt.surff', { docId: d.docId, optimizer: o.optimizer, convergence: o.convergence, maxIterations: Number(o.maxIterations) || 0,
        folder: o.folder || undefined, name: d.name, deleteConverged: o.deleteConverged !== false });
    } catch (e) {
      if (gen !== st.gen) return;
      // Fall back to UFF for this structure; three failures in a row: UFF for the rest of the run.
      st.failures++; st.failedTopologies.add(topologyKey(m));
      if (st.failures >= SURFF_FAILURE_LIMIT) { st.uffForRest = true; toast(`SURFF failed ${SURFF_FAILURE_LIMIT} times in a row; auto-optimise uses UFF until it is turned off and on again. (${e.message})`, { kind: 'warn', timeout: 9000 }); }
      app.status(`SURFF failed (${e.message}); relaxing with UFF`);
      await relaxUFF(d, gen);
      return;
    }
    if (gen !== st.gen || r.stopped) return;
    st.failures = 0;
    const a = await request('autoopt.apply', { docId: d.docId, positions: r.positions }).catch(() => null);
    if (gen !== st.gen || !a?.applied) return;
    app.applyMolecule(d, a.molecule, a.summary, { keepSelection: true }); d.dirty = true; app.updateTitle();
    const e = typeof r.energy === 'number' ? `, E = ${r.energy.toFixed(6)} Eh` : '';
    app.status(`Auto-optimised with SURFF${e} (${(r.seconds || 0).toFixed(1)} s)${r.converged ? '' : ' — not converged'}`);
  }

  // Every edit of the active document (app.edit) starts a new relaxation; undo/redo and clean-up don't.
  const edit = app.edit.bind(app);
  app.edit = async (op, opts) => {
    const r = await edit(op, opts);
    if (r && st.on && op?.type !== 'cleanUp') relax();
    return r;
  };
  // Undo and redo during a relaxation stop it; it would relax the restored structure again and drop the redo steps.
  for (const k of ['undo', 'redo']) {
    const run = app[k].bind(app);
    app[k] = () => { stop(); return run(); };
  }
  let shown = app.active;
  app.on('docs', () => { if (app.active !== shown) { shown = app.active; stop(); } });   // another tab: its run stops

  app.autoOptimise = { set, get on() { return st.on; }, get running() { return st.running; } };
}

const DEFAULT_CALC_FOLDER = '%USERPROFILE%\\calcs\\vibeview';

/**
 * Settings ▸ Calculations and Settings ▸ Auto-Optimise (settings-dialog.js passes its row builders). The calculations
 * folder goes to the engine (calc.setFolder); new jobs get <folder>\<name>-<program>-<time>, SURFF runs
 * <folder>\surff_runs unless a run folder is set.
 */
export function autoOptSettingsPage(app, section, { group, row, caption, check, select, h }) {
  const save = (patch) => { app.settings.autoOptimise = { ...autoOptSettings(app), ...patch }; app.saveSettingsSoon(); };
  const folderInput = (value, placeholder, onSet) => {
    const input = h('input', { type: 'text', value: value || '', placeholder, style: { flex: 1, minWidth: '240px' }, onchange: () => onSet(input.value.trim()) });
    const browse = h('button.btn', { onclick: async () => { const p = await window.vibeview.openFileDialog({ directory: true, title: 'Choose a folder' }); if (p?.[0]) { input.value = p[0]; onSet(p[0]); } } }, 'Choose…');
    const reset = h('button.btn', { title: 'Back to the default', onclick: () => { input.value = ''; onSet(''); } }, 'Default');
    return [input, browse, reset];
  };
  if (section === 'calculations') {
    return [group('Calculations folder',
      row('Folder', ...folderInput(app.settings.calcFolder, DEFAULT_CALC_FOLDER, (v) => {
        app.settings.calcFolder = v || undefined; app.saveSettingsSoon();
        request('calc.setFolder', { path: v || null }).catch(() => {});
      })),
      caption('Calculation Setup, xtb and SURFF runs write to a new folder here, named after the structure, the program and the time (no spaces), unless you choose another folder for a job.'))];
  }
  const o = autoOptSettings(app);
  const opt = (pairs, value, key, conv = (v) => v) => select(pairs.map(([v, label]) => ({ value: v, label })), value, (v) => save({ [key]: conv(v) }));
  const cycles = h('input', { type: 'number', min: 0, step: 100, value: o.maxIterations, style: { width: '90px' },
    onchange: () => save({ maxIterations: Math.max(0, Math.round(Number(cycles.value) || 0)) }) });
  return [
    group('Auto-Optimise',
      row('Force field', opt([['surff', 'SURFF with ORCA 7 (UFF without it)'], ['uff', 'UFF']], o.forceField, 'forceField')),
      caption('Relaxes the structure after every edit while Build ▸ Auto-Optimise While Editing is on (also `autoopt` in the console), for up to 500 atoms. Undo takes back the whole relaxation. When SURFF fails the structure is relaxed with UFF; after three failures in a row UFF is used until auto-optimise is turned off and on again.')),
    group('SURFF (ORCA 7)',
      row('Optimiser', opt([['L-Opt', 'L-Opt (fast, large structures)'], ['Opt', 'Opt (standard)']], o.optimizer, 'optimizer')),
      row('Convergence', opt([['loose', 'Loose'], ['normal', 'Normal'], ['tight', 'Tight']], o.convergence, 'convergence')),
      row('Maximum cycles', cycles, h('span.settings-caption', {}, '0: ORCA’s default')),
      row('Run folder', ...folderInput(o.folder, `${app.settings.calcFolder || DEFAULT_CALC_FOLDER}\\surff_runs`, (v) => save({ folder: v }))),
      check('Delete runs that converged', o.deleteConverged !== false, (v) => save({ deleteConverged: v })),
      caption('Each edit starts one SURFF run in its own folder; an edit made while it runs stops it. Runs that did not converge, or failed, are always kept so you can look at the output.')),
  ];
}
