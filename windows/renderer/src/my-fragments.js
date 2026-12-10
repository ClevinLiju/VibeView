// Library sidebar ▸ My Fragments (macOS 2c7e232 / ddd0007 / 42261e9 / ff77034, VibeViewApp/Palette/MyFragments.swift):
// fragments the user saved (from the structure, a selection or a SMILES) and built-in fragments they pinned.
// The engine keeps the saved ones as JSON files in %APPDATA%\VibeView\Fragments (VIBEVIEW_FRAGMENTS_DIR overrides it;
// same versioned format as macOS, MolBuild UserFragments) and registers them, so the Place tool attaches them like
// any library fragment (`placeFragment`). Pins are a setting (settings.json `pinnedFragments`; not saved in smoke runs).
//
// [+] in the section heading: Save Selection / Structure as Fragment…, From SMILES…. Right-click a saved fragment:
// Rename…, Set Attachment Point…, Delete…; a pinned one: Remove from My Fragments; a built-in one in the Fragments
// section: Add to / Remove from My Fragments. The 3D view's right-click menu also has Save … as Fragment….
import { h, clear, modal, toast } from './dom.js';
import { request } from './api.js';
import { showContextMenu } from './app.js';
import { drawFragmentSketch } from './fragment-sketch.js';
import { drawThumbnail } from './sidebar.js';

// The saved fragments of the last run, so the section is complete in the first frame (the engine lists them later).
const CACHE_KEY = 'vibeview.myfragments.v1';
const readCache = () => { try { const l = JSON.parse(localStorage.getItem(CACHE_KEY) || '[]'); return Array.isArray(l) ? l.filter((f) => f && typeof f.id === 'string' && typeof f.name === 'string') : []; } catch { return []; } };
const writeCache = (l) => { try { localStorage.setItem(CACHE_KEY, JSON.stringify(l)); } catch { /* storage full or unavailable */ } };

class MyFragments {
  constructor(app) {
    this.app = app;
    this.saved = readCache();
    this.directory = '';
    this.listeners = new Set();
    app.on('fragments', () => this.load());   // engine ready or restarted (it registers the files again on list)
    app.on('ui-theme', () => this.changed());
    this.load();   // the engine may already be up (its 'fragments' event came before the sidebar was built)
  }

  get pinned() { return Array.isArray(this.app.settings.pinnedFragments) ? this.app.settings.pinnedFragments : []; }
  isPinned(id) { return this.pinned.includes(id); }
  pin(id) { if (!this.isPinned(id)) { this.app.settings.pinnedFragments = [...this.pinned, id]; this.app.saveSettingsSoon(); this.changed(); } }
  unpin(id) { this.app.settings.pinnedFragments = this.pinned.filter((x) => x !== id); this.app.saveSettingsSoon(); this.changed(); }

  onChange(fn) { this.listeners.add(fn); return () => this.listeners.delete(fn); }
  changed() {
    if (this.listed) writeCache(this.saved);
    for (const f of this.listeners) { try { f(); } catch (e) { console.error(e); } }
  }

  async load() {
    try {
      const r = await request('fragments.list', {});
      const before = JSON.stringify(this.saved);
      this.saved = r.fragments || [];
      this.directory = r.directory || '';
      this.listed = true;
      if (JSON.stringify(this.saved) === before) return;   // as drawn from the cache
    } catch { this.saved = []; this.listed = false; }   // engine not ready, or an older engine
    this.changed();
  }

  upsert(f) {
    this.saved = [...this.saved.filter((x) => x.id !== f.id), f].sort((a, b) => a.name.localeCompare(b.name, undefined, { sensitivity: 'base' }));
    this.changed();
    // The Place tool shows the payload's name: keep it current after a rename.
    const p = this.app.payload;
    if (p.kind === 'fragment' && p.id === f.id && p.name !== f.name) this.app.setPayload({ kind: 'fragment', id: f.id, name: f.name });
  }

  /** The selection (or the whole structure) of the active document as a fragment; one selected H marks the attachment. */
  async saveAsFragment({ name, atoms } = {}) {
    const d = this.app.active;
    if (!d?.molecule?.atoms.length) { toast('Open or build a structure first', { kind: 'warn' }); return null; }
    const sel = atoms ?? [...d.selection].filter((i) => i < d.molecule.atoms.length).sort((a, b) => a - b);
    if (name == null) {
      name = await promptText({ title: 'Save as Fragment', info: saveInfo(d, sel), value: d.molecule.title || stem(d.name) || 'My fragment', button: 'Save' });
      if (name == null) return null;
    }
    try {
      const r = await request('fragments.save', { docId: d.docId, atoms: sel, name });
      this.upsert(r.fragment);
      toast(`Saved “${r.fragment.name}” to My Fragments`);
      return r.fragment;
    } catch (e) { fail(e); return null; }
  }

