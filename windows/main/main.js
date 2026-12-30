'use strict';
const { app, BrowserWindow, WebContentsView, ipcMain, dialog, Menu, shell, nativeTheme, session, net, crashReporter, protocol } = require('electron');
// The installed app takes no orders from VIBEVIEW_* variables, except smoke runs', harmless ones and the paths of the
// user's own programs: whoever starts it (an MCP client with a project's config) could otherwise turn agents on with
// Full control or swap the engine.
if (app.isPackaged) {
  for (const k of Object.keys(process.env)) {
    if (/^VIBEVIEW_/i.test(k) && !/^VIBEVIEW_(SMOKE_.*|MATERIAL|UPDATE_AUTO|UPDATE_CURRENT|CRASH_AUTO|ENGINE_VERBOSE|XTB|ORCA|GAUSSIAN|QCHEM|FORMCHK)$/i.test(k)) delete process.env[k];
  }
}
const path = require('path');
const os = require('os');
const fs = require('fs');
const { spawn } = require('child_process');
const { atomicWrite } = require('./atomic-write');
const { convertCom } = require('./com-convert');
const { EngineClient, resolveEnginePath, mockEngine } = require('./engine');
const { buildMenu } = require('./menu');
const xtbInstall = require('./xtb-install');
const explorerPictures = require('./explorer-pictures');
const { AgentBridge } = require('./agent-server');
const { FolderWatcher } = require('./folder-watch');
const { CrashReporting } = require('./crash-report');
const { UpdateChecker } = require('./update-check');
const { PAGE_URL, registerScheme, servePage, moveStorage, hasStorage } = require('./page-protocol');

const APP_ROOT = path.resolve(__dirname, '..');
const OPENABLE = ['xyz', 'pdb', 'cif', 'vasp', 'poscar', 'mmcif', 'ent', 'mol', 'mol2', 'pdbqt', 'sdf', 'cml', 'gjf', 'com', 'log', 'out', 'fchk', 'fch', 'cube', 'cub', 'molden', 'input', 'wfn', 'wfx',
  'vibeview', 'inp', 'in', 'hess', 'zmat', 'gzmat', 'trj',
  'xml', 'pwo', 'pwout', 'arc', 'coord', 'tmol',   // vasprun.xml, Quantum ESPRESSO, MOPAC, Turbomole
  'gro', 'xtc', 'trr', 'dcd', 'mdcrd'];   // MD structures and trajectories (renderer md.js)

// ---------- command line ----------
function parseArgs(argv) {
  const out = { files: [], smoke: null, screenshot: null, mock: false, dev: false, width: 1400, height: 900 };
  // In a packaged app argv[0] is the exe; in dev, argv[1] is the app dir ".".
  const args = argv.slice(app.isPackaged ? 1 : 2);
  for (let i = 0; i < args.length; i++) {
    const a = args[i];
    if (a === '--smoke-test') {
      out.smoke = true;
      if (args[i + 1] && !args[i + 1].startsWith('--')) out.files.push(path.resolve(args[++i]));
    } else if (a === '--screenshot') out.screenshot = path.resolve(args[++i]);
    else if (a === '--size') { const [w, h] = String(args[++i]).split('x').map(Number); if (w && h) { out.width = w; out.height = h; } }
    else if (a === '--mock-engine') out.mock = !app.isPackaged;
    else if (a === '--dev') out.dev = !app.isPackaged;
    else if (a.startsWith('--')) { /* chromium / electron switches */ }
    else if (a !== '.' && fs.existsSync(a) && (fs.statSync(a).isFile() || fs.statSync(a).isDirectory())) out.files.push(path.resolve(a));   // folders join the Files sidebar
  }
  return out;
}

const cli = parseArgs(process.argv);

// Scientific app: numbers always use a decimal point. Chromium formats <input type=number>, toLocaleString and
// Intl with the UI locale (e.g. "1,497" on an Italian system), so pin the renderer locale to en-US. Dialogs and
// menus are unaffected (they are ours or native). Typing ',' in number fields is mapped to '.' in the renderer.
app.commandLine.appendSwitch('lang', 'en-US');

// ---------- single instance ----------
if (!cli.smoke && !app.requestSingleInstanceLock()) {
  app.quit();
} else {
  main();
}

