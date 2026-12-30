// Tiny DOM helpers (no framework).
import { recordNotification } from './notifications.js';
export function h(tag, attrs = {}, ...children) {
  const [name, ...classes] = tag.split('.');
  const el = document.createElement(name || 'div');
  if (classes.length) el.className = classes.join(' ');
  for (const [k, v] of Object.entries(attrs || {})) {
    if (v == null || v === false) continue;
    if (k === 'class') el.className += (el.className ? ' ' : '') + v;
    else if (k === 'style' && typeof v === 'object') Object.assign(el.style, v);
    else if (k.startsWith('on') && typeof v === 'function') el.addEventListener(k.slice(2).toLowerCase(), v);
    else if (k === 'dataset') Object.assign(el.dataset, v);
    else if (k === 'innerHTML' || k === 'textContent') el[k] = v;
    else if (k in el && typeof v !== 'string') el[k] = v;
    else if (k === 'value') el.value = v;
    else el.setAttribute(k, v === true ? '' : v);
  }
  for (const c of children.flat(Infinity)) {
    if (c == null || c === false) continue;
    el.append(c instanceof Node ? c : document.createTextNode(String(c)));
  }
  return el;
}
export const $ = (sel, root = document) => root.querySelector(sel);
export const $$ = (sel, root = document) => [...root.querySelectorAll(sel)];
export function clear(el) { while (el.firstChild) el.removeChild(el.firstChild); return el; }

export function fmt(x, digits = 4) {
  if (x == null || !Number.isFinite(x)) return '–';
  return Number(x).toFixed(digits);
}

/** The engine's binary arrays (little-endian, base64) as typed arrays of `Type`. */
export function decodeArray(b64, Type) {
  if (!b64) return new Type(0);
  if (Uint8Array.fromBase64) return new Type(Uint8Array.fromBase64(b64).buffer);   // about three times faster
  const bin = atob(b64); const buf = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) buf[i] = bin.charCodeAt(i);
  return new Type(buf.buffer);
}
export const decodeF32 = (b64) => decodeArray(b64, Float32Array);

/** Segmented control. options: [{value, label, title}] */
export function segmented(options, value, onChange, cls = '') {
  const root = h('div.segmented' + (cls ? '.' + cls : ''), { role: 'radiogroup' });
  const render = (v) => {
    for (const b of root.children) b.classList.toggle('on', b.dataset.value === String(v));
  };
  for (const o of options) {
    root.append(h('button', { type: 'button', dataset: { value: String(o.value) }, title: o.title || o.label, onclick: () => { render(o.value); onChange(o.value); } }, o.icon ? h('span.ico', { innerHTML: o.icon }) : null, o.label != null && !o.iconOnly ? o.label : null));
  }
  render(value);
  root.setValue = render;
  return root;
}

export function field(label, control, hint) {
  return h('div.field', {}, h('span.field-label', {}, label), control, hint ? h('span.hint', { style: { fontSize: '11px', color: 'var(--text-3)' } }, hint) : null);
}

/**
 * Smooth live updates from a colour well or a slider. Dragging fires 'input' at the mouse's rate; `apply(value)` runs at
 * most once per animation frame, or, with `settle` (ms), only once the drag pauses that long (for updates that rebuild
 * the scene). `preview(value)`, if given, runs on every event for something cheap (a CSS colour, a number shown).
 * The final value is always applied on 'change' (picker closed, slider released). Returns the element.
 */
export function liveInput(el, apply, { preview = null, settle = 0 } = {}) {
  let raf = 0, timer = 0, last;
  const run = () => {
    if (raf) cancelAnimationFrame(raf);
    clearTimeout(timer); raf = 0; timer = 0;
    if (el.value === last) return;
    last = el.value; apply(el.value);
  };
  el.addEventListener('input', () => {
    preview?.(el.value);
    if (settle > 0) { clearTimeout(timer); timer = setTimeout(run, settle); } else if (!raf) raf = requestAnimationFrame(run);
  });
  el.addEventListener('change', run);
  el.addEventListener('focus', () => { last = el.value; });   // a value set by code since the last edit
  return el;
}

export function select(options, value, onChange) {
  const s = h('select', { onchange: () => onChange(s.value) }, options.map((o) => h('option', { value: String(o.value ?? o), selected: String(o.value ?? o) === String(value) }, o.label ?? o)));
  return s;
}