  async fromSMILES({ smiles, name } = {}) {
    if (smiles == null) {
      smiles = await promptText({ title: 'Fragment from SMILES', info: 'The fragment is built in 3D and attaches through its first carbon with a hydrogen (change it later by right-clicking).', value: '', button: 'Next', placeholder: 'e.g. CC(C)(C)OC(=O)', mono: true });
      if (smiles == null) return null;
      name = await promptText({ title: 'Name the Fragment', info: smiles, value: smiles, button: 'Save' });
      if (name == null) return null;
    }
    try {
      const r = await request('fragments.fromSmiles', { smiles, name: name || smiles });
      this.upsert(r.fragment);
      return r.fragment;
    } catch (e) { fail(e); return null; }
  }

  async rename(f, name) {
    if (name == null) { name = await promptText({ title: 'Rename Fragment', info: '', value: f.name, button: 'Rename' }); if (name == null) return; }
    try { this.upsert((await request('fragments.rename', { id: f.id, name })).fragment); } catch (e) { fail(e); }
  }

  async setAnchor(f, anchor) {
    try { this.upsert((await request('fragments.setAnchor', { id: f.id, anchor })).fragment); } catch (e) { fail(e); }
  }

  async remove(f) {
    try { await request('fragments.delete', { id: f.id }); } catch (e) { fail(e); return; }
    this.saved = this.saved.filter((x) => x.id !== f.id);
    // Deleting the fragment the Place tool is using falls back to carbon.
    if (this.app.payload.kind === 'fragment' && this.app.payload.id === f.id) this.app.setPayload({ kind: 'element', z: 6 });
    this.changed();
  }

  confirmDelete(f) {
    const dlg = modal(`Delete “${f.name}”?`, h('p', {}, 'It is removed from My Fragments. Structures already built with it are not changed.'), {
      width: 420, cls: 'myfrag-dialog',
      footer: [h('button.btn', { onclick: () => dlg.close() }, 'Cancel'),
        h('button.btn.primary.danger', { onclick: () => { dlg.close(); this.remove(f); } }, 'Delete')],
    });
    return dlg;
  }

  /** Set Attachment Point…: the anchor among the heavy atoms carrying a hydrogen, with the icon showing the new stub. */
  attachmentDialog(f) {
    const cands = f.candidates || [];
    if (!cands.length) return null;
    let chosen = f.anchor;
    const canvas = h('canvas.myfrag-preview', { width: 240, height: 240 });
    drawFragmentSketch(canvas, f.sketch);
    let seq = 0;
    const preview = async () => {
      const k = ++seq;
      try {
        const r = await request('fragments.setAnchor', { id: f.id, anchor: chosen, preview: true });
        if (k === seq) drawFragmentSketch(canvas, r.fragment.sketch);
      } catch { /* keep the last drawing */ }
    };
    const list = h('div.myfrag-anchors', { role: 'radiogroup', 'aria-label': 'Bonds through' },
      ...cands.map((c) => h('label', {}, h('input', { type: 'radio', name: 'myfrag-anchor', value: String(c.atom), checked: c.atom === f.anchor,
        onchange: () => { chosen = c.atom; preview(); } }), ' ', c.label)));
    const body = h('div', {}, h('p.dim', {}, 'Choose the atom that bonds to the structure; one of its hydrogens is replaced.'),
      h('div.myfrag-anchor-row', {}, canvas, list));
    const dlg = modal('Set Attachment Point', body, {
      width: 440, cls: 'myfrag-dialog',
      footer: [h('button.btn', { onclick: () => dlg.close() }, 'Cancel'),
        h('button.btn.primary', { onclick: () => { dlg.close(); if (chosen !== f.anchor) this.setAnchor(f, chosen); } }, 'Set')],
    });
    return dlg;
  }

  /** Right-click menu of a fragment tile (`builtIn`: a library fragment in the Fragments section). */
  tileMenu(ev, f, { builtIn = false } = {}) {
    ev.preventDefault();
    const items = [];
    if (builtIn || this.isPinned(f.id)) {
      items.push(this.isPinned(f.id) ? { label: 'Remove from My Fragments', run: () => this.unpin(f.id) } : { label: 'Add to My Fragments', run: () => this.pin(f.id) });
    } else {
      items.push({ label: 'Rename…', run: () => this.rename(f) });
      if ((f.candidates || []).length) items.push({ label: 'Set Attachment Point…', run: () => this.attachmentDialog(f) });
      items.push({ sep: true });
      items.push({ label: 'Delete…', run: () => this.confirmDelete(f) });
    }
    showContextMenu(ev.clientX, ev.clientY, items);
  }

