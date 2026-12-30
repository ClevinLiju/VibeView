// Left library sidebar, laid out like macOS (VibeViewApp/Window/LibrarySidebar.swift): a "Fragments" search field that
// filters everything below it, My Fragments (my-fragments.js), Elements (a 4-column grid of tinted tiles, the element
// in use outlined; clicking one offers its hybridized atoms and functional groups in a popover, macOS
// ElementGroupPicker), "Periodic Table…", then the fragment library by category as plain rows (small 3D picture + name).
// Recent files are in File ▸ Open Recent and the command palette. Also the periodic-table popover.
import { h, $, clear } from './dom.js';
import { element, cssColor, textOn, tablePosition, category, ELEMENTS } from './elements.js';
import { request } from './api.js';
import { buildMyFragmentsSection, myFragments, smokeMyFragments } from './my-fragments.js';   // My Fragments, fragment menus
import { drawFragmentSketch } from './fragment-sketch.js';

/** macOS LibrarySidebar.quickElements: H C N O / F P S Cl / Br I B Si. */
const COMMON = [1, 6, 7, 8, 9, 15, 16, 17, 35, 53, 5, 14];

const ICON = {
  search: '<svg viewBox="0 0 16 16" width="13" height="13" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round"><circle cx="6.8" cy="6.8" r="4.6"/><path d="M10.3 10.3L14 14"/></svg>',
  clear: '<svg viewBox="0 0 16 16" width="14" height="14"><circle cx="8" cy="8" r="7" fill="currentColor"/><path d="M5.5 5.5l5 5M10.5 5.5l-5 5" stroke="var(--lib-clear-x, #fff)" stroke-width="1.5" stroke-linecap="round"/></svg>',
  complex: '<svg viewBox="0 0 16 16" width="15" height="15" fill="currentColor" stroke="currentColor"><path d="M8 8V2.5M8 8v5.5M8 8 3 5.5M8 8l5 2.5M8 8 3 10.5M8 8l5-2.5" fill="none" stroke-width="1.1"/><circle cx="8" cy="8" r="2.4" stroke="none"/><g stroke="none"><circle cx="8" cy="2" r="1.3"/><circle cx="8" cy="14" r="1.3"/><circle cx="2.6" cy="5.2" r="1.3"/><circle cx="13.4" cy="5.2" r="1.3"/><circle cx="2.6" cy="10.8" r="1.3"/><circle cx="13.4" cy="10.8" r="1.3"/></g></svg>',
  table: '<svg viewBox="0 0 16 16" width="15" height="15" fill="currentColor"><rect x="1.5" y="1.5" width="3.4" height="3.4" rx="0.8"/><rect x="6.3" y="1.5" width="3.4" height="3.4" rx="0.8"/><rect x="11.1" y="1.5" width="3.4" height="3.4" rx="0.8"/><rect x="1.5" y="6.3" width="3.4" height="3.4" rx="0.8"/><rect x="6.3" y="6.3" width="3.4" height="3.4" rx="0.8"/><rect x="11.1" y="6.3" width="3.4" height="3.4" rx="0.8"/><rect x="1.5" y="11.1" width="3.4" height="3.4" rx="0.8"/><rect x="6.3" y="11.1" width="3.4" height="3.4" rx="0.8"/><rect x="11.1" y="11.1" width="3.4" height="3.4" rx="0.8"/></svg>',
};

// ---------- collapsible sections: as in a macOS sidebar list, a chevron shows on hover; the state is remembered ----------
const FOLD_KEY = 'vibeview.library.collapsed.v2';   // new key with the macOS layout: every section starts open
let foldState = null;
function folded(key) {
  if (!foldState) { try { foldState = JSON.parse(localStorage.getItem(FOLD_KEY) || '{}') || {}; } catch { foldState = {}; } }
  return !!foldState[key];
}
function setFolded(key, on) {
  folded(key);
  if (on) foldState[key] = true; else delete foldState[key];
  try { localStorage.setItem(FOLD_KEY, JSON.stringify(foldState)); } catch { /* storage unavailable: session-only */ }
}
/** Disclosure chevron placed after the heading's title; clicking the heading folds `target`. */
function makeFoldable(head, target, key, { onToggle } = {}) {
  const arrow = h('button.fold-arrow', { type: 'button', 'aria-label': 'Show or hide this section' });
  head.classList.add('foldable');
  head.append(arrow);
  const apply = () => {
    const on = folded(key);
    target.classList.toggle('folded', on);
    arrow.setAttribute('aria-expanded', String(!on));
    head.title = on ? 'Show' : 'Hide';
  };
  head.addEventListener('click', (ev) => {
    if (ev.target.closest('button, input, select, a') && ev.target !== arrow) return;   // controls inside the heading
    setFolded(key, !folded(key)); apply(); onToggle?.();
  });
  apply();
  return apply;
}
/** A library section: small grey heading (foldable) and its body; `title` may be text or an element. */
function foldSection(cls, key, title, ...body) {
  const head = h('h3', {}, h('span.fold-title', {}, title));
  const sec = h('div.section.lib-section' + cls, { dataset: { fold: key } }, head, h('div.section-body', {}, ...body));
  makeFoldable(head, sec, key);
  return sec;
}

