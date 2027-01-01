// 2D Structure: a skeletal (ChemDraw-style) drawing of the active structure in the inspector, on a white paper
// card, with its canonical SMILES, Copy SVG and Save SVG / CDXML / MOL. Click the drawing to enlarge it (with
// atom numbers, explicit hydrogens and colour options). Selected atoms are highlighted.
// Engine: drawing.depict / drawing.export (Methods+Drawing.swift). Ported from the macOS DrawingPanel (flat view).
import { h, clear, toast, modal } from './dom.js';
import { api, request, copyText, copyImage as copyPNG } from './api.js';
import { saveFileDialog } from './save-dialog.js';

const COPY_SVG = '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"><rect x="8" y="8" width="12" height="12" rx="2"/><path d="M16 8V5a1 1 0 0 0-1-1H5a1 1 0 0 0-1 1v10a1 1 0 0 0 1 1h3"/></svg>';
const EDIT_SVG = '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"><path d="M4 20l4-1 11-11-3-3L5 16l-1 4z"/><path d="M14 6l3 3"/></svg>';
const ENLARGE_SVG = '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"><path d="M14 4h6v6M10 20H4v-6M20 4l-7 7M4 20l7-7"/></svg>';
const FOLD_KEY = 'vibeview.drawing2d.folded';
const HL_FILL = '#3B82F6';
export const FORMATS = {
  svg: { name: 'SVG image', ext: 'svg' },
  cdxml: { name: 'ChemDraw (CDXML)', ext: 'cdxml' },
  mol: { name: 'MDL Molfile (2D)', ext: 'mol' },
};

/** Signature of the structure's graph: the drawing stays valid while atoms, bonds and charge do not change. */
function graphKey(d) {
  const m = d?.molecule;
  if (!m) return '';
  let s = `${d.docId}|${m.charge}|${m.atoms.length}|`;
  for (const a of m.atoms) s += a.z + (a.pseudoLabel ? `'${a.pseudoLabel}'` : '') + (a.isotope ? `i${a.isotope}` : '') + ',';
  for (const b of m.bonds) s += `${b.a}-${b.b}-${b.order};`;
  return s;
}

