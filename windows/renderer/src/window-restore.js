// Reopen documents after quit, offer them back after a crash (macOS 412ed36 WindowRestore / SessionStore).
//
// The open documents (tabs) are kept in a session file in the app's settings folder (%APPDATA%\VibeView\
// restore.vibeview, written by the engine's session.save, so unsaved changes, camera, measurements and the active tab
// come back). While VibeView runs it is rewritten a few seconds after documents change: that copy is only for crash
// recovery. The main process (main/main.js) leaves a marker file while the app runs; if it is still there at the next
// start the last run did not exit cleanly, and VibeView asks "Restore previous documents?" whatever the setting says.
// On a normal quit (after the save prompts) the file is written once more if the setting reopens the documents, and
// deleted otherwise, so the next start is an empty document.
// Setting: app.settings.startWith 'empty' (default, also when missing) or 'reopen', Settings ▸ General ▸ Start.
import { api, engine, request } from './api.js';
import { h, modal, toast } from './dom.js';
import { mdView, restoreMD } from './md.js';
import { orbitalsView, restoreOrbitals } from './orbitals.js';

const SAVE_DELAY_MS = 3000;

const enabled = (app) => app.settings.startWith === 'reopen';
const worthKeeping = (d) => !!(d.path || d.molecule?.atoms?.length);

/** Writes the restore file now (or removes it when there is nothing to reopen). */
async function saveNow(app, { force = false } = {}) {
  const info = app._restoreInfo;
  if (!info?.path || (app.noPersist && !force)) return;
  const docs = app.docs.filter(worthKeeping);
  if (!docs.length) { await api.restoreClear?.(); return; }
  const { colorScheme, uniformColor, background, ...renderOptions } = app.settings.view;
  if (app.active && app.docs.includes(app.active) && app.active.molecule?.atoms.length) app.active.camera = app.viewport.getCameraState();
  const views = {};
  for (const d of docs) {
    views[d.docId] = {
      renderOptions, frameIndex: d.frame, camera: d.camera || null, dirty: !!d.dirty, name: d.name, active: d === app.active,
      monitors: d.measurements.map((m) => ({ atoms: m.atoms, kind: m.kind })),
      ...mdView(d),   // MD trajectory and frame (md.js)
      ...orbitalsView(d),   // kept orbitals and localisation (orbitals.js)
    };
  }
  try { await request('session.save', { path: info.path, docs: docs.map((d) => d.docId), views }); } catch { /* engine busy or restarting */ }
}

function scheduleSave(app) {
  if (!app._restoreInfo || app.noPersist) return;
  clearTimeout(app._restoreT);
  app._restoreT = setTimeout(() => saveNow(app), SAVE_DELAY_MS);
}

/** Opens the documents of the restore file; true if any came back. */
async function loadRestore(app, path) {
  const r = await request('session.load', { path, network: 'allow' });   // our own file: documents the user had open
  const blank = app.active && !app.active.path && !app.active.dirty && !app.active.molecule.atoms.length ? app.active : null;
  let last = null; let active = null;
  for (const e of r.docs || []) {
    const sum = e.summary || e;
    if (!sum?.docId) continue;
    const m = await engine.molecule(sum.docId);
    const v = e.view && typeof e.view === 'object' ? e.view : {};
    const d = app.makeDoc(sum, m, sum.path);
    if (!sum.path && typeof v.name === 'string' && v.name) d.name = v.name;
    d.dirty = !!v.dirty;
    restoreMD(app, d, v);   // md.js
    restoreOrbitals(app, d, v);
    if (v.camera && Array.isArray(v.camera.target) && Array.isArray(v.camera.orientation) && Number.isFinite(v.camera.distance)) d.camera = v.camera;
    for (const mon of Array.isArray(v.monitors) ? v.monitors : []) {
      const atoms = Array.isArray(mon) ? mon : mon?.atoms;
      if (Array.isArray(atoms) && atoms.length >= 2 && atoms.length <= 4 && atoms.every((i) => Number.isInteger(i) && i >= 0 && i < m.atoms.length)) {
        d.measurements.push({ atoms, ...app.measureValue(m, atoms) });
      }
    }
    last = d;
    if (v.active) active = d;
  }
  const target = active || last;
  if (!target) return false;
  if (blank) await app.closeDoc(blank, { force: true, silent: true });
  app.activate(target, { fit: !target.camera });
  app.emit('docs', app.docs, app.active);
  return true;
}