/** CSS size of the fragment pictures in the sidebar rows (sidebar.css .frag canvas). */
export const FRAG_ICON = [34, 28];

// ---------- start-up: the library is drawn in the first frame from the last run's list (the engine answers seconds
// later; the same list then replaces it without a visible change), and the pictures are painted just after. ----------
const LIB_CACHE = 'vibeview.library.fragments.v1';
function cachedFragments() {
  try { const list = JSON.parse(localStorage.getItem(LIB_CACHE) || '[]'); return Array.isArray(list) ? list.filter((f) => f && typeof f.id === 'string' && typeof f.name === 'string') : []; } catch { return []; }
}
function cacheFragments(list) {
  try { const s = JSON.stringify(list); if (localStorage.getItem(LIB_CACHE) !== s) localStorage.setItem(LIB_CACHE, s); return s; } catch { return null; }
}
/** Pictures waiting to be drawn, a few milliseconds at a time after the next frame (rows show their names first). */
const pictureQueue = [];
let drawing = false;
function drawLater(fn) {
  pictureQueue.push(fn);
  if (drawing) return;
  drawing = true;
  const drain = () => {
    const t = performance.now();
    while (pictureQueue.length && performance.now() - t < 12) { try { pictureQueue.shift()(); } catch (e) { console.error(e); } }
    if (pictureQueue.length) setTimeout(drain, 0); else drawing = false;
  };
  requestAnimationFrame(() => setTimeout(drain, 0));
}

/** A library fragment as a row: a small 3D picture (drawn for the screen's pixel ratio, so it stays sharp) and its name. */
function fragmentRow(app, f) {
  const dpr = Math.max(1, Math.min(3, window.devicePixelRatio || 1));
  const c = h('canvas', { width: Math.round(FRAG_ICON[0] * dpr), height: Math.round(FRAG_ICON[1] * dpr) });
  drawLater(() => { if (f.molecule?.atoms?.length) drawThumbnail(c, f.molecule, { px: dpr }); else if (f.sketch) drawFragmentSketch(c, f.sketch); });
  return h('button.frag.lib-row', {
    type: 'button', dataset: { id: f.id, name: f.name.toLowerCase() },
    title: `${f.name}: click to pick, then click in the view (or on an atom to attach). Right-click for more`,
    onclick: () => app.setPayload({ kind: 'fragment', id: f.id, name: f.name }),
    oncontextmenu: (ev) => myFragments(app).tileMenu(ev, f, { builtIn: true }),
  }, c, h('span', {}, f.name));
}

