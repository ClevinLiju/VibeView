// Collections (File ▸ Open Collection…): an SDF, SMILES or CSV file browsed as a grid of 2D drawings or as a table,
// with text search, a substructure filter (SMILES with * wildcards, [#N] atoms and ~ any-bond) and sorting.
// Double-click (or Enter, or "Open in 3D") opens an entry as a new document: SDF records with 3D coordinates keep
// them, SMILES are built in 3D (MolBuild SMILES3D). Ported from the macOS CollectionWindow (0.6.0).
//
// The engine keeps the collection (Methods+Collections.swift). This window only holds the filtered index list and
// pages rows / drawings in for what is on screen (virtual scrolling), so 10 000-entry files stay responsive.
// When an entry opens, the window steps aside: a pill in the corner brings it back with its filters and scroll.
import { h, clear, modal, segmented } from './dom.js';
import { api, request, engine, copyText } from './api.js';

const SEARCH_SVG = '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round"><circle cx="11" cy="11" r="6.5"/><path d="M16 16l4.5 4.5"/></svg>';
const HEX_SVG = '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linejoin="round"><path d="M12 3l7.8 4.5v9L12 21l-7.8-4.5v-9z"/></svg>';
const GRID_SVG = '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8"><rect x="4" y="4" width="7" height="7" rx="1.5"/><rect x="13" y="4" width="7" height="7" rx="1.5"/><rect x="4" y="13" width="7" height="7" rx="1.5"/><rect x="13" y="13" width="7" height="7" rx="1.5"/></svg>';
const LIST_SVG = '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round"><path d="M8 6h12M8 12h12M8 18h12"/><circle cx="4" cy="6" r="1"/><circle cx="4" cy="12" r="1"/><circle cx="4" cy="18" r="1"/></svg>';
const COPY_SVG = '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"><rect x="8" y="8" width="12" height="12" rx="2"/><path d="M16 8V5a1 1 0 0 0-1-1H5a1 1 0 0 0-1 1v10a1 1 0 0 0 1 1h3"/></svg>';

export const COLLECTION_EXTENSIONS = ['sdf', 'sd', 'smi', 'smiles', 'csv', 'tsv', 'txt'];
const ROW_H = 54;            // table row height (px)
const PAGE = 120;            // rows fetched per request
const MAX_PICS = 2000;       // 2D drawings kept per collection
const open = [];             // live collection windows (hidden ones keep their pill)

export async function chooseCollection(app) {
  const paths = await api.openFileDialog({
    title: 'Open Collection',
    filters: [{ name: 'Molecule collections (SDF, SMILES, CSV)', extensions: COLLECTION_EXTENSIONS }, { name: 'All files', extensions: ['*'] }],
  });
  if (paths) for (const p of paths) await openCollection(app, p);
}

/** Opens `path` as a collection window. Returns the window controller (or null). */
export async function openCollection(app, path, opts = {}) {
  const already = open.find((c) => c.path.toLowerCase() === path.toLowerCase());
  if (already) { already.show(); return already; }
  app.setBusy?.(`Reading ${path.split(/[\\/]/).pop()}…`);
  let info;
  try { info = await request('collection.open', { path }); } catch (e) { app.error?.(`Could not open the collection ${path.split(/[\\/]/).pop()}`, e); return null; } finally { app.setBusy?.(null); }
  return buildWindow(app, path, info, opts);
}

function svgURL(svg) { return 'data:image/svg+xml;charset=utf-8,' + encodeURIComponent(svg); }
function fmtMass(m) { return m == null ? '' : Number(m).toFixed(2); }