/** Modal dialog. Returns {root, close}. */
export function modal(title, body, { width = 560, onClose, footer, cls = '' } = {}) {
  const backdrop = h('div.modal-backdrop');
  let behind = [];   // Tab stays in the dialog
  const close = () => { backdrop.remove(); for (const el of behind) el.inert = false; behind = []; document.removeEventListener('keydown', onKey, true); onClose && onClose(); };
  const onKey = (e) => { if (e.key === 'Escape' && [...document.querySelectorAll('.modal-backdrop')].pop() === backdrop) { e.stopPropagation(); close(); } };   // the top one only
  const dialog = h('div.modal' + (cls ? '.' + cls : ''), { role: 'dialog', 'aria-label': title, style: { width: width + 'px' } },
    h('div.modal-head', {}, h('h2', {}, title), h('button.icon-btn.close', { title: 'Close (Esc)', onclick: close, innerHTML: '&#x2715;' })),
    h('div.modal-body', {}, body),
    footer ? h('div.modal-foot', {}, footer) : null);
  backdrop.append(dialog);
  backdrop.addEventListener('mousedown', (e) => { if (e.target === backdrop) close(); });
  document.addEventListener('keydown', onKey, true);
  behind = [...document.body.children].filter((el) => !el.inert && !el.matches('.toasts, script'));
  for (const el of behind) el.inert = true;
  document.body.append(backdrop);
  setTimeout(() => { const f = dialog.querySelector('[autofocus], input, select, textarea, button.primary'); f && f.focus(); }, 0);
  return { root: dialog, close };
}

// Toasts: transient pop-ups that fade out by themselves (paused while hovered) and are also
// recorded in the notification centre (notifications.js), so nothing is lost when one fades.
// timeout: milliseconds on screen; 0 or omitted picks a duration from the kind and length
// (errors and long messages stay longer). No toast is sticky any more.
const MAX_TOASTS = 3;
let toastHost = null;
function toastDuration(kind, message, timeout) {
  const base = kind === 'error' ? 9000 : kind === 'warn' ? 7000 : 4500;
  const len = String(message ?? '').length;
  const auto = Math.min(15000, base + Math.max(0, len - 60) * 35);
  return timeout > 0 ? Math.max(timeout, 2500) : auto;
}
export function toast(message, { kind = 'info', timeout, action } = {}) {
  if (!toastHost) { toastHost = h('div.toasts', { 'aria-live': 'polite' }); document.body.append(toastHost); }
  recordNotification(message, { kind, action });
  let remaining = toastDuration(kind, message, timeout);
  let timer = null, started = 0, gone = false;
  const dismiss = () => {
    if (gone) return; gone = true; clearTimeout(timer);
    t.classList.add('leaving');
    setTimeout(() => t.remove(), 260);
  };
  const t = h('div.toast.' + kind, { role: kind === 'error' ? 'alert' : 'status' },
    h('span', {}, message),
    action ? h('button.link', { onclick: () => { action.run(); dismiss(); } }, action.label) : null,
    h('button.icon-btn', { onclick: dismiss, innerHTML: '&#x2715;', title: 'Dismiss (kept in Notifications)' }),
    h('div.toast-progress'));
  const bar = t.lastChild;
  const run = () => {
    if (gone) return;
    started = performance.now();
    timer = setTimeout(dismiss, remaining);
    bar.style.transition = 'none'; bar.style.transform = `scaleX(${remaining / total})`;
    void bar.offsetWidth;
    bar.style.transition = `transform ${remaining}ms linear`; bar.style.transform = 'scaleX(0)';
  };
  const total = remaining;
  t.addEventListener('mouseenter', () => {
    if (gone) return; clearTimeout(timer);
    remaining = Math.max(1200, remaining - (performance.now() - started));
    bar.style.transition = 'none'; bar.style.transform = `scaleX(${Math.min(1, remaining / total)})`;
  });
  t.addEventListener('mouseleave', run);
  toastHost.append(t);
  // Cap the stack: drop the oldest (it stays in the notification centre).
  const live = [...toastHost.children].filter((c) => !c.classList.contains('leaving'));
  for (const old of live.slice(0, Math.max(0, live.length - MAX_TOASTS))) old.dismiss?.();
  t.dismiss = dismiss;
  run();
  return t;
}