export function buildSidebar(app) {
  const root = $('#library');
  root.classList.add('lib-mac');
  // Before the engine is up: the fragments of the last run (also for My Fragments pins and the command palette).
  if (!app.fragments.length) app.fragments = cachedFragments();
  let shownJSON = app.fragments.length ? JSON.stringify(app.fragments) : null;   // the list the rows show
  let engineAnswered = false;

  // ---------- search: filters My Fragments, the element tiles and the fragment library ----------
  const clearBtn = h('button.lib-search-clear', { type: 'button', title: 'Clear', 'aria-label': 'Clear the search', innerHTML: ICON.clear, hidden: true,
    onclick: () => { search.value = ''; filter(); search.focus(); } });
  const search = h('input.lib-search-input', { type: 'text', placeholder: 'Fragments', spellcheck: false, 'aria-label': 'Search fragments and elements',
    oninput: () => filter(),
    onkeydown: (ev) => { if (ev.key === 'Escape' && search.value) { ev.preventDefault(); ev.stopPropagation(); search.value = ''; filter(); } } });
  const searchBar = h('div.lib-search', {}, h('label.lib-search-field', {}, h('span.lib-search-icon', { innerHTML: ICON.search }), search, clearBtn));

  // ---------- Elements ----------
  const tiles = h('div.lib-tiles', { role: 'group', 'aria-label': 'Elements' });
  const tile = (z, extra = false) => h('button.tile.lib-tile' + (extra ? '.recent' : ''), {
    type: 'button', dataset: { z }, 'aria-label': element(z).name,
    title: `${element(z).name} (${z}): click to sketch; hybridized forms and functional groups are offered${extra ? '\nRecently used' : ''}`,
    style: `--el: ${cssColor(z)}`,
    onclick: (ev) => pickElement(z, ev.currentTarget),
  }, element(z).symbol);
  const periodicRow = h('button.lib-row.lib-periodic', { type: 'button', title: 'Periodic table (Ctrl+T)', onclick: () => app.command('build.periodic') },
    h('span.lib-row-icon', { innerHTML: ICON.table }), h('span', {}, 'Periodic Table…'));
  const complexRow = h('button.lib-row.lib-periodic', { type: 'button', title: 'A metal with its ligands: geometry, isomer and charge', onclick: () => app.command('build.complex') },
    h('span.lib-row-icon', { innerHTML: ICON.complex }), h('span', {}, 'Metal Complex…'));
  const elementSection = foldSection('.lib-elements', 'element', 'Elements', tiles, periodicRow, complexRow);

  // ---------- fragment library ----------
  const frags = h('div.lib-frags');
  const noMatch = h('div.lib-empty', { hidden: true }, 'No matches');

  const mySection = buildMyFragmentsSection(app, foldSection, () => { mark(); filter(); }, { tileSize: FRAG_ICON });   // my-fragments.js (top, as on macOS)
  root.append(searchBar, h('div.lib-scroll', {}, mySection, elementSection, frags, noMatch));

  // Element tiles: the twelve of macOS, then elements used recently that are not among them (one more row at most).
  const renderTiles = () => {
    clear(tiles);
    for (const z of COMMON) tiles.append(tile(z));
    const extra = (app.settings.recentElements || []).filter((z) => !COMMON.includes(z) && element(z)).slice(0, 4);
    for (const z of extra) tiles.append(tile(z, true));
    mark();
  };
  const pickElement = (z, anchor) => {
    app.setPayload({ kind: 'element', z });
    openGroupPicker(app, z, anchor);   // the atom alone, hybridized atoms, functional groups (when it has any)
  };
  const mark = () => {
    const p = app.payload;
    for (const t of root.querySelectorAll('.tile')) t.classList.toggle('on', (p.kind === 'element' || p.kind === 'group') && Number(t.dataset.z) === p.z);
    for (const t of root.querySelectorAll('.frag')) t.classList.toggle('on', p.kind === 'fragment' && t.dataset.id === p.id);
  };
  const renderFragments = () => {
    clear(frags);
    if (!app.fragments.length) {
      // First start (nothing cached): grey rows where the library will be, until the engine answers.
      if (!engineAnswered) frags.append(h('div.lib-skeleton', { 'aria-hidden': 'true' }, [0, 1].map((k) => h('div.lib-skel-sec', {}, h('div.lib-skel-head'),
        Array.from({ length: k ? 4 : 6 }, (_, i) => h('div.lib-skel-row', {}, h('span.lib-skel-pic'), h('span.lib-skel-text', { style: { width: `${[62, 48, 70, 55, 40, 66][i]}%` } })))))));
      else frags.append(h('div.lib-empty', {}, 'The fragment library is not available (the engine is not running)'));
      return;
    }
    const byCat = new Map();
    for (const f of app.fragments) { const c = f.categoryTitle || f.category; if (!byCat.has(c)) byCat.set(c, []); byCat.get(c).push(f); }
    for (const [cat, items] of byCat) {
      const sec = foldSection('.lib-frag-cat', 'frag:' + cat, cat, h('div.frags.lib-list', {}, items.map((f) => fragmentRow(app, f))));
      sec.dataset.cat = cat.toLowerCase();
      frags.append(sec);
    }
    mark(); filter();
  };
  // Filtering: rows whose name (or category) holds the text; a section with no match is hidden, matches stay open.
  function filter() {
    const q = search.value.trim().toLowerCase();
    clearBtn.hidden = !q;
    root.classList.toggle('filtering', !!q);
    let any = false;
    for (const sec of root.querySelectorAll('.lib-frag-cat, .myfrag-section')) {
      const catHit = !!q && (sec.dataset.cat || '').includes(q);
      let n = 0;
      for (const r of sec.querySelectorAll('.frag')) {
        const name = (r.dataset.name || r.textContent || '').toLowerCase();
        const hit = !q || catHit || name.includes(q) || (r.dataset.id || '').toLowerCase().includes(q);
        r.hidden = !hit; if (hit) n++;
      }
      sec.hidden = !!q && n === 0;
      if (n) any = true;
    }
    let el = 0;
    for (const t of tiles.children) {
      const e = element(Number(t.dataset.z));
      const hit = !q || e.symbol.toLowerCase() === q || e.name.toLowerCase().includes(q);
      t.hidden = !hit; if (hit) el++;
    }
    const tableHit = !q || 'periodic table'.includes(q) || ELEMENTS.some((e) => e.z > 0 && (e.symbol.toLowerCase() === q || e.name.toLowerCase().startsWith(q)));
    periodicRow.hidden = !tableHit;
    const complexHit = !q || 'metal complex'.includes(q);
    complexRow.hidden = !complexHit;
    elementSection.hidden = !!q && !el && !tableHit && !complexHit;
    if (el || tableHit || complexHit) any = true;
    noMatch.hidden = !q || any;
  }

  app.on('fragments', () => {
    engineAnswered = true;
    const json = app.fragments.length ? cacheFragments(app.fragments) : null;
    if (json && json === shownJSON) return;   // the rows drawn from the cache are already right: keep them
    shownJSON = json;
    renderFragments();
  });
  app.on('payload', () => { if (!tiles.querySelector(`.tile[data-z="${app.payload.z}"]`) && (app.payload.kind === 'element' || app.payload.kind === 'group')) renderTiles(); else mark(); });
  renderTiles(); renderFragments();
  app.library = { focusSearch: () => { search.focus(); search.select(); } };
}

