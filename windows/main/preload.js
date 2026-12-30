'use strict';
// Narrow bridge between the sandboxed renderer and the main process.
const { contextBridge, ipcRenderer, webUtils } = require('electron');

let tokenCounter = 1;

function on(channel, fn) {
  const h = (_e, ...args) => fn(...args);
  ipcRenderer.on(channel, h);
  return () => ipcRenderer.removeListener(channel, h);
}

contextBridge.exposeInMainWorld('vibeview', {
  /** Engine request. Resolves with the envelope {ok, result} or {ok: false, error: {code, message}}.
   *  (An Error rejected across contextBridge loses its custom properties such as `code`, so the
   *  renderer's api.js turns the envelope into an Error itself.) */
  request(method, params, opts) {
    if (typeof method !== 'string') return Promise.resolve({ ok: false, error: { code: 'bad_request', message: 'method must be a string' } });
    const token = opts && opts.cancellable ? tokenCounter++ : null;
    const p = ipcRenderer.invoke('engine:request', method, params || {}, token);
    if (token != null && typeof opts.onToken === 'function') opts.onToken(token);
    return p;
  },
  cancel: (token) => ipcRenderer.invoke('engine:cancel', token),
  engineStatus: () => ipcRenderer.invoke('engine:status'),
  onEvent: (fn) => on('engine-event', fn),
  /** `request.progress` of a cancellable request, by its renderer token: fn(token, fraction). */
  onProgress: (fn) => on('engine-progress', fn),
  onEngineStatus: (fn) => on('engine-status', fn),
  onEngineRestarted: (fn) => on('engine-restarted', fn),
  onMenu: (fn) => on('menu', fn),
  onOpenFile: (fn) => on('open-file', fn),
  onSmokeTest: (fn) => on('smoke-test', fn),
  openFileDialog: (opts) => ipcRenderer.invoke('dialog:open', opts),
  saveFileDialog: (opts) => ipcRenderer.invoke('dialog:save', opts),   // native Windows dialog (fallback, Settings ▸ General)
  // In-app Save dialog (save-dialog.js): read-only listings, New Folder, and the chosen path onto the write allowlist.
  savePlaces: () => ipcRenderer.invoke('savefs:places'),
  listFolder: (dir) => ipcRenderer.invoke('savefs:list', dir),
  makeFolder: (parent, name) => ipcRenderer.invoke('savefs:mkdir', parent, name),
  chooseSavePath: (p) => ipcRenderer.invoke('savefs:choose', p),
  messageBox: (opts) => ipcRenderer.invoke('dialog:message', opts),
  recentFiles: () => ipcRenderer.invoke('recent:list'),
  addRecentFile: (p) => ipcRenderer.invoke('recent:add', p),
  writeFileBase64: (p, b64) => ipcRenderer.invoke('file:writeBase64', p, b64),
  writeTextFile: (p, text) => ipcRenderer.invoke('file:writeText', p, text),
  revealInExplorer: (p) => ipcRenderer.invoke('shell:reveal', p),
  watchFolders: (list) => ipcRenderer.invoke('folders:watch', list),   // Files browser (files-browser.js)
  onFoldersChanged: (fn) => on('folders-changed', fn),
  openPath: (p) => ipcRenderer.invoke('shell:openPath', p),
  openLogsFolder: () => ipcRenderer.invoke('shell:openLogs'),
  openTextFile: (p) => ipcRenderer.invoke('shell:openTextFile', p),
  xtbStatus: () => ipcRenderer.invoke('xtb:status'),
  setProgress: (f) => ipcRenderer.invoke('window:progress', f),
  notifyUser: (title, body) => ipcRenderer.invoke('window:notify', title, body),
  installXtb: () => ipcRenderer.invoke('xtb:install'),
  cancelXtbInstall: () => ipcRenderer.invoke('xtb:cancel'),   // installXtb() then resolves with {ok: false, cancelled: true}
  uninstallXtb: () => ipcRenderer.invoke('xtb:uninstall'),
  onXtbInstallProgress: (fn) => on('xtb-install-progress', fn),
  onUpdateProgress: (fn) => on('update-progress', fn),   // download of an update: {version, received, total}, null at its end
  cancelUpdate: () => ipcRenderer.invoke('update:cancel'),
  /** Pictures in File Explorer: on/off, null when they are not installed. With a boolean: switches them. */
  explorerPictures: (on) => ipcRenderer.invoke('explorer:pictures', on),
  loadSettings: () => ipcRenderer.invoke('settings:load'),
  saveSettings: (s) => ipcRenderer.invoke('settings:save', s),
  setTitle: (t) => ipcRenderer.invoke('window:setTitle', t),
  /** Closes the window and quits; resolves false when the user chose to stay because calculations are running. */
  closeWindow: () => ipcRenderer.invoke('window:close'),
  // Title bar (titlebar.js): native submenus popped up from its text buttons; theme → caption buttons, acrylic tint.
  menuNames: () => ipcRenderer.invoke('menu:names'),
  popupMenu: (name, x, y) => ipcRenderer.invoke('menu:popup', name, x, y),
  setWindowTheme: (t) => ipcRenderer.invoke('window:theme', t),
  onWindowFilled: (fn) => on('window-filled', fn),   // maximized or full screen: no glass (titlebar.js)
  appInfo: () => ipcRenderer.invoke('app:info'),
  restoreInfo: () => ipcRenderer.invoke('restore:info'),   // window-restore.js
  restoreClear: () => ipcRenderer.invoke('restore:clear'),
  crashCheck: () => ipcRenderer.invoke('crash:check'),   // main/crash-report.js: offer to report the last run's crash
  reportProblem: () => ipcRenderer.invoke('crash:reportProblem'),   // Help ▸ Report a Problem…
  convertCom: (list) => ipcRenderer.invoke('file:convertCom', list),   // main/com-convert.js
  pathKinds: (list) => ipcRenderer.invoke('fs:kinds', list),   // drop-router.js: 'folder' | 'file' | 'missing'
  fileSize: (p) => ipcRenderer.invoke('fs:size', p),   // opening.js: big files open with the "Opening …" card
  pathForFile: (file) => { try { return webUtils.getPathForFile(file); } catch { return null; } },
  shellReady: () => ipcRenderer.send('renderer:shell-ready'),   // the window chrome is painted: show the window
  ready: () => ipcRenderer.send('renderer:ready'),
  clipboardWrite: (d) => ipcRenderer.invoke('clipboard:write', d),   // clipboard.js (fragments)
  clipboardWriteImage: (pngB64) => ipcRenderer.invoke('clipboard:writeImage', pngB64),   // api.js copyImage
  clipboardRead: () => ipcRenderer.invoke('clipboard:read'),
  editRole: (role) => ipcRenderer.invoke('edit:role', role),
  smokeDone: (r) => ipcRenderer.invoke('smoke:done', r),
  smokeKey: (key) => ipcRenderer.invoke('smoke:key', key),
  smokeLog: (line) => ipcRenderer.send('smoke:log', String(line)),
  smokeWriteFile: (name, b64) => ipcRenderer.invoke('smoke:writeFile', name, b64),
  // AI agents (main/agent-server.js, renderer/src/agent.js)
  onAgentRequest: (fn) => on('agent-request', fn),
  agentReply: (reqId, payload) => ipcRenderer.invoke('agent:reply', reqId, payload),
  agentInfo: () => ipcRenderer.invoke('agent:info'),
  agentConfigure: (s) => ipcRenderer.invoke('agent:configure', s),
  onAgentStatus: (fn) => on('agent-status', fn),
  onAgentCancel: (fn) => on('agent-cancel', fn),   // fn(reqId)
  agentNote: (reqId, note) => ipcRenderer.send('agent:note', reqId, note),   // what a running request is doing
  agentStopCommands: () => ipcRenderer.invoke('agent:stopCommands'),
});
