// Long computations shown in the status bar (macOS Core/Activity.swift + Window/StatusBar.swift ActivityView):
// a progress bar, the title, percentage, elapsed time (after 3 s) and a Cancel button. Several can run at once;
// the newest is shown, with "+N more" when others are running.
//
//   const a = app.activity.start('Computing orbital 12 (fine grid)…', { cancel: () => api.cancel(token) });
//   a.progress(0.4);   // fraction 0..1, or null for "unknown" (indeterminate bar)
//   a.done();
import { h } from './dom.js';
import { api } from './api.js';

let nextId = 1;

export class ActivityCenter {
  constructor(app) {
    this.app = app;
    /** Running activities, oldest first: {id, label, fraction, started, cancel}. */
    this.items = [];
  }

  /** Starts an activity. `cancel` (optional) is called when the user presses Cancel. */
  start(label, { cancel } = {}) {
    const a = { id: nextId++, label: String(label || 'Working…'), fraction: null, started: Date.now(), cancel: typeof cancel === 'function' ? cancel : null };
    this.items.push(a);
    this.app.emit?.('activity-started', a);
    this.emit();
    let ended = false;
    return {
      id: a.id,
      progress: (f) => {
        if (ended) return;
        const v = f == null || !Number.isFinite(Number(f)) ? null : Math.max(0, Math.min(1, Number(f)));
        if (v === a.fraction) return;
        a.fraction = v; this.emit();
      },
      /** Changes the title (e.g. "Building the surface…" after the grid). */
      label: (s) => { if (!ended) { a.label = String(s); this.emit(); } },
      done: () => { if (ended) return; ended = true; this.remove(a.id); },
    };
  }

  /** Cancels an activity (Cancel button): calls its cancel callback and removes it. */
  cancel(id) {
    const a = this.items.find((x) => x.id === id);
    if (!a) return;
    this.remove(id);
    try { a.cancel?.(); } catch (e) { console.error(e); }
    this.app.status?.(`${a.label.replace(/…$/, '')} cancelled`);
  }

  remove(id) {
    const n = this.items.length;
    this.items = this.items.filter((x) => x.id !== id);
    if (this.items.length !== n) this.emit();
  }

  /** For vibeview_status (agent.js): [{task, progress?}]. */
  list() {
    return this.items.map((a) => (a.fraction == null ? { task: a.label } : { task: a.label, progress: Math.round(a.fraction * 100) / 100 }));
  }

  get busy() { return this.items.length > 0; }

  emit() { this.app.emit?.('activity', this.items); }
}

/** Status-bar view of the newest activity. Called from buildStatusBar (shell.js). */
export function buildActivityView(app, bar, before = null) {
  const fill = h('span.act-fill');
  const track = h('span.act-bar', {}, fill);
  const title = h('span.act-title');
  const pct = h('span.act-num');
  const time = h('span.act-num');
  const more = h('span.act-more');
  const cancel = h('button.act-cancel', { title: 'Cancel', 'aria-label': 'Cancel', innerHTML: '&#x2715;' });
  const el = h('span.activity', { hidden: true }, track, title, pct, time, more, cancel);
  bar.insertBefore(el, before);
  let timer = null;
  const render = () => {
    const items = app.activity.items;
    const a = items[items.length - 1];
    el.hidden = !a;
    if (!a) { clearInterval(timer); timer = null; return; }
    if (!timer) timer = setInterval(render, 250);
    track.classList.toggle('indeterminate', a.fraction == null);
    fill.style.width = a.fraction == null ? '' : `${(a.fraction * 100).toFixed(1)}%`;
    title.textContent = a.label; title.title = a.label;
    pct.textContent = a.fraction == null ? '' : `${Math.round(a.fraction * 100)}%`;
    const s = (Date.now() - a.started) / 1000;
    time.textContent = s > 3 ? `${Math.round(s)} s` : '';
    more.textContent = items.length > 1 ? `+${items.length - 1} more` : '';
    more.title = items.slice(0, -1).map((x) => x.label).join('\n');
    cancel.hidden = !a.cancel;
    cancel.onclick = () => app.activity.cancel(a.id);
  };
  app.on('activity', render);
  render();
  return el;
}

export function installActivity(app) {
  if (!app.activity) app.activity = new ActivityCenter(app);
  return app.activity;
}

/** The download of an update (main/update-install.js): progress and Cancel; the questions are the main process's. */
export function installUpdateProgress(app) {
  let a = null;
  api.onUpdateProgress((p) => {
    if (!p) { a?.done(); a = null; return; }
    a ??= app.activity.start(`Downloading VibeView ${p.version}…`, { cancel: () => api.cancelUpdate() });
    a.progress(p.received / p.total);
  });
}

/**
 * Smoke-test hook (VIBEVIEW_SMOKE_PROGRESS="<orbital|homo>[:<quality>][|cancel]"): computes that orbital surface of the
 * active document through requestWithProgress and returns once the status bar shows a progress fraction (the
 * screenshot then shows the bar with Cancel). With `cancel`, presses Cancel and checks the request ends 'cancelled'.
 */
export async function smokeProgress(app, spec, log) {
  const { requestWithProgress } = await import('./api.js');
  const [what, extra] = String(spec).split('|');
  const [orb, quality = 'ultra'] = what.split(':');
  const d = app.active;
  if (!d) return { ok: false };
  let orbital = Number(orb) - 1;
  if (!(orbital >= 0)) {
    const lv = await (await import('./api.js')).request('analysis.orbitals', { docId: d.docId });
    const homo = (lv.columns?.[0]?.levels || []).find((l) => l.isHOMO);
    orbital = homo ? homo.orbitalIndices[homo.orbitalIndices.length - 1] : 0;
  }
  const t0 = Date.now();
  let outcome = 'running';
  const p = requestWithProgress('analysis.orbitalSurface', { docId: d.docId, orbital, quality, isovalue: 0.03 }, { label: `Computing orbital ${orbital + 1} (${quality} grid)…`, app })
    .then(() => { outcome = 'finished'; }, (e) => { outcome = e.code || 'error'; });
  const seen = [];
  while (outcome === 'running' && Date.now() - t0 < 60000) {
    const a = app.activity.items[app.activity.items.length - 1];
    if (a?.fraction != null && !seen.includes(a.fraction)) seen.push(a.fraction);
    if (a?.fraction != null && a.fraction >= 0.2) break;
    await new Promise((r) => setTimeout(r, 40));
  }
  log(`progress: ${outcome}, fractions seen ${JSON.stringify(seen)}, busy ${JSON.stringify(app.activity.list())} after ${Date.now() - t0} ms`);
  let ok = seen.length > 0;
  if (extra === 'cancel' && outcome === 'running') {
    const a = app.activity.items[app.activity.items.length - 1];
    document.querySelector('#statusbar .act-cancel')?.click();
    await p;
    log(`progress: after Cancel ${outcome}, activities ${app.activity.items.length} (${a?.label})`);
    ok = ok && outcome === 'cancelled' && app.activity.items.length === 0;
  }
  return { ok, seen, outcome };
}