// ---------- element group picker (macOS ElementGroupPicker): popover beside the tile ----------

let openPicker = null;
/** Opens the picker for element z next to `anchor` (a tile); does nothing when z has no groups. */
export async function openGroupPicker(app, z, anchor) {
  openPicker?.close();
  const items = await groupItems(z);
  if (items.length < 2 || !anchor?.isConnected) return false;
  const e = element(z);
  const grid = (list) => h('div.egp-grid', {}, list.map((it) => {
    const c = h('canvas', { width: 80, height: 64 });
    if (it.molecule) drawThumbnail(c, it.molecule); else drawAtomTile(c, z);
    return h('button.egp-item', { type: 'button', dataset: { key: payloadKey(it.payload) }, title: it.title,
      onclick: () => { app.setPayload(it.payload); close(); } },
    c, h('span.egp-label', {}, it.kind === 'atom' && !it.molecule ? e.symbol : it.label),
    h('span.egp-sub', {}, it.kind === 'atom' && !it.molecule ? 'alone, +H' : subtitle(it)));
  }));
  const atoms = items.filter((it) => it.kind === 'atom');
  const groups = items.filter((it) => it.kind !== 'atom');
  const pop = h('div.egp', { role: 'dialog', 'aria-label': `${e.name}: atom or group` },
    h('div.egp-head', {}, h('span.egp-title', {}, e.name), h('span.egp-hint', {}, 'Click empty space to place, a hydrogen to substitute it, a heavy atom to replace it')),
    h('div.egp-sec', {}, 'Atom'), grid(atoms),
    groups.length ? [h('div.egp-sec', {}, 'Functional groups'), grid(groups)] : null);
  const markOn = () => { for (const b of pop.querySelectorAll('.egp-item')) b.classList.toggle('on', b.dataset.key === payloadKey(app.payload)); };
  const place = () => {
    const r = anchor.getBoundingClientRect();
    const side = (anchor.closest('#library') || anchor).getBoundingClientRect();
    const m = pop.getBoundingClientRect();
    pop.style.left = Math.min(window.innerWidth - m.width - 8, side.right + 10) + 'px';
    pop.style.top = Math.max(8, Math.min(window.innerHeight - m.height - 8, r.top - 14)) + 'px';
  };
  const onKey = (ev) => { if (ev.key === 'Escape') { ev.stopPropagation(); ev.preventDefault(); close(); } };
  const onDown = (ev) => { if (!pop.contains(ev.target) && ev.target !== anchor && !anchor.contains(ev.target)) close(); };
  const unsubscribe = app.on('payload', markOn);
  function close() {
    if (openPicker?.pop !== pop) return;
    openPicker = null;
    pop.remove();
    document.removeEventListener('keydown', onKey, true);
    document.removeEventListener('mousedown', onDown, true);
    window.removeEventListener('resize', place);
    unsubscribe?.();
  }
  openPicker = { pop, close };
  document.body.append(pop);
  markOn(); place();
  document.addEventListener('keydown', onKey, true);
  document.addEventListener('mousedown', onDown, true);
  window.addEventListener('resize', place);
  return true;
}
function subtitle(it) {
  if (it.kind === 'atom' && it.hyb) return { sp: 'linear', sp2: 'trigonal', sp3: 'tetrahedral' }[it.hyb] || it.hyb;
  const t = it.title.split(' (')[0];
  return t.length <= 16 ? t : t.slice(0, 15) + '…';
}

