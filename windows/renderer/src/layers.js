// Layers (macOS VibeViewApp/Layers): overlay conformers, optimisation frames or poses from another program on the
// document's structure. Each layer has its own opacity and tint; Align superposes it on heavy atoms or all atoms
// (engine layer.align: Kabsch fit, atoms matched by file order or through the bonds) and reports the RMSD.
// XYZ / SDF / multi-model PDB ensembles become one layer per structure.
//
// State per document: d.layers = [{layerId, name, molecule, fit, problem, opacity, tint, visible}], d.layerAtoms
// ('heavy' | 'all' | 'protein': by sequence, with d.layerChain and d.layerTargetChain, '' for the most alike), d.layerMatching ('auto' | 'order' | 'graph'). Coordinates and fits live in the engine
// (Methods+Layers.swift); opacity, tint and visibility only here.
//
// Entry points: File ▸ Add Layer… (Ctrl+Alt+O), View ▸ Layers panel, the command palette, Shift+drop of files on the
// window (or a drop on the panel), and the console commands `layer …` and `rmsd …` (handled here, see consoleLayer).
import { h, $, clear, toast } from './dom.js';
import { request, api } from './api.js';
import { consoleWords } from './console-words.js';
import { sliderValueField } from './slider-value.js';
import { LayerOverlay } from './layer-overlay.js';

/** Distinct layer tints (macOS LayerPalette: teal, orange, violet, pink, green, blue, gold). */
export const LAYER_TINTS = ['#1aa6b3', '#f28c26', '#8c59d9', '#e64d8c', '#4db34d', '#4080e6', '#cca61a'];
const MAX_UNTINTED = 0; // every new layer starts tinted (element colours are one click away)

const fmtFit = (f) => f?.summary || (f ? `${f.rmsd.toFixed(3)} Å` : '');