function baseName(d) {
  return String(d?.name || 'structure').replace(/\.[^.]+$/, '').replace(/[\\/:*?"<>|]+/g, '_') || 'structure';
}

/** Parses the engine's SVG into an element sized to `w`×`h` px and highlights `selected` (source atom indices). */
function svgElement(r, w, hgt, selected) {
  const doc = new DOMParser().parseFromString(r.svg, 'image/svg+xml');
  const svg = document.importNode(doc.documentElement, true);
  svg.setAttribute('width', String(Math.round(w)));
  svg.setAttribute('height', String(Math.round(hgt)));
  svg.setAttribute('preserveAspectRatio', 'xMidYMid meet');
  if (selected && selected.size && r.atomIndex) {
    const NS = 'http://www.w3.org/2000/svg';
    const g = document.createElementNS(NS, 'g');
    g.setAttribute('class', 'd2-hl');
    const on = r.atomIndex.map((src) => src >= 0 && selected.has(src));
    const bl = r.bondLength || 30;
    for (let k = 0; k + 1 < (r.bondAtoms || []).length; k += 2) {
      const a = r.bondAtoms[k], b = r.bondAtoms[k + 1];
      if (!on[a] || !on[b]) continue;
      const l = document.createElementNS(NS, 'line');
      Object.entries({ x1: r.atomX[a], y1: r.atomY[a], x2: r.atomX[b], y2: r.atomY[b], stroke: HL_FILL, 'stroke-opacity': 0.28, 'stroke-width': bl * 0.42, 'stroke-linecap': 'round' }).forEach(([k2, v]) => l.setAttribute(k2, v));
      g.append(l);
    }
    on.forEach((v, i) => {
      if (!v) return;
      const c = document.createElementNS(NS, 'circle');
      Object.entries({ cx: r.atomX[i], cy: r.atomY[i], r: bl * 0.34, fill: HL_FILL, 'fill-opacity': 0.3 }).forEach(([k2, val]) => c.setAttribute(k2, val));
      g.append(c);
    });
    // Under the bonds, above the white background.
    const bg = svg.querySelector('rect');
    if (bg) bg.after(g); else svg.prepend(g);
  }
  return svg;
}

/** Requests sent with the active document (selection drawn when the structure is too large to draw whole). */
function depictParams(app, d, extra = {}) {
  const sel = [...(d.selection || [])].filter((i) => i < d.molecule.atoms.length).sort((a, b) => a - b);
  return { docId: d.docId, selection: sel, stereoLabels: !!app.stereoLabels, ...extra };
}

function exportAs(app, d, format, opts = {}) { return saveDrawing(app, baseName(d), depictParams(app, d, { format, ...opts })); }

/** Saves a drawing (`params` of drawing.export) where the user chooses. */
export async function saveDrawing(app, name, params) {
  try {
    const r = await request('drawing.export', params);
    if (r.status !== 'ok' || !r.text) { toast(r.message || 'Nothing to export.', { kind: 'warn' }); return; }
    const f = FORMATS[params.format];
    const p = await saveFileDialog({ title: `Save 2D structure as ${f.name}`, defaultPath: `${name}-2d.${f.ext}`, filters: [{ name: f.name, extensions: [f.ext] }, { name: 'All files', extensions: ['*'] }] });
    if (!p) return;
    await api.writeTextFile(p, r.text);
    app.status(`Saved ${p.split(/[\\/]/).pop()}`);
  } catch (e) { toast(`Could not save the 2D structure: ${e.message}`, { kind: 'error' }); }
}

/** PNG (base64) of an SVG string at `scale`× (white background), for the clipboard. */
export function svgToPngBase64(svgText, scale = 2) {
  return new Promise((resolve, reject) => {
    const img = new Image();
    img.onload = () => {
      const c = document.createElement('canvas');
      c.width = Math.max(1, Math.round(img.naturalWidth * scale)); c.height = Math.max(1, Math.round(img.naturalHeight * scale));
      const g = c.getContext('2d');
      g.fillStyle = '#fff'; g.fillRect(0, 0, c.width, c.height);
      g.drawImage(img, 0, 0, c.width, c.height);
      resolve(c.toDataURL('image/png').split(',')[1]);
    };
    img.onerror = () => reject(new Error('the SVG could not be rendered'));
    img.src = 'data:image/svg+xml;charset=utf-8,' + encodeURIComponent(svgText);
  });
}

function copyButton(app, getText, what) {
  return h('button.icon-btn.d2-copy', {
    title: `Copy ${what}`, innerHTML: COPY_SVG,
    onclick: (e) => { e.stopPropagation(); const t = getText(); if (!t) return; copyText(t); app.status(`${what} copied`); },
  });
}

let section = null;   // { root, refresh, setFolded, isFolded }

/** The inspector's "2D Structure" section. */
export function buildDrawingSection(app) {
  // Hidden until View ▸ 2D Structure (Ctrl+Alt+D) or the display pill's 2D button shows it (macOS: a panel toggled from the View menu).
  let foldedNow = localStorage.getItem(FOLD_KEY) !== '0';
  let last = null;          // last drawing.depict result
  let lastKey = '';         // graphKey + selection (when it matters) of `last`
  let seq = 0;
  let timer = null;

  const card = h('div.d2-card', { title: 'Click to enlarge', role: 'button', tabindex: 0 });
  const enlarge = h('button.icon-btn.d2-enlarge', { title: 'Enlarge', innerHTML: ENLARGE_SVG, onclick: (e) => { e.stopPropagation(); openEnlarged(app); } });
  const note = h('div.d2-note');
  const smilesText = h('span.d2-smiles.selectable.mono');
  const smilesRow = h('div.d2-smiles-row', {}, h('span.k', {}, 'SMILES'), smilesText, copyButton(app, () => last?.smiles, 'SMILES'));
  const copySvg = h('button.btn.small', { title: 'Copy the drawing as SVG text (paste into Inkscape, PowerPoint, web pages)', onclick: () => { if (last?.svg) { copyText(last.svg); app.status('SVG copied'); } } }, 'Copy SVG');
  const saveBtns = Object.entries(FORMATS).map(([k, f]) => h('button.btn.small', { title: `Save as ${f.name}…`, onclick: () => app.active && exportAs(app, app.active, k) }, f.ext.toUpperCase() + '…'));
  const actions = h('div.d2-actions', {}, copySvg, h('span.grow'), ...saveBtns);
  // 2D editor (sketch-editor.js): change the drawing and render it back in 3D.
  const editBtn = h('button.icon-btn.d2-enlarge.d2-edit', { title: 'Edit in the 2D editor (Ctrl+Alt+K), then Render 3D', innerHTML: EDIT_SVG, onclick: (e) => { e.stopPropagation(); app.command('build.sketch', { fromStructure: true }); } });
  const body = h('div.section-body', {}, h('div.d2-card-wrap', {}, card, editBtn, enlarge), note, smilesRow, actions);
  const closeBtn = h('button.icon-btn.d2-close', { type: 'button', title: 'Hide the 2D structure (Ctrl+Alt+D)', 'aria-label': 'Hide the 2D structure', innerHTML: '&#x2715;', onclick: () => setFolded(true) });
  const head = h('h3', {}, h('span', {}, '2D Structure'), h('span.grow'), closeBtn);
  const root = h('div.section.drawing2d', { dataset: { fold: 'drawing2d' } }, head, body);

  const applyFold = () => {
    root.hidden = foldedNow;
  };
  const setFolded = (on) => {
    foldedNow = !!on; applyFold();
    try { localStorage.setItem(FOLD_KEY, foldedNow ? '1' : '0'); } catch { /* session only */ }
    if (!foldedNow) schedule(0);
  };
  card.addEventListener('click', () => { if (last?.svg) openEnlarged(app); });
  card.addEventListener('keydown', (e) => { if (e.key === 'Enter' || e.key === ' ') { e.preventDefault(); if (last?.svg) openEnlarged(app); } });
  applyFold();

  const draw = () => {
    clear(card);
    const d = app.active;
    const r = last;
    if (!d || !d.molecule.atoms.length) {
      card.classList.add('empty'); card.append(h('span.d2-empty', {}, 'No structure'));
      note.textContent = ''; smilesRow.hidden = true; actions.hidden = true; enlarge.hidden = true; editBtn.hidden = true; return;
    }
    if (!r) { card.classList.add('empty'); card.append(h('span.spinner')); enlarge.hidden = true; editBtn.hidden = true; return; }
    const ok = r.status === 'ok' && r.svg;
    smilesRow.hidden = !r.smiles; smilesText.textContent = r.smiles || ''; smilesText.title = r.smiles || '';
    actions.hidden = !ok; enlarge.hidden = !ok; editBtn.hidden = !ok;
    note.textContent = r.message || '';
    note.classList.toggle('warn', r.status !== 'ok');
    if (!ok) { card.classList.add('empty'); card.append(h('span.d2-empty', {}, r.status === 'tooLarge' ? 'Too large to draw' : 'Nothing to draw')); return; }
    card.classList.remove('empty');
    // Fit the card's width, at most 150 px tall, bonds no longer than 26 px (small molecules stay small).
    const cw = Math.max(120, (card.clientWidth || 246) - 12);
    const s = Math.min(cw / r.width, 150 / r.height, 26 / (r.bondLength || 30));
    card.append(svgElement(r, r.width * s, r.height * s, d.selection));
  };

  const refresh = async () => {
    timer = null;
    const d = app.active;
    if (foldedNow || app.settings?.panels?.inspector === false) return;   // redrawn when shown again
    if (!d || !d.molecule.atoms.length) { last = null; lastKey = ''; draw(); return; }
    // The selection matters only when the structure is too large to draw whole.
    const bigSel = last && last.subset !== 'all' && last.subset !== 'smiles' && last.status !== 'empty';
    const key = graphKey(d) + (bigSel ? '|' + [...d.selection].sort((a, b) => a - b).join(',') : '');
    if (key === lastKey && last) { draw(); return; }
    const my = ++seq;
    try {
      const r = await request('drawing.depict', depictParams(app, d));
      if (my !== seq || d !== app.active) return;
      last = r; lastKey = graphKey(d) + (r.subset !== 'all' ? '|' + [...d.selection].sort((a, b) => a - b).join(',') : '');
    } catch (e) {
      if (my !== seq || e.code === 'cancelled') return;
      last = { status: 'error', message: `The 2D drawing failed: ${e.message}` }; lastKey = '';
    }
    draw();
  };
  const schedule = (ms = 350) => { clearTimeout(timer); timer = setTimeout(refresh, ms); };

  app.on('doc', () => { last = null; lastKey = ''; draw(); schedule(50); });
  app.on('molecule', () => schedule());
  app.on('selection', () => {
    if (last && last.subset !== 'all' && last.subset !== 'smiles') schedule(250); else draw();
  });
  app.on('panels', () => schedule(0));
  app.on('stereo-labels', () => { lastKey = ''; schedule(0); });   // identity.js
  app.on('local-identity', () => schedule());   // an inverted centre: the same atoms and bonds, other wedges
  let lastW = 0;
  new ResizeObserver(() => { const w = card.clientWidth; if (w && w !== lastW) { lastW = w; if (last && !foldedNow) draw(); } }).observe(card);

  section = { root, refresh, setFolded, isFolded: () => foldedNow, last: () => last };
  draw();
  return root;
}

/** View ▸ 2D Structure (Ctrl+Alt+D): shows the inspector and the section, or hides the section. */
export function toggleDrawingSection(app, { show = false } = {}) {
  if (!section) return;
  if (show) {   // console `draw`: show, never hide
    if (app.settings.panels.inspector === false) { app.settings.panels.inspector = true; app.saveSettingsSoon?.(); app.emit('panels'); }
    section.setFolded(false);
  } else if (app.settings.panels.inspector === false) {
    app.settings.panels.inspector = true; app.saveSettingsSoon?.(); app.emit('panels');
    section.setFolded(false);
  } else section.setFolded(!section.isFolded());
  if (!section.isFolded()) {
    if (app.settings.files?.tab === 'files') app.files?.setTab?.('inspector');   // shown on the Inspector, not under Files
    section.root.scrollIntoView({ block: 'nearest' });
  }
}

/** Large view: the drawing at a readable size, with options and the exports. */
export function openEnlarged(app) {
  const d = app.active;
  if (!d) return null;
  const opts = { atomNumbers: false, explicitHydrogens: false, colorByElement: true, subscriptDigits: false };
  let current = null;
  const stage = h('div.d2-stage');
  const smiles = h('div.d2-big-smiles.selectable.mono');
  const msg = h('div.d2-note');
  const check = (label, key, title) => {
    const input = h('input', { type: 'checkbox', checked: opts[key], onchange: () => { opts[key] = input.checked; load(); } });
    return h('label.check', { title }, input, label);
  };
  const load = async () => {
    clear(stage).append(h('span.spinner'));
    try {
      const r = await request('drawing.depict', depictParams(app, d, { ...opts, bondLength: 30 }));
      current = r;
      clear(stage);
      smiles.textContent = r.smiles || '';
      msg.textContent = r.message || '';
      if (r.status !== 'ok' || !r.svg) { stage.append(h('span.d2-empty', {}, r.message || 'Nothing to draw')); return; }
      // Bonds up to 40 px, within 760 × 480.
      const s = Math.min(760 / r.width, 480 / r.height, 40 / r.bondLength);
      stage.append(svgElement(r, r.width * s, r.height * s, d.selection));
    } catch (e) { clear(stage).append(h('span.d2-empty', {}, `The 2D drawing failed: ${e.message}`)); }
  };
  const copyImage = async () => {
    if (!current?.svg) return;
    try {
      await copyPNG(await svgToPngBase64(current.svg, 3));
      app.status('2D structure copied as an image');
    } catch (e) { toast(`Could not copy the image: ${e.message}`, { kind: 'warn' }); }
  };
  const body = h('div.d2-big', {},
    stage,
    h('div.d2-big-row', {}, smiles, copyButton(app, () => current?.smiles, 'SMILES')),
    msg,
    h('div.d2-big-row', {}, check('Atom numbers', 'atomNumbers', 'Number the atoms as in the 3D structure'),
      check('Explicit H', 'explicitHydrogens', 'Draw every hydrogen as its own atom instead of folding them into labels'),
      check('Colour', 'colorByElement', 'Colour heteroatom labels by element'),
      check('Subscript trailing digits', 'subscriptDigits', 'Draw the digits at the end of your own labels as subscripts (R1 as R₁)')));
  const footer = [
    h('button.btn', { title: 'Copy the drawing as a PNG picture (paste into Word, PowerPoint…)', onclick: copyImage }, 'Copy image'),
    h('button.btn', { onclick: () => { if (current?.svg) { copyText(current.svg); app.status('SVG copied'); } } }, 'Copy SVG'),
    h('button.btn', { title: 'Change the drawing in the 2D editor, then Render 3D (Ctrl+Alt+K)', onclick: () => { m.close(); app.command('build.sketch', { fromStructure: true }); } }, 'Edit in 2D…'),
    h('span.grow'),
    ...Object.entries(FORMATS).map(([k, f]) => h('button.btn', { title: `Save as ${f.name}…`, onclick: () => exportAs(app, d, k, opts) }, `Save ${f.ext.toUpperCase()}…`)),
  ];
  const m = modal(`2D Structure — ${d.name}`, body, { width: 820, footer, cls: 'd2-modal' });
  load();
  return m;
}

/** Smoke test (VIBEVIEW_SMOKE_DRAWING): "open", "open;select:1,2,3", "open;enlarge", "fold". */
export async function smokeDrawing(app, spec, log) {
  const wait = (ms) => new Promise((r) => setTimeout(r, ms));
  let ok = !!section;
  for (const step of String(spec).split(';').map((s) => s.trim()).filter(Boolean)) {
    if (step === 'open') { section.setFolded(false); await section.refresh(); await wait(300); }
    else if (step === 'fold') section.setFolded(true);
    else if (step.startsWith('select:')) { app.setSelection(step.slice(7).split(',').map((x) => Number(x) - 1).filter((x) => x >= 0)); await wait(500); }
    else if (step === 'enlarge') { openEnlarged(app); await wait(1500); }
    const r = section.last();
    log(`drawing2d ${step}: ${r ? `${r.status} ${r.subset || ''} smiles=${r.smiles || '-'} atoms=${r.drawnAtomCount ?? '-'} ${r.message || ''}` : 'no result'}`);
    if (step === 'open' && (!r || r.status === 'error')) ok = false;
  }
  return { ok };
}
