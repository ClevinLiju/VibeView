// Access to the preload bridge (window.vibeview).
const bridge = window.vibeview;
if (!bridge) throw new Error('VibeView must run inside its Electron shell (window.vibeview is missing).');

export const api = bridge;

/** Engine request; `opts.cancellable` gives a token through `opts.onToken` for api.cancel(token). */
export function request(method, params = {}, opts) {
  return bridge.request(method, params, opts).then((r) => {
    if (r && r.ok) return r.result;
    const e = (r && r.error) || {};
    const err = new Error(e.message || e.code || 'engine request failed');
    err.code = e.code || 'internal';
    throw err;
  });
}

/** Small typed helpers for frequent calls. */
export const engine = {
  info: () => request('engine.info'),
  newDoc: () => request('doc.new', {}),
  open: (path) => request('doc.open', { path, companions: true }),
  openText: (text, format, fileName) => request('doc.openText', { text, format, fileName }),
  close: (docId) => request('doc.close', { docId }),
  save: (docId, path, format = null) => request('doc.save', { docId, path, format }),
  molecule: (docId, frame = null) => request('doc.molecule', { docId, frame }),
  summary: (docId) => request('doc.summary', { docId }),
  undo: (docId) => request('doc.undo', { docId }),
  redo: (docId) => request('doc.redo', { docId }),
  result: (docId) => request('doc.result', { docId }),
  frames: (docId) => request('doc.frames', { docId }),
  edit: (docId, op) => request('edit.apply', { docId, op }),
  fragments: () => request('build.fragments', {}),
  measure: (docId, atoms) => request('analysis.measure', { docId, atoms }),
};

/**
 * Puts plain text on the system clipboard through the main process. navigator.clipboard.writeText
 * silently rejects in Electron when the document lacks focus (after a toast, a popover or a click
 * on a button that steals focus), so copy buttons reported success with an empty clipboard.
 */
export async function copyText(text) {
  const s = String(text ?? '');
  try { await bridge.clipboardWrite({ text: s }); return true; }
  catch (_) {
    try { await navigator.clipboard.writeText(s); return true; } catch (e) { return false; }
  }
}

/** Puts a PNG (base64) on the system clipboard as a picture, through the main process; throws when it fails. */
export const copyImage = (pngB64) => bridge.clipboardWriteImage(pngB64);

/**
 * Long, cancellable engine request shown as an activity in the status bar (activity.js): label, progress from the
 * engine's `request.progress` events (see docs/WINDOWS_PROTOCOL.md), elapsed time and Cancel. Rejects like
 * `request` (with code 'cancelled' after Cancel). `opts.onToken(token)`, `opts.onActivity(a)` and `opts.onProgress(f)` are
 * optional; without `app` no status-bar activity is shown (`onProgress` alone feeds the caller's own view).
 */
const progressHandlers = new Map(); // renderer token -> fn(fraction)
let progressHooked = false;
export function requestWithProgress(method, params = {}, { label = 'Working…', app, onToken, onActivity, onProgress } = {}) {
  if (!progressHooked && typeof bridge.onProgress === 'function') {
    progressHooked = true;
    bridge.onProgress((token, fraction) => progressHandlers.get(token)?.(fraction));
  }
  let token = null;
  const act = app?.activity?.start(label, { cancel: () => { if (token != null) bridge.cancel(token); } });
  if (act && onActivity) onActivity(act);
  const p = request(method, params, {
    cancellable: true,
    onToken: (t) => {
      token = t;
      if (act || onProgress) progressHandlers.set(t, (f) => { act?.progress(f); onProgress?.(f); });   // onProgress: own UI (opening.js)
      onToken?.(t);
    },
  });
  return p.finally(() => { if (token != null) progressHandlers.delete(token); act?.done(); });
}