// ---------- element groups (engine `build.groups`, MolBuild GroupLibrary) ----------

let groupCache = null;
async function loadGroups() {
  if (groupCache) return groupCache;
  try {
    const r = await request('build.groups', {});
    const map = new Map();
    for (const g of r.groups || []) { if (!map.has(g.element)) map.set(g.element, []); map.get(g.element).push(g); }
    groupCache = map;
  } catch { return new Map(); }   // engine not ready (or an old engine): try again next time
  return groupCache;
}

const payloadKey = (p) => (p.kind === 'group' ? 'g:' + p.id : p.kind === 'element' ? 'e:' + p.z : 'f:' + p.id);

/** Picker items for element z: the atom with automatic hydrogens first, then hybridized atoms and groups. */
async function groupItems(z) {
  const e = element(z);
  const groups = (await loadGroups()).get(z) || [];
  const items = [{ label: `${e.symbol} atom`, title: `${e.name}: hydrogens are added to suit its bonds`, payload: { kind: 'element', z }, molecule: null, kind: 'atom' }];
  for (const g of groups) {
    const bond = g.bondOrder === 2 ? ' (double bond to the clicked atom)' : g.bondOrder === 3 ? ' (triple bond to the clicked atom)' : '';
    items.push({ label: g.label, title: g.name + bond,
      payload: { kind: 'group', id: g.id, z, name: g.name, label: g.label }, molecule: g.molecule, kind: g.kind, hyb: g.hybridization || null });
  }
  return items;
}