export function buildLayers(app) {
  const vp = app.viewport;
  const overlay = new LayerOverlay(vp);
  app.layerOverlay = overlay;
  let panelOpen = false;

  // ---------- state ----------
  const layersOf = (d) => (d.layers ||= []);
  const atomsMode = (d) => d.layerAtoms || 'heavy';
  const matching = (d) => d.layerMatching || 'auto';
  const FIT_ON = { heavy: 'heavy atoms', all: 'all atoms', protein: 'the protein chains' };
  /** What to align on, as the engine's parameters. */
  const alignParams = (d) => ({ atoms: atomsMode(d), matching: matching(d), ...(atomsMode(d) === 'protein' ? { chain: d.layerChain || undefined, targetChain: d.layerTargetChain || undefined } : {}) });
  const refParams = (d) => (d.frame != null ? { frame: d.frame } : {});
  const nextTint = (d, except = null) => {
    const used = new Set(layersOf(d).filter((l) => l !== except).map((l) => l.tint).filter(Boolean));
    return LAYER_TINTS.find((c) => !used.has(c)) || LAYER_TINTS[layersOf(d).length % LAYER_TINTS.length];
  };
  /** Engine layer JSON merged into the display state (keeps opacity/tint/visibility of a known layer). */
  const adopt = (d, j, old = null) => ({
    layerId: j.layerId, name: j.name, molecule: j.molecule, fit: j.fit || null, problem: j.problem || null,
    formula: j.formula, atomCount: j.atomCount, chains: j.chains || null, targetChains: j.targetChains || null,
    opacity: old?.opacity ?? 0.55, tint: old ? old.tint : (layersOf(d).length < MAX_UNTINTED ? null : nextTint(d)), visible: old?.visible ?? true,
  });
  const merge = (d, list) => {
    for (const j of list) {
      const i = layersOf(d).findIndex((l) => l.layerId === j.layerId);
      if (i >= 0) d.layers[i] = adopt(d, j, d.layers[i]); else d.layers.push(adopt(d, j));
    }
  };

  const sync = () => {
    const d = app.active;
    overlay.setLayers(d ? layersOf(d) : []);
    render();
  };

  /** Engine call that survives an engine restart: lost layers are re-sent (current coordinates) and the call retried. */
  async function call(d, method, params) {
    try { return await request(method, { docId: d.docId, ...params }); } catch (e) {
      if (e.code !== 'not_found' || !layersOf(d).length) throw e;
      const known = (await request('layer.list', { docId: d.docId })).layers.map((l) => l.layerId);
      if (layersOf(d).every((l) => known.includes(l.layerId))) throw e;
      for (const l of d.layers) {
        if (known.includes(l.layerId)) continue;
        const r = await request('layer.add', { docId: d.docId, molecule: l.molecule, name: l.name });
        if (params.layerId === l.layerId) params = { ...params, layerId: r.layer.layerId };
        l.layerId = r.layer.layerId;
      }
      return request(method, { docId: d.docId, ...params });
    }
  }

  // ---------- actions ----------
  /** The number of layers added. A file that can't be read is reported to the user, and to the caller in `problems` ("name: why"). */
  async function addFiles(paths, d = app.active, problems = []) {
    if (!d || !paths?.length) return 0;
    let added = 0;
    for (const path of paths) {
      const name = path.split(/[\\/]/).pop();
      // An empty document takes the first file as its structure (macOS: the document becomes the reference).
      if (!d.molecule.atoms.length && !layersOf(d).length) {
        const nd = await app.openPath(path);
        if (nd) d = nd; else problems.push(`${name}: could not be opened`);
        continue;
      }
      app.setBusy?.(`Adding ${name} as a layer…`);
      try {
        const r = await request('layer.load', { docId: d.docId, path, ...alignParams(d), ...refParams(d) });
        merge(d, r.layers);
        added += r.added;
        const bad = r.layers.filter((l) => l.problem).length;
        if (bad) toast(`${name}: ${r.layers.find((l) => l.problem).problem}${bad > 1 ? ` (${bad} layers)` : ''}`, { kind: 'warn' });
        if (r.truncated) toast(`${name}: only the first ${r.added} structures were added`, { kind: 'warn' });
      } catch (e) { problems.push(`${name}: ${e.message}`); app.error(`Could not add ${name} as a layer`, e); } finally { app.setBusy?.(null); }
    }
    if (added) {
      panelOpen = true;
      sync();
      vp.ensureVisible();
      app.status?.(`Added ${added} layer${added === 1 ? '' : 's'}`);
    }
    return added;
  }

  async function chooseFiles() {
    const d = app.active; if (!d) return;
    const paths = await api.openFileDialog({ title: 'Add Layers: structures to overlay on this one', defaultPath: d.path || undefined });
    if (paths) await addFiles(paths, d);
  }

  /** True when the layer was added. */
  async function addSnapshot() {
    const d = app.active; if (!d || !d.molecule.atoms.length) return false;
    try {
      const r = await request('layer.add', { docId: d.docId, ...refParams(d), name: d.frame != null ? `Frame ${d.frame + 1}` : undefined });
      merge(d, [r.layer]); panelOpen = true; sync();
      return true;
    } catch (e) { app.error('Could not add a snapshot layer', e); return false; }
  }

  async function addFrames(frames) {
    const d = app.active; if (!d) return;
    try {
      const r = await request('layer.addFrames', { docId: d.docId, frames, ...alignParams(d), ...refParams(d) });
      merge(d, r.layers); panelOpen = true; sync();
    } catch (e) { app.error('Could not add frames as layers', e); }
  }

  async function align(layerId = null, d = app.active) {
    if (!d || !layersOf(d).length) return null;
    try {
      const r = await call(d, 'layer.align', { ...(layerId ? { layerId } : {}), ...alignParams(d), ...refParams(d) });
      merge(d, r.layers);
      if (d === app.active) sync();
      if (!layerId && r.aligned) app.status?.(`Aligned ${r.aligned} layer${r.aligned === 1 ? '' : 's'} on ${FIT_ON[atomsMode(d)]}`);
      return r;
    } catch (e) { app.error('Alignment failed', e); return null; }
  }

  async function reset(l, d = app.active) {
    try { const r = await call(d, 'layer.reset', { layerId: l.layerId }); merge(d, [r.layer]); sync(); } catch (e) { app.error('Could not reset the layer', e); }
  }

  async function remove(l, d = app.active) {
    d.layers = layersOf(d).filter((x) => x !== l);
    sync();
    request('layer.remove', { docId: d.docId, layerId: l.layerId }).catch(() => {});
  }

  async function removeAll(d = app.active) {
    if (!d) return;
    d.layers = [];
    sync();
    request('layer.remove', { docId: d.docId, all: true }).catch(() => {});
  }

  const setLayer = (l, patch) => { Object.assign(l, patch); overlay.setLayers(layersOf(app.active)); };

  // ---------- panel ----------
  const wrap = $('#viewport-wrap');
  const list = h('div.ly-list');
  const empty = h('div.ly-empty', {}, 'Drop structure files here (or Shift+drop them anywhere on the window), or use + to add files, a snapshot of this structure or optimisation frames. Layers are aligned on the structure and their RMSD is shown.');
  const atomsSeg = h('div.segmented.ly-seg', { role: 'radiogroup' },
    ...[['heavy', 'Heavy atoms', 'Fit on heavy atoms (hydrogens follow the fit but don\'t count)'], ['all', 'All atoms', 'Fit on every atom, hydrogens paired by position'], ['protein', 'Protein', 'Fit on the Cα atoms of residues paired by a sequence alignment; residues that lie apart are left out']].map(([v, label, title]) =>
      h('button', { type: 'button', dataset: { value: v }, title, onclick: () => setAtoms(v) }, label)));
  const matchSel = h('select.ly-match', { title: 'How atoms are paired: Auto tries the file order and the bond graph and keeps the better fit',
    onchange: () => { const d = app.active; if (!d) return; d.layerMatching = matchSel.value; if (layersOf(d).some((l) => l.fit || l.problem)) align(); } },
    h('option', { value: 'auto' }, 'Auto'), h('option', { value: 'order' }, 'File order'), h('option', { value: 'graph' }, 'Bonds'));
  const chainSel = (key, title) => h('select.ly-match', { title, 'aria-label': title, onchange: (ev) => { const d = app.active; if (!d) return; d[key] = ev.target.value; align(); } });
  const layerChain = chainSel('layerChain', 'Chain of the layer to fit (Auto: the one most alike)'), targetChain = chainSel('layerTargetChain', 'Chain of the structure to fit on (Auto: the one most alike)');
  const chainRow = h('div.ly-chains', {}, h('span', {}, 'Chain'), layerChain, h('span', {}, 'on'), targetChain);
  const alignAllBtn = h('button.btn.small.primary', { title: 'Superpose every layer on the structure (Kabsch fit) and report the RMSD', onclick: () => align() }, 'Align All');
  const foot = h('div.ly-foot', {}, atomsSeg, matchSel, chainRow, h('span.grow'), alignAllBtn);
  const menu = h('div.ly-menu', { hidden: true });
  const addBtn = h('button.icon-btn.ly-add', { title: 'Add layers', innerHTML: '&#xFF0B;', onclick: (e) => { e.stopPropagation(); toggleMenu(); } });
  const head = h('div.ly-head', {}, h('span', {}, 'Layers'), h('span.grow'), addBtn,
    h('button.icon-btn', { title: 'Hide the layers panel (layers stay visible)', innerHTML: '&#x2715;', onclick: () => { panelOpen = false; render(); } }));
  const panel = h('div.layers-panel', { hidden: true }, head, menu, empty, list, foot);
  wrap.append(panel);

  function setAtoms(v) {
    const d = app.active; if (!d) return;
    d.layerAtoms = v;
    for (const b of atomsSeg.children) b.classList.toggle('on', b.dataset.value === v);
    if (layersOf(d).some((l) => l.fit || l.problem)) align();
  }

  function toggleMenu(force) {
    const show = force ?? menu.hidden;
    menu.hidden = !show;
    if (!show) return;
    const d = app.active;
    clear(menu);
    const item = (label, fn, title) => h('button.ly-menu-item', { type: 'button', title, onclick: () => { toggleMenu(false); fn(); } }, label);
    menu.append(item('Add files…', chooseFiles, 'Structure files to overlay (Ctrl+Alt+O)'),
      item('Add snapshot of the structure', addSnapshot, 'Copy the current structure into a layer, to compare against later edits'));
    const n = d?.summary?.frameCount || 1;
    if (n > 1) menu.append(item('Add first frame', () => addFrames('first')), item('Add first and last frames', () => addFrames('firstLast')),
      item(`Add all frames${n > 60 ? ' (first 60)' : ''}`, () => addFrames('all')));
    if (d && layersOf(d).length) menu.append(h('div.ly-menu-sep'), item('Remove all layers', () => removeAll()));
  }
  document.addEventListener('mousedown', (e) => { if (!menu.hidden && !menu.contains(e.target) && e.target !== addBtn) toggleMenu(false); });

  const swatch = (d, l) => {
    const sw = h('button.ly-swatch' + (l.tint ? '' : '.element'), {
      type: 'button', style: l.tint ? { background: l.tint } : null,
      title: l.tint ? 'Single tint. Click to choose another colour or element colours.' : 'Element colours. Click for a single tint.',
      onclick: (e) => { e.stopPropagation(); openTints(sw, d, l); },
    }, l.tint ? '' : 'C');
    return sw;
  };
  let tintPop = null, tintAnchor = null;
  function openTints(anchor, d, l) {
    tintPop?.remove();
    tintAnchor = anchor;
    tintPop = h('div.ly-tints', {},
      ...LAYER_TINTS.map((c) => h('button.ly-swatch', { type: 'button', style: { background: c }, title: c, onclick: () => { setLayer(l, { tint: c }); closeTints(); render(); } })),
      h('button.ly-swatch.element', { type: 'button', title: 'Element colours', onclick: () => { setLayer(l, { tint: null }); closeTints(); render(); } }, 'C'));
    anchor.after(tintPop);
  }
  function closeTints() {
    if (tintPop?.contains(document.activeElement)) tintAnchor.focus();   // the keyboard goes back to the swatch it came from
    tintPop?.remove(); tintPop = null;
  }
  document.addEventListener('mousedown', (e) => { if (tintPop && !tintPop.contains(e.target)) closeTints(); });

  function render() {
    const d = app.active;
    const ls = d ? layersOf(d) : [];
    panel.hidden = !d || !(panelOpen || false);
    if (panel.hidden) return;
    closeTints();
    empty.hidden = ls.length > 0;
    foot.hidden = !ls.length;
    for (const b of atomsSeg.children) b.classList.toggle('on', b.dataset.value === atomsMode(d));
    matchSel.value = matching(d);
    matchSel.hidden = atomsMode(d) === 'protein'; chainRow.hidden = !matchSel.hidden;
    for (const [sel, key, ids] of [[layerChain, 'layerChain', ls.flatMap((l) => l.chains || [])], [targetChain, 'layerTargetChain', ls.flatMap((l) => l.targetChains || [])]]) {
      const all = [...new Set([...ids, ...(d[key] ? [d[key]] : [])])];
      clear(sel).append(h('option', { value: '' }, 'Auto'), ...all.map((c) => h('option', { value: c }, c || '(none)')));
      sel.value = d[key] || '';
    }
    // The rows are made anew: the keyboard stays on the same button of the same row.
    const controls = (row) => [...(row?.querySelectorAll('button, input') || [])];
    const at = [...list.children].findIndex((r) => r.contains(document.activeElement)), which = controls(list.children[at]).indexOf(document.activeElement);
    clear(list);
    for (const l of ls) {
      const pct = sliderValueField({ value: l.opacity, min: 0.05, max: 1, digits: 0, scale: 100, suffix: '%', label: 'Layer opacity', width: 44,
        commit: (v) => { setLayer(l, { opacity: v }); slider.value = Math.round(v * 100); } });
      const slider = h('input.ly-opacity', { type: 'range', min: 5, max: 100, step: 1, value: Math.round(l.opacity * 100), title: 'Opacity',
        oninput: () => { setLayer(l, { opacity: slider.value / 100 }); pct.show(slider.value / 100); } });
      slider.addEventListener('keydown', (e) => e.stopPropagation());
      const status = l.fit ? h('div.ly-fit', { title: l.fit.method === 'sequence' ? `Residues matched by sequence; ${l.fit.alignedRmsd.toFixed(2)} Å over all ${l.fit.aligned} aligned ones` : `Atoms matched by ${l.fit.method === 'order' ? 'file order' : 'bonds'}` }, `RMSD ${fmtFit(l.fit)}`)
        : l.problem ? h('div.ly-problem', {}, l.problem) : h('div.ly-note', {}, 'Not aligned (file coordinates)');
      list.append(h('div.ly-row' + (l.visible ? '' : '.off'), {},
        h('div.ly-line', {},
          swatch(d, l),
          h('span.ly-name', { title: `${l.name} · ${l.formula || ''} · ${l.atomCount} atoms` }, l.name),
          h('button.icon-btn.ly-eye' + (l.visible ? '.on' : ''), { title: l.visible ? 'Hide layer' : 'Show layer',
            innerHTML: l.visible
              ? '<svg viewBox="0 0 16 16" width="14" height="14"><path d="M1 8s2.6-4.5 7-4.5S15 8 15 8s-2.6 4.5-7 4.5S1 8 1 8z" fill="none" stroke="currentColor" stroke-width="1.3"/><circle cx="8" cy="8" r="2.2" fill="currentColor"/></svg>'
              : '<svg viewBox="0 0 16 16" width="14" height="14"><path d="M1 8s2.6-4.5 7-4.5S15 8 15 8s-2.6 4.5-7 4.5S1 8 1 8z" fill="none" stroke="currentColor" stroke-width="1.3" opacity=".5"/><path d="M2.5 13.5l11-11" stroke="currentColor" stroke-width="1.3"/></svg>',
            onclick: () => { setLayer(l, { visible: !l.visible }); overlay.updateBounds(); render(); } }),
          h('button.btn.small.ly-align', { title: `Superpose this layer on the structure (${FIT_ON[atomsMode(d)]})`, onclick: () => align(l.layerId) }, 'Align'),
          h('button.icon-btn', { title: 'Reset to file coordinates', innerHTML: '&#x21BA;', disabled: !l.fit && !l.problem, onclick: () => reset(l) }),
          h('button.icon-btn', { title: 'Remove layer', innerHTML: '&#x2715;', onclick: () => remove(l) })),
        h('div.ly-line', {}, h('span.ly-op-ico', { innerHTML: '<svg viewBox="0 0 16 16" width="12" height="12"><circle cx="8" cy="8" r="6" fill="none" stroke="currentColor" stroke-width="1.3"/><path d="M8 2a6 6 0 0 1 0 12z" fill="currentColor"/></svg>' }), slider, pct),
        status));
    }
    if (which >= 0) {
      const now = controls(list.children[Math.min(at, list.children.length - 1)]);
      (now[which] && !now[which].disabled ? now[which] : now.find((b) => !b.disabled))?.focus({ preventScroll: true });
    }
  }

  // Drop files on the panel, or Shift+drop anywhere: add them as layers instead of opening them.
  const hint = $('#drop-hint');
  window.addEventListener('dragover', (e) => {
    if (!hint || hint.hidden) return;
    const asLayer = e.shiftKey || panel.contains(e.target);
    const t = asLayer ? 'Drop to add as layers (aligned on the structure)' : 'Drop files to open them  ·  Shift+drop: add as layers';
    if (hint.firstChild && hint.firstChild.textContent !== t) hint.firstChild.textContent = t;
  }, true);
  window.addEventListener('drop', async (e) => {
    const asLayer = (e.shiftKey || (!panel.hidden && panel.contains(e.target))) && app.active?.molecule.atoms.length;
    if (hint?.firstChild) hint.firstChild.textContent = 'Drop files to open them';
    if (!asLayer || e.target.closest?.('.modal-backdrop')) return;   // a dialog takes its own drops
    // shell.js's drop handler still runs (it resets its drag counter) and skips files marked here.
    e.preventDefault(); e.vibeviewLayerDrop = true;
    const paths = [...(e.dataTransfer?.files || [])].map((f) => api.pathForFile(f)).filter(Boolean);
    await addFiles(paths);
  }, true);

  // Document switches, edits and view options.
  app.on('doc', () => { overlay.setLayers(app.active ? layersOf(app.active) : []); render(); });
  app.on('options', () => overlay.refresh());

  // Console: `layer …` and `rmsd …` lines run here (the engine console has no access to display state).
  app.consoleIntercept = (line, print) => consoleLayer(line, print);

  async function consoleLayer(line, print) {
    const words = consoleWords(line);
    const cmd = words[0]?.toLowerCase();
    if (!['layer', 'layers', 'rmsd'].includes(cmd) || line.includes(';')) return false;
    const d = app.active;
    if (!d) { print('No document.', 'error'); return true; }
    const args = words.slice(1);
    const fail = (m) => { print(m, 'error'); return true; };
    const table = () => {
      const lines = [`0  structure${d.name ? ` (${d.name})` : ''}  reference`];
      layersOf(d).forEach((l, k) => lines.push(`${k + 1}  ${l.name}  opacity ${l.opacity.toFixed(2)}${l.visible ? '' : '  hidden'}${l.fit ? `  RMSD ${fmtFit(l.fit)}` : l.problem ? `  (${l.problem})` : ''}`));
      for (const s of lines) print(s);
      return true;
    };
    const resolve = (p) => (/^([a-zA-Z]:[\\/]|[\\/])/.test(p) ? p : `${(d.path || '').replace(/[\\/][^\\/]*$/, '')}\\${p}`);
    const pick = (s) => {
      if (s === 'all') return layersOf(d);
      const n = Number(s);
      if (!Number.isInteger(n) || n < 1 || n > layersOf(d).length) throw new Error(`no layer ${s} (1–${layersOf(d).length})`);
      return [d.layers[n - 1]];
    };
    try {
      if (cmd === 'rmsd') {
        if (['heavy', 'all', 'protein'].includes(args[0])) { d.layerAtoms = args.shift(); render(); }
        if (args.length) {
          const r = await request('layer.rmsd', { docId: d.docId, path: resolve(args.join(' ')), ...alignParams(d), ...refParams(d) });
          if (r.method === 'sequence') { print(`RMSD ${r.summary}`, 'success'); return true; }
          print(`RMSD ${r.rmsd.toFixed(4)} Å over ${r.matched} ${r.atoms === 'heavy' ? 'heavy atoms' : 'atoms'} (atoms matched by ${r.method === 'order' ? 'file order' : 'bonds'})`, 'success');
          return true;
        }
        if (!layersOf(d).length) return fail('no layers; give a file (rmsd other.xyz) or add layers first');
        await align(); return table();
      }
      const sub = (args.shift() || 'list').toLowerCase();
      switch (sub) {
        case 'list': case 'ls': panelOpen = true; render(); return table();
        case 'add': {
          if (!args.length) return fail('usage: layer add <files...>');
          const problems = [], n = await addFiles(args.map(resolve), d, problems);
          if (n || !problems.length) print(`added ${n} layer(s)`, n ? 'success' : '');
          for (const p of problems) print(p, 'error');
          return true;
        }
        case 'snapshot': if (!(await addSnapshot())) return fail(d.molecule.atoms.length ? 'the snapshot could not be added' : 'nothing to copy: the structure is empty'); print(`added ${layersOf(d).at(-1)?.name || 'snapshot'}`, 'success'); return true;
        case 'frames': await addFrames(args[0] || 'firstLast'); return table();
        case 'align':
          if (args[0]) { if (!['heavy', 'all', 'protein'].includes(args[0])) return fail('align on heavy, all or protein'); d.layerAtoms = args[0]; }
          if (args[0] === 'protein') { d.layerChain = args[1] || ''; d.layerTargetChain = args[2] || ''; }   // layer align protein [chain of the layer] [chain of the structure]
          else if (args[1]) { if (!['auto', 'order', 'graph'].includes(args[1])) return fail('matching: auto, order or graph'); d.layerMatching = args[1]; }
          if (!layersOf(d).length) return fail('no layers to align');
          await align(); return table();
        case 'opacity': {
          const v = Number(args[1]);
          if (args.length !== 2 || !(v >= 0 && v <= 1)) return fail('usage: layer opacity <n|all> <0-1>');
          for (const l of pick(args[0])) l.opacity = Math.max(0.05, v);
          sync(); return true;
        }
        case 'show': case 'hide':
          if (args.length !== 1) return fail(`usage: layer ${sub} <n|all>`);
          for (const l of pick(args[0])) l.visible = sub === 'show';
          sync(); return true;
        case 'tint': {
          if (args.length !== 2) return fail('usage: layer tint <n|all> <#rrggbb|colour name|element>');
          let tint = null;
          if (args[1].toLowerCase() !== 'element') {
            const probe = new Option().style; probe.color = args[1];
            if (!probe.color) return fail(`unknown colour '${args[1]}'`);
            const c = document.createElement('canvas').getContext('2d'); c.fillStyle = probe.color; tint = c.fillStyle;
          }
          for (const l of pick(args[0])) l.tint = tint;
          sync(); return true;
        }
        case 'remove': case 'rm':
          if (args.length !== 1) return fail('usage: layer remove <n|all>');
          if (args[0] === 'all') await removeAll(); else for (const l of pick(args[0])) await remove(l);
          print(`${layersOf(d).length} layer(s) left`); return true;
        default:
          return fail(`unknown layer command '${sub}'. Try: list, add, snapshot, frames, align, opacity, show, hide, tint, remove`);
      }
    } catch (e) { return fail(e.message); }
  }

  app.layers = {
    chooseFiles, addFiles, addSnapshot, addFrames, align, removeAll,
    /** Layers the engine already added (structure.fromSMILES / the 2D editor / console `smiles X layer`). */
    addEngineLayers: (list, d = app.active) => { if (!d || !list?.length) return; merge(d, list); panelOpen = true; if (d === app.active) { sync(); vp.ensureVisible(); } app.status?.(`Added ${list.length} layer${list.length === 1 ? '' : 's'}`); },
    togglePanel: () => { panelOpen = !panelOpen; render(); },
    showPanel: () => { panelOpen = true; render(); },
    /** Smoke test: open the + menu ('menu') or the first layer's tint palette ('tints'). */
    smokeUI: (kind) => { if (kind === 'menu') toggleMenu(true); if (kind === 'tints') list.querySelector('.ly-swatch')?.click(); },
  };
  render();
}

/**
 * Smoke-test hook (VIBEVIEW_SMOKE_LAYER): "<file>[|heavy|all][|order|graph|auto][|menu|tints]" adds the file as layers on
 * the active document, aligns them and logs each layer's RMSD; menu/tints open that part of the panel for a screenshot.
 */
export async function smokeLayer(app, spec, log) {
  const [file, atoms = 'heavy', match = 'auto', ui = ''] = spec.split('|');
  const d = app.active;
  if (!d || !app.layers) return { ok: false };
  d.layerAtoms = atoms; d.layerMatching = match;
  const n = await app.layers.addFiles([file]);
  const r = await app.layers.align();
  for (const [k, l] of (d.layers || []).entries()) log(`layer ${k + 1} ${l.name}: ${l.fit ? `RMSD ${l.fit.summary} (${l.fit.method})` : l.problem}`);
  app.viewport.fit();
  if (ui) app.layers.smokeUI(ui);
  return { ok: n > 0 && !!r && r.aligned > 0, count: n };
}
