// Application state, documents, tools and viewport interaction.
import * as THREE from 'three';
import { mdView, restoreMD } from './md.js';
import { api, engine, request } from './api.js';
import { saveFileDialog } from './save-dialog.js';
import { Viewport, DEFAULT_OPTIONS } from './viewport.js';
import { sessionOutlineColor, outlineColorHex } from './look-settings.js';
import { element, elementBySymbol } from './elements.js';
import { h, $, toast } from './dom.js';
import { colorMenuItems } from './atom-colors.js';
import { identityMenuItems } from './identity.js';
import { ActivityCenter } from './activity.js';
import { hideShownOrbital, orbitalsView, restoreOrbitals } from './orbitals.js';
import { ORBITAL_LOOK_FACTORY } from './result-defaults.js';
import { openInEngine } from './opening.js';

/** A path as Windows writes it. The console's `open` gives "C:/x/a.xyz": one file must have one name, or it opens twice. */
const nativePath = (p) => (p ? String(p).replace(/\//g, '\\') : null);
/** File types Save writes back in place. */
const SAVE_IN_PLACE = /\.(xyz|pdb|ent|mol|sdf|sd|cml|gjf|com|gau|vasp|poscar|gro)$/i;
/**
 * Whether Save may write over the file the document was opened from. Calculation outputs, whatever their extension,
 * files with several geometries (Save writes only the structure shown), ORCA and Q-Chem inputs (their keywords and
 * blocks are not kept) and types VibeView can't write go through Save As instead (macOS ReadOnlyAutosave.swift).
 */
export function savesInPlace(d) {
  if (!d.path) return false;
  if (d.savedPath && d.savedPath.toLowerCase() === d.path.toLowerCase()) return true;   // written by VibeView before
  const s = d.summary || {};
  if (s.hasResult || s.hasWavefunction || (s.volumeNames || []).length) return false;
  if ((s.frameCount || 1) > 1 && s.format !== 'gaussianInput') return false;   // Link1 steps are kept by the engine
  if (['orcaInput', 'qchemInput', 'cube', 'molden', 'crystalCIF'].includes(s.format)) return false;
  return SAVE_IN_PLACE.test(d.path);
}

/**
 * Where each atom of `before` is in `after` when atoms were added or removed (null: gone). Atoms that stay keep their
 * coordinates, so they are matched by position; when most moved as well, the numbering is taken as unchanged.
 */
function atomMap(before, after) {
  if (before.atoms.length === after.atoms.length) return (i) => (i < after.atoms.length ? i : null);
  const same = (i) => (before.atoms[i]?.z === after.atoms[i]?.z && i < after.atoms.length ? i : null);
  const at = new Map(after.atoms.map((a, i) => [a.pos.join(), i]));
  const to = before.atoms.map((a) => at.get(a.pos.join()) ?? null);
  const kept = to.reduce((n, i) => n + (i != null ? 1 : 0), 0);
  return kept * 2 < Math.min(before.atoms.length, after.atoms.length) && kept < after.atoms.length ? same : (i) => to[i] ?? null;
}

const BOND_NAMES = { 1: 'single', 1.5: 'aromatic', 2: 'double', 3: 'triple' };

export class App {
  constructor() {
    this.docs = [];
    this.active = null;
    this.tool = 'select';
    this.payload = { kind: 'element', z: 6 };
    this.bondOrder = 1;
    this.fragments = [];
    this.engineInfo = null;
    this.listeners = {};
    this.settings = {
      view: { ...DEFAULT_OPTIONS },
      orbitalLook: structuredClone(ORBITAL_LOOK_FACTORY), // result-defaults.js ORBITAL_LOOK_FACTORY
      panels: { library: true, inspector: true, results: true, console: false },
      uiTheme: 'system',
      recentElements: [6, 1, 7, 8],
      fastSpheres: true, // Settings ▸ Viewer ▸ Fast sphere drawing: GPU sphere impostors above 1,200 atoms (macOS atomImpostors)
      sceneThemeV2: true, // settings written since the scene default became the macOS light gray (see init)
    };
    this.jobs = new Map(); // jobId -> {jobId, title, lines[], done, ok, directory}
    this.activity = new ActivityCenter(this); // long computations in the status bar (activity.js)
  }

  on(name, fn) { (this.listeners[name] ||= []).push(fn); return () => { this.listeners[name] = this.listeners[name].filter((f) => f !== fn); }; }
  emit(name, ...a) { for (const f of this.listeners[name] || []) { try { f(...a); } catch (e) { console.error(e); } } }

  async init() {
    const appInfo = await api.appInfo();
    this.noPersist = appInfo.smoke; // smoke tests use defaults and leave the user's settings alone
    const saved = this.noPersist ? {} : await api.loadSettings().catch(() => ({}));
    if (saved && typeof saved === 'object') {
      if (saved.view) Object.assign(this.settings.view, saved.view);
      // The scene used to default to 'auto' (dark on a dark Windows); it now defaults to the macOS light gray. Settings
      // saved before carry the old default (the whole view is saved), so move an untouched 'auto' to 'light'; a theme
      // or background colour picked since is kept.
      if (saved.view && !saved.sceneThemeV2 && (saved.view.theme ?? 'auto') === 'auto' && !saved.view.background) this.settings.view.theme = 'light';
      if (saved.orbitalLook) this.settings.orbitalLook = { ...this.settings.orbitalLook, ...saved.orbitalLook };
      if (saved.panels) Object.assign(this.settings.panels, saved.panels);
      if (saved.uiTheme) this.settings.uiTheme = saved.uiTheme;
      if (Array.isArray(saved.recentElements)) this.settings.recentElements = saved.recentElements;
      if (saved.programPaths && typeof saved.programPaths === 'object') this.settings.programPaths = { ...saved.programPaths };
      if (saved.files && typeof saved.files === 'object') this.settings.files = { ...saved.files };   // Files browser (files-browser.js)
      if (typeof saved.sidebarTint === 'string') this.settings.sidebarTint = saved.sidebarTint;   // sidebar colour (sidebar-tint.js)
      if (saved.resultDefaults && typeof saved.resultDefaults === 'object') this.settings.resultDefaults = { ...saved.resultDefaults };   // Settings ▸ Results (result-defaults.js)
      if (typeof saved.fastSpheres === 'boolean') this.settings.fastSpheres = saved.fastSpheres;   // Settings ▸ Viewer ▸ Fast sphere drawing
      if (Array.isArray(saved.pinnedFragments)) this.settings.pinnedFragments = saved.pinnedFragments.filter((x) => typeof x === 'string');   // My Fragments pins (my-fragments.js)
      // Settings ▸ General switches the main process reads from settings.json (crash-report.js, update-check.js, main.js).
      for (const k of ['offerCrashReports', 'checkForUpdates', 'neverOnline', 'jobNotifications']) if (typeof saved[k] === 'boolean') this.settings[k] = saved[k];
      // Settings ▸ General ▸ Start (window-restore.js): 'empty' unless 'reopen' was chosen.
      if (saved.startWith === 'reopen' || saved.startWith === 'empty') this.settings.startWith = saved.startWith;
      // Dialogs' own settings, each merged with its defaults where it is used. What isn't copied here is forgotten at the
      // next start, and gone from settings.json with the next save.
      for (const k of ['calcDefaults', 'autoOptimise', 'xtb', 'xtbOutput', 'export', 'exportAnim', 'exportStructure', 'toolCards', 'supportingInfo']) {
        if (saved[k] && typeof saved[k] === 'object' && !Array.isArray(saved[k])) this.settings[k] = { ...saved[k] };
      }
      if (this.settings.xtb) Object.assign(this.settings.xtb, { charge: null, uhf: null });   // those belonged to one molecule
      for (const k of ['calcFolder', 'lookupSource']) if (typeof saved[k] === 'string') this.settings[k] = saved[k];
      if (typeof saved.sequenceHeight === 'number') this.settings.sequenceHeight = saved.sequenceHeight;   // Sequence strip (sequence-viewer.js)
      if (typeof saved.orcaAutoMolden === 'boolean') this.settings.orcaAutoMolden = saved.orcaAutoMolden;
      // Save dialog (save-dialog.js): Windows dialogs instead, the last folder per kind, recent folders.
      if (typeof saved.nativeSaveDialogs === 'boolean') this.settings.nativeSaveDialogs = saved.nativeSaveDialogs;
      if (saved.saveFolders && typeof saved.saveFolders === 'object') this.settings.saveFolders = Object.fromEntries(Object.entries(saved.saveFolders).filter(([, v]) => typeof v === 'string'));
      if (Array.isArray(saved.recentSaveFolders)) this.settings.recentSaveFolders = saved.recentSaveFolders.filter((x) => typeof x === 'string').slice(0, 6);
    }
    this.viewport = new Viewport($('#viewport'), $('#overlay'));
    this.viewport.setOptions(this.settings.view);
    this.viewport.on('options', (o) => { this.settings.view = { ...o }; this.saveSettingsSoon(); this.emit('options', o); });
    this.installInteraction();
    this.on('selection', () => this.syncSelectionSoon());
    api.onEvent((name, params) => this.onEngineEvent(name, params));
    api.onEngineStatus((s) => this.onEngineStatus(s));
    api.onEngineRestarted(() => this.onEngineRestarted());
  }

  /** The engine side of start-up (main.js calls it once the window chrome is on screen): status, info, fragments. */
  async connectEngine() {
    const st = await api.engineStatus();
    this.onEngineStatus(st);
    await this.loadEngineInfo();
  }

  /** Program locations from Settings → engine (kept in memory there, so re-sent after every (re)start). */
  async sendProgramPaths() {
    const saved = this.settings.programPaths || {};
    let programs = null;
    for (const program of ['xtb', 'orca', 'gaussian', 'qchem']) {
      const p = typeof saved[program] === 'string' && saved[program].trim() ? saved[program].trim() : null;
      try { programs = await request('calc.setProgramPath', { program, path: p }); } catch (e) { if (p) toast(`${program} path not used: ${e.message}`, { kind: 'warn' }); }
    }
    if (programs && this.engineInfo) { this.engineInfo.programs = programs; this.emit('engine-info', this.engineInfo); }
    return programs;
  }

  /**
   * What the Calculation Setup last ran or saved ({programs: {gaussian: {method, basis}, …}, nprocs, memoryMB}) → engine:
   * Save As, Convert To and the console's `convert` and `save` write their inputs with it. Kept in memory there too.
   */
  async sendCalcDefaults() {
    const d = this.settings.calcDefaults;
    if (d && typeof d === 'object') await request('calc.setDefaults', { programs: d.programs || {}, nprocs: d.nprocs || 0, memoryMB: d.memoryMB || 0 }).catch(() => {});
  }

  /** Mirrors the viewport selection into the engine (the console's `sel`), debounced. */
  syncSelectionSoon() {
    clearTimeout(this._selT);
    this._selT = setTimeout(() => {
      const d = this.active; if (!d) return;
      const atoms = [...d.selection].filter((i) => i < d.molecule.atoms.length).sort((a, b) => a - b);
      const key = `${d.docId}:${atoms.join(',')}`;
      if (key === this._selKey) return;
      this._selKey = key;
      request('doc.setSelection', { docId: d.docId, atoms }).catch(() => { this._selKey = null; });
    }, 150);
  }

  async loadEngineInfo() {
    this._selKey = null; // a restarted engine has no selection
    if (this.settings.programPaths && Object.keys(this.settings.programPaths).length) await this.sendProgramPaths();
    if (this.settings.calcFolder) await request('calc.setFolder', { path: this.settings.calcFolder }).catch(() => {});   // Settings ▸ Calculations
    await this.sendCalcDefaults();
    try { this.engineInfo = await engine.info(); } catch (e) { this.engineInfo = null; }
    try { this.fragments = (await engine.fragments()).fragments || []; } catch { this.fragments = []; }
    this.emit('engine-info', this.engineInfo);
    this.emit('fragments', this.fragments);
  }

  onEngineStatus(s) {
    this.engineStatus = s;
    this.emit('engine-status', s);
    if (s.state === 'restarting' || s.state === 'failed' || s.state === 'missing') toast(s.message, { kind: s.state === 'restarting' ? 'warn' : 'error', timeout: s.state === 'restarting' ? 9000 : 0 });
  }

  /** The engine lost its documents. The window still has them, newer than the restore file: reopen their files (for the
   *  results) and put the structures back as they were, unsaved changes included. */
  async onEngineRestarted() {
    const run = this._restart = (this._restart || 0) + 1;
    const again = () => run !== this._restart;   // the engine stopped once more: the next call starts over
    // Its jobs are gone too, and will never report back.
    for (const j of this.jobs.values()) if (!j.done && !j.remote) { j.done = true; j.ok = false; j.error = 'the engine stopped'; this.emit('job', j); }
    this.busyJob = null; this.setBusy(null);
    if (this._reopening) { this._reopening.fileStopsEngine = true; this._reopening = null; }   // reading this file is what stopped it
    for (const d of this.docs) d.docId = null;   // an old id could name another document of the new engine
    await this.loadEngineInfo();
    let lost = 0;
    for (const d of [...this.docs]) {
      if (again()) return;
      if (!this.docs.includes(d)) continue;   // closed meanwhile
      try {
        let s = null;
        if (d.path && !d.fileStopsEngine) {
          this._reopening = d;
          s = await engine.open(d.path).catch(() => null);   // moved or deleted: the structure is still here
          if (again()) return;
          this._reopening = null;
        }
        const fromFile = !!s;
        if (!s) s = await engine.newDoc();
        if (d.molecule?.atoms.length && (d.dirty || !fromFile)) s = (await engine.edit(s.docId, { type: 'replaceMolecule', molecule: d.molecule })).summary;
        if (d.path && !fromFile) d.dirty = true;
        d.docId = s.docId; d.summary = s; d.cache = {};
        if (d.md) { const v = mdView(d); d.md.dispose({ restore: false }); d.md = null; restoreMD(this, d, v); }
      } catch (e) {
        if (again()) return;
        lost += 1;
        d.docId = `lost-${++this._lost || (this._lost = 1)}`; toast(`Could not restore ${d.name}: ${e.message}`, { kind: 'error' });
      }
    }
    if (this.active) this.activate(this.active, { fit: false });
    if (!lost && this.docs.some((d) => d.path || d.molecule?.atoms.length)) toast('Your documents are open again, with their unsaved changes.', { kind: 'ok' });
  }

  saveSettingsSoon() {
    if (this.noPersist) return;
    clearTimeout(this._saveT);
    this._saveT = setTimeout(() => api.saveSettings(this.settings), 400);
  }

  // ---------- documents ----------
  makeDoc(summary, molecule, path = null) {
    const d = {
      docId: summary.docId, summary, molecule, path: nativePath(path || summary.path),
      name: path ? path.split(/[\\/]/).pop() : (summary.title || 'Untitled'),
      selection: new Set(), measurements: [], dirty: false, cache: {}, frame: null, surfaces: [],
    };
    this.docs.push(d);
    return d;
  }

  async newDocument() {
    try {
      const s = await engine.newDoc();
      const m = await engine.molecule(s.docId);
      const d = this.makeDoc(s, m);
      d.name = `Untitled ${this.docs.filter((x) => !x.path).length}`;
      this.activate(d, { fit: true });
    } catch (e) { this.error('Could not create a document', e); }
  }

  async openPath(path) {
    path = nativePath(path);
    const existing = this.docs.find((d) => d.path && d.path.toLowerCase() === path.toLowerCase());
    if (existing) { this.activate(existing); return existing; }
    if (/\.vibeview$/i.test(path)) return this.loadSession(path);
    // The same file asked for again while it is still being read (a second drop, Open Recent): one document.
    const key = path.toLowerCase();
    const opening = (this._opening ||= new Map());
    if (opening.has(key)) return opening.get(key);
    const p = this.openPathNow(path);
    opening.set(key, p);
    try { return await p; } finally { opening.delete(key); }
  }

  async openPathNow(path) {
    this.setBusy(`Opening ${path.split(/[\\/]/).pop()}…`);
    try {
      const s = await openInEngine(this, path);   // opening.js: big files show the "Opening …" card (progress, Cancel)
      const m = await engine.molecule(s.docId);
      // Replace an empty untitled document instead of piling up tabs.
      const blank = this.active && !this.active.path && !this.active.dirty && !this.active.molecule.atoms.length ? this.active : null;
      const d = this.makeDoc(s, m, path);
      if (blank) this.closeDoc(blank, { force: true, silent: true });
      this.activate(d, { fit: true, orient: true });
      api.addRecentFile(path);
      const unused = (s.companions || []).filter((c) => c.used);
      if (unused.length) this.status(`Loaded with ${unused.map((c) => c.fileName).join(', ')}`);
      return d;
    } catch (e) {
      if (e.code !== 'cancelled') this.error(`Could not open ${path.split(/[\\/]/).pop()}`, e);   // Cancel on the card
      return null;
    } finally { this.setBusy(null); }
  }

  async openDialog() {
    const paths = await api.openFileDialog({ title: 'Open', defaultPath: this.active?.path || undefined });
    if (paths) for (const p of paths) await this.openPath(p);
  }

  activate(d, { fit = false, orient = false } = {}) {
    const vp = this.viewport;
    // Per-document camera: remember the outgoing document's view and restore the incoming one's.
    if (this.active && this.docs.includes(this.active) && this.active.molecule?.atoms.length) this.active.camera = vp.getCameraState();
    if (!d.atomView) d.atomView = { hidden: new Set(), colors: new Map() };   // console `hide` and `color`: per document
    const restoreCamera = !fit && !orient && d.camera ? d.camera : null;
    this.active = d;
    vp.stopVibration();
    vp.showArrows(null);
    vp.clearSurfaces();
    vp.setMolecule(d.molecule, { fit: (fit && !orient) || (!orient && !restoreCamera && !d.camera), atomView: d.atomView });
    if (orient) vp.orientToPrincipalAxes();
    else if (restoreCamera) vp.setCameraState(restoreCamera);
    vp.setSelection(d.selection);
    vp.setMeasurements(d.measurements);
    for (const s of d.surfaces) vp.addSurfaces(s.meshes, s.look, s.tag);
    this.pending = [];
    vp.setPendingPicks([]);
    this.updateTitle();
    this.emit('docs', this.docs, d);
    this.emit('doc', d);
    this.emit('molecule', d.molecule);
    this.emit('selection', d.selection);
  }

  async closeDoc(d = this.active, { force = false, silent = false } = {}) {
    if (!d || !this.docs.includes(d)) return true;
    if (d.dirty && !force) {
      if (d.closing) return false;   // already being asked about
      d.closing = true;
      try { if (!(await this.confirmClose(d))) return false; } finally { d.closing = false; }
      if (!this.docs.includes(d)) return true;
    }
    this.docs = this.docs.filter((x) => x !== d);
    engine.close(d.docId).catch(() => {});
    if (this.active === d) {
      this.active = null;
      if (this.docs.length) this.activate(this.docs[this.docs.length - 1]);
      else if (!silent) await this.newDocument();
    }
    this.emit('docs', this.docs, this.active);
    return true;
  }

  /** Asks about unsaved changes; false when the document stays open. */
  async confirmClose(d) {
    const r = await api.messageBox({ type: 'question', message: `Save changes to ${d.name}?`, detail: 'Your changes will be lost if you don\'t save them.', buttons: ['Save', 'Don\'t Save', 'Cancel'], defaultId: 0, cancelId: 2 });
    if (r === 2) return false;
    return r !== 0 || this.save(d);
  }

  async quitRequest() {
    if (this._quitting) return;   // the close button again while a question is open
    this._quitting = true;
    try { await this.quitNow(); } finally { this._quitting = false; }
  }

  async quitNow() {
    // Nothing is closed until every question is answered: Cancel at any of them leaves all documents as they are.
    // (Running jobs are asked about by the main process.)
    const discarded = new Set();
    for (const d of [...this.docs]) {
      if (!d.dirty) continue;
      this.activate(d);
      if (!(await this.confirmClose(d))) return;
      if (d.dirty) discarded.add(d);   // Don't Save
    }
    const docs = this.docs;
    this.docs = docs.filter((d) => !discarded.has(d));
    try { await this.beforeQuit?.(); } catch { /* keep quitting */ } finally { this.docs = docs; }   // window-restore.js: documents for the next start
    // False: the user stays (a job was started meanwhile). The crash-recovery copy starts again.
    if ((await api.closeWindow()) === false) this.emit('docs', this.docs, this.active);
  }

  updateTitle() {
    const d = this.active;
    const name = d ? d.name : 'VibeView';
    const sub = d && d.molecule.atoms.length ? ` — ${d.summary.formula}, ${d.molecule.atoms.length} atoms` : '';
    api.setTitle(`${d?.dirty ? '• ' : ''}${name}${sub} — VibeView`);
  }

  async save(d = this.active, { as = false } = {}) {
    if (!d) return false;
    let path = d.path;
    if (as || !savesInPlace(d)) {
      const base = (d.path ? d.path.replace(/\.[^.\\/]+$/, '') : (d.summary.title || 'molecule')) + (d.molecule.cell ? '.cif' : '.xyz'); // crystals: P1 CIF (unit-cell.js)
      path = await saveFileDialog({
        title: 'Save As', defaultPath: base, kind: 'document',
        filters: [
          { name: 'XYZ', extensions: ['xyz'] }, { name: 'MDL Molfile', extensions: ['mol'] }, { name: 'SDF', extensions: ['sdf'] },
          { name: 'PDB', extensions: ['pdb'] }, { name: 'CML', extensions: ['cml'] },
          // Save As only: Save doesn't write a .mol2 back in place, which would drop its substructures and force-field types.
          { name: 'Tripos mol2', extensions: ['mol2'] },
          { name: 'Crystal CIF (P1)', extensions: ['cif'] }, { name: 'VASP POSCAR', extensions: ['vasp'] }, { name: 'Gaussian input', extensions: ['gjf', 'com'] },
          { name: 'VibeView session', extensions: ['vibeview'] },
        ],
      });
      if (!path) return false;
    }
    try {
      if (/\.vibeview$/i.test(path)) return this.saveSession(path);
      const r = await engine.save(d.docId, path, null);
      d.path = r.path || path; d.name = d.path.split(/[\\/]/).pop(); d.dirty = false; d.savedPath = d.path;
      api.addRecentFile(d.path);
      this.updateTitle(); this.emit('docs', this.docs, this.active);
      this.status(`Saved ${d.name}`);
      return true;
    } catch (e) { this.error('Could not save', e); return false; }
  }

  async saveSession(path) {
    if (!path) path = await saveFileDialog({ title: 'Save Session', kind: 'session', defaultPath: 'session.vibeview', filters: [{ name: 'VibeView session', extensions: ['vibeview'] }] });
    if (!path) return false;
    try {
      const views = {};
      const { colorScheme, uniformColor, background, ...renderOptions } = this.settings.view;
      renderOptions.outlineColor = sessionOutlineColor(renderOptions.outlineColor); // macOS RGBA or null (look-settings.js)
      for (const d of this.docs) {
        views[d.docId] = { renderOptions, monitors: d.measurements.map((m) => ({ atoms: m.atoms, kind: m.kind })), frameIndex: d.frame, ...mdView(d), ...orbitalsView(d) };   // md.js, orbitals.js
      }
      await request('session.save', { path, docs: this.docs.map((d) => d.docId), views });
      api.addRecentFile(path);
      this.status('Session saved');
      return true;
    } catch (e) { this.error('Could not save the session', e); return false; }
  }

  async loadSession(path) {
    try {
      const load = (network) => request('session.load', { path, ...(network ? { network } : {}) });
      const r = await load().catch(async (e) => {
        if (e.code !== 'needs_approval') throw e;
        // Reaching another computer signs in there: only when the user knows it.
        const c = await api.messageBox({ type: 'warning', title: 'Files on another computer', message: 'This session refers to files on another computer',
          detail: `${e.message}\n\nOpening them connects to that computer with your Windows account. Connect only if you know it and trust whoever sent you the session.`,
          buttons: ["Don't Connect", 'Connect', 'Cancel'], defaultId: 0, cancelId: 2 });
        return c === 2 ? null : load(c === 1 ? 'allow' : 'skip');
      });
      if (!r) return null;
      const list = r.docs || [];
      let last = null; let ro = null;
      for (const e of list) {
        const sum = e.summary || e;
        if (!sum?.docId) continue;
        const m = await engine.molecule(sum.docId);
        last = this.makeDoc(sum, m, sum.path);
        restoreMD(this, last, e.view);   // MD trajectory (md.js)
        restoreOrbitals(this, last, e.view);   // orbitals.js
        const mons = Array.isArray(e.view?.monitors) ? e.view.monitors : [];
        for (const mon of mons) {
          const atoms = Array.isArray(mon) ? mon : mon?.atoms;
          if (Array.isArray(atoms) && atoms.length >= 2 && atoms.length <= 4 && atoms.every((i) => Number.isInteger(i) && i >= 0 && i < m.atoms.length)) {
            last.measurements.push({ atoms, ...this.measureValue(m, atoms) });
          }
        }
        if (!ro && e.view?.renderOptions && typeof e.view.renderOptions === 'object') ro = e.view.renderOptions;
      }
      if (ro) {
        // Only take known, primitive options (also accepts the macOS RenderOptions keys that match).
        const patch = {};
        for (const [k, v] of Object.entries(ro)) if (k in DEFAULT_OPTIONS && k !== 'colorScheme' && k !== 'colourSafe' && typeof v === typeof DEFAULT_OPTIONS[k]) patch[k] = v;
        if ('outlineColor' in ro) patch.outlineColor = outlineColorHex(ro.outlineColor); // look: macOS RGBA or "#rrggbb"
        this.viewport.setOptions(patch);
      }
      if (last) this.activate(last, { fit: true });
      api.addRecentFile(path);
      return last;
    } catch (e) { this.error('Could not open the session', e); return null; }
  }

  // ---------- editing ----------
  async edit(op, { keepSelection = false, message } = {}) {
    const d = this.active; if (!d) return null;
    try {
      const r = await engine.edit(d.docId, op);
      this.applyMolecule(d, r.molecule, r.summary, { keepSelection });
      d.dirty = true; this.updateTitle();
      if (message) this.status(message);
      return r;
    } catch (e) {
      if (d === this.active) this.viewport.setMolecule(d.molecule, { keepSelection: true });
      this.error('Edit failed', e); return null;
    }
  }

  applyMolecule(d, molecule, summary, { keepSelection = false, fit = false } = {}) {
    const to = atomMap(d.molecule, molecule), remap = (set) => new Set([...set].map(to).filter((i) => i != null));
    if (d.atomView) {
      d.atomView = { hidden: remap(d.atomView.hidden), colors: new Map([...d.atomView.colors].map(([i, c]) => [to(i), c]).filter(([i]) => i != null)) };
    }
    d.molecule = molecule;
    if (summary) d.summary = summary;
    d.cache = d.cache.nmrLabels ? { nmrLabels: d.cache.nmrLabels } : {};   // nmr.js drops them when the structure is another one
    d.frame = null;
    if (!keepSelection) d.selection = new Set();
    else d.selection = remap(d.selection);
    for (const m of d.measurements) m.atoms = m.atoms.map(to);
    d.measurements = d.measurements.filter((m) => m.atoms.every((i) => i != null));
    this.recomputeMeasurements(d);
    if (d.molSurface?.atoms) {   // a surface of some atoms (surfaces.js) stays with them
      const atoms = [...remap(d.molSurface.atoms)];
      if (atoms.length) d.molSurface = { ...d.molSurface, atoms }; else this.surfaceLayer?.hide(d);
    }
    if (d === this.active) {
      const hadAtoms = this.viewport.positions.length > 0;
      this.viewport.setMolecule(molecule, { fit: fit || (!hadAtoms && molecule.atoms.length > 0), keepSelection: true, atomView: d.atomView });
      this.viewport.setSelection(d.selection);
      this.viewport.setMeasurements(d.measurements);
      this.emit('molecule', molecule);
      this.emit('doc', d);
      this.emit('selection', d.selection);
    }
  }

  async undo() {
    const d = this.active; if (!d || !d.summary.canUndo) return;
    try { const r = await engine.undo(d.docId); this.applyMolecule(d, r.molecule, r.summary, { keepSelection: true }); d.dirty = true; this.updateTitle(); } catch (e) { this.error('Undo failed', e); }
  }
  async redo() {
    const d = this.active; if (!d || !d.summary.canRedo) return;
    try { const r = await engine.redo(d.docId); this.applyMolecule(d, r.molecule, r.summary, { keepSelection: true }); d.dirty = true; this.updateTitle(); } catch (e) { this.error('Redo failed', e); }
  }

  deleteSelection() {
    const d = this.active; if (!d || !d.selection.size) return;
    const atoms = [...d.selection].sort((a, b) => a - b);
    this.edit({ type: 'deleteAtoms', atoms }, { message: `Deleted ${atoms.length} atom${atoms.length > 1 ? 's' : ''}` });
  }

  setSelection(set) {
    const d = this.active; if (!d) return;
    d.selection = new Set(set);
    this.viewport.setSelection(d.selection);
    this.emit('selection', d.selection);
  }
  selectAll() { if (this.active) this.setSelection(this.active.molecule.atoms.map((_, i) => i)); }
  selectNone() { this.setSelection([]); }
  selectInvert() { const d = this.active; if (d) this.setSelection(d.molecule.atoms.map((_, i) => i).filter((i) => !d.selection.has(i))); }
  fragmentOf(i) {
    const m = this.active.molecule; const adj = m.atoms.map(() => []);
    for (const b of m.bonds) { adj[b.a].push(b.b); adj[b.b].push(b.a); }
    const seen = new Set([i]); const stack = [i];
    while (stack.length) { const x = stack.pop(); for (const y of adj[x]) if (!seen.has(y)) { seen.add(y); stack.push(y); } }
    return seen;
  }

  // ---------- measurements ----------
  measureValue(mol, atoms) {
    const P = atoms.map((i) => mol.atoms[i].pos);
    const sub = (a, b) => [a[0] - b[0], a[1] - b[1], a[2] - b[2]];
    const dot = (a, b) => a[0] * b[0] + a[1] * b[1] + a[2] * b[2];
    const cross = (a, b) => [a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0]];
    const len = (a) => Math.hypot(a[0], a[1], a[2]);
    if (P.length === 2) return { kind: 'distance', value: len(sub(P[1], P[0])) };
    if (P.length === 3) { const u = sub(P[0], P[1]), v = sub(P[2], P[1]); return { kind: 'angle', value: Math.acos(Math.max(-1, Math.min(1, dot(u, v) / (len(u) * len(v) || 1)))) * 180 / Math.PI }; }
    const b1 = sub(P[1], P[0]), b2 = sub(P[2], P[1]), b3 = sub(P[3], P[2]);
    const n1 = cross(b1, b2), n2 = cross(b2, b3); const l2 = len(b2) || 1;
    const m1 = cross(n1, [b2[0] / l2, b2[1] / l2, b2[2] / l2]);
    // IUPAC sign (same as the engine's analysis.measure and GeometryEdit): n1×b̂2 points the opposite way to b̂2×n1.
    return { kind: 'dihedral', value: -Math.atan2(dot(m1, n2), dot(n1, n2)) * 180 / Math.PI };
  }
  recomputeMeasurements(d) {
    for (const m of d.measurements) Object.assign(m, this.measureValue(d.molecule, m.atoms));
  }
  addMeasurement(atoms) {
    const d = this.active; if (!d) return;
    const key = atoms.join('-'), rkey = [...atoms].reverse().join('-');
    if (d.measurements.some((m) => m.atoms.join('-') === key || m.atoms.join('-') === rkey)) return;
    d.measurements.push({ atoms: [...atoms], ...this.measureValue(d.molecule, atoms) });
    this.viewport.setMeasurements(d.measurements);
    this.emit('measurements', d.measurements);
  }
  removeMeasurement(idx) {
    const d = this.active; if (!d) return;
    d.measurements.splice(idx, 1);
    this.viewport.setMeasurements(d.measurements);
    this.emit('measurements', d.measurements);
  }
  async setMeasurementValue(m, value) {
    const type = { distance: 'setDistance', angle: 'setAngle', dihedral: 'setDihedral' }[m.kind];
    await this.edit({ type, atoms: m.atoms, value }, { keepSelection: true });
    this.emit('measurements', this.active?.measurements || []);
  }

  // ---------- tools ----------
  setTool(t) {
    this.tool = t;
    this.pending = []; this.viewport.setPendingPicks([]);
    $('#viewport').dataset.tool = t;
    this.emit('tool', t);
  }
  setPayload(p) {
    this.payload = p;
    if (p.kind === 'element') {
      this.settings.recentElements = [p.z, ...this.settings.recentElements.filter((z) => z !== p.z)].slice(0, 8);
      this.saveSettingsSoon();
    }
    if (this.tool !== 'place') this.setTool('place');
    this.emit('payload', p);
  }

  async placeAt(x, y, pick, { grow = false } = {}) {
    const vp = this.viewport; const d = this.active; if (!d) return;
    const p = this.payload;
    if (p.kind === 'fragment') {
      const at = pick?.kind === 'atom' ? pick.index : null;
      const pos = at == null ? vp.unprojectOnTargetPlane(x, y).toArray() : null;
      await this.edit({ type: 'placeFragment', fragmentId: p.id, at, pos }, { message: `Placed ${p.name || p.id}` });
      return;
    }
    if (p.kind === 'group' && pick?.kind !== 'bond' && !(grow && pick?.kind === 'atom')) {
      // Element group from the periodic-table picker (engine MolBuild GroupLibrary): replace an H / attach / place.
      const at = pick?.kind === 'atom' ? pick.index : null;
      const pos = at == null ? vp.unprojectOnTargetPlane(x, y).toArray() : null;
      await this.edit({ type: 'placeGroup', groupId: p.id, at, pos }, { message: `Placed ${p.name || p.id}` });
      return;
    }
    if (pick?.kind === 'atom') {
      // MolBuild rules: an H is substituted, a heavy atom is replaced in place; Ctrl/Alt grows a bonded atom.
      if (grow) await this.edit({ type: 'growAtom', from: pick.index, z: p.z });
      else await this.edit({ type: 'placeElement', z: p.z, at: pick.index, pos: null });
      return;
    }
    if (pick?.kind === 'bond') { await this.cycleBond(pick.index); return; }
    const pos = vp.unprojectOnTargetPlane(x, y).toArray();
    await this.edit({ type: 'placeElement', z: p.z, at: null, pos });
  }

  async cycleBond(bi) {
    const b = this.active.molecule.bonds[bi]; if (!b) return;
    const next = b.order === 1 ? 2 : b.order === 2 ? 3 : 1;
    await this.edit({ type: 'setBondOrder', a: b.a, b: b.b, order: next }, { keepSelection: true, message: `Bond order ${BOND_NAMES[next]}` });
  }

  async onClick(x, y, e, pick) {
    const d = this.active; if (!d) return;
    if (this.modify?.onClick(pick)) return; // Modify Bond/Angle/Dihedral picking its atoms (modify.js)
    switch (this.tool) {
      case 'select': {
        if (pick?.kind === 'atom') {
          const s = new Set(d.selection);
          if (e.ctrlKey) { s.has(pick.index) ? s.delete(pick.index) : s.add(pick.index); }
          else if (e.shiftKey) s.add(pick.index);
          else { s.clear(); s.add(pick.index); }
          this.setSelection(s);
        } else if (pick?.kind === 'bond') {
          const b = d.molecule.bonds[pick.index];
          const s = e.shiftKey || e.ctrlKey ? new Set(d.selection) : new Set();
          s.add(b.a); s.add(b.b); this.setSelection(s);
        } else if (!e.shiftKey && !e.ctrlKey) this.selectNone();
        break;
      }
      case 'place': await this.placeAt(x, y, pick, { grow: e.ctrlKey || e.altKey }); break;
      case 'link': {
        if (pick?.kind === 'bond') {
          const b = d.molecule.bonds[pick.index];
          if (e.ctrlKey || e.altKey) await this.edit({ type: 'deleteBond', a: b.a, b: b.b }, { message: 'Bond deleted' });
          else await this.cycleBond(pick.index);
          return;
        }
        if (pick?.kind !== 'atom') { this.pending = []; this.viewport.setPendingPicks([]); return; }
        if (!this.pending.length || this.pending[0] === pick.index) { this.pending = [pick.index]; this.viewport.setPendingPicks(this.pending); this.status('Now click the second atom'); return; }
        const [a] = this.pending; this.pending = []; this.viewport.setPendingPicks([]);
        await this.edit({ type: 'addBond', a, b: pick.index, order: this.bondOrder }, { message: `${BOND_NAMES[this.bondOrder]} bond added` });
        break;
      }
      case 'gauge': {
        if (pick?.kind === 'bond') { const b = d.molecule.bonds[pick.index]; this.addMeasurement([b.a, b.b]); return; }
        if (pick?.kind !== 'atom') { this.finishGauge(); return; }
        if (this.pending.includes(pick.index)) return;
        this.pending.push(pick.index);
        this.viewport.setPendingPicks(this.pending);
        if (this.pending.length >= 2) {
          const v = this.measureValue(d.molecule, this.pending);
          this.status(`${v.kind}: ${v.value.toFixed(v.kind === 'distance' ? 4 : 2)}${v.kind === 'distance' ? ' Å' : '°'} — click another atom to extend, empty space or Enter to keep`);
        } else this.status('Click more atoms: 2 for a distance, 3 for an angle, 4 for a dihedral');
        if (this.pending.length === 4) this.finishGauge();
        break;
      }
      case 'delete':
        if (pick?.kind === 'atom') await this.edit({ type: 'deleteAtoms', atoms: d.selection.has(pick.index) ? [...d.selection] : [pick.index] });
        else if (pick?.kind === 'bond') { const b = d.molecule.bonds[pick.index]; await this.edit({ type: 'deleteBond', a: b.a, b: b.b }); }
        break;
      default: break;
    }
  }

  finishGauge() {
    if (this.pending.length >= 2) this.addMeasurement(this.pending);
    this.pending = []; this.viewport.setPendingPicks([]);
  }

  // ---------- viewport interaction ----------
  installInteraction() {
    const vp = this.viewport;
    const el = vp.renderer.domElement;
    const tip = $('#tooltip');
    let drag = null;
    // A drag belongs to the structure it started on: another tab, an edit or undo meanwhile ends it.
    const stale = (dr) => ['moveSel', 'rotateSel', 'box'].includes(dr.mode) && (this.active !== dr.doc || dr.doc?.molecule !== dr.molecule);
    const drop = () => { drag = null; vp.boxRect = null; vp.dirty = true; };
    const pos = (e) => { const r = el.getBoundingClientRect(); return { x: e.clientX - r.left, y: e.clientY - r.top }; };
    el.addEventListener('contextmenu', (e) => e.preventDefault());
    // Hover picking runs at most once per animation frame (pointermove can fire several times per frame).
    let hoverAt = null, hoverRaf = 0;
    const hoverSoon = (x, y) => {
      hoverAt = { x, y };
      if (!hoverRaf) hoverRaf = requestAnimationFrame(() => { hoverRaf = 0; if (!drag && hoverAt) this.updateHover(hoverAt.x, hoverAt.y); });
    };
    el.addEventListener('pointerdown', (e) => {
      el.focus();
      vp.beginDrag(); // a press stops an orbit/pan glide where it is
      const p = pos(e);
      const pick = vp.pick(p.x, p.y);
      drag = { x0: p.x, y0: p.y, x: p.x, y: p.y, button: e.button, pick, moved: false, mode: null, e, doc: this.active, molecule: this.active?.molecule };
      el.setPointerCapture(e.pointerId);
      tip.hidden = true;
    });
    el.addEventListener('pointermove', (e) => {
      const p = pos(e);
      if (!drag) { hoverSoon(p.x, p.y); return; }
      if (stale(drag)) { drop(); return; }
      const dx = p.x - drag.x, dy = p.y - drag.y;
      if (!drag.moved && Math.hypot(p.x - drag.x0, p.y - drag.y0) > 4) {
        drag.moved = true;
        const d = this.active;
        if (drag.button === 2 || drag.button === 1) drag.mode = e.ctrlKey ? 'zoom' : 'pan';
        else if (this.tool === 'select' && drag.pick?.kind === 'atom' && d?.selection.has(drag.pick.index) && !e.shiftKey && !e.ctrlKey) {
          drag.mode = e.altKey ? 'rotateSel' : 'moveSel';
          drag.base = d.molecule.atoms.map((a) => a.pos.slice());
          drag.anchor = vp.unprojectOnTargetPlane(drag.x0, drag.y0, vp.positions[drag.pick.index]);
        } else if (this.tool === 'select' && (e.shiftKey || e.ctrlKey) && !drag.pick) drag.mode = 'box';
        else drag.mode = e.altKey ? 'roll' : 'rotate';
      }
      if (!drag.moved) return;
      // Camera drags are queued and applied once per frame by the viewport (smooth, one camera update per rAF).
      if (drag.mode === 'rotate') vp.dragOrbit(dx, dy);
      else if (drag.mode === 'roll') vp.dragRoll(dx * 0.01);
      else if (drag.mode === 'pan') vp.dragPan(dx, dy);
      else if (drag.mode === 'zoom') vp.dragZoom(Math.exp(dy * 0.01));
      else if (drag.mode === 'box') { vp.boxRect = { x: Math.min(drag.x0, p.x), y: Math.min(drag.y0, p.y), w: Math.abs(p.x - drag.x0), h: Math.abs(p.y - drag.y0) }; vp.dirty = true; }
      else if (drag.mode === 'moveSel') {
        const now = vp.unprojectOnTargetPlane(p.x, p.y, vp.positions[drag.pick.index]);
        const delta = now.clone().sub(drag.anchor);
        drag.delta = delta.toArray();
        const sel = this.active.selection;
        vp.setDisplayedPositions(drag.base.map((q, i) => (sel.has(i) ? [q[0] + delta.x, q[1] + delta.y, q[2] + delta.z] : q)));
      } else if (drag.mode === 'rotateSel') {
        drag.angle = (drag.angle || 0) + dx * 0.01;
        const sel = [...this.active.selection];
        const c = sel.reduce((s, i) => s.map((v, k) => v + drag.base[i][k] / sel.length), [0, 0, 0]);
        const axis = vp.camera.getWorldDirection(new THREE.Vector3()).negate();
        drag.center = c; drag.axis = axis.toArray();
        const q = new THREE.Quaternion().setFromAxisAngle(axis, drag.angle);
        const selSet = this.active.selection;
        vp.setDisplayedPositions(drag.base.map((b, i) => {
          if (!selSet.has(i)) return b;
          const v = new THREE.Vector3(b[0] - c[0], b[1] - c[1], b[2] - c[2]).applyQuaternion(q);
          return [v.x + c[0], v.y + c[1], v.z + c[2]];
        }));
      }
      drag.x = p.x; drag.y = p.y;
    });
    const end = async (e) => {
      if (!drag) return;
      const dr = drag; drag = null;
      if (stale(dr)) { drop(); return; }
      try { el.releasePointerCapture(e.pointerId); } catch { /* released */ }
      const p = pos(e);
      if (dr.mode === 'rotate' || dr.mode === 'pan') vp.endDrag(); // light inertia after a flick
      if (!dr.moved) {
        if (dr.button === 0) await this.onClick(p.x, p.y, e, dr.pick);
        else if (dr.button === 2) this.contextMenu(e, dr.pick);
        return;
      }
      if (dr.mode === 'box') {
        const ids = vp.atomsInRect(dr.x0, dr.y0, p.x, p.y);
        const s = new Set(e.ctrlKey && !e.shiftKey ? [] : this.active.selection);
        for (const i of ids) { if (e.ctrlKey && !e.shiftKey && this.active.selection.has(i)) continue; s.add(i); }
        if (e.ctrlKey && !e.shiftKey) for (const i of this.active.selection) if (!ids.includes(i)) s.add(i);
        vp.boxRect = null; vp.dirty = true;
        this.setSelection(s);
      } else if (dr.mode === 'moveSel' && dr.delta) {
        await this.edit({ type: 'moveAtoms', atoms: [...this.active.selection], delta: dr.delta }, { keepSelection: true });
      } else if (dr.mode === 'rotateSel' && dr.angle) {
        await this.edit({ type: 'rotateAtoms', atoms: [...this.active.selection], axisPoint: dr.center, axis: dr.axis, degrees: dr.angle * 180 / Math.PI }, { keepSelection: true });
      }
    };
    el.addEventListener('pointerup', end);
    // Cancelled by the system (touch, pen, a window switch): nothing is clicked or moved.
    el.addEventListener('pointercancel', () => {
      const dr = drag; if (!dr) return;
      drop(); vp.endDrag();
      if ((dr.mode === 'moveSel' || dr.mode === 'rotateSel') && !stale(dr)) vp.setDisplayedPositions(dr.base);
    });
    el.addEventListener('pointerleave', () => { if (!drag) { vp.setHover(null); tip.hidden = true; } });
    // Wheel zoom eases toward its goal (Viewport.zoomBy). A notched wheel sends deltaY ±100 per notch (~12 %);
    // precision touchpads send many small pixel deltas; line/page modes are converted to pixels; a touchpad
    // pinch arrives as a ctrl+wheel with small deltas and gets a stronger gain.
    el.addEventListener('wheel', (e) => {
      e.preventDefault();
      let dy = e.deltaY;
      if (e.deltaMode === 1) dy *= 33; else if (e.deltaMode === 2) dy *= vp.height || 600;
      dy = Math.max(-600, Math.min(600, dy));
      vp.zoomBy(Math.exp(dy * (e.ctrlKey ? 0.01 : 0.0012)));
    }, { passive: false });
    el.addEventListener('dblclick', (e) => {
      const p = pos(e); const pick = vp.pick(p.x, p.y);
      if (this.tool === 'select' && pick?.kind === 'atom') {
        const frag = this.fragmentOf(pick.index);
        const s = e.shiftKey || e.ctrlKey ? new Set([...this.active.selection, ...frag]) : frag;
        this.setSelection(s);
      } else if (!pick) vp.fit();
    });
    el.addEventListener('keydown', (e) => this.viewportKey(e));
  }

  updateHover(x, y) {
    const vp = this.viewport; const tip = $('#tooltip'); const d = this.active;
    const pick = vp.pick(x, y);
    vp.setHover(pick);
    if (!pick || !d) { tip.hidden = true; return; }
    const m = d.molecule;
    let html;
    if (pick.kind === 'atom') {
      const a = m.atoms[pick.index]; const el = element(a.z);
      const q = a.charge ? ` · q ${a.charge >= 0 ? '+' : ''}${Number(a.charge).toFixed(3)}` : '';
      const pos = vp.positions[pick.index];
      html = `<b>${a.symbol}${pick.index + 1}</b> ${el.name}${q}${a.label ? ` · ${escapeHTML(a.label)}` : ''}<br><span class="dim">${pos.x.toFixed(3)}, ${pos.y.toFixed(3)}, ${pos.z.toFixed(3)} Å</span>`;
    } else {
      const b = m.bonds[pick.index]; const A = m.atoms[b.a], B = m.atoms[b.b];
      const len = vp.positions[b.a].distanceTo(vp.positions[b.b]);
      html = `<b>${A.symbol}${b.a + 1}–${B.symbol}${b.b + 1}</b> ${len.toFixed(4)} Å<br><span class="dim">${BOND_NAMES[b.order] || 'order ' + b.order} bond</span>`;
    }
    tip.innerHTML = html;
    tip.hidden = false;
    const W = vp.width;
    tip.style.left = Math.min(x + 16, W - tip.offsetWidth - 8) + 'px';
    tip.style.top = Math.max(8, y - tip.offsetHeight - 10) + 'px';
  }

  viewportKey(e) {
    if (e.ctrlKey || e.metaKey) return;
    const vp = this.viewport;
    if (e.key === 'Delete' || e.key === 'Backspace') { e.preventDefault(); this.deleteSelection(); return; }
    if (e.key === 'Escape' && this.modify?.active) { this.modify.cancel(); return; }
    if (e.key === 'Enter' && this.modify?.active && !this.modify.picking) { this.modify.commit(); return; }
    if (e.key === 'Escape' && !this.pending.length && this.tool === 'select' && hideShownOrbital(this)) return;   // orbitals.js
    if (e.key === 'Escape') { this.pending = []; vp.setPendingPicks([]); if (this.tool !== 'select') this.setTool('select'); else this.selectNone(); return; }
    if (e.key === 'Enter' && this.tool === 'gauge') { this.finishGauge(); return; }
    if (e.key === 'f' || e.key === 'F') { vp.fit(); return; }
    const step = e.shiftKey ? 0.4 : 0.1;
    const arrows = { ArrowLeft: [-20, 0], ArrowRight: [20, 0], ArrowUp: [0, -20], ArrowDown: [0, 20] };
    if (arrows[e.key]) { e.preventDefault(); vp.rotate(arrows[e.key][0] * step * 5, arrows[e.key][1] * step * 5); return; }
    if (e.key === '+' || e.key === '=') { vp.zoomBy(0.9); return; }
    if (e.key === '-') { vp.zoomBy(1.1); return; }
    if (['1', '2', '3'].includes(e.key) && this.tool === 'link') { this.bondOrder = Number(e.key); this.emit('tool', this.tool); return; }
    // Type an element symbol to pick it for the Place tool (e.g. C, N, O, Cl).
    if (/^[a-zA-Z]$/.test(e.key) && !e.altKey) {
      const now = performance.now();
      const buf = (this._symBuf && now - this._symT < 700) ? this._symBuf + e.key.toLowerCase() : e.key.toLowerCase();
      this._symBuf = buf; this._symT = now;
      const el = elementBySymbol(buf) || elementBySymbol(buf.slice(-1));
      if (el && el.z > 0 && this.tool === 'place') this.setPayload({ kind: 'element', z: el.z });
    }
  }

  contextMenu(e, pick) {
    const d = this.active; if (!d) return;
    const items = [];
    if (pick?.kind === 'atom') {
      const i = pick.index; const a = d.molecule.atoms[i];
      if (!d.selection.has(i)) this.setSelection([i]);
      items.push({ label: `${a.symbol}${i + 1}`, header: true });
      items.push({ label: 'Delete atom', run: () => this.edit({ type: 'deleteAtoms', atoms: [i] }, { keepSelection: true }) });
      if (this.payload.kind === 'element' && this.payload.z !== a.z) items.push({ label: `Change to ${element(this.payload.z).symbol}`, run: () => this.edit({ type: 'setElement', atom: i, z: this.payload.z }) });
      items.push({ label: `Grow ${element(this.payload.kind === 'element' ? this.payload.z : 6).symbol}`, run: () => this.edit({ type: 'growAtom', from: i, z: this.payload.kind === 'element' ? this.payload.z : 6 }) });
      items.push(...identityMenuItems(this, d, i)); // Invert centre (identity.js)
      items.push({ label: 'Select fragment', run: () => this.setSelection(this.fragmentOf(i)) });
      items.push({ label: 'Center view here', run: () => { this.viewport.target.copy(this.viewport.positions[i]); this.viewport.updateCamera(); } });
    } else if (pick?.kind === 'bond') {
      const b = d.molecule.bonds[pick.index];
      items.push({ label: `Bond ${b.a + 1}–${b.b + 1}`, header: true });
      for (const [o, n] of [[1, 'Single'], [2, 'Double'], [3, 'Triple'], [1.5, 'Aromatic']]) items.push({ label: n, checked: b.order === o, run: () => this.edit({ type: 'setBondOrder', a: b.a, b: b.b, order: o }) });
      items.push({ sep: true });
      items.push({ label: 'Measure length', run: () => this.addMeasurement([b.a, b.b]) });
      items.push({ label: 'Delete bond', run: () => this.edit({ type: 'deleteBond', a: b.a, b: b.b }) });
    } else {
      items.push({ label: 'Fit to window', run: () => this.viewport.fit() });
      items.push({ label: 'Select all', run: () => this.selectAll() });
      items.push({ label: 'Add hydrogens', run: () => this.command('build.addHydrogens') });
      items.push({ label: 'Clean up geometry', run: () => this.command('build.cleanUp') });
      items.push({ label: 'Export image…', run: () => this.command('file.exportImage') });
    }
    if (d.selection.size > 1 && pick?.kind === 'atom') {
      items.push({ sep: true });
      items.push({ label: `Delete ${d.selection.size} selected atoms`, run: () => this.deleteSelection() });
      if (d.selection.size >= 2 && d.selection.size <= 4) items.push({ label: 'Measure selected atoms', run: () => this.addMeasurement([...d.selection]) });
    }
    if (pick?.kind === 'atom') items.push(...colorMenuItems(this, d, pick.index)); // atom-colors.js
    if (this.modify) items.push(...this.modify.menuItems(pick)); // Modify Bond/Angle/Dihedral… (modify.js)
    if (this.clipboard) items.push(...this.clipboard.menuItems(pick)); // Copy / Cut / Paste / Replace with Copied Fragment (clipboard.js)
    if (this.myFragments) items.push(...this.myFragments.menuItems(pick)); // Save Selection / Structure as Fragment… (my-fragments.js)
    showContextMenu(e.clientX, e.clientY, items, { keyboard: e.keyboard });
  }

  // ---------- engine events / jobs ----------
  onEngineEvent(name, params) {
    if (name === 'job.log') {
      const j = this.ensureJob(params.jobId);
      j.lines.push(params);
      if (j.lines.length > 20000) j.lines.splice(0, j.lines.length - 20000);
      this.emit('job-log', j, params);
    } else if (name === 'job.started' && params.title) {   // started inside another request (orbital-path.js)
      this.ensureJob(params.jobId, { title: params.title, directory: params.directory }); this.emit('jobs');
    } else if (name === 'job.finished') {
      const j = this.ensureJob(params.jobId);
      j.done = true; j.ok = params.ok; j.exitCode = params.exitCode; j.error = params.error;
      this.emit('job', j);
      this.onJobFinished(j, params);
    } else if (name === 'engine.log') {
      if (params.level === 'error') console.warn('engine:', params.text);
    }
  }
  ensureJob(jobId, extra = {}) {
    if (!this.jobs.has(jobId)) this.jobs.set(jobId, { jobId, title: jobId, lines: [], done: false, ok: null, started: Date.now(), ...extra });
    const j = this.jobs.get(jobId); Object.assign(j, extra);
    return j;
  }
  /** Registers a job returned by xtb.run/calc.run/console and shows the busy pill, unless the job
   *  already finished (job.finished can arrive before the response that started it). */
  jobStarted(jobId, extra, label) {
    const j = this.ensureJob(jobId, extra);
    this.emit('jobs');
    if (j.done) { if (this.busyJob === jobId || !this.busyJob) this.setBusy(null); return j; }
    this.busyJob = jobId; this.busyJobLabel = label;
    this.setBusy(label);
    return j;
  }
  async onJobFinished(j, p) {
    if (!this.busyJob || this.busyJob === j.jobId || ![...this.jobs.values()].some((x) => !x.done && !x.remote)) { this.busyJob = null; this.setBusy(null); }
    if (p.cancelled) { this.status(`${j.title} cancelled`); return; }
    if (this.settings.jobNotifications !== false && Date.now() - j.started > 10_000) api.notifyUser?.(p.ok ? 'Calculation finished' : 'Calculation failed', j.title).catch(() => {});
    if (!p.ok) { toast(`${j.title} failed${p.error ? ': ' + p.error : ''}`, { kind: 'error', timeout: 0, action: { label: 'Show log', run: () => this.command('calc.jobs', j.jobId) } }); return; }
    if (p.docId) {
      let d = this.docs.find((x) => x.docId === p.docId);
      const m = await engine.molecule(p.docId).catch(() => null);
      if (!m) return;
      if (d) { this.applyMolecule(d, m, p.summary || (await engine.summary(p.docId)), { keepSelection: true }); d.dirty = true; }
      else {
        const s = p.summary || (await engine.summary(p.docId));
        d = this.makeDoc(s, m, s.path); d.name = s.path ? s.path.split(/[\\/]/).pop() : `${j.title} result`;
        this.activate(d, { fit: true });
      }
      toast(`${j.title} finished`, { kind: 'ok' });
    } else toast(`${j.title} finished`, { kind: 'ok' });
  }

  // ---------- misc ----------
  /** Long engine request with a busy pill and a Cancel button. Returns null when cancelled or failed. */
  async runCancellable(method, params, label) {
    let token = null;
    this.setBusy(label, () => { if (token != null) api.cancel(token); });
    try {
      return await request(method, params, { cancellable: true, onToken: (t) => { token = t; } });
    } catch (e) {
      if (e.code !== 'cancelled') this.error(label.replace(/…$/, '') + ' failed', e);
      else this.status('Cancelled');
      return null;
    } finally { this.setBusy(null); }
  }

  async openTextDoc(text, fileName) {
    try {
      const s = await engine.openText(text, null, fileName);
      const m = await engine.molecule(s.docId);
      const d = this.makeDoc(s, m); d.name = fileName || 'Dropped text';
      this.activate(d, { fit: true });
    } catch (e) { this.error(`Could not read ${fileName || 'the text'}`, e); }
  }

  /** ViewChange from a console command run on `d`. Nothing is drawn if another document is active by now. */
  applyViewChange(v, d = this.active) {
    const vp = this.viewport;
    if (d !== this.active) { if (v.close && d) this.closeDoc(d); return; }
    const styleMap = { ball: 'ballAndStick', stick: 'tube', spacefill: 'spaceFilling', wire: 'wireframe', cartoon: 'cartoon', ballAndStick: 'ballAndStick', tube: 'tube', spaceFilling: 'spaceFilling', wireframe: 'wireframe' };
    const hex = (c) => '#' + c.slice(0, 3).map((x) => Math.round(Math.max(0, Math.min(1, x)) * 255).toString(16).padStart(2, '0')).join('');
    const patch = {};
    if (v.style && styleMap[v.style]) patch.style = styleMap[v.style];
    if (v.labels) patch.labelMode = { none: 'none', atoms: 'elementIndex', charges: 'charge', element: 'element', index: 'index', elementIndex: 'elementIndex', charge: 'charge', custom: 'custom' }[v.labels] || 'element';
    if (Array.isArray(v.background) && v.background.length >= 3) patch.background = hex(v.background);
    if (typeof v.hydrogens === 'boolean') patch.showHydrogens = v.hydrogens;
    if (Array.isArray(v.colors) && v.colors.length) {
      for (const c of v.colors) for (const i of c.atoms || []) vp.colorOverrides.set(i, hex(c.rgba || [0.5, 0.5, 0.5]));
      vp.rebuild();
    }
    if (Array.isArray(v.hidden) && v.hidden.length) {
      for (const hd of v.hidden) for (const i of hd.atoms || []) (hd.hidden ? vp.hidden.add(i) : vp.hidden.delete(i));
      vp.rebuild();
    }
    if (Object.keys(patch).length) vp.setOptions(patch);
    if (Array.isArray(v.selection) && d) this.setSelection(v.selection);
    if (Array.isArray(v.measurements)) for (const atoms of v.measurements) if (atoms.length >= 2 && atoms.length <= 4) this.addMeasurement(atoms);
    if (v.charges) this.emit('charges-command', v.charges); // console `charges <scheme>|off` (charges.js)
    if (v.density) this.emit('density-command', v.density); // console `density …`, `excited …` (densities.js)
    if (v.nmr) this.emit('nmr-command', v.nmr); // console `nmr [nucleus] [labels|off]` (nmr.js)
    if (v.dipole) this.emit('dipole-command', v.dipole); // console `dipole show|hide` (dipole-layer.js)
    if (v.espExtrema) this.emit('esp-extrema-command', v.espExtrema); // console `esp extrema` (esp-extrema.js)
    if (v.clip) this.emit('clip-command', v.clip); // console `clip` (clip-plane.js)
    if (v.volume) this.emit('volume-command', v.volume); // console `cube subtract …` (cubes.js)
    if (v.wfn) this.emit('wfn-command', v.wfn); // console `wfn [charges <scheme>]` (wavefunction.js)
    if (v.identify) this.emit('identify-command'); // console `name` (wavefunction.js, naming.js)
    if (v.autoOptimise) this.autoOptimise?.set(v.autoOptimise.on, v.autoOptimise.forceField || undefined); // console `autoopt` (auto-optimise.js)
    if (v.symmetry) this.emit('symmetry-command', v.symmetry); // console `symmetry show|hide` (symmetry-layer.js)
    if (typeof v.stereoLabels === 'boolean') this.emit('stereo-command', v.stereoLabels); // console `stereo labels on|off` (identity.js)
    if (typeof v.unitCell === 'boolean') this.emit('unitcell-command', v.unitCell); // console `cell show|hide` (unit-cell.js)
    if (v.ellipsoids) this.emit('ellipsoids-command', v.ellipsoids); // console `ellipsoids [on|off] [50%]` (disorder.js)
    if (v.assembly) this.emit('assembly-command', v.assembly); // console `assembly asu|<id>` (assembly.js)
    if (v.surface) this.emit('surface-command', v.surface); // console `surface …|off` (surfaces.js)
    if (v.drawing || v.layers) this.emit('smiles-view', v); // console `draw`, `smiles X layer` (smiles-build.js)
    for (const r of v.rotate || []) {
      const axis = new THREE.Vector3(r.axis === 'x' ? 1 : 0, r.axis === 'y' ? 1 : 0, r.axis === 'z' ? 1 : 0);
      vp.orientation.premultiply(new THREE.Quaternion().setFromAxisAngle(axis, -THREE.MathUtils.degToRad(r.degrees || 0))).normalize();
      vp.updateCamera();
    }
    if (v.view) vp.viewAlong(v.view);
    else if (v.fit) vp.fit();
    if (v.orbitalActions?.length && d) this.emit('orbital-actions', v.orbitalActions, d); // console `orbital …` (orbitals.js)
    if (v.vibration) { this.emit('results-tab', 'vibrations'); this.emit('show-mode', v.vibration.mode); }
    if (v.exportImage?.token) {
      // Console `export image|gif|mp4|csv` (export.js runConsoleExport; the engine writes the bytes).
      import('./export.js').then((m) => m.runConsoleExport(this, v.exportImage))
        .then((msg) => { this.status(msg); toast(msg, { kind: 'ok' }); })
        .catch((e) => this.error('Export failed', e));
    }
    if (v.close && d) this.closeDoc(d);
  }

  applyUITheme() {
    const t = this.settings.uiTheme;
    const dark = t === 'dark' || (t === 'system' && window.matchMedia('(prefers-color-scheme: dark)').matches);
    document.documentElement.dataset.uiTheme = dark ? 'dark' : 'light';
    this.viewport.setSystemDark(dark);
    this.emit('ui-theme', dark);
  }

  setBusy(msg, onCancel) {
    // Something else finished while a job runs: its pill comes back.
    if (!msg && this.busyJob && this.jobs.get(this.busyJob)?.done === false) { msg = this.busyJobLabel; onCancel = undefined; }
    this.busy = msg; this.emit('busy', msg, onCancel);
  }
  status(msg) { this.emit('status', msg); }
  error(title, e) {
    console.error(title, e);
    const msg = e?.message || String(e);
    const hint = e?.code === 'not_installed' ? ' (program not installed)' : e?.code === 'offline' ? ' (offline)' : '';
    toast(`${title}: ${msg}${hint}`, { kind: 'error', timeout: 8000 });
  }

  /** Commands from the menu, palette, toolbar and keyboard are dispatched here (see commands.js). */
  command(id, arg) { this.emit('command', id, arg); }
}

export function escapeHTML(s) { return String(s).replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c])); }

