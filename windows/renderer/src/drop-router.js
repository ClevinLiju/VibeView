// Drag and drop routing (macOS 412ed36 DropRouter / DropKind): one place that decides what a dropped file, folder
// or piece of text does.
//   folder                    → added to the Files sidebar (files-browser.js), which is shown
//   .vibeview                 → session: its documents open (app.openPath → loadSession)
//   .smi .smiles .csv .tsv    → collection window (collections.js)
//   .xtc .trr .dcd .mdcrd       → MD trajectory (md.js): played on the window's structure when the atoms agree,
//                               otherwise opened with the structure found next to it
//   .sdf/.sd with several different molecules → collection; an ensemble of one molecule (conformers, same atom
//                               count in every record) opens as a document with frames
//   anything else             → opened as a document
//   Shift+drop / drop on the Layers panel → layers (layers.js, which handles the event before this module)
//   dragged text (SMILES, coordinates, file text from a browser or editor) → pasted as a structure (clipboard.js)
// Folders and files given on the command line or to a second instance arrive through the same router.
import { api } from './api.js';
import { openCollection } from './collections.js';
import { isTrajectoryPath, dropTrajectory } from './md.js';

const COLLECTION_EXT = new Set(['smi', 'smiles', 'csv', 'tsv']);
const SDF_EXT = new Set(['sdf', 'sd']);
const ext = (p) => (/\.([^.\\/]+)$/.exec(p)?.[1] || '').toLowerCase();

/** 'folder' | 'session' | 'collection' | 'sdf' | 'trajectory' | 'structure' for a path (+ its kind from the main process). */
export function dropKind(path, fsKind) {
  if (fsKind === 'folder') return 'folder';
  const e = ext(path);
  if (e === 'vibeview') return 'session';
  if (COLLECTION_EXT.has(e)) return 'collection';
  if (SDF_EXT.has(e)) return 'sdf';
  if (isTrajectoryPath(path)) return 'trajectory';
  return 'structure';
}

/** True when SDF text holds several records that are not all the same molecule (atom counts differ). */
export function sdfIsCollection(text) {
  // Each record starts right after the "$$$$" line (its title line may be empty).
  const recs = text.replace(/\r\n/g, '\n').split(/^\$\$\$\$[^\n]*\n?/m).filter((r) => r.trim());
  if (recs.length < 2) return false;
  const counts = new Set();
  for (const r of recs.slice(0, 200)) {
    const lines = r.split('\n');
    // header: title, program, comment, counts line ("aaabbb…V2000")
    const c = lines[3] || '';
    counts.add(/V3000/.test(c) ? (/COUNTS\s+(\d+)/.exec(r)?.[1] || '?') : c.slice(0, 3).trim());
    if (counts.size > 1) return true;
  }
  return false;
}

async function readHead(file) {
  try { return await file.slice(0, 4_000_000).text(); } catch { return ''; }
}

/**
 * Opens `items` = [{path, file?, kind?}] by kind. Folders are collected and added to the Files sidebar at once.
 * Returns the number of things handled.
 */
export async function openPaths(app, items) {
  const need = items.filter((it) => !it.kind && it.path);
  if (need.length && api.pathKinds) {
    try { const k = await api.pathKinds(need.map((it) => it.path)); need.forEach((it, i) => { it.kind = k[i]; }); } catch { /* treat as files */ }
  }
  const folders = [];
  let n = 0;
  for (const it of items) {
    if (!it.path) continue;
    if (it.kind === 'missing') { app.error?.(`Not found: ${it.path}`, new Error('the file or folder does not exist')); continue; }
    const kind = dropKind(it.path, it.kind);
    n++;
    if (kind === 'folder') { folders.push(it.path); continue; }
    if (kind === 'collection') { await openCollection(app, it.path); continue; }
    if (kind === 'trajectory') { await dropTrajectory(app, it.path); continue; }   // md.js
    if (kind === 'sdf' && it.file && sdfIsCollection(await readHead(it.file))) { await openCollection(app, it.path); continue; }
    await app.openPath(it.path);   // structures, outputs and .vibeview sessions
  }
  if (folders.length && app.files?.addFolders) {
    app.files.setTab?.('files');
    if (!app.settings.panels.inspector) { app.settings.panels.inspector = true; app.saveSettingsSoon(); app.emit('panels'); }
    await app.files.addFolders(folders);
    app.status(folders.length === 1 ? `Added “${folders[0].split(/[\\/]/).pop()}” to Files` : `Added ${folders.length} folders to Files`);
  }
  return n;
}

/** The window's drop handler (shell.js installDragDrop calls it after layers.js had its chance). */
export async function routeDrop(app, e) {
  const dt = e.dataTransfer;
  if (!dt) return;
  const files = [...(dt.files || [])];
  const entries = [...(dt.items || [])].filter((it) => it.kind === 'file').map((it) => { try { return it.webkitGetAsEntry?.(); } catch { return null; } });
  if (files.length) {
    const items = [];
    const noPath = [];
    files.forEach((f, i) => {
      const p = api.pathForFile(f);
      if (!p) { noPath.push(f); return; }
      const ent = entries[i];
      items.push({ path: p, file: f, kind: ent ? (ent.isDirectory ? 'folder' : 'file') : undefined });
    });
    await openPaths(app, items);
    for (const f of noPath) {
      // No path (e.g. dragged from a browser): send the text.
      if (f.size >= 20_000_000) continue;
      try { const text = await f.text(); await app.openTextDoc(text, f.name); } catch (err) { app.error('Could not read the dropped file', err); }
    }
    return;
  }
  // Dragged text: a SMILES, coordinates or a file's text, pasted as a structure.
  const text = (dt.getData('text/plain') || '').trim();
  if (text && app.clipboard?.pasteText) await app.clipboard.pasteText(text, { source: 'drop' });
}

/** Smoke test (VIBEVIEW_SMOKE_DROP): "<path>[;<path>…]" routes these paths as if dropped (folders → Files);
 *  "text=<s>" drops text (a SMILES or coordinates, "\n" for line breaks). */
export async function smokeDrop(app, spec, log) {
  try {
    if (spec.startsWith('text=')) {
      const r = await app.clipboard.pasteText(spec.slice(5).replace(/\\n/g, '\n'), { source: 'drop' });
      log(`drop: text → ${r?.message} (${r?.source}); formula ${app.active?.summary?.formula}`);
      return { ok: !!r };
    }
    const n = await openPaths(app, spec.split(';').filter(Boolean).map((path) => ({ path })));
    log(`drop: routed ${n}; docs ${app.docs.length}; Files folders ${app.files?.folders().length ?? 0}`);
    return { ok: n > 0 };
  } catch (e) { log(`drop failed: ${e.stack || e}`); return { ok: false }; }
}
