// Offline SMILES → 3D (macOS 0.5.2 "Build 3D", SMILES3D): Build ▸ From SMILES… (Ctrl+Alt+M) shows a live 2D preview
// of the typed SMILES (stereo wedges included) and builds it as the structure, in a new document or as a layer.
// No network: the engine lifts the 2D depiction into 3D and relaxes it with UFF, keeping @/@@ and / \.
// Engine: structure.fromSMILES (Methods+SMILES.swift). Also handles the console's `smiles X new|layer` and `draw`
// view changes (app.applyViewChange → 'smiles-view').
import { h, clear, modal, toast } from './dom.js';
import { request } from './api.js';

export const SMILES_TARGETS = {
  replace: 'Replace the structure',
  new: 'Open as a new document',
  layer: 'Add as a layer',
};

/** Builds `smiles` in 3D and puts it where `target` says. Returns the engine result, or null on failure. */
export async function buildFromSMILES(app, smiles, target = 'replace', { name, quiet = false } = {}) {
  const smi = String(smiles || '').trim();
  if (!smi) return null;
  let d = app.active;
  if (target !== 'new' && !d) target = 'new';
  // An empty document takes the structure (a layer needs something to sit on).
  if (target === 'layer' && d && !d.molecule.atoms.length) target = 'replace';
  const r = await app.runCancellable('structure.fromSMILES',
    { smiles: smi, target, docId: target === 'new' ? undefined : d?.docId, name: name || smi }, 'Building the 3D structure…');
  if (!r) return null;
  await adoptBuilt(app, r, d, smi);
  if (!quiet) app.status(`Built ${r.formula} (${r.atomCount} atoms, UFF geometry${r.stereo?.centres || r.stereo?.doubleBonds ? `, ${stereoText(r.stereo)}` : ''}): optimise with xtb for a real one`);
  return r;
}

/** Applies a structure.fromSMILES / structure.fromSketch result with target replace|new|layer to the front end. */
export async function adoptBuilt(app, r, d, name) {
  if (r.target === 'replace' && d) {
    app.applyMolecule(d, r.molecule, r.summary, { fit: true });
    d.dirty = true; app.updateTitle();
    app.viewport.fit();
  } else if (r.target === 'new' && r.summary) {
    const nd = app.makeDoc(r.summary, r.molecule);
    nd.name = shortName(name || r.formula);
    app.activate(nd, { fit: true });
    app.emit('docs', app.docs, app.active);
  } else if (r.target === 'layer' && r.layer && d) {
    app.layers?.addEngineLayers?.([r.layer], d);
  }
}

export function stereoText(s) {
  if (!s) return '';
  const parts = [];
  if (s.centres) parts.push(`${s.centres} stereocentre${s.centres === 1 ? '' : 's'}`);
  if (s.doubleBonds) parts.push(`${s.doubleBonds} E/Z double bond${s.doubleBonds === 1 ? '' : 's'}`);
  return parts.join(', ');
}

function shortName(s) { s = String(s || 'SMILES'); return s.length > 40 ? s.slice(0, 38) + '…' : s; }

