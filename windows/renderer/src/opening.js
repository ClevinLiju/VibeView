// "Opening …" card for big files (macOS 5fc7351 Shell/OpeningProgress.swift). The engine reads a file in the
// background either way, but a 30 MB output (CASSCF with printed orbitals) used to leave the window with no sign of
// life but a status line. Files from 1 MB on show, after a moment, a small card over the 3D view: the file name, its
// size, the engine's read progress (`request.progress` from doc.open, Methods+Doc.swift / MolIO ReadProgress) and
// Cancel (or Esc), which stops the read. Several files opening at once share the card ("2 more files waiting").
//
//   const summary = await openInEngine(app, path);   // rejects with err.code === 'cancelled' after Cancel
import { h } from './dom.js';
import { api, requestWithProgress, request } from './api.js';

const THRESHOLD = 1_000_000;   // bytes: smaller files read in a moment
const SHOW_AFTER_MS = 300;

const fmtSize = (n) => (n < 1024 ** 2 ? `${Math.max(1, Math.round(n / 1024))} KB` : n < 1024 ** 3 ? `${(n / 1024 ** 2).toFixed(1)} MB` : `${(n / 1024 ** 3).toFixed(2)} GB`);
const fileName = (p) => String(p).split(/[\\/]/).pop();

let items = [];   // {path, name, size, fraction, cancel}
let card = null;
let showTimer = 0;

/** doc.open for `path`, with the card for big files. Resolves to the DocSummary. */
export async function openInEngine(app, path) {
  let size = null;
  try { size = await api.fileSize?.(path); } catch { /* unknown size: no card */ }
  if (!(size >= THRESHOLD)) return request('doc.open', { path, companions: true });
  let token = null;
  const item = { path, name: fileName(path), size, fraction: null, cancelled: false, cancel: () => { item.cancelled = true; if (token != null) api.cancel(token); } };
  items.push(item);
  if (card?.isConnected) update();
  else if (!showTimer) showTimer = setTimeout(() => { showTimer = 0; if (items.length) render(app); }, SHOW_AFTER_MS);
  try {
    return await requestWithProgress('doc.open', { path, companions: true }, {
      onToken: (t) => { token = t; if (item.cancelled) api.cancel(t); },
      onProgress: (f) => { item.fraction = f; if (card?.isConnected) update(); },
    });
  } finally {
    items = items.filter((x) => x !== item);
    if (!items.length) hide(); else if (card?.isConnected) update();
  }
}

/** True while the card lists files (for vibeview_status / smoke runs). */
export function openingFiles() { return items.map((x) => ({ file: x.name, bytes: x.size, progress: x.fraction })); }

function cancelAll(app) {
  const names = items.map((x) => x.name);
  for (const x of items) x.cancel();
  hide();
  if (names.length) app.status?.(`Opening ${names.join(', ')} cancelled`);
}

function onKey(e) {
  if (e.key !== 'Escape' || !card?.isConnected) return;
  e.preventDefault(); e.stopPropagation();
  card.querySelector('.opening-cancel')?.click();
}

function render(app) {
  if (!card?.isConnected) {
    card = h('div.opening-card', { role: 'status', 'aria-live': 'polite' },
      h('div.opening-row', {},
        h('span.opening-icon', { innerHTML: '<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M14 3H7a2 2 0 0 0-2 2v14a2 2 0 0 0 2 2h10a2 2 0 0 0 2-2V8z"/><path d="M14 3v5h5M9 13h6M9 17h6"/></svg>' }),
        h('div.opening-text', {}, h('div.opening-title'), h('div.opening-detail')),
        h('button.btn.small.opening-cancel', { title: 'Stop reading (Esc)', onclick: () => cancelAll(app) }, 'Cancel')),
      h('div.opening-bar', {}, h('span.opening-fill')));
    (document.getElementById('center') || document.body).append(card);
    document.addEventListener('keydown', onKey, true);
  }
  update();
}

function update() {
  const first = items[0];
  if (!first || !card) return;
  card.querySelector('.opening-title').textContent = `Opening ${first.name}`;
  card.querySelector('.opening-title').title = first.path;
  const more = items.length - 1;
  const pct = first.fraction == null ? '' : ` · ${Math.round(first.fraction * 100)} %`;
  card.querySelector('.opening-detail').textContent = more > 0
    ? `${fmtSize(first.size)}${pct} · ${more} more file${more === 1 ? '' : 's'} waiting`
    : `${fmtSize(first.size)} · reading the calculation${pct}`;
  const bar = card.querySelector('.opening-bar');
  bar.classList.toggle('indeterminate', first.fraction == null);
  card.querySelector('.opening-fill').style.width = first.fraction == null ? '' : `${(first.fraction * 100).toFixed(1)}%`;
}

function hide() {
  clearTimeout(showTimer); showTimer = 0;
  card?.remove(); card = null;
  document.removeEventListener('keydown', onKey, true);
}
