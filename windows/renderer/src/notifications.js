// Notification centre: every toast() is recorded here. A bell button in the toolbar shows the
// unread count and opens a drop-down list (newest first) where entries can be re-run
// (their action button), dismissed one by one or cleared.
import { h, clear } from './dom.js';

const MAX_ENTRIES = 100;
const entries = [];          // newest first: {id, kind, message, action, time, read}
const listeners = new Set();
let nextId = 1;

export function recordNotification(message, { kind = 'info', action } = {}) {
  const e = { id: nextId++, kind, message: String(message ?? ''), action: action || null, time: new Date(), read: false };
  entries.unshift(e);
  if (entries.length > MAX_ENTRIES) entries.length = MAX_ENTRIES;
  notify();
  return e;
}

export const notifications = () => entries.slice();
export const unreadCount = () => entries.reduce((n, e) => n + (e.read ? 0 : 1), 0);
export function markAllRead() { let ch = false; for (const e of entries) if (!e.read) { e.read = true; ch = true; } if (ch) notify(); }
export function dismissNotification(id) { const i = entries.findIndex((e) => e.id === id); if (i >= 0) { entries.splice(i, 1); notify(); } }
export function clearNotifications() { entries.length = 0; notify(); }
export function onNotifications(fn) { listeners.add(fn); return () => listeners.delete(fn); }
function notify() { for (const fn of listeners) { try { fn(); } catch (err) { console.error(err); } } }

const BELL = '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round"><path d="M6 16V11a6 6 0 0 1 12 0v5l1.5 2h-15z"/><path d="M10 20.5a2 2 0 0 0 4 0"/></svg>';
const KIND_ICON = { info: 'i', ok: '✓', warn: '!', error: '✕' };
const KIND_LABEL = { info: 'Info', ok: 'Done', warn: 'Warning', error: 'Error' };

function timeLabel(t) {
  const s = Math.round((Date.now() - t.getTime()) / 1000);
  if (s < 10) return 'just now';
  if (s < 60) return `${s} s ago`;
  if (s < 3600) return `${Math.floor(s / 60)} min ago`;
  return t.toLocaleTimeString([], { hour: '2-digit', minute: '2-digit' });
}

/** The toolbar bell button with its drop-down. Returns the button element. */
export function notificationButton() {
  const badge = h('span.notif-badge', { hidden: true });
  const btn = h('button.tb-btn.notif-btn', { type: 'button', title: 'Notifications', 'aria-haspopup': 'true', 'aria-expanded': 'false' },
    h('span', { innerHTML: BELL }), badge);
  let panel = null;
  let ticker = null;

  const close = () => {
    if (!panel) return;
    panel.remove(); panel = null;
    clearInterval(ticker); ticker = null;
    btn.classList.remove('on'); btn.setAttribute('aria-expanded', 'false');
    document.removeEventListener('mousedown', onDoc, true);
    document.removeEventListener('keydown', onKey, true);
  };
  const onDoc = (e) => { if (panel && !panel.contains(e.target) && !btn.contains(e.target)) close(); };
  const onKey = (e) => { if (e.key === 'Escape') { e.stopPropagation(); close(); } };

  const renderList = () => {
    if (!panel) return;
    const list = panel.querySelector('.notif-list');
    clear(list);
    panel.querySelector('.notif-clear').disabled = !entries.length;
    if (!entries.length) { list.append(h('div.notif-empty', {}, 'No notifications')); return; }
    for (const e of entries) {
      list.append(h('div.notif-item.' + e.kind + (e.read ? '' : '.unread'), { dataset: { id: e.id } },
        h('span.notif-kind', { title: KIND_LABEL[e.kind] || e.kind }, KIND_ICON[e.kind] || 'i'),
        h('div.notif-body', {},
          h('div.notif-msg', {}, e.message),
          h('div.notif-meta', {}, h('span.notif-time', { title: e.time.toLocaleString() }, timeLabel(e.time)),
            e.action ? h('button.link', { type: 'button', onclick: () => { close(); e.action.run(); } }, e.action.label) : null)),
        h('button.icon-btn.notif-x', { type: 'button', title: 'Dismiss', innerHTML: '&#x2715;', onclick: (ev) => { ev.stopPropagation(); dismissNotification(e.id); } })));
    }
  };

  const open = () => {
    panel = h('div.notif-panel', { role: 'dialog', 'aria-label': 'Notifications' },
      h('div.notif-head', {}, h('b', {}, 'Notifications'), h('span.grow'),
        h('button.link.notif-clear', { type: 'button', onclick: () => clearNotifications() }, 'Clear all')),
      h('div.notif-list'));
    document.body.append(panel);
    const r = btn.getBoundingClientRect();
    panel.style.top = Math.round(r.bottom + 6) + 'px';
    panel.style.right = Math.max(8, Math.round(window.innerWidth - r.right)) + 'px';
    btn.classList.add('on'); btn.setAttribute('aria-expanded', 'true');
    renderList();
    markAllRead();
    ticker = setInterval(() => {
      if (!panel) return;
      for (const el of panel.querySelectorAll('.notif-item')) {
        const e = entries.find((x) => x.id === Number(el.dataset.id));
        const t = el.querySelector('.notif-time');
        if (e && t) t.textContent = timeLabel(e.time);
      }
    }, 15000);
    document.addEventListener('mousedown', onDoc, true);
    document.addEventListener('keydown', onKey, true);
  };

  btn.addEventListener('click', () => (panel ? close() : open()));

  const refresh = () => {
    if (panel) { renderList(); if (unreadCount()) markAllRead(); }
    const n = unreadCount();
    badge.hidden = !n;
    badge.textContent = n > 99 ? '99+' : String(n);
    const hasErr = entries.some((e) => !e.read && e.kind === 'error');
    badge.classList.toggle('error', hasErr);
    btn.title = n ? `Notifications (${n} unread)` : 'Notifications';
  };
  onNotifications(refresh);
  refresh();
  return btn;
}
