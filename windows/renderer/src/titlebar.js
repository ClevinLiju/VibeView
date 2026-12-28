// The window's title bar (macOS unified toolbar): sidebar toggle, the menu titles, the document title with its
// "Edited" subtitle, and at the right search, notifications and the inspector toggle (calculations are in the
// Calculate menu, as on macOS since 0.7.1). The window has
// no native frame (main.js titleBarStyle 'hidden'): Windows draws its caption buttons over the right end
// (titleBarOverlay), and the menu titles pop up the application menu's submenus (main.js menu:popup), so the menu,
// its shortcuts and the recent files stay defined once in main/menu.js.
import { h, $, clear } from './dom.js';
import { api } from './api.js';
import { notificationButton } from './notifications.js';

const s = (body) => `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round">${body}</svg>`;
const TB_ICONS = {
  sidebarLeft: s('<rect x="3" y="4.5" width="18" height="15" rx="3"/><path d="M9.5 4.5v15"/><path d="M5.5 8h2M5.5 10.5h2M5.5 13h2"/>'),
  sidebarRight: s('<rect x="3" y="4.5" width="18" height="15" rx="3"/><path d="M14.5 4.5v15"/><path d="M16.5 8h2M16.5 10.5h2M16.5 13h2"/>'),
  search: s('<circle cx="10.5" cy="10.5" r="6"/><path d="M15 15l5 5"/>'),
};
const FALLBACK_MENUS = ['File', 'Edit', 'View', 'Build', 'Calculate', 'Help'];

export function buildTitleBar(app) {
  const bar = $('#titlebar');
  const btn = (icon, title, onclick, cls = '') => h('button.tb-icon' + cls, { type: 'button', title, 'aria-label': title.split(' (')[0], onclick, innerHTML: icon });

  // ---- left: sidebar toggle + menu titles ----
  const libBtn = btn(TB_ICONS.sidebarLeft, 'Show or hide the library (Ctrl+Alt+L)', () => app.command('panel.library'), '.lib-toggle');
  const menus = h('nav.tb-menus', { role: 'menubar', 'aria-label': 'Menu' });
  let menuBtns = [];
  let openMenu = null, closing = false;
  const popup = async (b) => {
    if (openMenu) return;
    openMenu = b; b.classList.add('open'); b.setAttribute('aria-expanded', 'true');
    const r = b.getBoundingClientRect();
    try { await api.popupMenu(b.dataset.menu, r.left, r.bottom + 4); } finally {
      b.classList.remove('open'); b.setAttribute('aria-expanded', 'false');
      // A press on the same title closes the native menu first and arrives here just after.
      setTimeout(() => { openMenu = null; }, 120);
    }
  };
  const renderMenus = (names) => {
    clear(menus);
    menuBtns = names.map((n) => h('button.tb-menu', { type: 'button', role: 'menuitem', 'aria-haspopup': 'menu', 'aria-expanded': 'false', dataset: { menu: n },
      // Opened when the button is released: a menu that does not fit below the title is moved up by Windows, under the
      // pointer, and the release would choose the item there. A press that has just closed this menu does not reopen it.
      onmousedown: (e) => { if (e.button === 0) { e.preventDefault(); closing = openMenu === e.currentTarget; } },
      onclick: (e) => { if (!closing) popup(e.currentTarget); closing = false; },
      onkeydown: (e) => { if (e.key === 'Enter' || e.key === ' ' || e.key === 'ArrowDown') { e.preventDefault(); popup(e.currentTarget); } } }, n));
    menus.append(...menuBtns);
  };
  renderMenus(FALLBACK_MENUS);
  api.menuNames?.().then((n) => { if (Array.isArray(n) && n.length) renderMenus(n); }, () => {});

  // ---- centre: document title + subtitle ----
  const name = h('div.tb-name');
  const sub = h('div.tb-sub');
  const title = h('div.tb-title', {}, name, sub);

  // ---- right: search, notifications, inspector ----
  const search = btn(TB_ICONS.search, 'Search commands, or look up a structure by name (Ctrl+K)', () => app.command('panel.palette'), '.round');
  const bell = notificationButton();
  bell.classList.remove('tb-btn'); bell.classList.add('tb-icon');
  const insBtn = btn(TB_ICONS.sidebarRight, 'Show or hide the inspector (Ctrl+Alt+I)', () => app.command('panel.inspector'), '.ins-toggle');

  bar.append(
    h('div.tb-left', {}, libBtn, menus),
    title,
    h('div.tb-drag'),
    h('div.tb-right', {}, search, bell, insBtn),
    h('div.tb-caption-space', { 'aria-hidden': 'true' }),
  );

  // ---- state ----
  const renderTitle = () => {
    const d = app.active;
    name.textContent = d ? d.name : 'VibeView';
    name.title = d?.path || '';
    sub.textContent = d?.dirty ? 'Edited' : '';
    title.classList.toggle('has-sub', !!d?.dirty);
  };
  const origUpdate = app.updateTitle.bind(app);
  app.updateTitle = (...a) => { const r = origUpdate(...a); renderTitle(); return r; };
  const renderPanels = () => {
    const p = app.settings.panels || {};
    libBtn.classList.toggle('on', !!p.library);
    insBtn.classList.toggle('on', !!p.inspector);
    document.body.classList.toggle('no-library', !p.library);
    document.body.classList.toggle('no-inspector', !p.inspector);
  };
  app.on('doc', renderTitle); app.on('docs', renderTitle);
  app.on('panels', renderPanels);
  renderTitle(); renderPanels();

  // The in-app theme drives the caption buttons and the material's tint (main.js window:theme).
  const syncTheme = (dark) => api.setWindowTheme?.({ dark: !!dark, source: app.settings.uiTheme || 'system' });
  app.on('ui-theme', syncTheme);
  syncTheme(document.documentElement.dataset.uiTheme === 'dark');
  // With a backdrop material (acrylic) the page leaves the window background see-through (styles.css :root.material).
  // Not while the window fills the screen: Electron can show the material as black there (main.js windowFilled).
  let material = false, filled = false;
  const renderMaterial = () => document.documentElement.classList.toggle('material', material && !filled);
  api.onWindowFilled?.((f) => { filled = !!f; renderMaterial(); });
  api.appInfo?.().then((i) => { material = !!i?.material; filled = !!i?.filled; renderMaterial(); }, () => {});

  // Alt alone opens File; Alt+the first letter of a menu opens that menu (as the native menu bar did).
  let altAlone = false;
  window.addEventListener('keydown', (e) => {
    if (e.key === 'Alt') { altAlone = !e.repeat && !e.ctrlKey && !e.shiftKey && !e.metaKey; return; }
    altAlone = false;
    if (!e.altKey || e.ctrlKey || e.metaKey || e.shiftKey || e.defaultPrevented || e.repeat || !/^Key[A-Z]$/.test(e.code)) return;
    const letter = e.code.slice(3);
    const b = menuBtns.find((x) => x.dataset.menu[0].toUpperCase() === letter);
    if (b) { e.preventDefault(); popup(b); }
  });
  window.addEventListener('keyup', (e) => {
    if (e.key === 'Alt' && altAlone && menuBtns[0]) { e.preventDefault(); popup(menuBtns[0]); }
    altAlone = false;
  });
  window.addEventListener('mousedown', () => { altAlone = false; }, true);
  window.addEventListener('blur', () => { altAlone = false; });
}

export { TB_ICONS };
