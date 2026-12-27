'use strict';
// The window's page is served from app://vibeview/ (Electron protocol.handle) rather than file://: a file:// page may ask
// for any file on the disk and, on Windows, for other computers (file://host/…). Only the renderer folder is served.
const fs = require('fs');
const path = require('path');
const { pathToFileURL } = require('url');

const SCHEME = 'app';
const HOST = 'vibeview';
const PAGE_URL = `${SCHEME}://${HOST}/index.html`;
const TYPES = {
  '.html': 'text/html; charset=utf-8', '.css': 'text/css; charset=utf-8', '.js': 'text/javascript; charset=utf-8',
  '.map': 'application/json; charset=utf-8', '.json': 'application/json; charset=utf-8', '.txt': 'text/plain; charset=utf-8',
  '.svg': 'image/svg+xml', '.png': 'image/png', '.woff2': 'font/woff2',
};

/** Before the app is ready: app:// is an ordinary secure origin ('self' in the CSP, storage, workers). */
function registerScheme(protocol) {
  protocol.registerSchemesAsPrivileged([{ scheme: SCHEME, privileges: { standard: true, secure: true, supportFetchAPI: true, codeCache: true } }]);
}

/** The file for a request, or null: a known type inside `root`. The URL parser has resolved plain and %2e dots by now;
 *  encoded slashes, backslashes, drive letters and stream names are refused. */
function fileFor(url, root) {
  let u, name;
  try { u = new URL(url); name = decodeURIComponent(u.pathname); } catch { return null; }
  if (u.protocol !== `${SCHEME}:` || u.host !== HOST || /%2f|%5c/i.test(u.pathname) || /[\\:\0]/.test(name)) return null;
  const file = path.resolve(root, '.' + (name === '/' ? '/index.html' : name));
  return file.startsWith(path.resolve(root) + path.sep) && TYPES[path.extname(file).toLowerCase()] ? file : null;
}

function servePage(session, root) {
  session.protocol.handle(SCHEME, async (req) => {
    if (req.method !== 'GET' && req.method !== 'HEAD') return new Response(null, { status: 405 });
    const file = fileFor(req.url, root);
    let data;
    try { data = file && await fs.promises.readFile(file); } catch { data = null; }
    if (!data) return new Response('not found', { status: 404, headers: { 'content-type': 'text/plain' } });
    return new Response(req.method === 'HEAD' ? null : data, {
      headers: { 'content-type': TYPES[path.extname(file).toLowerCase()], 'x-content-type-options': 'nosniff', 'cache-control': 'no-cache' },
    });
  });
}

const MOVE_TRIES = 3;

/**
 * Browser storage (pane sizes, spectrum settings, console history…) belongs to the origin, so what the file:// page of
 * VibeView 0.8.1 and earlier kept is copied to app:// once. What the new page already has wins; the old copy stays.
 * `sessionDir`/page-storage.json records that it is done. Returns the number of entries copied (null: nothing to do).
 */
async function moveStorage({ session, sessionDir, root, WebContentsView, hadStorage }) {
  const marker = path.join(sessionDir, 'page-storage.json');
  let state = {};
  try { state = JSON.parse(fs.readFileSync(marker, 'utf8')) || {}; } catch { /* first time */ }
  if (state.moved || state.tries >= MOVE_TRIES) return null;
  const note = (s) => { try { fs.mkdirSync(sessionDir, { recursive: true }); fs.writeFileSync(marker, JSON.stringify(s)); } catch { /* next start tries again */ } };
  if (!hadStorage) { note({ moved: true }); return null; }
  note({ tries: (state.tries || 0) + 1 });
  // Pages without a window: closing a hidden window would count as the last one closed. With the fuse
  // GrantFileProtocolExtraPrivileges off, a file:// page has no storage unless webSecurity is off, so the empty page that
  // reads the old entries has it off; it holds no script and is closed right away.
  const pages = [];
  const open = async (url, webSecurity) => {
    const wc = new WebContentsView({ webPreferences: { session, sandbox: true, contextIsolation: true, nodeIntegration: false, webSecurity } }).webContents;
    pages.push(wc);
    await wc.loadURL(url);
    return wc;
  };
  let timer;
  try {
    return await Promise.race([
      (async () => {
        const old = await (await open(pathToFileURL(path.join(root, 'blank.html')).href, false)).executeJavaScript('JSON.stringify(Object.entries(localStorage))');
        const page = await open(`${SCHEME}://${HOST}/blank.html`, true);
        const n = await page.executeJavaScript(`(() => { let n = 0; for (const [k, v] of ${old}) if (localStorage.getItem(k) === null) { try { localStorage.setItem(k, v); n++; } catch { /* full */ } } return n; })()`);
        await session.flushStorageData();
        note({ moved: true });
        return n;
      })(),
      new Promise((_r, reject) => { timer = setTimeout(() => reject(new Error('timed out')), 5000); }),
    ]);
  } finally { clearTimeout(timer); for (const wc of pages) if (!wc.isDestroyed()) wc.close(); }
}

const hasStorage = (sessionDir) => fs.existsSync(path.join(sessionDir, 'Local Storage', 'leveldb'));

module.exports = { PAGE_URL, registerScheme, fileFor, servePage, moveStorage, hasStorage };