/** 3D-looking thumbnail drawn from the fragment's own geometry (depth-sorted shaded balls and bonds); `px`: canvas pixels per CSS pixel. */
export function drawThumbnail(canvas, mol, { bg = null, px = 1 } = {}) {
  const ctx = canvas.getContext('2d');
  const W = canvas.width, H = canvas.height;
  ctx.clearRect(0, 0, W, H);
  if (bg) { ctx.fillStyle = bg; ctx.fillRect(0, 0, W, H); }
  if (!mol || !mol.atoms?.length) return;
  // Principal-ish orientation: tilt slightly so planar rings read as 3D.
  const ax = -0.45, ay = 0.35;
  const rot = (p) => {
    let [x, y, z] = p;
    let y1 = y * Math.cos(ax) - z * Math.sin(ax), z1 = y * Math.sin(ax) + z * Math.cos(ax);
    let x2 = x * Math.cos(ay) + z1 * Math.sin(ay), z2 = -x * Math.sin(ay) + z1 * Math.cos(ay);
    return [x2, y1, z2];
  };
  const P = mol.atoms.map((a) => rot(a.pos));
  const cx = P.reduce((s, p) => s + p[0], 0) / P.length, cy = P.reduce((s, p) => s + p[1], 0) / P.length;
  let ext = 0.8;
  for (const p of P) ext = Math.max(ext, Math.abs(p[0] - cx) * (H / W), Math.abs(p[1] - cy));
  // Row icons (under ~48 CSS px) get fuller balls and thicker bonds, so the structure still reads at that size.
  const small = H / px < 48;
  const k = (Math.min(W, H) * (small ? 0.46 : 0.42)) / (ext + (small ? 0.4 : 0.5));
  const sx = (p) => W / 2 + (p[0] - cx) * k, sy = (p) => H / 2 - (p[1] - cy) * k;
  const items = [];
  for (const b of mol.bonds) items.push({ z: (P[b.a][2] + P[b.b][2]) / 2 - 0.01, bond: b });
  mol.atoms.forEach((a, i) => items.push({ z: P[i][2], atom: i }));
  items.sort((a, b) => a.z - b.z);
  for (const it of items) {
    if (it.bond) {
      const { a, b, order } = it.bond;
      ctx.strokeStyle = '#8a8f98'; ctx.lineWidth = Math.max(1.2 * px, k * (small ? 0.16 : 0.11)); ctx.lineCap = 'round';
      if (order >= 2) {
        const dx = sx(P[b]) - sx(P[a]), dy = sy(P[b]) - sy(P[a]); const l = Math.hypot(dx, dy) || 1;
        const ox = (-dy / l) * k * 0.09, oy = (dx / l) * k * 0.09;
        for (const s of order === 3 ? [-1.6, 0, 1.6] : [-1, 1]) {
          ctx.beginPath(); ctx.moveTo(sx(P[a]) + ox * s, sy(P[a]) + oy * s); ctx.lineTo(sx(P[b]) + ox * s, sy(P[b]) + oy * s); ctx.stroke();
        }
      } else {
        if (order === 1.5) ctx.setLineDash([]);
        ctx.beginPath(); ctx.moveTo(sx(P[a]), sy(P[a])); ctx.lineTo(sx(P[b]), sy(P[b])); ctx.stroke();
      }
    } else {
      const a = mol.atoms[it.atom]; const r = Math.max((a.z === 1 ? 1.7 : 2.4) * px, k * (a.z === 1 ? (small ? 0.26 : 0.2) : (small ? 0.4 : 0.3)));
      const x = sx(P[it.atom]), y = sy(P[it.atom]);
      const g = ctx.createRadialGradient(x - r * 0.35, y - r * 0.35, r * 0.1, x, y, r);
      g.addColorStop(0, '#ffffff'); g.addColorStop(0.35, cssColor(a.z)); g.addColorStop(1, shade(cssColor(a.z), 0.55));
      ctx.fillStyle = g; ctx.beginPath(); ctx.arc(x, y, r, 0, Math.PI * 2); ctx.fill();
      ctx.strokeStyle = 'rgba(0,0,0,0.25)'; ctx.lineWidth = 0.8 * px; ctx.stroke();
    }
  }
}

function shade(hex, f) {
  const n = parseInt(hex.slice(1), 16);
  const r = Math.round(((n >> 16) & 255) * f), g = Math.round(((n >> 8) & 255) * f), b = Math.round((n & 255) * f);
  return `rgb(${r},${g},${b})`;
}

/** Thumbnail for "the atom alone": an element disc with its symbol. */
function drawAtomTile(canvas, z) {
  const ctx = canvas.getContext('2d');
  const W = canvas.width, H = canvas.height, r = Math.min(W, H) * 0.3;
  ctx.clearRect(0, 0, W, H);
  const g = ctx.createRadialGradient(W / 2 - r * 0.35, H / 2 - r * 0.35, r * 0.1, W / 2, H / 2, r);
  g.addColorStop(0, '#ffffff'); g.addColorStop(0.35, cssColor(z)); g.addColorStop(1, shade(cssColor(z), 0.55));
  ctx.fillStyle = g; ctx.beginPath(); ctx.arc(W / 2, H / 2, r, 0, Math.PI * 2); ctx.fill();
  ctx.fillStyle = textOn(z); ctx.font = `600 ${Math.round(r * 0.9)}px system-ui, sans-serif`;
  ctx.textAlign = 'center'; ctx.textBaseline = 'middle';
  ctx.fillText(element(z).symbol, W / 2, H / 2 + 1);
}

/**
 * Periodic table popover: compact, anchored at the viewer's top-left corner, with a GaussView-style picker below
 * the table (the atom alone, hybridized atoms, functional groups). Clicking an element picks the plain atom and
 * keeps the popover open; picking a group (or double-clicking an element, Enter, Esc, clicking outside) closes it.
 */