function buildWindow(app, path, info, opts) {
  const cid = info.collectionId;
  const rows = new Map();          // index → row
  const pics = new Map();          // index → {svg, message}
  const pending = new Set();       // indices whose rows are being fetched
  const pendingPics = new Set();
  let indices = [];                // filtered, sorted display order
  let mode = opts.mode || 'cards';
  let cardW = 176;
  let selected = null;
  let sort = 'index', descending = false;
  let filterToken = null, filterSeq = 0, filterTimer = 0;
  let status = '';
  let disposed = false;

  // ---------- toolbar ----------
  const search = h('input.coll-search', { type: 'search', placeholder: 'Search name, SMILES, formula, data', title: 'Words in names, SMILES, formulas and data columns (all must match)', oninput: () => scheduleFilter(120) });
  const sub = h('input.coll-sub', { type: 'text', spellcheck: false, placeholder: 'Substructure, e.g. c1ccccc1C(=O)O', title: 'Substructure as SMILES: * any atom, [#7] any nitrogen, ~ any bond. Aromatic rings also match Kekulé rings.', oninput: () => scheduleFilter(350) });
  const subStatus = h('span.coll-substatus');
  const count = h('span.coll-count');
  const size = h('input', { type: 'range', min: 120, max: 300, value: cardW, title: 'Card size', oninput: () => { cardW = Number(size.value); layout(); } });
  const sizeWrap = h('span.coll-size', {}, size);
  const modeSel = segmented([{ value: 'cards', label: 'Grid', icon: GRID_SVG, iconOnly: true, title: 'Grid of drawings' }, { value: 'table', label: 'Table', icon: LIST_SVG, iconOnly: true, title: 'Table' }], mode, (v) => setMode(v), 'coll-mode');
  const sortSel = h('select.coll-sort', { title: 'Sort by', onchange: () => { sort = sortSel.value; refilter(); } },
    [['index', 'File order'], ['name', 'Name'], ['formula', 'Formula'], ['mass', 'Mass'], ['smiles', 'SMILES'], ...(info.columns || []).map((c) => ['prop:' + c, c])]
      .map(([v, l]) => h('option', { value: v }, l)));
  const dirBtn = h('button.icon-btn.coll-dir', { title: 'Ascending / descending', onclick: () => { descending = !descending; dirBtn.textContent = descending ? '↓' : '↑'; refilter(); } }, '↑');
  const toolbar = h('div.coll-toolbar', {},
    h('label.coll-field', {}, h('span.ico', { innerHTML: SEARCH_SVG }), search),
    h('label.coll-field.mono', {}, h('span.ico', { innerHTML: HEX_SVG }), sub),
    subStatus, h('span.grow'), count, h('span.coll-sortwrap', {}, sortSel, dirBtn), modeSel, sizeWrap);

  // ---------- content (virtual scroller) ----------
  const spacer = h('div.coll-spacer');
  const layer = h('div.coll-layer');
  const header = h('div.coll-thead');
  const scroller = h('div.coll-scroll', { tabindex: 0, onscroll: () => render(), onkeydown: (e) => onKey(e) }, spacer, layer);
  const empty = h('div.coll-empty');
  const content = h('div.coll-content', {}, header, scroller, empty);

  // ---------- detail ----------
  const detail = h('div.coll-detail');

  const footInfo = h('span.grow');
  const openBtn = h('button.btn.primary', { disabled: true, onclick: () => selected != null && open3D(selected) }, 'Open in 3D');
  const root = h('div.coll-root', {}, toolbar, h('div.coll-main', {}, content, detail));
  const footer = [footInfo, h('button.btn', { onclick: () => dispose() }, 'Close'), openBtn];
  // Hiding closes the modal (so Esc and the backdrop belong to whatever is in front); showing mounts it again with
  // the same elements, filters and scroll position.
  let dlg = null, hiding = false;
  const mount = () => {
    dlg = modal(`Collection — ${info.fileName}`, root, { width: 1220, cls: 'coll-modal', footer, onClose: () => { if (!hiding) dispose(true); } });
  };
  mount();
  const pill = h('div.coll-pill', { hidden: true },
    h('button.coll-pill-show', { title: 'Show the collection', onclick: () => ctl.show() }, h('span.ico', { innerHTML: GRID_SVG }), info.fileName),
    h('button.icon-btn', { title: 'Close the collection', innerHTML: '&#x2715;', onclick: () => dispose() }));
  document.body.append(pill);

  const notes = [];
  if (info.truncated) notes.push(`only the first ${info.count.toLocaleString()} entries were read`);
  if (info.failed) notes.push(`${info.failed} entr${info.failed === 1 ? 'y' : 'ies'} could not be read`);
  footInfo.textContent = `${info.kind.toUpperCase()} · ${info.count.toLocaleString()} entr${info.count === 1 ? 'y' : 'ies'}${info.smilesColumn ? ` · SMILES from column “${info.smilesColumn}”` : ''}${notes.length ? ' · ' + notes.join(', ') : ''}. Double-click to open in 3D.`;

  const ctl = {
    path, collectionId: cid,
    show() {
      if (disposed) return;
      if (!dlg) { const top = scroller.scrollTop; mount(); scroller.scrollTop = top; }
      pill.hidden = true; positionPills(); scroller.focus(); render();
    },
    hide() { if (!dlg) return; hiding = true; dlg.close(); dlg = null; hiding = false; pill.hidden = false; positionPills(); },
    setSearch(t) { search.value = t; refilter(); },
    setSubstructure(q) { sub.value = q; return refilter(); },
    setMode: (m) => { setMode(m); modeSel.setValue(m); },
    select: (k) => select(k),
    get count() { return indices.length; },
    whenIdle,
  };
  open.push(ctl);

  function dispose(fromModal = false) {
    if (disposed) return;
    disposed = true;
    clearTimeout(filterTimer);
    if (filterToken != null) api.cancel(filterToken);
    pill.remove();
    const i = open.indexOf(ctl); if (i >= 0) open.splice(i, 1);
    positionPills();
    request('collection.close', { collectionId: cid }).catch(() => {});
    if (!fromModal && dlg) dlg.close();
  }

  // ---------- filtering ----------
  function scheduleFilter(ms) { clearTimeout(filterTimer); filterTimer = setTimeout(refilter, ms); }
  let idle = Promise.resolve();
  function whenIdle() { return idle; }
  function refilter() {
    clearTimeout(filterTimer);
    if (filterToken != null) { api.cancel(filterToken); filterToken = null; }
    const seq = ++filterSeq;
    const q = sub.value.trim();
    if (q) { subStatus.textContent = 'Searching…'; subStatus.className = 'coll-substatus'; }
    idle = request('collection.filter', { collectionId: cid, text: search.value, substructure: q, sort, descending },
      { cancellable: true, onToken: (t) => { filterToken = t; } })
      .then((r) => {
        if (seq !== filterSeq || disposed) return;
        filterToken = null;
        indices = r.indices;
        status = r.substructureStatus || '';
        subStatus.textContent = status;
        subStatus.className = 'coll-substatus' + (r.queryValid ? '' : ' bad');
        if (selected == null || !indices.includes(selected)) selected = indices.length ? indices[0] : null;
        scroller.scrollTop = 0;
        layout();
        showDetail();
      })
      .catch((e) => { if (e.code !== 'cancelled' && seq === filterSeq) { subStatus.textContent = e.message; subStatus.className = 'coll-substatus bad'; } });
    return idle;
  }

  // ---------- paging ----------
  function need(list) {
    const rowsMissing = list.filter((k) => !rows.has(k) && !pending.has(k));
    if (rowsMissing.length) {
      // fetch in pages around what is visible
      for (let s = 0; s < rowsMissing.length; s += PAGE) {
        const chunk = rowsMissing.slice(s, s + PAGE);
        chunk.forEach((k) => pending.add(k));
        request('collection.rows', { collectionId: cid, indices: chunk }).then((r) => {
          for (const row of r.rows) rows.set(row.index, row);
          chunk.forEach((k) => pending.delete(k));
          if (!disposed) { render(); if (chunk.includes(selected)) showDetail(); }
        }).catch(() => chunk.forEach((k) => pending.delete(k)));
      }
    }
  }
  let picTimer = 0;
  function needPics(list) {
    const missing = list.filter((k) => !pics.has(k) && !pendingPics.has(k));
    if (!missing.length) return;
    clearTimeout(picTimer);
    // short delay: fast scrolling through thousands of cards does not queue drawings for cards already gone
    picTimer = setTimeout(() => {
      const now = visibleIndices().filter((k) => !pics.has(k) && !pendingPics.has(k));
      for (let s = 0; s < now.length; s += 48) {
        const chunk = now.slice(s, s + 48);
        chunk.forEach((k) => pendingPics.add(k));
        request('collection.depict', { collectionId: cid, indices: chunk, bondLength: 20 }).then((r) => {
          for (const it of r.items) pics.set(it.index, it);
          // Drawings far from the view are drawn again when scrolled back to.
          if (pics.size > MAX_PICS) {
            const keep = new Set([...visibleIndices(), ...chunk, selected]);
            for (const k of pics.keys()) { if (pics.size <= MAX_PICS / 2) break; if (!keep.has(k)) pics.delete(k); }
          }
          chunk.forEach((k) => pendingPics.delete(k));
          if (!disposed) { render(); if (chunk.includes(selected)) showDetail(); }
        }).catch(() => chunk.forEach((k) => pendingPics.delete(k)));
      }
    }, 60);
  }

  // ---------- layout + virtual rendering ----------
  let cols = 1, cardH = 0, rowsTotal = 0;
  function geometry() {
    const w = scroller.clientWidth - 16;
    if (mode === 'cards') {
      cols = Math.max(1, Math.floor((w + 12) / (cardW + 12)));
      const cw = (w - 12 * (cols - 1)) / cols;
      cardH = Math.round(cw * 0.78) + 30;
      rowsTotal = Math.ceil(indices.length / cols);
      return { cw, rowH: cardH + 12 };
    }
    cols = 1; rowsTotal = indices.length;
    return { cw: w, rowH: ROW_H };
  }
  function visibleRange() {
    const { rowH } = geometry();
    const top = scroller.scrollTop;
    const first = Math.max(0, Math.floor(top / rowH) - 2);
    const last = Math.min(rowsTotal, Math.ceil((top + scroller.clientHeight) / rowH) + 2);
    return { first, last, rowH };
  }
  function visibleIndices() {
    const { first, last } = visibleRange();
    return indices.slice(first * cols, last * cols);
  }
  function layout() {
    const { rowH } = geometry();
    spacer.style.height = (rowsTotal * rowH + 16) + 'px';
    sizeWrap.hidden = mode !== 'cards';
    header.hidden = mode !== 'table';
    content.classList.toggle('table', mode === 'table');
    count.textContent = indices.length === info.count ? `${info.count.toLocaleString()} entries` : `${indices.length.toLocaleString()} of ${info.count.toLocaleString()}`;
    empty.textContent = indices.length ? '' : (sub.value.trim() || search.value.trim() ? 'Nothing matches.' : 'The collection is empty.');
    empty.hidden = !!indices.length;
    if (mode === 'table') buildHeader();
    render();
  }

  const extraCols = (info.columns || []).slice(0, 12);
  const colTemplate = () => `64px 56px minmax(140px, 1.3fr) 110px 76px minmax(160px, 1.6fr)${extraCols.map(() => ' minmax(90px, 1fr)').join('')}`;
  function buildHeader() {
    clear(header);
    header.style.gridTemplateColumns = colTemplate();
    const hd = (label, key) => h('div.coll-th' + (sort === key ? '.on' : ''), {
      title: key ? 'Sort' : '',
      onclick: key ? () => { if (sort === key) { descending = !descending; dirBtn.textContent = descending ? '↓' : '↑'; } else { sort = key; descending = false; dirBtn.textContent = '↑'; } sortSel.value = key; refilter(); } : null,
    }, label, sort === key ? (descending ? ' ↓' : ' ↑') : '');
    header.append(hd('', null), hd('#', 'index'), hd('Name', 'name'), hd('Formula', 'formula'), hd('Mass', 'mass'), hd('SMILES', 'smiles'), ...extraCols.map((c) => hd(c, 'prop:' + c)));
  }

  function thumb(k) {
    const p = pics.get(k);
    if (p?.svg) return h('img', { src: svgURL(p.svg), alt: '', draggable: false });
    if (p) return h('span.coll-nopic', { title: p.message || '' }, '⚠');
    return h('span.coll-loading');
  }

  function render() {
    if (disposed) return;
    const { first, last, rowH } = visibleRange();
    const { cw } = geometry();
    const vis = indices.slice(first * cols, last * cols);
    need(vis);
    needPics(vis);
    clear(layer);
    if (mode === 'table') { header.scrollLeft = scroller.scrollLeft; layer.style.width = header.scrollWidth + 'px'; }
    vis.forEach((k, j) => {
      const r = first + Math.floor(j / cols), c = j % cols;
      const row = rows.get(k);
      const on = k === selected;
      let el;
      if (mode === 'cards') {
        el = h('div.coll-card' + (on ? '.on' : ''), { style: { left: (8 + c * (cw + 12)) + 'px', top: (8 + r * rowH) + 'px', width: cw + 'px', height: cardH + 'px' }, title: row ? `${row.name}\n${row.smiles}` : '' },
          h('div.coll-thumb', {}, thumb(k)),
          h('div.coll-name', {}, row ? row.name : '…'));
      } else {
        el = h('div.coll-tr' + (on ? '.on' : '') + (row && !row.valid ? '.invalid' : ''), { style: { top: (8 + r * rowH) + 'px', gridTemplateColumns: colTemplate(), width: header.scrollWidth + 'px' } },
          h('div.coll-thumb.small', {}, thumb(k)),
          h('div.num', {}, String(k + 1)),
          h('div.name', {}, row?.name ?? '…'),
          h('div', {}, row?.formula ?? ''),
          h('div.num', {}, fmtMass(row?.mass)),
          h('div.mono', { title: row?.smiles || '' }, row?.smiles ?? ''),
          ...extraCols.map((cn) => { const v = row?.properties.find((p) => p[0] === cn)?.[1] ?? ''; return h('div', { title: v }, v); }));
      }
      // Selecting makes the cards anew; the second click of a double click must find the card it began on.
      el.addEventListener('mousedown', () => { if (k !== selected) select(k); });
      el.addEventListener('dblclick', () => open3D(k));
      layer.append(el);
    });
  }

  function select(k, scroll = false) {
    if (k == null) return;
    selected = k;
    openBtn.disabled = false;
    if (scroll) {
      const pos = indices.indexOf(k);
      const { rowH } = geometry();
      const top = Math.floor(pos / cols) * rowH;
      if (top < scroller.scrollTop) scroller.scrollTop = top;
      else if (top + rowH > scroller.scrollTop + scroller.clientHeight) scroller.scrollTop = top + rowH - scroller.clientHeight + 16;
    }
    render();
    showDetail();
  }

  function onKey(e) {
    if (!indices.length) return;
    const pos = Math.max(0, indices.indexOf(selected));
    const step = { ArrowRight: 1, ArrowLeft: -1, ArrowDown: cols, ArrowUp: -cols, PageDown: cols * 5, PageUp: -cols * 5 }[e.key];
    if (step) { e.preventDefault(); select(indices[Math.max(0, Math.min(indices.length - 1, pos + step))], true); }
    else if (e.key === 'Home') { e.preventDefault(); select(indices[0], true); }
    else if (e.key === 'End') { e.preventDefault(); select(indices[indices.length - 1], true); }
    else if (e.key === 'Enter' && selected != null) { e.preventDefault(); open3D(selected); }
  }

  function setMode(m) { mode = m; scroller.scrollTop = 0; layout(); if (selected != null) select(selected, true); }

  function showDetail() {
    clear(detail);
    if (selected == null) { detail.append(h('div.coll-empty-detail', {}, indices.length ? 'Select a molecule' : '')); openBtn.disabled = true; return; }
    const k = selected;
    const row = rows.get(k);
    if (!row) { need([k]); detail.append(h('div.coll-empty-detail', {}, '…')); return; }
    const p = pics.get(k);
    if (!p) needPics([k]);
    const big = h('div.coll-big', {}, p?.svg ? h('img', { src: svgURL(p.svg), alt: row.name, draggable: false }) : h('span.coll-msg', {}, p?.message || (row.valid ? '' : row.problem || 'No structure')));
    const copy = h('button.icon-btn.coll-copy', { title: 'Copy SMILES', innerHTML: COPY_SVG, onclick: () => copyText(row.smiles).then(() => app.status?.('SMILES copied')) });
    detail.append(...[big,
      h('div.coll-dname.selectable', {}, row.name),
      row.formula ? h('div.coll-dsub', {}, `${row.formula}${row.mass != null ? ` · ${Number(row.mass).toFixed(2)} g/mol` : ''}${row.atomCount ? ` · ${row.atomCount} atoms` : ''}${row.threeD ? ' · 3D coordinates' : ''}`) : null,
      row.smiles ? h('div.coll-dsmiles', {}, h('span.mono.selectable', {}, row.smiles), copy) : null,
      h('button.btn.coll-open3d', { disabled: !row.valid && !row.smiles, onclick: () => open3D(k) }, 'Open in 3D'),
      row.properties.length ? h('div.coll-props', {}, row.properties.map(([n, v]) => h('div.coll-prop', {}, h('span.k', {}, n), h('span.v.selectable', { title: v }, v)))) : null].filter(Boolean));
    openBtn.disabled = !row.valid && !row.smiles;
  }

  async function open3D(k) {
    const row = rows.get(k);
    app.setBusy?.(`Building ${row?.name || 'the structure'} in 3D…`);
    try {
      const r = await request('collection.entry', { collectionId: cid, index: k });
      const m = await engine.molecule(r.summary.docId);
      const blank = app.active && !app.active.path && !app.active.dirty && !app.active.molecule.atoms.length ? app.active : null;
      const d = app.makeDoc(r.summary, m);
      d.name = r.name || row?.name || 'Molecule';
      d.dirty = false;
      if (blank) app.closeDoc(blank, { force: true, silent: true });
      app.activate(d, { fit: true, orient: true });
      app.status?.(`Opened ${d.name}${r.how === 'smiles3D' ? ' (3D built from SMILES; clean up or optimise with xtb for real work)' : ''}`);
      if (!opts.keepOpen) ctl.hide();
      return d;
    } catch (e) {
      app.error?.(`Could not open ${row?.name || 'the entry'} in 3D`, e);
      return null;
    } finally { app.setBusy?.(null); }
  }
  ctl.open3D = open3D;

  let rafPending = false;
  new ResizeObserver(() => { if (rafPending) return; rafPending = true; requestAnimationFrame(() => { rafPending = false; if (!disposed && dlg) layout(); }); }).observe(scroller);
  if (opts.substructure) sub.value = opts.substructure;
  if (opts.search) search.value = opts.search;
  refilter();
  setTimeout(() => scroller.focus(), 0);
  return ctl;
}

function positionPills() {
  // stack the pills of hidden collections from the left
  let x = 12;
  for (const p of document.querySelectorAll('.coll-pill')) {
    if (p.hidden) continue;
    p.style.left = x + 'px';
    x += p.offsetWidth + 8;
  }
}

/** Smoke test: VIBEVIEW_SMOKE_COLLECTION="path[|substructure[|table|open]]". */
export async function smokeCollection(app, spec, log) {
  const [path, query, view] = spec.split('|');
  const c = await openCollection(app, path, { mode: view === 'table' ? 'table' : 'cards' });
  if (!c) return { ok: false };
  if (query) await c.setSubstructure(query); else await c.whenIdle();
  await new Promise((r) => setTimeout(r, 1500));
  log(`collection: ${c.count} shown`);
  if (view === 'open') {
    const d = await c.open3D((await request('collection.filter', { collectionId: c.collectionId, substructure: query || '' })).indices[0]);
    log(`collection: opened ${d?.name} (${d?.molecule.atoms.length} atoms)`);
    return { ok: !!d, count: c.count };
  }
  return { ok: c.count > 0, count: c.count };
}