  /** Items for the 3D view's right-click menu (app.js contextMenu). */
  menuItems() {
    const d = this.app.active;
    if (!d?.molecule?.atoms.length) return [];
    return [{ sep: true }, { label: d.selection.size ? 'Save Selection as Fragment…' : 'Save Structure as Fragment…', run: () => this.saveAsFragment() }];
  }

  /** Header [+] menu. */
  addMenu(btn) {
    const r = btn.getBoundingClientRect();
    const d = this.app.active;
    const has = !!d?.molecule?.atoms.length;
    showContextMenu(r.left, r.bottom + 2, [
      has ? { label: d.selection.size ? 'Save Selection as Fragment…' : 'Save Structure as Fragment…', run: () => this.saveAsFragment() }
        : { el: () => h('button', { role: 'menuitem', disabled: true, title: 'Open or build a structure first' }, h('span.check'), 'Save Structure as Fragment…') },
      { label: 'From SMILES…', run: () => this.fromSMILES() },
    ]);
  }
}

export function myFragments(app) {
  if (!app.myFragments) app.myFragments = new MyFragments(app);
  return app.myFragments;
}

/**
 * A fragment tile (icon + name), as in the Fragments section. `size: [w, h]` (CSS pixels) draws the icon at that size
 * × devicePixelRatio and sets its CSS size, so small sidebar icons stay sharp; without it the canvas is 144×112 and
 * the stylesheet sizes it.
 */
export function fragmentTile(app, f, { builtIn = false, size = null } = {}) {
  const dpr = Math.max(1, window.devicePixelRatio || 1);
  const c = Array.isArray(size) && size[0] > 0 && size[1] > 0
    ? h('canvas', { width: Math.round(size[0] * dpr), height: Math.round(size[1] * dpr), style: { width: `${size[0]}px`, height: `${size[1]}px` } })
    : h('canvas', { width: 144, height: 112 });
  if (f.molecule?.atoms?.length) drawThumbnail(c, f.molecule, { px: size ? dpr : 1 }); else if (f.sketch) drawFragmentSketch(c, f.sketch);   // 3D pictures, as the library rows
  return h('button.frag', {
    dataset: { id: f.id },
    title: `${f.name}: click to pick, then click in the view (or on an atom to attach). Right-click for more`,
    onclick: () => app.setPayload({ kind: 'fragment', id: f.id, name: f.name }),
    oncontextmenu: (ev) => myFragments(app).tileMenu(ev, f, { builtIn }),
  }, c, h('span', {}, f.name));
}

/**
 * The sidebar section. `foldSection(cls, key, title, ...body)` is sidebar.js's foldable section; `onRender` runs after
 * each redraw (the sidebar marks the tile in use). `tileSize: [w, h]` (CSS pixels) draws the icons at that size (fragmentTile).
 */
export function buildMyFragmentsSection(app, foldSection, onRender, { tileSize = null } = {}) {
  const mf = myFragments(app);
  const grid = h('div.frags.myfrags');
  const hint = h('div.empty.myfrag-hint', {}, 'Save a structure or selection with +, or right-click a fragment below ▸ Add to My Fragments.');
  const sec = foldSection('.myfrag-section', 'my-fragments', 'My Fragments', hint, grid);
  const head = sec.querySelector('h3');
  const plus = h('button.icon-btn.myfrag-add', { type: 'button', title: 'Add a fragment', 'aria-label': 'Add a fragment', onclick: () => mf.addMenu(plus) }, '+');
  head.insertBefore(h('span.grow'), head.querySelector('.fold-arrow'));
  head.insertBefore(plus, head.querySelector('.fold-arrow'));
  const render = (notify = true) => {
    clear(grid);
    const pinned = mf.pinned.map((id) => app.fragments.find((f) => f.id === id)).filter(Boolean);
    hint.hidden = pinned.length + mf.saved.length > 0;
    grid.hidden = !hint.hidden;
    for (const f of pinned) grid.append(fragmentTile(app, f, { builtIn: true, size: tileSize }));
    for (const f of mf.saved) grid.append(fragmentTile(app, f, { size: tileSize }));
    if (notify) onRender?.();
  };
  mf.onChange(render);
  app.on('fragments', render);
  render(false);   // built before the sidebar finishes: it marks the tiles itself
  return sec;
}

// ---------- small dialogs ----------

function promptText({ title, info, value = '', button = 'OK', placeholder = '', mono = false }) {
  return new Promise((resolve) => {
    let done = false;
    const finish = (v) => { if (done) return; done = true; dlg.close(); resolve(v); };
    const input = h('input.myfrag-input' + (mono ? '.mono' : ''), { type: 'text', value, placeholder, spellcheck: false, autofocus: true,
      onkeydown: (e) => { if (e.key === 'Enter') { e.preventDefault(); ok(); } } });
    const ok = () => { const s = input.value.trim(); finish(s || null); };
    const dlg = modal(title, h('div', {}, info ? h('p.dim', {}, info) : null, input), {
      width: 440, cls: 'myfrag-dialog',
      onClose: () => { if (!done) { done = true; resolve(null); } },
      footer: [h('button.btn', { onclick: () => finish(null) }, 'Cancel'), h('button.btn.primary', { onclick: ok }, button)],
    });
    setTimeout(() => { input.focus(); input.select(); }, 0);
  });
}