function main() {
  const userDir = path.join(app.getPath('appData'), 'VibeView');
  // Smoke tests read the user's settings but never write them, and keep browser storage (localStorage: library
  // folds, panel states) in a throwaway folder, so test runs can't change the user's app.
  // VIBEVIEW_SMOKE_PROFILE=shared opts out (for tests of saving itself).
  const smokeIsolated = !!cli.smoke && process.env.VIBEVIEW_SMOKE_PROFILE !== 'shared';
  if (smokeIsolated) app.setPath('sessionData', fs.mkdtempSync(path.join(require('os').tmpdir(), 'vibeview-smoke-')));
  if (smokeIsolated) {   // nor the user's clusters and ssh config (a development engine reads these; the installed one ignores them)
    process.env.VIBEVIEW_CLUSTERS_DIR ||= path.join(app.getPath('sessionData'), 'clusters');
    process.env.VIBEVIEW_SSH_CONFIG ||= path.join(app.getPath('sessionData'), 'no-ssh-config');
  }
  registerScheme(protocol);
  const hadStorage = hasStorage(app.getPath('sessionData'));   // before this start makes any
  const logDir = path.join(userDir, 'logs');
  const recentPath = path.join(userDir, 'recent.json');
  const settingsPath = path.join(userDir, 'settings.json');
  let win = null;
  let crash = null;   // CrashReporting (below)
  let updates = null; // UpdateChecker (update-check.js, below)
  let rendererReady = false;
  let windowCreatedAt = 0;   // start-up timing (renderer main.js logs it in smoke runs)
  // Acrylic needs Windows 11 22H2 (build 22621). Smoke screenshots capture the page only (no desktop behind it), so
  // they use the solid background unless VIBEVIEW_SMOKE_GLASS=1 (window on screen). VIBEVIEW_MATERIAL=none|mica|acrylic.
  const MATERIAL = ['mica', 'acrylic', 'tabbed'].includes(process.env.VIBEVIEW_MATERIAL) ? process.env.VIBEVIEW_MATERIAL : 'acrylic';
  const smokeGlass = !!cli.smoke && process.env.VIBEVIEW_SMOKE_GLASS === '1';
  const useMaterial = process.platform === 'win32' && Number(os.release().split('.')[2] || 0) >= 22621
    && process.env.VIBEVIEW_MATERIAL !== 'none' && (!cli.smoke || smokeGlass);
  let windowTheme = {};
  // Maximized or full screen: the page paints an opaque background instead of the glass (titlebar.js). Electron shows a
  // backdrop material as black in a maximized window on some versions and systems (electron#41824, #46753, #47026).
  const windowFilled = () => !!win && !win.isDestroyed() && (win.isMaximized() || win.isFullScreen());
  const TITLEBAR_H = 44;
  const overlayFor = (dark) => ({ color: '#00000000', symbolColor: dark ? '#e6e7eb' : '#1c1d21', height: TITLEBAR_H });
  const pendingOpen = [...cli.files];
  const tokens = new Map(); // renderer cancel token -> engine request id
  const agentCommands = new Set(); // engine request ids of command lines that agents run (one at a time)
  const userChosen = new Set(); // normalized paths returned by Save dialogs (write allowlist)
  const norm = (p) => path.resolve(p).toLowerCase();
  const isAbsPath = (p) => typeof p === 'string' && p.length < 32768 && path.isAbsolute(p) && !p.includes('\0');

  // ----- recent files -----
  function readRecent() {
    try { return JSON.parse(fs.readFileSync(recentPath, 'utf8')).filter((p) => typeof p === 'string'); } catch { return []; }
  }
  function writeRecent(list) {
    try { fs.mkdirSync(userDir, { recursive: true }); atomicWrite(recentPath, JSON.stringify(list.slice(0, 15), null, 1)); } catch { /* ignore */ }
  }
  function addRecent(p) {
    if (cli.smoke) return;
    const list = [p, ...readRecent().filter((q) => q.toLowerCase() !== p.toLowerCase())];
    writeRecent(list);
    try { app.addRecentDocument(p); } catch { /* not supported */ }
    refreshMenu();
  }
  function refreshMenu() {
    Menu.setApplicationMenu(buildMenu({ send: sendMenu, recent: readRecent(), openPath, clearRecent: () => { writeRecent([]); try { app.clearRecentDocuments(); } catch { } refreshMenu(); }, logDir, dev: cli.dev,
      quit: () => requestQuit(), reportProblem: () => crash?.reportProblem(win), checkUpdates: () => updates?.check({ manual: true, win }) }));
  }
  function sendMenu(cmd, arg) {
    if (win) win.webContents.send('menu', cmd, arg);
  }
  function openPath(p) {
    if (!win) { pendingOpen.push(p); return; }
    if (win.isMinimized()) win.restore();
    win.focus();
    if (rendererReady) win.webContents.send('open-file', p);
    else pendingOpen.push(p);
  }

  // ----- engine -----
  const engine = new EngineClient({
    logDir,
    resolve: () => {
      if (cli.mock || process.env.VIBEVIEW_MOCK_ENGINE === '1') return mockEngine(APP_ROOT);
      const real = resolveEnginePath({ isPackaged: app.isPackaged, resourcesPath: process.resourcesPath, appRoot: APP_ROOT });
      if (real) return real;
      // Development fallback so the UI is usable before the Swift engine builds.
      if (!app.isPackaged && fs.existsSync(path.join(APP_ROOT, 'dev', 'mock-engine.js'))) return mockEngine(APP_ROOT);
      return null;
    },
  });
  let engineStatus = { state: 'starting' };
  engine.on('status', (s) => { engineStatus = s; if (win) win.webContents.send('engine-status', s); });
  engine.on('event', (name, params) => { if (win) win.webContents.send('engine-event', name, params); });
  // request.progress {id, fraction} → the renderer token of that request (api.js requestWithProgress).
  engine.on('event', (name, params) => {
    if (name !== 'request.progress' || !win) return;
    for (const [t, id] of tokens) if (id === params?.id) win.webContents.send('engine-progress', t, params.fraction ?? null);
  });
  engine.on('restarted', () => { if (win) win.webContents.send('engine-restarted'); });

  // Settings ▸ General ▸ Never go online: refused here, whatever part of the app asks (lookups, xtb download, update check).
  let settingsNow = null;
  const readSettings = () => { try { return JSON.parse(fs.readFileSync(settingsPath, 'utf8')) || {}; } catch { return {}; } };
  const neverOnline = () => (settingsNow ??= readSettings()).neverOnline === true;
  const ONLINE_METHODS = new Set(['lookup.suggest', 'lookup.structure', 'lookup.download', 'lookup.identify',
    'cluster.test', 'cluster.browse', 'cluster.submit', 'cluster.poll', 'cluster.cancel', 'cluster.fetch']);
  const OFFLINE_TEXT = 'VibeView is set to never go online (Settings ▸ General ▸ Confidential).';

  /** Why the engine may not write where the window says, or null: a new file needs a Save dialog, as for file:write* below;
   *  otherwise only a molecule file that is already there (Save) or the restore snapshot. */
  function engineWriteRefusal(method, p) {
    const target = method === 'doc.save' || method === 'session.save' ? p?.path : method === 'files.convert' ? p?.destination : null;
    if (target == null || target === '') return null;
    if (typeof target === 'string' && isPlainPath(target) && !BLOCKED_EXT.test(target) && !/[. ]$/.test(target)) {
      if (userChosen.has(norm(target)) || norm(target) === norm(restorePath)) return null;
      try { if (fs.statSync(target).isFile() && OPENABLE.includes(path.extname(target).slice(1).toLowerCase())) return null; } catch { /* new file */ }
    }
    return 'write refused: path was not chosen in a Save dialog';
  }

  // ----- IPC -----
  ipcMain.handle('engine:request', async (_e, method, params, token) => {
    if (typeof method !== 'string' || !/^[a-zA-Z]+(\.[a-zA-Z]+)*$/.test(method) || (params != null && typeof params !== 'object')) {
      return { ok: false, error: { code: 'bad_request', message: 'invalid engine request' } };
    }
    if (ONLINE_METHODS.has(method) && neverOnline()) return { ok: false, error: { code: 'never_online', message: OFFLINE_TEXT } };
    const refused = engineWriteRefusal(method, params);
    if (refused) return { ok: false, error: { code: 'bad_request', message: refused } };
    const id = engine.peekNextId();
    if (token != null) tokens.set(token, id);
    if (method === 'command.execute' && params?.agent) agentCommands.add(id);
    try {
      return { ok: true, result: await engine.request(method, params || {}) };
    } catch (e) {
      return { ok: false, error: { code: e.code || 'internal', message: e.message } };
    } finally {
      agentCommands.delete(id);
      // After a page reload the token numbers start over: the entry may belong to a newer request by now.
      if (token != null && tokens.get(token) === id) tokens.delete(token);
    }
  });
  ipcMain.handle('engine:cancel', (_e, token) => { const id = tokens.get(token); if (id != null) engine.cancel(id); });
  ipcMain.handle('engine:status', () => ({ ...engineStatus, logPath: engine.logPath }));
  ipcMain.handle('dialog:open', async (_e, opts = {}) => {
    const r = await dialog.showOpenDialog(win, {
      title: opts.title || 'Open',
      properties: opts.directory ? ['openDirectory', 'createDirectory'] : ['openFile', 'multiSelections'],
      defaultPath: opts.defaultPath,
      filters: opts.directory ? undefined : (opts.filters || [
        { name: 'Molecular files', extensions: OPENABLE },
        { name: 'All files', extensions: ['*'] },
      ]),
    });
    return r.canceled ? null : r.filePaths;
  });
  ipcMain.handle('dialog:save', async (_e, opts = {}) => {
    const r = await dialog.showSaveDialog(win, {
      title: opts.title || 'Save As', defaultPath: opts.defaultPath, filters: opts.filters,
    });
    if (r.canceled || !r.filePath) return null;
    userChosen.add(norm(r.filePath));
    return r.filePath;
  });
  // ----- in-app Save dialog (renderer save-dialog.js): a folder browser over read-only listings, New Folder, and
  // savefs:choose, which puts the picked path on the write allowlist as the native dialog does. Paths must be plain
  // absolute paths (no \\?\ or \\.\ device paths, no reserved names, no alternate data streams). -----
  const RESERVED = /^(con|prn|aux|nul|com[0-9]|lpt[0-9])(\..*)?$/i;
  const BLOCKED_EXT = /\.(exe|dll|sys|drv|bat|cmd|ps1|psm1|psd1|vbs|vbe|js|jse|wsf|wsh|msc|msi|msp|scr|cpl|pif|lnk|url|hta|reg|inf|jar|application|appref-ms|gadget|scf)$/i;
  const isPlainPath = (p) => {
    if (!isAbsPath(p) || /^[\\/]{2}[?.][\\/]/.test(p)) return false;
    const rest = process.platform === 'win32' ? p.replace(/^[a-zA-Z]:/, '') : p;
    if (process.platform === 'win32' && /[<>:"|?*\x00-\x1f]/.test(rest)) return false;
    return !path.resolve(p).split(/[\\/]/).some((c) => RESERVED.test(c.trim()));
  };
  const HIDDEN_NAMES = new Set(['desktop.ini', 'thumbs.db', 'ntuser.ini', 'appdata', 'application data', 'cookies', 'local settings', 'nethood', 'printhood',
    'recent', 'sendto', 'start menu', 'templates', 'my documents', 'my music', 'my pictures', 'my videos', 'system volume information', 'recovery',
    'config.msi', 'documents and settings', 'pagefile.sys', 'hiberfil.sys', 'swapfile.sys', 'dumpstack.log', 'dumpstack.log.tmp', 'intelgraphicsprofiles']);
  const isHiddenName = (n) => n.startsWith('.') || n.startsWith('$') || n.startsWith('~$') || HIDDEN_NAMES.has(n.toLowerCase()) || /^ntuser\.(dat|pol)/i.test(n);
  const withTimeout = (p, ms) => Promise.race([p, new Promise((r) => setTimeout(() => r(null), ms))]);
  ipcMain.handle('savefs:places', async () => {
    const known = {};
    for (const k of ['home', 'desktop', 'documents', 'downloads']) { try { known[k] = app.getPath(k); } catch { /* none */ } }
    const drives = [];
    if (process.platform === 'win32') {
      const letters = 'CDEFGHIJKLMNOPQRSTUVWXYZ'.split('');
      const found = await Promise.all(letters.map((l) => withTimeout(fs.promises.stat(`${l}:\\`).then(() => true, () => false), 600)));
      letters.forEach((l, i) => { if (found[i]) drives.push(`${l}:\\`); });
    } else drives.push('/');
    return { ...known, drives };
  });
  ipcMain.handle('savefs:list', async (_e, dir) => {
    if (!isPlainPath(dir)) throw new Error('not a valid folder path');
    const abs = path.resolve(dir);
    const dirents = await fs.promises.readdir(abs, { withFileTypes: true });
    const entries = [];
    for (const de of dirents.slice(0, 5000)) {
      if (isHiddenName(de.name)) continue;
      let dirFlag = de.isDirectory(); let size = 0; let mtime = 0;
      try {
        const st = await fs.promises.stat(path.join(abs, de.name));   // follows junctions / links
        dirFlag = st.isDirectory(); size = dirFlag ? 0 : st.size; mtime = st.mtimeMs;
      } catch { if (de.isSymbolicLink()) continue; }
      if (!dirFlag && !de.isFile() && !de.isSymbolicLink()) continue;
      entries.push({ name: de.name, dir: dirFlag, size, mtime });
    }
    return { path: abs, parent: path.dirname(abs) === abs ? null : path.dirname(abs), entries };
  });
  ipcMain.handle('savefs:mkdir', async (_e, parent, name) => {
    if (!isPlainPath(parent) || typeof name !== 'string' || !name.trim() || name.length > 255 || /[\\/<>:"|?*\x00-\x1f]/.test(name) || RESERVED.test(name.trim()) || /^\.+$/.test(name.trim()) || /[. ]$/.test(name)) {
      throw new Error('That name can’t be used for a folder.');
    }
    const p = path.join(path.resolve(parent), name.trim());
    await fs.promises.mkdir(p);   // not recursive: the parent must exist; fails if the name is taken
    return p;
  });
  ipcMain.handle('savefs:choose', async (_e, p) => {
    // Windows drops dots and spaces at the end of a name: "x.bat." would be written as x.bat.
    if (!isPlainPath(p) || BLOCKED_EXT.test(p) || /[. ]$/.test(p)) throw new Error('That file name can’t be used.');
    const abs = path.resolve(p);
    try { if (!fs.statSync(path.dirname(abs)).isDirectory()) throw new Error(); } catch { throw new Error('The folder doesn’t exist.'); }
    let isDir = false;
    try { isDir = fs.statSync(abs).isDirectory(); } catch { /* new file */ }
    if (isDir) throw new Error('A folder with that name already exists.');
    userChosen.add(norm(abs));
    return abs;
  });
  ipcMain.handle('dialog:message', async (_e, opts = {}) => {
    const r = await dialog.showMessageBox(win, {
      type: opts.type || 'info', title: opts.title || 'VibeView', message: opts.message || '', detail: opts.detail,
      buttons: opts.buttons || ['OK'], defaultId: opts.defaultId ?? 0, cancelId: opts.cancelId ?? (opts.buttons ? opts.buttons.length - 1 : 0),
    });
    return r.response;
  });
  ipcMain.handle('recent:list', () => readRecent());
  ipcMain.handle('recent:add', (_e, p) => { if (isAbsPath(p)) addRecent(path.normalize(p)); });
  // Writes go only to paths the user picked in a Save dialog (console exports go through the engine: command.writeExport).
  ipcMain.handle('file:writeBase64', async (_e, p, b64) => {
    if (!isAbsPath(p) || typeof b64 !== 'string' || !userChosen.has(norm(p))) throw new Error('write refused: path was not chosen in a Save dialog');
    atomicWrite(p, Buffer.from(b64, 'base64')); return true;
  });
  ipcMain.handle('file:writeText', async (_e, p, text) => {
    if (!isAbsPath(p) || typeof text !== 'string' || !userChosen.has(norm(p))) throw new Error('write refused: path was not chosen in a Save dialog');
    atomicWrite(p, text); return true;
  });
  // .com → .gjf copies beside the originals (com-convert.js): only ever creates new .gjf files.
  ipcMain.handle('file:convertCom', (_e, list) => (Array.isArray(list) ? list.filter(isAbsPath).slice(0, 500).map(convertCom) : []));
  // Copy / paste of fragments (renderer clipboard.js): plain text + an HTML flavour carrying the fragment JSON;
  // edit roles (copy/cut/paste) for text fields, since the Edit menu items route through the renderer.
  // Pictures go through here too: navigator.clipboard needs a permission, and the window is refused every one (below).
  // Electron 45's clipboard is asynchronous and takes ClipboardItems, like the web one.
  ipcMain.handle('clipboard:write', async (_e, d = {}) => {
    const { clipboard, ClipboardItem } = require('electron');
    await clipboard.write([new ClipboardItem({ 'text/plain': String(d.text || ''), ...(d.html ? { 'text/html': String(d.html) } : {}) })]);
    return true;
  });
  ipcMain.handle('clipboard:writeImage', async (_e, pngB64) => {
    const { clipboard, ClipboardItem, nativeImage } = require('electron');
    const png = Buffer.from(String(pngB64 || ''), 'base64');
    if (nativeImage.createFromBuffer(png).isEmpty()) throw new Error('the picture is empty');
    await clipboard.write([new ClipboardItem({ 'image/png': new Blob([png], { type: 'image/png' }) })]);
    return true;
  });
  ipcMain.handle('clipboard:read', async () => {
    const { clipboard } = require('electron');
    const items = await clipboard.read();
    const get = async (type) => { const it = items.find((i) => i.types.includes(type)); return it ? (await it.getType(type)).text() : ''; };
    return { text: await get('text/plain'), html: await get('text/html') };
  });
  ipcMain.handle('edit:role', (e, role) => { if (['copy', 'cut', 'paste'].includes(role)) e.sender[role](); });
  ipcMain.handle('shell:reveal', (_e, p) => { if (isAbsPath(p)) shell.showItemInFolder(path.normalize(p)); });   // Explorer takes no "/"
  // Files browser (renderer files-browser.js): watch the added folders; the renderer lists them again on a change.
  const folderWatcher = new FolderWatcher((folder) => { if (win) win.webContents.send('folders-changed', folder); });
  ipcMain.handle('folders:watch', (_e, list) => folderWatcher.set(list));
  // Only folders (job directories): shell.openPath on a file would run it with its default handler.
  ipcMain.handle('shell:openPath', (_e, p) => {
    try { if (isAbsPath(p) && fs.statSync(p).isDirectory()) return shell.openPath(path.normalize(p)); } catch { /* missing */ }
    return 'not a folder';
  });
  // Taskbar progress (null: none, -1: working, 0…1) and the notification of a finished job while VibeView is in the background.
  ipcMain.handle('window:progress', (_e, f) => { if (win && !cli.smoke) win.setProgressBar(f == null ? -1 : f < 0 ? 2 : Math.min(1, Number(f) || 0)); });
  ipcMain.handle('window:notify', (_e, title, body) => {
    const { Notification } = require('electron');
    if (!win || win.isFocused() || cli.smoke || !Notification.isSupported()) return false;
    const n = new Notification({ title: String(title).slice(0, 100), body: String(body).slice(0, 300) });
    n.on('click', () => { if (win) { if (win.isMinimized()) win.restore(); win.focus(); } });
    n.show(); win.flashFrame(true);
    return true;
  });
  ipcMain.handle('shell:openLogs', () => shell.openPath(logDir));
  // Opens a job's text file with its default program, but only text-like job files (never executables or scripts).
  ipcMain.handle('shell:openTextFile', (_e, p) => {
    const ok = isAbsPath(p) && /\.(log|out|inp|in|gjf|com|xyz|txt|err|hess|engrad|molden|input)$/i.test(p);
    try {
      if (ok && fs.statSync(p).isFile()) {
        if (!/\.com$/i.test(p)) return shell.openPath(p);
        // A Gaussian input can be called .com, which Windows would run as a program.
        const notepad = spawn(path.join(process.env.SystemRoot || 'C:\\Windows', 'System32', 'notepad.exe'), [p], { detached: true, stdio: 'ignore' });
        notepad.on('error', () => { /* not available */ });
        notepad.unref();
        return '';
      }
    } catch { /* missing */ }
    return 'not a job text file';
  });
  // ----- xtb that VibeView installs itself (Calculate > Install xtb…) into %APPDATA%\VibeView\xtb, where the engine
  // looks for it (MolCompute ProgramLocator.managedDirectory). See xtb-install.js. -----
  let xtbBusy = null;
  let xtbAbort = null;
  ipcMain.handle('xtb:status', () => xtbInstall.status(app.getPath('appData')));
  ipcMain.handle('xtb:install', () => {
    if (xtbBusy) return xtbBusy;
    if (neverOnline()) return { ok: false, error: OFFLINE_TEXT };
    const send = (p) => { if (win) win.webContents.send('xtb-install-progress', p); };
    xtbAbort = new AbortController();
    xtbBusy = xtbInstall.install({ net, appDataDir: app.getPath('appData'), onProgress: send, signal: xtbAbort.signal })
      .then((r) => ({ ok: true, ...r }), (e) => ({ ok: false, error: e.message, cancelled: xtbAbort.signal.aborted }))
      .finally(() => { xtbBusy = null; });
    return xtbBusy;
  });
  ipcMain.handle('xtb:cancel', () => { if (xtbBusy) xtbAbort.abort(); });
  ipcMain.handle('xtb:uninstall', () => { if (xtbBusy) throw new Error('an xtb install is running'); return xtbInstall.uninstall(app.getPath('appData')); });
  // Only an installed VibeView has the Explorer handlers; a development or smoke run never touches their setting.
  ipcMain.handle('explorer:pictures', (_e, on) => (!app.isPackaged || cli.smoke ? null : typeof on === 'boolean' ? explorerPictures.set(on) : explorerPictures.status()));
  ipcMain.handle('settings:load', () => (settingsNow = readSettings()));
  ipcMain.handle('settings:save', (_e, s) => { if (!s || typeof s !== 'object') return; settingsNow = s; if (smokeIsolated) return; try { fs.mkdirSync(userDir, { recursive: true }); atomicWrite(settingsPath, JSON.stringify(s, null, 1)); } catch { } });
  // ----- window chrome (renderer titlebar.js): the title bar is ours, the native menus pop up from its text buttons -----
  ipcMain.handle('window:theme', (_e, { dark, source } = {}) => {
    if (['system', 'light', 'dark'].includes(source) && nativeTheme.themeSource !== source) nativeTheme.themeSource = source;   // acrylic tint follows it
    windowTheme = { dark: !!dark };
    if (win) { try { win.setTitleBarOverlay(overlayFor(!!dark)); } catch { /* no overlay */ } }
  });
  ipcMain.handle('menu:names', () => (Menu.getApplicationMenu()?.items || []).filter((i) => i.submenu && i.visible !== false).map((i) => i.label.replace(/&(?!&)/g, '')));
  ipcMain.handle('menu:popup', (_e, name, x, y) => {
    if (!win || typeof name !== 'string') return false;
    const menu = (Menu.getApplicationMenu()?.items || []).find((i) => i.submenu && i.label.replace(/&(?!&)/g, '') === name)?.submenu;
    if (!menu) return false;
    return new Promise((resolve) => menu.popup({ window: win, x: Math.round(Number(x) || 0), y: Math.round(Number(y) || 0), callback: () => resolve(true) }));
  });
  // A new title (taskbar, Alt+Tab) makes Windows paint its classic caption, bar and text, into the top of a maximized
  // window whose title bar is hidden (SetWindowText -> DefWindowProc), over our title bar until the next full repaint.
  // Setting the background colour again invalidates the whole window, which wipes it. The colour must be the one the
  // window was made with (transparent under the glass material; getBackgroundColor() drops the alpha).
  ipcMain.handle('window:setTitle', (_e, t) => {
    if (!win || typeof t !== 'string' || win.getTitle() === t.slice(0, 300)) return;
    win.setTitle(t.slice(0, 300));
    if (process.platform === 'win32') win.setBackgroundColor(useMaterial ? '#00000000' : (windowTheme.dark ?? nativeTheme.shouldUseDarkColors) ? '#16171a' : '#dfe2e7');
  });
  // ----- reopen documents (renderer window-restore.js): the engine keeps the open documents in restore.vibeview; a
  // marker file left while the app runs means, if it is still there at the next start, that the last run crashed. -----
  const restorePath = path.join(userDir, 'restore.vibeview');
  const runningMarker = path.join(userDir, 'running.marker');
  // The last run did not close its documents (restore them?) / and that was a crash (report it?). Windows shutting down
  // or signing out ends the app without the save prompts: only the first.
  let crashedLastRun = false;
  let unexpectedQuit = false;
  let marked = false;
  const setMarker = (text = String(process.pid)) => {
    if (cli.smoke) return;
    try { fs.mkdirSync(userDir, { recursive: true }); fs.writeFileSync(runningMarker, text); marked = true; } catch { /* read-only profile */ }
  };
  if (!cli.smoke) {
    try { unexpectedQuit = fs.readFileSync(runningMarker, 'utf8') !== 'session-end'; crashedLastRun = true; } catch { /* clean exit */ }
    setMarker();
  }
  // Once per run: a VibeView started while this one is still ending has its own marker by then.
  const markCleanExit = () => { if (marked) { marked = false; try { fs.unlinkSync(runningMarker); } catch { /* gone */ } } };
  // ----- crash reporting (crash-report.js, macOS 7432581): an unexpected quit or a crashed process is offered for a
  // GitHub issue at the next start; Help ▸ Report a Problem… any time. -----
  if (!cli.smoke) CrashReporting.startDumps(crashReporter);
  crash = new CrashReporting({ userDir, logDir, settingsPath, crashedLastRun: unexpectedQuit, smoke: !!cli.smoke, version: app.getVersion(), currentLog: () => engine.logPath });
  crash.watch({ app, engine });
  // Update check (update-check.js, macOS 45c7706): daily at launch, Help ▸ Check for Updates…
  // Its download and installer (update-install.js) are started from its own message boxes only; the page can just cancel.
  updates = new UpdateChecker({ userDir, settingsPath, version: app.getVersion(), smoke: !!cli.smoke, isPackaged: app.isPackaged, neverOnline,
    quitThen: (run) => requestQuit(run), onProgress: (p) => { if (win) win.webContents.send('update-progress', p); } });
  ipcMain.handle('update:cancel', () => updates.cancelDownload());
  ipcMain.handle('crash:check', () => crash.checkAtLaunch(win));
  ipcMain.handle('crash:reportProblem', () => crash.reportProblem(win));
  ipcMain.handle('restore:info', () => {
    if (cli.smoke) return { path: null, exists: false, crashed: false, count: 0 };
    let count = 0;
    const exists = fs.existsSync(restorePath);
    if (exists) { try { const s = JSON.parse(fs.readFileSync(restorePath, 'utf8')); count = Array.isArray(s.documents) ? s.documents.length : 1; } catch { count = 0; } }
    return { path: restorePath, exists: exists && count > 0, crashed: crashedLastRun, count };
  });
  ipcMain.handle('restore:clear', () => { try { fs.unlinkSync(restorePath); } catch { /* none */ } });
  // Folders and files dropped or passed on the command line (renderer drop-router.js): which is which.
  ipcMain.handle('fs:kinds', (_e, list) => (Array.isArray(list) ? list.slice(0, 500) : []).map((p) => {
    try { if (!isAbsPath(p)) return 'missing'; const s = fs.statSync(p); return s.isDirectory() ? 'folder' : s.isFile() ? 'file' : 'other'; } catch { return 'missing'; }
  }));
  ipcMain.handle('fs:size', (_e, p) => { try { if (!isAbsPath(p)) return null; const s = fs.statSync(p); return s.isFile() ? s.size : null; } catch { return null; } });
  // Agents can: Ask me (agent-server.js). The question is the main process's own, so no page content can answer it.
  async function askAgent(what, reason, stop) {
    if (cli.smoke) return process.env.VIBEVIEW_AGENT_ANSWER === 'allow';
    if (!win || what.length > 1500) return false;   // what can't be shown in full can't be agreed to
    if (!win.isFocused()) win.flashFrame(true);
    const shown = what.replace(/[^\P{C}\n]/gu, (c) => `\\u{${c.codePointAt(0).toString(16)}}`);   // no invisible characters
    const r = await dialog.showMessageBox(win, {
      type: 'question', title: 'VibeView', message: 'Allow the AI agent to do this?', detail: `${shown}\n\n${reason}`,
      buttons: ['Allow Once', 'Don’t Allow'], defaultId: 1, cancelId: 1, noLink: true, signal: AbortSignal.any([stop, AbortSignal.timeout(100_000)]),
    });
    return r.response === 0;
  }
  // AI agents (MCP): named-pipe bridge to renderer/src/agent.js, Edit > AI Agents… (agent-server.js).
  const agents = new AgentBridge({ userDir, logPath: cli.smoke ? null : path.join(logDir, 'agents.log'), approve: askAgent, getWindow: () => win,
    stopCommands: () => { for (const id of agentCommands) engine.cancel(id); },
    // MolCommand AgentPolicy over the engine's parser and command registry (aliases and prefixes): {refusal, networkPath}.
    engineCheck: async (line) => {
      try { return await engine.request('command.agentRefusal', { line }); } catch (e) {
        if (engine.target?.mock && e.code === 'bad_request') return null;   // the mock engine has no such method
        throw e;
      }
    },
    isRendererReady: () => rendererReady, ipcMain, appRoot: APP_ROOT, isPackaged: app.isPackaged, resourcesPath: process.resourcesPath, execPath: process.execPath });
  ipcMain.handle('app:info', () => ({ material: useMaterial ? MATERIAL : null, filled: windowFilled(), version: app.getVersion(), smoke: !!cli.smoke, dev: cli.dev, platform: process.platform, darkMode: nativeTheme.shouldUseDarkColors, createdAt: windowCreatedAt }));
  // The renderer has painted the window chrome (title bar, sidebars, status bar): show the window now, so it never
  // appears empty or half-built. Smoke runs show theirs off-screen at load; VIBEVIEW_SMOKE_STARTUP=1 captures the page
  // at this moment next to the screenshot (<name>-startup.png).
  ipcMain.on('renderer:shell-ready', async () => {
    if (!win) return;
    if (!cli.smoke) { if (!win.isVisible()) win.show(); return; }
    if (process.env.VIBEVIEW_SMOKE_STARTUP === '1' && cli.screenshot) {
      try { const img = await win.webContents.capturePage(); fs.mkdirSync(path.dirname(cli.screenshot), { recursive: true }); fs.writeFileSync(cli.screenshot.replace(/\.png$/i, '') + '-startup.png', img.toPNG()); } catch { /* no capture */ }
    }
  });
  ipcMain.on('renderer:ready', () => {
    rendererReady = true;
    crashedLastRun = false;   // answered (window-restore.js)
    updates?.scheduleAtLaunch(() => win);
    const files = pendingOpen.splice(0);
    if (cli.smoke) win.webContents.send('smoke-test', { files, screenshot: cli.screenshot, tab: process.env.VIBEVIEW_SMOKE_TAB || null, orbital: process.env.VIBEVIEW_SMOKE_ORBITAL || null, ui: process.env.VIBEVIEW_SMOKE_UI || null, view: process.env.VIBEVIEW_SMOKE_VIEW || null, console: process.env.VIBEVIEW_SMOKE_CONSOLE || null, exportSpec: process.env.VIBEVIEW_SMOKE_EXPORT || null, dialog: process.env.VIBEVIEW_SMOKE_DIALOG || null, zmatrix: process.env.VIBEVIEW_SMOKE_ZMATRIX || null, build: process.env.VIBEVIEW_SMOKE_BUILD || null, measure: process.env.VIBEVIEW_SMOKE_MEASURE || null, lookup: process.env.VIBEVIEW_SMOKE_LOOKUP || null, layer: process.env.VIBEVIEW_SMOKE_LAYER || null, drawing: process.env.VIBEVIEW_SMOKE_DRAWING || null, agent: process.env.VIBEVIEW_SMOKE_AGENT || null, clipboard: process.env.VIBEVIEW_SMOKE_CLIPBOARD || null, focus: process.env.VIBEVIEW_SMOKE_FOCUS || null, sketch: process.env.VIBEVIEW_SMOKE_SKETCH || null, smiles: process.env.VIBEVIEW_SMOKE_SMILES || null, filesSpec: process.env.VIBEVIEW_SMOKE_FILES || null, collection: process.env.VIBEVIEW_SMOKE_COLLECTION || null, energy: process.env.VIBEVIEW_SMOKE_ENERGY || null, restore: process.env.VIBEVIEW_SMOKE_RESTORE || null, shortcuts: process.env.VIBEVIEW_SMOKE_SHORTCUTS || null, keys: process.env.VIBEVIEW_SMOKE_KEYS || null, drop: process.env.VIBEVIEW_SMOKE_DROP || null, charges: process.env.VIBEVIEW_SMOKE_CHARGES || null, cell: process.env.VIBEVIEW_SMOKE_CELL || null, md: process.env.VIBEVIEW_SMOKE_MD || null, surface: process.env.VIBEVIEW_SMOKE_SURFACE || null, progress: process.env.VIBEVIEW_SMOKE_PROGRESS || null, settings: process.env.VIBEVIEW_SMOKE_SETTINGS || null, saveDialog: process.env.VIBEVIEW_SMOKE_SAVE || null, sequence: process.env.VIBEVIEW_SMOKE_SEQUENCE || null, assembly: process.env.VIBEVIEW_SMOKE_ASSEMBLY || null, ligand: process.env.VIBEVIEW_SMOKE_LIGAND || null });
    else for (const f of files) win.webContents.send('open-file', f);
  });
  ipcMain.handle('smoke:done', async (_e, { ok, message, viewportPngB64 }) => {
    const out = cli.screenshot || path.join(APP_ROOT, 'dist', 'smoke.png');
    try {
      fs.mkdirSync(path.dirname(out), { recursive: true });
      const img = await win.webContents.capturePage();
      const png = img.toPNG();
      if (png.length > 1000) fs.writeFileSync(out, png);
      if (viewportPngB64) fs.writeFileSync(out.replace(/\.png$/i, '') + '-viewport.png', Buffer.from(viewportPngB64, 'base64'));
      process.stdout.write(`smoke-test: ${ok ? 'ok' : 'FAILED'} ${message || ''}\nscreenshot: ${out} (${png.length} bytes)\n`);
    } catch (e) {
      process.stdout.write(`smoke-test: capture failed ${e.message}\n`);
      ok = false;
    }
    setTimeout(() => app.exit(ok ? 0 : 1), 100);
  });
  ipcMain.on('smoke:log', (_e, line) => process.stdout.write(`[renderer] ${line}\n`));
  // Smoke test only (VIBEVIEW_SMOKE_KEYS): one real key press, e.g. "Ctrl+Right" (keyboard-nav.js).
  ipcMain.handle('smoke:key', async (_e, name) => {
    if (!cli.smoke || typeof name !== 'string' || !win) throw new Error('smoke mode only');
    const dbg = win.webContents.debugger;   // the hidden window counts as focused, so that :focus and focus events work
    if (!dbg.isAttached()) { dbg.attach('1.3'); await dbg.sendCommand('Emulation.setFocusEmulationEnabled', { enabled: true }); }
    const parts = name.split('+'), keyCode = parts.pop() || 'Plus';
    const modifiers = parts.filter(Boolean).map((m) => ({ Ctrl: 'control', Shift: 'shift', Alt: 'alt' })[m]).filter(Boolean);
    for (const type of ['keyDown', 'keyUp']) win.webContents.sendInputEvent({ type, keyCode, modifiers });
  });
  // Smoke test only (VIBEVIEW_SMOKE_EXPORT): export.js writes its files next to the screenshot.
  ipcMain.handle('smoke:writeFile', (_e, name, b64) => {
    if (!cli.smoke || typeof name !== 'string' || typeof b64 !== 'string') throw new Error('smoke mode only');
    const dir = path.dirname(cli.screenshot || path.join(APP_ROOT, 'dist', 'smoke.png'));
    const p = path.join(dir, path.basename(name).replace(/[^\w.-]+/g, '_'));
    fs.mkdirSync(dir, { recursive: true }); fs.writeFileSync(p, Buffer.from(b64, 'base64')); return p;
  });

  app.on('second-instance', (_e, argv, workingDirectory) => {
    // Relative paths are relative to the second launch's directory, not to ours.
    const cwd = typeof workingDirectory === 'string' && workingDirectory ? workingDirectory : process.cwd();
    const files = argv.slice(1).filter((a) => typeof a === 'string' && !a.startsWith('-') && a !== '.')
      .map((a) => path.resolve(cwd, a))
      .filter((a) => { try { const st = fs.statSync(a); return st.isFile() || st.isDirectory(); } catch { return false; } });   // folders: Files sidebar
    for (const f of files) openPath(f);
    if (win) { if (win.isMinimized()) win.restore(); win.focus(); }
    else if (app.isReady() && !starting) { setMarker(); createWindow(); agents.sync(); }   // was finishing jobs in the background
  });

  // ----- quitting ----- (macOS 9f6ec27 QuitGuard) With calculations running, the user chooses: stop them, let them
  // finish (VibeView stays without a window until they have, because the engine that runs them ends with it), or stay.
  const ACTIVE_JOB = new Set(['running', 'postprocessing', 'queued']);
  const startedJobs = new Set();   // from the job events, for when the engine doesn't answer
  engine.on('event', (name, p) => {
    if (name === 'job.started' && p?.jobId) startedJobs.add(p.jobId);
    else if (name === 'job.finished') { startedJobs.delete(p?.jobId); if (background) setTimeout(quitWhenJobsEnd, 1000); }
  });
  engine.on('crashed', () => { startedJobs.clear(); if (background) app.quit(); });
  let background = false;
  let quitAnswer = null;   // {action: 'stop' | 'keep', jobs: ids it was given for}
  let asking = false;
  let afterQuit = null;   // started when everything has ended (the installer of an update)

  /** Jobs that quitting would affect: [{id, queued}]. */
  async function activeJobs() {
    try {
      const r = await engine.request('jobs.list', {}, { timeoutMs: 5000 });
      return (r.jobs || []).filter((j) => ACTIVE_JOB.has(j.status)).map((j) => ({ id: j.jobId, queued: j.status === 'queued' }));
    } catch { return engine.proc ? [...startedJobs].map((id) => ({ id, queued: false })) : []; }
  }

  /** 'stop' (also when there is nothing to stop), 'keep', or null: don't quit. */
  async function confirmQuit() {
    const jobs = await activeJobs();
    if (!jobs.length) return 'stop';
    if (quitAnswer && jobs.every((j) => quitAnswer.jobs.includes(j.id))) return quitAnswer.action;
    const queued = jobs.filter((j) => j.queued).length; const running = jobs.length - queued;
    const parts = [];
    if (running) parts.push(running === 1 ? '1 calculation is running' : `${running} calculations are running`);
    if (queued) parts.push(queued === 1 ? '1 is waiting' : `${queued} are waiting`);
    const r = await dialog.showMessageBox(win, {
      type: 'question', title: 'VibeView', message: running ? 'Stop the running calculations?' : 'Quit with calculations waiting?',
      detail: `${parts.join(' and ')}. If you keep them, VibeView closes its window and quits once they have finished; the results are in their job folders.`,
      buttons: ['Stop Jobs and Quit', 'Quit When Finished', 'Cancel'], defaultId: 0, cancelId: 2, noLink: true,
    });
    if (r.response === 2) return null;
    quitAnswer = { action: r.response === 1 ? 'keep' : 'stop', jobs: jobs.map((j) => j.id) };
    return quitAnswer.action;
  }

  /** The close button, Alt+F4 and File ▸ Exit: running jobs first, then the renderer's save prompts (window:close). */
  async function requestQuit(then = null) {
    if (!win || asking) return;
    asking = true;
    afterQuit = then;   // a quit the user called off takes its installer with it: the next one starts without
    try {
      quitAnswer = null;
      const action = await confirmQuit();
      if (!action || !win) return;
      if (rendererReady && !win.__unresponsive) { win.webContents.send('menu', 'app.quit-request'); return; }
      // No page to ask about unsaved changes: still starting, crashed or hanging.
      if (win.__unresponsive) {
        const r = await dialog.showMessageBox(win, {
          type: 'warning', title: 'VibeView', message: 'VibeView isn’t responding', detail: 'Unsaved changes may be lost if you close it now.',
          buttons: ['Wait', 'Close Anyway'], defaultId: 0, cancelId: 0, noLink: true,
        });
        if (r.response === 0 || !win) return;
      }
      closeNow(action, { keepMarker: crashedLastRun || win.__unresponsive || win.__crashed });   // the next start offers the documents
    } finally { asking = false; }
  }

  function closeNow(action, { keepMarker = false } = {}) {
    if (!win) return;
    background = action === 'keep';
    if (keepMarker) {
      if (!unexpectedQuit && !win.__crashed && !win.__unresponsive) setMarker('session-end');   // nothing new to report
      marked = false;
    }
    win.__allowClose = true;
    win.close();
  }

  async function quitWhenJobsEnd() {
    if (background && !(await activeJobs()).length && background) app.quit();
  }
  setInterval(quitWhenJobsEnd, 30_000);   // in case a job ends without an event

  function createWindow() {
    background = false; quitAnswer = null; afterQuit = null; rendererReady = false;
    const dark = windowTheme.dark ?? nativeTheme.shouldUseDarkColors;
    win = new BrowserWindow({
      width: cli.width, height: cli.height, minWidth: 900, minHeight: 600,
      show: false,   // shown when the renderer has painted its chrome (renderer:shell-ready), or after a timeout
      skipTaskbar: !!cli.smoke,
      title: 'VibeView',
      // Our own title bar (renderer titlebar.js) with the system caption buttons drawn over its right end.
      titleBarStyle: 'hidden',
      titleBarOverlay: overlayFor(dark),
      // Windows 11 glass: the desktop shows blurred through the chrome; the page paints the panels over it.
      ...(useMaterial ? { backgroundMaterial: MATERIAL, backgroundColor: '#00000000' } : { backgroundColor: dark ? '#16171a' : '#dfe2e7' }),
      icon: path.join(APP_ROOT, 'build', 'icon.ico'),
      webPreferences: {
        preload: path.join(__dirname, 'preload.js'),
        contextIsolation: true,
        nodeIntegration: false,
        sandbox: true,
        spellcheck: false,
        backgroundThrottling: !cli.smoke,
      },
    });
    windowCreatedAt = Date.now();
    win.loadURL(PAGE_URL);
    // In case the renderer never reports its chrome (a start-up error), show the window anyway.
    if (!cli.smoke) win.webContents.once('did-finish-load', () => setTimeout(() => { if (win && !win.isVisible()) win.show(); }, 4000));
    if (cli.smoke) {
      // A hidden window does not composite WebGL, so show it without focus, far off-screen (VIBEVIEW_SMOKE_GLASS=1: on screen, with the material).
      win.webContents.once('did-finish-load', () => { if (!smokeGlass) win.setPosition(-cli.width - 4000, 0); win.showInactive(); });
    }
    win.webContents.setWindowOpenHandler(({ url }) => { if (/^https:\/\//i.test(url)) shell.openExternal(url); return { action: 'deny' }; });
    win.webContents.on('will-navigate', (e) => e.preventDefault());
    win.on('close', (e) => {
      if (win.__allowClose || cli.smoke) return;
      e.preventDefault();
      requestQuit();
    });
    // Windows is shutting down or the user signs out: no crash to report, but the documents can be restored.
    win.on('session-end', () => { setMarker('session-end'); marked = false; afterQuit = null; });
    const w = win;
    const tellFilled = (filled) => { if (!w.isDestroyed()) w.webContents.send('window-filled', filled); };
    for (const e of ['maximize', 'enter-full-screen']) win.on(e, () => tellFilled(true));
    for (const e of ['unmaximize', 'leave-full-screen', 'restore']) win.on(e, () => tellFilled(windowFilled()));
    win.on('unresponsive', () => { w.__unresponsive = true; });
    win.on('responsive', () => { w.__unresponsive = false; });
    win.webContents.on('render-process-gone', async (_e, d) => {
      if (d?.reason === 'clean-exit') return;
      rendererReady = false; w.__crashed = true; w.__unresponsive = false;
      for (const id of tokens.values()) engine.cancel(id);
      tokens.clear();
      agents.dropPending('the VibeView window crashed');
      if (cli.smoke) { process.stdout.write(`smoke-test: the renderer crashed (${d?.reason})\n`); app.exit(3); return; }
      const r = await dialog.showMessageBox(w, {
        type: 'error', title: 'VibeView', message: 'The VibeView window crashed',
        detail: 'Reload it to go on; documents from before the crash are offered back.', buttons: ['Reload', 'Quit'], defaultId: 0, cancelId: 0, noLink: true,
      });
      if (w.isDestroyed()) return;
      if (r.response === 1) { requestQuit(); return; }
      crashedLastRun = true;   // window-restore.js asks
      w.__crashed = false;
      // The crashed page's documents: the reloaded one opens its own.
      if (!(await activeJobs()).length) {
        try { for (const doc of (await engine.request('doc.list')).docs || []) engine.request('doc.close', { docId: doc.docId }).catch(() => {}); } catch { /* engine gone */ }
      }
      if (!w.isDestroyed()) w.webContents.reload();
    });
    ipcMain.removeHandler('window:close');
    ipcMain.handle('window:close', async () => {
      const action = await confirmQuit();   // answered in requestQuit, unless a job was started since
      if (action) closeNow(action);
      return !!action;
    });
    win.on('closed', () => { win = null; rendererReady = false; folderWatcher.set([]); agents.dropPending(); });
    if (cli.smoke) {
      win.webContents.on('console-message', (e) => process.stdout.write(`[console:${e.level}] ${e.message}\n`));
      // VIBEVIEW_SMOKE_TIMEOUT=<s> for large files (default 90 s).
      setTimeout(() => { process.stdout.write('smoke-test: timed out\n'); app.exit(2); }, (Number(process.env.VIBEVIEW_SMOKE_TIMEOUT) || 90) * 1000);
    }
  }

  let starting = true;   // no window yet, but one is on its way
  app.whenReady().then(async () => {
    // A development run has an id of its own, so Windows never takes its icon or shortcut for the installed app's.
    app.setAppUserModelId(app.isPackaged ? 'io.github.vibeview.windows' : 'io.github.vibeview.windows.dev');
    // The renderer needs no camera, microphone, notifications, geolocation, …
    session.defaultSession.setPermissionRequestHandler((_wc, _perm, cb) => cb(false));
    // On Windows file://host/… is another computer, which Windows would sign in to.
    session.defaultSession.webRequest.onBeforeRequest({ urls: ['file://*/*'] }, (d, cb) => cb({ cancel: !!new URL(d.url).hostname }));
    servePage(session.defaultSession, path.join(APP_ROOT, 'renderer'));
    engine.start();
    refreshMenu();
    try {
      const n = await moveStorage({ session: session.defaultSession, sessionDir: app.getPath('sessionData'), root: path.join(APP_ROOT, 'renderer'), WebContentsView, hadStorage });
      if (n != null) engine.log(`browser storage: ${n} entries carried over from file://`);
    } catch (e) { engine.log(`browser storage was not carried over: ${e.message}`); }
    starting = false;
    createWindow();
    agents.sync();
  });
  app.on('quit', () => agents.stop());   // also after app.exit() (smoke runs): removes the token file
  app.on('window-all-closed', () => {
    agents.closed();
    if (!background) { app.quit(); return; }
    agents.stop();   // an agent that needs the window starts VibeView again (second-instance)
    markCleanExit();
    quitWhenJobsEnd();
  });
  // will-quit, not before-quit: a quit that ends at a "save changes?" must leave the engine running.
  let stopped = false;
  app.on('will-quit', (e) => {
    if (stopped) return;
    e.preventDefault();   // until the engine and the programs it runs are gone
    agents.stop(); folderWatcher.stop(); xtbAbort?.abort(); updates?.cancelDownload(); markCleanExit();
    app.releaseSingleInstanceLock();   // VibeView started again right now opens normally
    engine.stop().catch(() => {}).then(() => afterQuit?.())
      .catch((err) => dialog.showErrorBox('The update was not started', `${err.message}\n\nVibeView was not changed.`))
      .finally(() => { stopped = true; app.quit(); });
  });
}