let openPopover = null;
export function openPeriodicTable(app) {
  if (openPopover) { openPopover.close(); return; }
  const grid = h('div.ptp-grid');
  const info = h('div.ptp-info', {}, 'Pick an element, then the atom alone or a group.');
  const groupHead = h('div.ptp-ghead');
  const groupGrid = h('div.ptp-groups');
  const pop = h('div.ptp', { role: 'dialog', 'aria-label': 'Periodic table' },
    h('div.ptp-head', {}, h('span.ptp-title', {}, 'Periodic table'), h('span.grow'),
      h('button.icon-btn.close', { title: 'Close (Esc)', innerHTML: '&#x2715;', onclick: () => close() })),
    grid, info, groupHead, groupGrid);
  let selZ = app.payload.kind === 'element' || app.payload.kind === 'group' ? app.payload.z : 6;
  const tiles = new Map();
  for (let z = 1; z <= 118; z++) {
    const [row, col] = tablePosition(z);
    const e = element(z);
    const b = h('button.ptp-el.ptc-' + category(z), {
      style: { gridRow: String(row), gridColumn: String(col) },
      title: `${e.name} (${z})`,
      onmouseenter: () => { info.textContent = `${e.name} · Z ${z} · ${e.mass} u · covalent r ${e.covalent.toFixed(2)} Å · vdW r ${e.vdw.toFixed(2)} Å`; },
      onclick: () => { app.setPayload({ kind: 'element', z }); select(z); },
      ondblclick: () => close(),
    }, h('small', {}, z), e.symbol);
    tiles.set(z, b);
    grid.append(b);
  }
  grid.append(h('div.ptp-gap', { style: { gridRow: '8', gridColumn: '1 / -1' } }));
  const markGroups = () => { for (const c of groupGrid.children) c.classList.toggle('on', c.dataset.key === payloadKey(app.payload)); };
  async function select(z) {
    selZ = z;
    for (const [k, t] of tiles) t.classList.toggle('on', k === z);
    groupHead.textContent = `${element(z).name}: the atom alone or a group`;
    const items = await groupItems(z);
    if (selZ !== z || !openPopover) return;
    clear(groupGrid);
    for (const it of items) {
      const c = h('canvas', { width: 104, height: 72 });
      if (it.molecule) drawThumbnail(c, it.molecule); else drawAtomTile(c, z);
      groupGrid.append(h('button.ptp-grp' + (it.kind === 'atom' ? '.atom' : ''), {
        dataset: { key: payloadKey(it.payload) }, title: it.title,
        onclick: () => { app.setPayload(it.payload); close(); },
      }, c, h('span', {}, it.label)));
    }
    markGroups();
  }
  const place = () => {
    const host = document.querySelector('#viewport-wrap') || document.body;
    const r = host.getBoundingClientRect();
    const top = Math.max(8, r.top + 10);
    pop.style.left = Math.max(8, r.left + 10) + 'px';
    pop.style.top = top + 'px';
    pop.style.maxHeight = Math.max(240, window.innerHeight - top - 12) + 'px';
  };
  const onKey = (ev) => {
    // Enter on a button reached with Tab presses it; on the chosen element, or anywhere else, it closes the table.
    if (ev.key === 'Enter' && pop.contains(document.activeElement) && document.activeElement.matches('button:not(.ptp-el.on)')) return;
    if (ev.key === 'Escape' || ev.key === 'Enter') { ev.stopPropagation(); ev.preventDefault(); close(); }
  };
  // Clicks outside close it; the toolbar's element button toggles it itself.
  const onDown = (ev) => { if (!pop.contains(ev.target) && !ev.target.closest?.('.element-btn')) close(); };
  const unsubscribe = app.on('payload', markGroups);
  function close() {
    if (!openPopover) return;
    openPopover = null;
    pop.remove();
    document.removeEventListener('keydown', onKey, true);
    document.removeEventListener('mousedown', onDown, true);
    window.removeEventListener('resize', place);
    unsubscribe?.();
  }
  openPopover = { close };
  document.body.append(pop);
  place();
  document.addEventListener('keydown', onKey, true);
  document.addEventListener('mousedown', onDown, true);
  window.addEventListener('resize', place);
  select(selZ);
}

/**
 * Smoke test (VIBEVIEW_SMOKE_BUILD): steps separated by ';' go through the same Place-tool path as clicks.
 * `<groupId>` places it in empty space, `<groupId>@H` clicks the last hydrogen, `<groupId>@<n>` clicks atom n,
 * `periodic:<Symbol>` opens the periodic-table popover with that element picked (left open for the screenshot),
 * `elements:open` opens the element picker of the current element's tile (left open), `search:<text>` types in the
 * library's search field, `fold:<key>` clicks a section heading (fold or unfold it), `click:<button text>` clicks a
 * visible button (e.g. `click:Move exactly`), `type:<field aria-label>=<text>` types into a field (`type:Rotate Z=60`).
 */
