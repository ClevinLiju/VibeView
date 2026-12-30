// Title bar, document tabs, status bar, splitters and drag-and-drop.
import { h, $, clear } from './dom.js';
import { buildTitleBar } from './titlebar.js';
import { routeDrop } from './drop-router.js';
import { buildActivityView } from './activity.js';

export const TOOLS = [
  { id: 'select', label: 'Select', key: 'Ctrl+1', tip: 'Select atoms: click, Shift-click to add, Ctrl-click to toggle, double-click for a fragment, Shift-drag for a box. Drag selected atoms to move them, Alt-drag to rotate them.' },
  { id: 'place', label: 'Place', key: 'Ctrl+2', tip: 'Place the current element or fragment: click empty space to add, click an atom to change or substitute it, Ctrl-click an atom to grow a bonded atom.' },
  { id: 'link', label: 'Link', key: 'Ctrl+3', tip: 'Bond two atoms: click one, then the other. Click a bond to cycle its order, Ctrl-click to delete it. Keys 1–3 set the order.' },
  { id: 'gauge', label: 'Gauge', key: 'Ctrl+4', tip: 'Measure: click 2, 3 or 4 atoms for a distance, angle or dihedral. Enter or a click on empty space keeps it.' },
  { id: 'delete', label: 'Delete', key: 'Ctrl+5', tip: 'Click an atom or bond to delete it.' },
];

/** The window's title bar (titlebar.js). The old toolbar row is gone: its commands are in the menus, the ƒ(x) Compute
 *  pop-up, the search button (command palette) and the pills over the 3D view. */
export function buildToolbar(app) { buildTitleBar(app); }

export function buildDocTabs(app) {
  const bar = $('#doc-tabs');
  const render = () => {
    clear(bar);
    // Like macOS window tabs: the strip shows only while two or more documents are open.
    bar.hidden = app.docs.length < 2;
    for (const d of app.docs) {
      bar.append(h('div.doc-tab' + (d === app.active ? '.on' : ''), { title: d.path || d.name, onmousedown: (e) => { if (e.button === 1) { e.preventDefault(); app.closeDoc(d); } else if (e.button === 0) app.activate(d); } },
        d.dirty ? h('span.dot', { title: 'Unsaved changes' }) : null,
        h('span.name', {}, d.name),
        h('button.x', { title: 'Close (Ctrl+W)', innerHTML: '&#x2715;', onmousedown: (e) => e.stopPropagation(), onclick: (e) => { e.stopPropagation(); app.closeDoc(d); } })));
    }
    bar.append(h('button.doc-tab-add', { title: 'New document (Ctrl+N)', onclick: () => app.newDocument() }, '+'));
  };
  app.on('docs', render);
  app.on('doc', render);
  render();
}

export function buildStatusBar(app) {
  const bar = $('#statusbar');
  const engineEl = h('span', { title: '' });
  const msg = h('span.grow');
  const counts = h('span');
  const sel = h('span');
  const view = h('button', { title: 'Toggle orthographic projection (Ctrl+Shift+O)', onclick: () => app.command('view.ortho') });
  bar.append(engineEl, msg, sel, counts, view);
  buildActivityView(app, bar, sel); // long computations: progress, elapsed time, Cancel (activity.js)
  let msgTimer;
  app.on('status', (t) => { msg.textContent = t || ''; clearTimeout(msgTimer); if (t) msgTimer = setTimeout(() => { msg.textContent = hintFor(app); }, 6000); });
  // A new job or computation: what a cancelled or failed one left there goes.
  const clearOld = () => { if (/\b(cancelled|failed|stopped)\b/i.test(msg.textContent)) { clearTimeout(msgTimer); msg.textContent = hintFor(app); } };
  app.on('busy', (m) => { if (m) clearOld(); });
  app.on('activity-started', clearOld);
  const renderEngine = () => {
    const s = app.engineStatus || {};
    const mock = s.mock;
    const cls = mock ? 'mock' : (s.state || 'starting');
    const label = s.state === 'running' ? (mock ? 'Mock engine' : `Engine ${app.engineInfo?.version || ''}`) : s.state === 'restarting' ? 'Engine restarting…' : s.state === 'missing' ? 'Engine not found' : s.state === 'failed' ? 'Engine stopped' : 'Engine starting…';
    clear(engineEl).append(h('span.engine-dot.' + cls), label);
    engineEl.title = `${s.path || s.message || ''}${s.logPath ? '\nLog: ' + s.logPath : ''}`;
  };
  const renderDoc = () => {
    const d = app.active;
    const m = d?.molecule;
    // Molecule facts are shown once (macOS 0.6.0): in the inspector, here only while the inspector is hidden.
    counts.hidden = !!app.settings.panels?.inspector && app.settings.files?.tab !== 'files';   // Files tab (files-browser.js): inspector facts not on screen
    counts.textContent = m && m.atoms.length ? `${d.summary.formula} · ${m.atoms.length} atoms · ${m.bonds.length} bonds · charge ${m.charge}, mult ${m.multiplicity}` : '';
    if (!msg.textContent) msg.textContent = hintFor(app);
  };
  const renderSel = () => {
    const d = app.active;
    sel.textContent = d && d.selection.size ? `${d.selection.size} selected` : '';
  };
  const renderView = () => { view.textContent = app.viewport.options.projection === 'orthographic' ? 'Orthographic' : 'Perspective'; };
  app.on('engine-status', renderEngine); app.on('engine-info', renderEngine);
  app.on('doc', renderDoc); app.on('molecule', renderDoc); app.on('panels', renderDoc); app.on('right-tab', renderDoc); app.on('selection', renderSel); app.on('options', renderView);
  app.on('tool', () => { msg.textContent = hintFor(app); });
  renderEngine(); renderView();
}