/** `keyboard`: opened with a key, so the first item gets the focus, which goes back afterwards. */
export function showContextMenu(x, y, items, { keyboard = false } = {}) {
  document.querySelector('.ctxmenu')?.remove();
  const menu = h('div.ctxmenu', { role: 'menu' });
  const back = keyboard ? document.activeElement : null;
  const done = () => { menu.remove(); document.removeEventListener('mousedown', close, true); document.removeEventListener('keydown', onKey, true); back?.focus?.(); };
  const close = (e) => { if (!menu.contains(e.target)) done(); };
  const onKey = (e) => {
    if (e.key === 'Escape' || !menu.isConnected) { if (keyboard && menu.isConnected) { e.preventDefault(); e.stopPropagation(); } done(); return; }
    const by = { ArrowDown: 1, ArrowUp: -1, Home: 0, End: 0 }[e.key];
    if (by == null && !(keyboard && e.key === 'Tab')) return;
    e.preventDefault(); e.stopPropagation();
    if (by == null) { done(); return; }
    const list = [...menu.querySelectorAll('button:not(:disabled)')], at = list.indexOf(document.activeElement);
    list[e.key === 'Home' ? 0 : e.key === 'End' ? list.length - 1 : at < 0 ? (by > 0 ? 0 : list.length - 1) : (at + by + list.length) % list.length]?.focus();
  };
  for (const it of items) {
    if (it.sep) menu.append(h('div.sep'));
    else if (it.header) menu.append(h('div.ctx-header', {}, it.label));
    else if (it.el) menu.append(it.el(() => done())); // custom row (atom colour swatches)
    else menu.append(h('button', { role: 'menuitem', onclick: () => { done(); it.run(); } }, h('span.check', {}, it.checked ? '✓' : ''), it.label));
  }
  document.body.append(menu);
  const r = menu.getBoundingClientRect();
  menu.style.left = Math.min(x, window.innerWidth - r.width - 4) + 'px';
  menu.style.top = Math.min(y, window.innerHeight - r.height - 4) + 'px';
  setTimeout(() => menu.isConnected && document.addEventListener('mousedown', close, true), 0);
  document.addEventListener('keydown', onKey, true);
  if (keyboard) menu.querySelector('button:not(:disabled)')?.focus();
}
