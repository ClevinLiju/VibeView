// Sidebar colour (macOS 0.6.1 SidebarTint / SidebarBackdrop): the library (left) and inspector (right) sidebars carry
// a wash of one colour, strongest at the top and fading down the panel; slate blue by default. The gradient itself is
// CSS (styles.css, "Sidebar colour" block: color-mix of --sidebar-tint into --panel, stronger in the dark UI theme);
// this module sets --sidebar-tint on the root, or marks the root `data-sidebar-tint="none"` for plain sidebars.
// Setting: app.settings.sidebarTint = '#RRGGBB' | 'none' (missing = default). Edited in Inspector ▸ Scene.
import { h, liveInput } from './dom.js';

export const SIDEBAR_TINT_DEFAULT = '#476F94';

const HEX = /^#?([0-9a-f]{6})$/i;
/** '#RRGGBB' (the '#' optional) normalised to upper case, 'none', or null if it is neither. */
export function parseTint(v) {
  if (typeof v !== 'string') return null;
  const s = v.trim();
  if (s.toLowerCase() === 'none') return 'none';
  const m = HEX.exec(s);
  return m ? '#' + m[1].toUpperCase() : null;
}

/** The stored setting, falling back to the default when missing or malformed (macOS SidebarTint.resolve). */
export function sidebarTint(app) { return parseTint(app.settings.sidebarTint) || SIDEBAR_TINT_DEFAULT; }

export function applySidebarTint(app) {
  const t = sidebarTint(app);
  const root = document.documentElement;
  if (t === 'none') { root.dataset.sidebarTint = 'none'; root.style.removeProperty('--sidebar-tint'); }
  else { root.dataset.sidebarTint = 'on'; root.style.setProperty('--sidebar-tint', t); }
  app.emit('sidebar-tint', t);
}

export function setSidebarTint(app, value) {
  const t = parseTint(value) || SIDEBAR_TINT_DEFAULT;
  app.settings.sidebarTint = t;
  applySidebarTint(app);
  app.saveSettingsSoon();
}

/** Colour well, None, Reset row (Settings ▸ Appearance builds its own; kept for other hosts). */
export function buildSidebarTintRow(app) {
  const well = liveInput(h('input', { type: 'color', title: 'Sidebar colour: tints the library and inspector sidebars, strongest at the top' }), (v) => setSidebarTint(app, v));
  const none = h('button.btn.small', { title: 'Plain sidebars without a colour wash', onclick: () => setSidebarTint(app, 'none') }, 'None');
  const reset = h('button.btn.small', { title: `Back to the default slate blue (${SIDEBAR_TINT_DEFAULT})`, onclick: () => setSidebarTint(app, SIDEBAR_TINT_DEFAULT) }, 'Reset');
  const row = h('div.row.sidebar-tint-row', { style: { marginTop: '6px' } }, h('label', {}, 'Sidebar colour'), well, none, reset);
  const refresh = () => {
    const t = sidebarTint(app);
    if (document.activeElement !== well) well.value = t === 'none' ? SIDEBAR_TINT_DEFAULT.toLowerCase() : t.toLowerCase();
    well.classList.toggle('off', t === 'none');
    none.classList.toggle('on', t === 'none');
    none.disabled = t === 'none';
    reset.disabled = t === SIDEBAR_TINT_DEFAULT;
  };
  app.on('sidebar-tint', refresh);
  refresh();
  return row;
}