/** "Restore previous documents?" after a crash: resolves true for Restore. */
function askRestore(count) {
  return new Promise((resolve) => {
    let answered = false;
    const done = (v) => { if (answered) return; answered = true; dlg.close(); resolve(v); };
    const dlg = modal('Restore previous documents?', h('div.wr-ask', {},
      h('p', {}, 'VibeView did not close properly the last time it ran.'),
      h('p', {}, `Reopen the ${count === 1 ? 'document' : `${count} documents`} that ${count === 1 ? 'was' : 'were'} open, with any unsaved changes?`)), {
      width: 440, onClose: () => done(false),
      footer: [h('button.btn', { onclick: () => done(false) }, 'Don’t Restore'), h('button.btn.primary', { autofocus: true, onclick: () => done(true) }, 'Restore')],
    });
  });
}

/**
 * At start: reopens the last run's documents (setting on), or offers them after a crash. Returns true when documents
 * were restored (the caller then skips the blank first document). Also starts keeping the restore file current.
 */
export async function restoreAtStart(app, { ask = askRestore } = {}) {
  let info = null;
  try { info = await api.restoreInfo?.(); } catch { info = null; }
  if (!info?.path) return false;
  app._restoreInfo = info;
  let restored = false;
  if (info.exists) {
    let go = false;
    if (info.crashed) {
      const n = Number(info.count) || 0;   // main.js counts the documents in the file
      go = n > 0 && await ask(n);
    } else go = enabled(app);
    if (go) {
      try { restored = await loadRestore(app, info.path); } catch (e) { toast(`Could not reopen the previous documents: ${e.message}`, { kind: 'warn' }); }
      if (restored) app.status(info.crashed ? 'Restored the documents from the last session' : 'Reopened the documents from the last session');
    }
    // Not reopened (setting off, or Don't Restore): forget them, so a later crash can't offer this old session.
    if (!restored) await api.restoreClear?.();
  }
  for (const ev of ['docs', 'molecule', 'doc']) app.on(ev, () => scheduleSave(app));
  // Clean quit (app.quitRequest, after the save prompts): keep the documents for the next start (Reopen last
  // documents), or delete the crash-recovery copy (Empty document).
  app.beforeQuit = async () => {
    clearTimeout(app._restoreT);
    if (enabled(app)) await saveNow(app); else await api.restoreClear?.();
  };
  return restored;
}

/** Smoke test (VIBEVIEW_SMOKE_RESTORE): "<session.vibeview>[:crash]" loads that file as the restore file;
 *  ":crash" shows the restore prompt (left open for the screenshot), otherwise the documents reopen.
 *  "roundtrip=<file.vibeview>": deletes the last atom of the active document (unsaved change), writes the restore file
 *  there, closes every document and reopens them from it. */
export async function smokeRestore(app, spec, log) {
  if (spec.startsWith('roundtrip=')) {
    try {
      const path = spec.slice(10);
      const d = app.active;
      if (d?.molecule.atoms.length) await app.edit({ type: 'deleteAtoms', atoms: [d.molecule.atoms.length - 1] });
      const before = app.docs.map((x) => `${x.name}:${x.molecule.atoms.length}${x.dirty ? '*' : ''}`).join(', ');
      app._restoreInfo = { path };
      await saveNow(app, { force: true });
      for (const x of [...app.docs]) await app.closeDoc(x, { force: true, silent: true });
      const ok = await loadRestore(app, path);
      const after = app.docs.map((x) => `${x.name}:${x.molecule.atoms.length}${x.dirty ? '*' : ''}`).join(', ');
      log(`restore: before [${before}] after [${after}] active ${app.active?.name}`);
      return { ok: ok && before === after };
    } catch (e) { log(`restore failed: ${e.stack || e}`); return { ok: false }; }
  }
  const crash = spec.endsWith(':crash');
  const path = crash ? spec.slice(0, -6) : spec;
  try {
    if (crash) {
      askRestore(2);   // left open for the screenshot
      log('restore: prompt shown');
      return { ok: true };
    }
    const ok = await loadRestore(app, path);
    log(`restore: ${ok ? 'reopened' : 'nothing'}; tabs ${app.docs.map((d) => `${d.name}${d.dirty ? '*' : ''}`).join(', ')}`);
    return { ok };
  } catch (e) { log(`restore failed: ${e.stack || e}`); return { ok: false }; }
}
