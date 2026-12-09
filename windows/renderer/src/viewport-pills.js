// Floating pills over the 3D view (macOS e4fc030, Window/ViewportControls.swift):
//   tool pill (top right, beside the inspector where the active tool's card shows): the five tools, then the
//     Inspector toggle as the button nearest the inspector. While the tool card can't be seen (inspector hidden or
//     on Files) Link's bond order rides along in the pill (Gauge's list floats via measurepanel.js).
//   display pill (top left, only with atoms): style, hydrogens, labels, more display settings (⋯), 2D structure,
//     layers. ⋯ calls app.openDisplayPopover(anchor) when a module provides it; otherwise Settings ▸ Viewer.
// Compute (Optimize, Calculation) and Search (Look up, Commands) are in the title bar (titlebar.js; macOS: the same).
// Panels that used to sit in the top corners of the view (layers, measurements, Modify) move down below the pills.
import { h, $ } from './dom.js';
import { ICONS } from './icons.js';
import { TOOLS } from './shell.js';
import { toolCardVisible } from './tool-cards.js';

const s = (body) => `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round">${body}</svg>`;
const PILL_ICONS = {
  ballAndStick: s('<circle cx="7" cy="16" r="3.2"/><circle cx="17" cy="8" r="2.6"/><path d="M9.6 14.2l5.2-4.6"/>'),
  tube: s('<path d="M5 17L19 7" stroke-width="4"/>'),
  wireframe: s('<path d="M3 16l5-7 5 6 4-6 4 5"/>'),
  spaceFilling: s('<circle cx="9" cy="13" r="5.5"/><circle cx="16" cy="10" r="4.5"/>'),
  cartoon: s('<path d="M3 15c2-6 4-6 6 0s4 6 6 0"/><path d="M15 12h4l2 2-2 2h-4z"/>'),
  labels: s('<path d="M4 5h9l7 7-8 8-8-8z"/><circle cx="8.5" cy="9.5" r="1.3"/>'),
  more: s('<circle cx="6" cy="12" r="1.1"/><circle cx="12" cy="12" r="1.1"/><circle cx="18" cy="12" r="1.1"/>'),
  drawing: s('<path d="M7 18l-3-5 3-5h6l3 5-3 5z"/><path d="M16 13h5"/>'),
  layers: s('<path d="M12 3l9 5-9 5-9-5z"/><path d="M3 13l9 5 9-5"/><path d="M3 17.5l9 5 9-5" opacity=".6"/>'),
};
const STYLES = [
  { value: 'ballAndStick', label: 'Ball and stick', key: 'Alt+1' }, { value: 'tube', label: 'Tube', key: 'Alt+2' },
  { value: 'wireframe', label: 'Wireframe', key: 'Alt+3' }, { value: 'spaceFilling', label: 'Space filling', key: 'Alt+4' },
  { value: 'cartoon', label: 'Cartoon' },
];