/** Build ▸ From SMILES…: SMILES field, live 2D preview, Replace / New document / Add as layer / Edit in 2D. */
export function openFromSMILES(app, initial = '') {
  const input = h('input.mono', { type: 'text', spellcheck: false, autofocus: true, placeholder: 'Type or paste a SMILES, e.g. N[C@@H](C)C(=O)O or C/C=C/C', value: initial });
  const preview = h('div.smb-preview');
  const info = h('div.smb-info');
  let last = null, seq = 0, timer = null;
  const buttons = {};
  const go = async (target) => {
    if (!last || last.status !== 'ok') return;
    m.close();
    await buildFromSMILES(app, input.value, target);
  };
  buttons.replace = h('button.btn.primary', { onclick: () => go('replace') }, app.active?.molecule.atoms.length ? 'Replace structure' : 'Build 3D');
  buttons.new = h('button.btn', { onclick: () => go('new') }, 'New document');
  buttons.layer = h('button.btn', { title: 'Overlay it on the structure (Layers panel)', onclick: () => go('layer') }, 'Add as layer');
  const editBtn = h('button.btn', { title: 'Open the SMILES in the 2D editor to change it', onclick: () => { m.close(); app.command('build.sketch', { smiles: input.value.trim() }); } }, 'Edit in 2D…');
  const setEnabled = (on) => { for (const b of Object.values(buttons)) b.disabled = !on; editBtn.disabled = !on; buttons.layer.disabled = !on || !app.active?.molecule.atoms.length; };

  const draw = async () => {
    timer = null;
    const smi = input.value.trim();
    const my = ++seq;
    if (!smi) { last = null; clear(preview).append(h('span.d2-empty', {}, 'The drawing appears here')); info.textContent = 'Builds offline: no network needed. Stereo (@, @@, /, \\) is kept.'; info.classList.remove('warn'); setEnabled(false); return; }
    try {
      const r = await request('drawing.depict', { smiles: smi, bondLength: 30 });
      if (my !== seq) return;
      last = r;
      clear(preview);
      if (r.status !== 'ok' || !r.svg) {
        preview.append(h('span.d2-empty', {}, 'Not a valid SMILES'));
        info.textContent = (r.message || 'Not a valid SMILES').replace(/^Not a valid SMILES: /, 'Not a valid SMILES: ');
        info.classList.add('warn'); setEnabled(false); return;
      }
      const doc = new DOMParser().parseFromString(r.svg, 'image/svg+xml');
      const svg = document.importNode(doc.documentElement, true);
      const s = Math.min(600 / r.width, 280 / r.height, 36 / (r.bondLength || 30));
      svg.setAttribute('width', String(Math.round(r.width * s))); svg.setAttribute('height', String(Math.round(r.height * s)));
      preview.append(svg);
      const wedges = (r.wedges || []).length;
      info.textContent = `${r.formula} · ${r.heavyAtomCount} heavy atoms${wedges ? ` · ${wedges} stereocentre${wedges === 1 ? '' : 's'}` : ''} · canonical ${r.smiles}`;
      info.title = r.smiles || '';
      info.classList.remove('warn');
      setEnabled(true);
    } catch (e) {
      if (my !== seq) return;
      last = null; clear(preview).append(h('span.d2-empty', {}, 'Not a valid SMILES')); info.textContent = e.message; info.classList.add('warn'); setEnabled(false);
    }
  };
  input.addEventListener('input', () => { clearTimeout(timer); timer = setTimeout(draw, 250); });
  input.addEventListener('keydown', (e) => { if (e.key === 'Enter') { e.preventDefault(); clearTimeout(timer); draw().then(() => go('replace')); } });
  const m = modal('Structure from SMILES', h('div.smb', {}, input, h('div.smb-card', {}, preview), info), {
    width: 680, cls: 'smb-modal',
    footer: [editBtn, h('span.grow'), buttons.layer, buttons.new, buttons.replace],
  });
  m.smiles = { set: (s) => { input.value = s; return draw(); }, build: go };
  app.smilesDialog = m;
  draw();
  return m;
}

/** Console view changes: `draw` (panel / editor) and layers added by `smiles X layer`. */
export function installSMILESView(app) {
  app.on('smiles-view', async (v) => {
    const d = app.active;
    if (v.layers?.added?.length && d) app.layers?.addEngineLayers?.(v.layers.added, d);
    if (v.drawing) {
      if (v.drawing.action === 'panel') app.command('view.drawing2d', { show: true });
      else if (v.drawing.action === 'edit') app.command('build.sketch', v.drawing.smiles ? { smiles: v.drawing.smiles } : { fromStructure: true });
    }
  });
}

/** Smoke test (VIBEVIEW_SMOKE_SMILES): "dialog:<smiles>" opens the dialog; "<smiles>|replace|new|layer" builds. */
export async function smokeSMILES(app, spec, log) {
  const wait = (ms) => new Promise((r) => setTimeout(r, ms));
  let ok = true;
  for (const step of String(spec).split(';;').map((s) => s.trim()).filter(Boolean)) {
    if (step.startsWith('dialog:')) {
      const m = openFromSMILES(app);
      await m.smiles.set(step.slice(7));
      await wait(300);
      log(`smiles dialog: ${app.smilesDialog ? 'open' : 'missing'}`);
      continue;
    }
    const [smi, target = 'replace'] = step.split('|');
    const r = await buildFromSMILES(app, smi, target);
    log(`smiles ${smi} -> ${target}: ${r ? `${r.formula} ${r.atomCount} atoms, canonical ${r.smiles}` : 'failed'}`);
    if (!r) ok = false;
  }
  return { ok };
}