function saveInfo(d, sel) {
  const m = d.molecule;
  if (sel.length === 1 && m.atoms[sel[0]]?.z === 1) return 'The whole structure, attached through the selected hydrogen.';
  if (sel.length && sel.length < m.atoms.length) return `The ${sel.length} selected atoms, attached where the selection is cut from the rest. Right-click the fragment later to change the attachment point.`;
  return 'The whole structure. Select one hydrogen first to choose where it attaches, or right-click the fragment later ▸ Set Attachment Point.';
}

function stem(name) { return String(name || '').replace(/\.[^.]+$/, ''); }

function fail(e) { toast(`Couldn't save the fragment: ${e?.message || e}`, { kind: 'error' }); }

/**
 * Smoke steps (VIBEVIEW_SMOKE_BUILD, sidebar.js smokeBuild), `myfrag:` then:
 *   save=<name>[@<atoms, 1-based, comma>]   save the structure or those atoms
 *   smiles=<SMILES>|<name>                 a fragment from SMILES
 *   pin=<builtin id>                       pin a library fragment
 *   anchor=<name>:<atom, 1-based>          move the attachment point
 *   pick=<name>                            pick a saved fragment for the Place tool
 *   place=<name>@H                         attach it in place of the last bonded hydrogen
 *   dialog=anchor:<name> | menu=<name>     leave the attachment dialog / tile menu open for the screenshot
 */
export async function smokeMyFragments(app, step, log) {
  const mf = myFragments(app);
  const [verb, ...rest] = step.split('=');
  const arg = rest.join('=');
  const byName = (n) => mf.saved.find((f) => f.name === n);
  if (verb === 'save') {
    const [name, atoms] = arg.split('@');
    const f = await mf.saveAsFragment({ name, atoms: atoms ? atoms.split(',').map((x) => Number(x) - 1) : undefined });
    log(`myfrag: saved ${f ? `${f.name} (${f.molecule.atoms.length} atoms, anchor ${f.molecule.atoms[f.anchor].symbol}${f.anchor + 1})` : 'NOTHING'}`);
  } else if (verb === 'smiles') {
    const [smiles, name] = arg.split('|');
    const f = await mf.fromSMILES({ smiles, name: name || smiles });
    log(`myfrag: from SMILES ${f ? f.name : 'FAILED'}`);
  } else if (verb === 'pin') {
    mf.pin(arg); log(`myfrag: pinned ${arg}`);
  } else if (verb === 'anchor') {
    const [name, atom] = arg.split(':');
    const f = byName(name);
    if (f) await mf.setAnchor(f, Number(atom) - 1);
    log(`myfrag: anchor ${name} -> ${byName(name)?.anchor + 1}`);
  } else if (verb === 'pick') {
    const f = byName(arg);
    if (f) app.setPayload({ kind: 'fragment', id: f.id, name: f.name });
    log(`myfrag: pick ${arg}${f ? '' : ' (not found)'}`);
  } else if (verb === 'place') {   // place=<name>@H: attach it in place of the structure's last bonded hydrogen
    const f = byName(arg.split('@')[0]);
    const m = app.active?.molecule;
    let h = -1;
    for (let i = (m?.atoms.length || 0) - 1; i >= 0 && h < 0; i--) if (m.atoms[i].z === 1 && m.bonds.some((b) => b.a === i || b.b === i)) h = i;
    if (f && h >= 0) {
      app.setPayload({ kind: 'fragment', id: f.id, name: f.name });
      await app.placeAt(0, 0, { kind: 'atom', index: h });
    }
    log(`myfrag: place ${arg} -> ${app.active?.summary?.formula}`);
  } else if (verb === 'dialog' && arg.startsWith('anchor:')) {
    const f = byName(arg.slice(7));
    if (f) mf.attachmentDialog(f);
    await new Promise((r) => setTimeout(r, 400));
    log(`myfrag: attachment dialog ${f ? 'open' : 'NOT found'}`);
  } else if (verb === 'menu') {
    const tile = [...document.querySelectorAll('.myfrags .frag')].find((t) => t.textContent === arg);
    const r = tile?.getBoundingClientRect();
    tile?.dispatchEvent(new MouseEvent('contextmenu', { bubbles: true, clientX: r.left + r.width / 2, clientY: r.top + r.height / 2 }));
    log(`myfrag: menu ${arg}${tile ? '' : ' (not found)'}`);
  } else {
    log(`myfrag: unknown step ${step}`);
  }
}