export function buildViewportPills(app) {
  const wrap = $('#viewport-wrap');
  wrap.classList.add('has-pills');
  const vp = app.viewport;
  const pillBtn = (icon, title, onclick, extra = {}) => h('button.pill-btn', { type: 'button', title, onclick, innerHTML: icon, ...extra });

  // ---------- tool pill (top right) ----------
  const toolBtns = TOOLS.map((t) => pillBtn(ICONS[t.id], `${t.label} (${t.key})\n${t.tip}`, () => app.setTool(t.id), { dataset: { tool: t.id }, 'aria-label': t.label }));
  const order = h('div.pill-order', { title: 'Bond order for the Link tool (keys 1–3)' },
    [1, 2, 3].map((o) => h('button.pill-btn.txt', { type: 'button', dataset: { order: o }, onclick: () => { app.bondOrder = o; app.emit('tool', app.tool); } }, ['–', '=', '≡'][o - 1])));
  const inspectorBtn = pillBtn(ICONS.inspector, 'Inspector: molecule, selection and the active tool\'s controls (Ctrl+Alt+I)', () => app.command('panel.inspector'), { 'aria-label': 'Inspector' });
  const toolPill = h('div.vp-pill.tool-pill', { role: 'toolbar', 'aria-label': 'Tools' }, ...toolBtns, order, h('span.pill-sep'), inspectorBtn);

  // ---------- display pill (top left) ----------
  const styleBtn = pillBtn('', 'Style', () => toggleStyleMenu(), { 'aria-haspopup': 'menu' });
  const hBtn = h('button.pill-btn.txt.h', { type: 'button', title: 'Show or hide hydrogens', onclick: () => app.command('view.hydrogens') }, 'H');
  let lastLabels = 'element';
  const labelsBtn = pillBtn(PILL_ICONS.labels, 'Atom labels on or off (⋯ Display ▸ Labels chooses the kind)', () => {
    const m = vp.options.labelMode;
    if (m && m !== 'none') { lastLabels = m; vp.setOptions({ labelMode: 'none' }); } else vp.setOptions({ labelMode: lastLabels });
  });
  const moreBtn = pillBtn(PILL_ICONS.more, 'Every display setting', () => {
    if (app.openDisplayPopover) app.openDisplayPopover(moreBtn); else app.command('settings.open', 'viewer');
  });
  const drawBtn = pillBtn(PILL_ICONS.drawing, '2D structure (Ctrl+Alt+D)', () => app.command('view.drawing2d'));
  const layersBtn = pillBtn(PILL_ICONS.layers, 'Layers: overlay, align and compare structures', () => app.command('panel.layers'));
  const displayPill = h('div.vp-pill.display-pill', { role: 'toolbar', 'aria-label': 'Display' }, styleBtn, hBtn, labelsBtn, moreBtn, h('span.pill-sep'), drawBtn, layersBtn);
  wrap.append(displayPill, toolPill);

  // style menu
  let menu = null;
  const closeMenu = () => { menu?.remove(); menu = null; document.removeEventListener('mousedown', outside, true); };
  const outside = (e) => { if (menu && !menu.contains(e.target) && !styleBtn.contains(e.target)) closeMenu(); };
  function toggleStyleMenu() {
    if (menu) { closeMenu(); return; }
    menu = h('div.pill-menu', { role: 'menu' }, STYLES.map((st) => h('button.pill-menu-item' + (vp.options.style === st.value ? '.on' : ''), {
      type: 'button', role: 'menuitem', onclick: () => { vp.setOptions({ style: st.value }); closeMenu(); },
    }, h('span.ico', { innerHTML: PILL_ICONS[st.value] }), h('span.grow', {}, st.label), st.key ? h('span.key', {}, st.key) : null)));
    displayPill.append(menu);
    document.addEventListener('mousedown', outside, true);
  }

  // ---------- refresh ----------
  const refreshTool = () => {
    for (const b of toolBtns) b.classList.toggle('on', b.dataset.tool === app.tool);
    order.hidden = app.tool !== 'link' || toolCardVisible(app);
    for (const b of order.children) b.classList.toggle('on', Number(b.dataset.order) === (app.bondOrder || 1));
  };
  const refreshPanels = () => { inspectorBtn.classList.toggle('on', !!app.settings.panels?.inspector); refreshTool(); };
  const refreshOptions = () => {
    const o = vp.options;
    const st = STYLES.find((x) => x.value === o.style) || STYLES[0];
    styleBtn.innerHTML = PILL_ICONS[st.value];
    styleBtn.title = `Style: ${st.label}`;
    hBtn.classList.toggle('on', !!o.showHydrogens);
    labelsBtn.classList.toggle('on', !!o.labelMode && o.labelMode !== 'none');
    if (o.labelMode && o.labelMode !== 'none') lastLabels = o.labelMode;
  };
  const refreshDoc = () => { displayPill.hidden = !app.active?.molecule.atoms.length; if (displayPill.hidden) closeMenu(); };
  app.on('tool', refreshTool);
  app.on('panels', refreshPanels);
  app.on('right-tab', refreshTool);
  app.on('options', refreshOptions);
  app.on('doc', refreshDoc);
  app.on('molecule', refreshDoc);
  refreshPanels(); refreshOptions(); refreshDoc();
}