function hintFor(app) {
  const t = TOOLS.find((x) => x.id === app.tool);
  return t ? t.tip : '';
}

const SIDE_MIN = 200, SIDE_MAX = 460;   // both side panels (styles.css .side min/max-width)
/** Resizable side panels and bottom panel. */
export function installSplitters(app) {
  for (const sp of document.querySelectorAll('.splitter')) {
    sp.addEventListener('pointerdown', (e) => {
      const target = sp.dataset.target === 'bottom' ? document.querySelector('#bottom > .panel:not([hidden])') : $('#' + sp.dataset.target);
      if (!target) return;
      sp.setPointerCapture(e.pointerId); sp.classList.add('dragging');
      const start = { x: e.clientX, y: e.clientY, w: target.offsetWidth, h: target.offsetHeight };
      const move = (ev) => {
        if (sp.classList.contains('h')) target.style.height = Math.max(100, start.h - (ev.clientY - start.y)) + 'px';
        else target.style.width = Math.max(SIDE_MIN, Math.min(SIDE_MAX, start.w + (sp.dataset.side === 'left' ? 1 : -1) * (ev.clientX - start.x))) + 'px';
      };
      const up = () => {
        sp.classList.remove('dragging');
        sp.removeEventListener('pointermove', move); sp.removeEventListener('pointerup', up); sp.removeEventListener('pointercancel', up);
      };
      sp.addEventListener('pointermove', move); sp.addEventListener('pointerup', up); sp.addEventListener('pointercancel', up);
    });
    // Double-click: back to the default size (both side panels share --side-width).
    sp.addEventListener('dblclick', () => {
      const target = sp.dataset.target === 'bottom' ? document.querySelector('#bottom > .panel:not([hidden])') : $('#' + sp.dataset.target);
      if (target) target.style[sp.classList.contains('h') ? 'height' : 'width'] = '';
    });
  }
  const apply = () => {
    const p = app.settings.panels;
    $('#library').hidden = !p.library; document.querySelector('[data-target="library"]').hidden = !p.library;
    $('#inspector').hidden = !p.inspector; document.querySelector('[data-target="inspector"]').hidden = !p.inspector;
    $('#console').hidden = !p.console;
    const hasResults = !!app.active && (hasResultData(app.active) || !!app.zmatrixOpen || !!app.active.md); // zmatrixOpen: Z-Matrix tab (zmatrix.js); md: MD tab (md.js)
    $('#results').hidden = !(p.results && hasResults);
    document.querySelector('[data-target="bottom"]').hidden = $('#console').hidden && $('#results').hidden;
  };
  app.on('panels', apply); app.on('doc', apply);
  apply();
}

export function hasResultData(d) {
  const s = d.summary || {};
  return !!(s.program || s.modeCount || s.orbitalCount || s.frameCount > 1 || s.excitedStateCount || (s.volumeNames || []).length || s.hasWavefunction);
}

export function installDragDrop(app) {
  const hint = $('#drop-hint');
  let depth = 0;
  window.addEventListener('dragenter', (e) => { if ([...(e.dataTransfer?.types || [])].includes('Files')) { depth++; hint.hidden = false; } });
  window.addEventListener('dragleave', () => { depth = Math.max(0, depth - 1); if (!depth) hint.hidden = true; });
  // Text dragged into a text field is the field's own.
  const intoField = (e) => ![...(e.dataTransfer?.types || [])].includes('Files') && !!e.target.closest?.('input, textarea, [contenteditable="true"]');
  window.addEventListener('dragover', (e) => { if (intoField(e)) return; e.preventDefault(); e.dataTransfer.dropEffect = 'copy'; });
  window.addEventListener('drop', async (e) => {
    if (intoField(e)) { depth = 0; hint.hidden = true; return; }
    e.preventDefault(); depth = 0; hint.hidden = true;
    if (e.vibeviewLayerDrop) return; // Shift+drop / drop on the layers panel: added as layers (layers.js)
    if (e.vibeviewFilesDrop) return; // dropped on the Files sidebar: added there (files-browser.js)
    // Folders → Files sidebar, sessions, collections, documents; dragged text → pasted structure (drop-router.js).
    await routeDrop(app, e);
  });
}