export async function smokeBuild(app, spec, log) {
  let ok = true;
  for (const step of spec.split(';').map((s) => s.trim()).filter(Boolean)) {
    try {
      if (step === 'elements:open') {   // the element picker of the current element's tile (left open for the screenshot)
        const z = app.payload.z || 6;
        const t = document.querySelector('#library .tile[data-z="' + z + '"]');
        const open = t ? await openGroupPicker(app, z, t) : false;
        log(`build: element picker ${open ? 'open' : 'NOT open'} (${document.querySelectorAll('.egp-item').length} items)`);
        continue;
      }
      if (step.startsWith('search:')) {
        const input = document.querySelector('#library .lib-search-input');
        if (input) { input.value = step.slice(7); input.dispatchEvent(new Event('input')); }
        const rows = [...document.querySelectorAll('#library .frag')].filter((r) => r.offsetParent !== null).length;
        log(`build: search ${step.slice(7)}: ${rows} fragment rows`);
        continue;
      }
      if (step.startsWith('myfrag:')) { await smokeMyFragments(app, step.slice(7), log); continue; }   // my-fragments.js
      if (step.startsWith('click:')) {   // click:<button text>, e.g. click:Move exactly (unfolds that tool-card section)
        const b = [...document.querySelectorAll('button')].find((x) => x.offsetParent !== null && x.textContent.trim() === step.slice(6));
        b?.click();
        log('build: ' + step + (b ? '' : ' (not found)'));
        continue;
      }
      if (step.startsWith('type:')) {   // type:<field aria-label>=<text>, e.g. type:Rotate Z=60
        const [label, text = ''] = step.slice(5).split('=');
        const input = document.querySelector(`:is(input, select, textarea)[aria-label="${label}"]`);
        if (input) { input.value = text; input.dispatchEvent(new Event(input.tagName === 'SELECT' ? 'change' : 'input')); await new Promise((r) => setTimeout(r, 900)); }
        log('build: ' + step + (input ? '' : ' (not found)'));
        continue;
      }
      if (step.startsWith('command:')) { Promise.resolve(app.command(step.slice(8))).catch(() => {}); await new Promise((r) => setTimeout(r, 800)); log('build: ' + step); continue; }   // e.g. command:help.about
      if (step.startsWith('fold:')) {   // clicks the heading of a sidebar section (fold:element, fold:frag:<Category>)
        const key = step.slice(5);
        const head = [...document.querySelectorAll('#library .section[data-fold]')].find((s) => s.dataset.fold === key)?.querySelector(':scope > h3');
        head?.click();
        log('build: fold ' + key + (head ? '' : ' (not found)'));
        continue;
      }
      if (step.startsWith('periodic:')) {
        const sym = step.slice(9).toLowerCase();
        const e = ELEMENTS.find((x) => x.symbol.toLowerCase() === sym);
        if (!openPopover) openPeriodicTable(app);
        if (e) document.querySelectorAll('.ptp-el')[e.z - 1]?.click();
        await new Promise((r) => setTimeout(r, 500));
        log(`build: periodic ${sym}: ${document.querySelectorAll('.ptp-grp').length} picker items`);
        continue;
      }
      const [id, target] = step.split('@');
      const z = elementBySymbolPrefix(id);
      app.setPayload(/^[A-Z][a-z]?$/.test(id) ? { kind: 'element', z } : { kind: 'group', id, z, name: id, label: id });
      const m = app.active.molecule;
      let pick = null;
      if (target === 'H') { for (let i = m.atoms.length - 1; i >= 0; i--) if (m.atoms[i].z === 1 && m.bonds.some((b) => b.a === i || b.b === i)) { pick = { kind: 'atom', index: i }; break; } }
      else if (target != null) pick = { kind: 'atom', index: Number(target) };
      const rect = app.viewport.renderer?.domElement?.getBoundingClientRect?.() || { width: 800, height: 600 };
      await app.placeAt(rect.width / 2, rect.height / 2, pick);
      const mol = app.active.molecule;
      log(`build: ${step} -> ${mol.atoms.length} atoms, ${mol.bonds.length} bonds (${app.active.summary.formula})`);
    } catch (e) { ok = false; log(`build: ${step} failed: ${e.message || e}`); }
  }
  app.viewport.fit?.();
  return { ok };
}
function elementBySymbolPrefix(id) {
  const sym = id.split('.')[0].toLowerCase();
  return ELEMENTS.find((x) => x.symbol.toLowerCase() === sym)?.z ?? 6;
}

export { ELEMENTS };
