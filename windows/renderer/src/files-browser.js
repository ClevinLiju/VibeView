// Files browser (macOS 0.6.1 FilesBrowser): the right sidebar gets an "Inspector | Files" switch. Files lists the
// folders the user added (remembered in the settings, app.settings.files.folders) as a tree of their subfolders and
// the files VibeView can open (engine files.list = MolIO FolderListing). Click a file to open it; right-click for
// Open, Open as Layer (layers.js), Show in Explorer, Remove Folder. The main process watches the folders (fs.watch,
// main/folder-watch.js) and the tree lists them again when something changes; the refresh button does the same.
//
// The inspector (inspector.js) is left as it is: its sections move into the "Inspector" pane of the switch, and
// anything appended to #inspector later moves there as well.
import { h, $, clear, segmented } from './dom.js';
import { request, api } from './api.js';
import { showContextMenu } from './app.js';

const svg = (body, size = 16) => `<svg viewBox="0 0 24 24" width="${size}" height="${size}" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round">${body}</svg>`;
const IC = {
  chevron: svg('<path d="M9 6l6 6-6 6"/>', 12),
  folder: svg('<path d="M3 7a2 2 0 0 1 2-2h4l2 2h8a2 2 0 0 1 2 2v8a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2z"/>'),
  folderFill: '<svg viewBox="0 0 24 24" width="16" height="16"><path fill="currentColor" d="M3 7a2 2 0 0 1 2-2h4l2 2h8a2 2 0 0 1 2 2v8a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2z"/></svg>',
  add: svg('<path d="M12 5v14M5 12h14"/>'),
  refresh: svg('<path d="M20 11a8 8 0 1 0-2.3 5.7"/><path d="M20 4v7h-7"/>'),
  output: svg('<path d="M6 3h8l4 4v6"/><path d="M6 3v18h6"/><circle cx="16.5" cy="17.5" r="3"/><path d="M18.7 19.7L21 22"/>'),
  input: svg('<path d="M6 3h8l4 4v14H6z"/><path d="M9 12h6M9 16h4"/>'),
  protein: svg('<path d="M4 16c2-6 4 2 6-4s4 2 6-4 3 2 4 0"/>'),
  grid: svg('<circle cx="12" cy="12" r="3"/><circle cx="12" cy="12" r="8" stroke-dasharray="2.5 2.5"/>'),
  atom: svg('<circle cx="12" cy="12" r="2"/><ellipse cx="12" cy="12" rx="9" ry="3.6"/><ellipse cx="12" cy="12" rx="9" ry="3.6" transform="rotate(60 12 12)"/><ellipse cx="12" cy="12" rx="9" ry="3.6" transform="rotate(120 12 12)"/>'),
  session: svg('<rect x="4" y="4" width="16" height="16" rx="3"/><path d="M8 9h8M8 13h8M8 17h5"/>'),
};
/** Icon per file kind (macOS FileRow.icon). */
function fileIcon(name) {
  const ext = name.split('.').pop().toLowerCase();
  if (['out', 'log', 'orcaout', 'qcout', 'xtbout', 'gukout', 'diracout', 'gamout', 'nwout'].includes(ext)) return IC.output;
  if (['gjf', 'com', 'gau', 'inp', 'in', 'qcin'].includes(ext)) return IC.input;
  if (['pdb', 'ent', 'cif', 'mmcif'].includes(ext)) return IC.protein;
  if (['cube', 'cub', 'fchk', 'fch', 'molden', 'mold', 'input', 'wfn', 'wfx'].includes(ext)) return IC.grid;
  if (ext === 'vibeview') return IC.session;
  return IC.atom;
}
const baseName = (p) => p.replace(/[\\/]+$/, '').split(/[\\/]/).pop() || p;
const samePath = (a, b) => !!a && !!b && a.replace(/[\\/]+$/, '').toLowerCase() === b.replace(/[\\/]+$/, '').toLowerCase();
const under = (p, folder) => samePath(p, folder) || p.toLowerCase().startsWith(folder.replace(/[\\/]+$/, '').toLowerCase() + '\\') || p.toLowerCase().startsWith(folder.replace(/[\\/]+$/, '').toLowerCase() + '/');

export function buildFilesBrowser(app) {
  const root = $('#inspector');
  const st = (app.settings.files ||= {});
  if (!Array.isArray(st.folders)) st.folders = [];
  st.folders = st.folders.filter((f) => typeof f === 'string' && f);
  if (st.tab !== 'files') st.tab = 'inspector';

  // ---------- Inspector | Files switch; the inspector's sections move into their own pane ----------
  const inspectorPane = h('div.rs-pane.rs-inspector');
  const filesPane = h('div.rs-pane.rs-files');
  const sw = segmented([{ value: 'inspector', label: 'Inspector' }, { value: 'files', label: 'Files', title: 'Browse folders of structures and calculation outputs' }],
    st.tab, (v) => setTab(v));
  const header = h('div.rs-switch', {}, sw);
  inspectorPane.append(...root.childNodes);
  root.append(header, inspectorPane, filesPane);
  root.classList.add('has-rs-switch');
  // Sections another module appends to #inspector later still belong to the inspector.
  new MutationObserver((muts) => {
    for (const m of muts) for (const n of m.addedNodes) if (n !== header && n !== inspectorPane && n !== filesPane && n.parentNode === root) inspectorPane.append(n);
  }).observe(root, { childList: true });

  function setTab(v) {
    st.tab = v === 'files' ? 'files' : 'inspector';
    sw.setValue(st.tab);
    inspectorPane.hidden = st.tab !== 'inspector';
    filesPane.hidden = st.tab !== 'files';
    root.scrollTop = 0;
    if (st.tab === 'files') render();
    app.emit('right-tab', st.tab);   // shell.js: status-bar molecule facts while the inspector is not showing
    app.saveSettingsSoon();
  }

  // ---------- state ----------
  const listings = new Map();     // folder path (lower case) -> {exists, entries} | 'loading'
  const expanded = new Set();     // lower-case paths of open subfolders (root folders: st.collapsed holds the closed ones)
  const collapsedRoots = new Set((Array.isArray(st.collapsed) ? st.collapsed : []).map((p) => p.toLowerCase()));
  const key = (p) => p.toLowerCase();
  const isOpen = (p, isRoot) => (isRoot ? !collapsedRoots.has(key(p)) : expanded.has(key(p)));

  async function list(folder) {
    try {
      const r = await request('files.list', { folder });
      listings.set(key(folder), { exists: r.exists, entries: r.entries || [] });
    } catch (e) {
      listings.set(key(folder), { exists: false, entries: [], error: e.message });
    }
  }
  /** Lists `folder` and every open folder below it again, then redraws. */
  async function reload(folder = null) {
    const roots = folder ? st.folders.filter((f) => under(folder, f) || under(f, folder)) : st.folders;
    const todo = [];
    const walk = (p, isRoot) => {
      if (!isOpen(p, isRoot)) return;
      todo.push(p);
      const l = listings.get(key(p));
      if (l && l !== 'loading') for (const e of l.entries) if (e.isFolder) walk(e.path, false);
    };
    for (const r of roots) walk(r, true);
    await Promise.all(todo.map(list));
    render();
  }
  function watch() { api.watchFolders?.(st.folders).catch(() => {}); }
  function save() { st.collapsed = [...collapsedRoots]; app.saveSettingsSoon(); }

  async function addFolders(paths) {
    let added = 0;
    for (const p of paths || []) {
      if (!st.folders.some((f) => samePath(f, p))) { st.folders.push(p); added++; }
      collapsedRoots.delete(key(p));
    }
    if (!added) return;
    save(); watch();
    if (st.tab !== 'files') setTab('files');
    await reload();
  }
  async function chooseFolders() {
    const r = await api.openFileDialog({ title: 'Add a folder to the Files sidebar', directory: true });
    if (r?.length) await addFolders(r);
  }
  function removeFolder(p) {
    st.folders = st.folders.filter((f) => !samePath(f, p));
    collapsedRoots.delete(key(p));
    for (const k of [...listings.keys()]) if (under(k, p)) listings.delete(k);
    save(); watch(); render();
  }
  async function toggle(p, isRoot) {
    if (isRoot) { if (collapsedRoots.has(key(p))) collapsedRoots.delete(key(p)); else collapsedRoots.add(key(p)); save(); }
    else if (expanded.has(key(p))) expanded.delete(key(p)); else expanded.add(key(p));
    if (isOpen(p, isRoot)) { listings.set(key(p), listings.get(key(p)) || 'loading'); render(); await list(p); }
    render();
  }
  async function openAsLayer(p) {
    if (!app.layers?.addFiles) return;
    await app.layers.addFiles([p]);
  }

  // ---------- view ----------
  const refreshBtn = h('button.icon-btn', { title: 'Refresh', innerHTML: IC.refresh, onclick: () => { watch(); reload(); } });
  const addBtn = h('button.icon-btn', { title: 'Add a folder…', innerHTML: IC.add, onclick: chooseFolders });
  const tree = h('div.fb-tree', { role: 'tree' });
  const empty = h('div.fb-empty', {},
    h('span.fb-empty-icon', { innerHTML: svg('<path d="M3 7a2 2 0 0 1 2-2h4l2 2h8a2 2 0 0 1 2 2v8a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2z"/><path d="M12 10.5v5M9.5 13h5"/>', 30) }),
    h('div', {}, 'Add a folder to browse its structures and calculation outputs here.'),
    h('button.btn', { onclick: chooseFolders }, 'Add Folder…'));
  filesPane.append(h('div.fb-head', {}, h('span.fb-title', {}, 'Folders'), h('span.grow'), refreshBtn, addBtn), empty, tree);

  const indent = (depth) => ({ paddingLeft: `${6 + depth * 14}px` });
  function folderRow(p, name, depth, isRoot) {
    const open = isOpen(p, isRoot);
    const row = h('div.fb-row.fb-folder' + (isRoot ? '.root' : ''), {
      role: 'treeitem', 'aria-expanded': String(open), title: p, style: indent(depth),
      onclick: () => toggle(p, isRoot),
      oncontextmenu: (e) => {
        e.preventDefault();
        showContextMenu(e.clientX, e.clientY, [
          { label: 'Show in Explorer', run: () => api.revealInExplorer(p) },
          { label: 'Refresh', run: () => reload(p) },
          ...(isRoot ? [{ sep: true }, { label: 'Remove Folder', run: () => removeFolder(p) }] : []),
        ]);
      },
    },
    h('span.fb-chev' + (open ? '.open' : ''), { innerHTML: IC.chevron }),
    h('span.fb-ico.fb-ico-folder', { innerHTML: isRoot ? IC.folderFill : IC.folder }),
    h('span.fb-name', {}, name));
    return row;
  }
  function fileRow(e, depth) {
    const current = samePath(app.active?.path, e.path);
    return h('div.fb-row.fb-file' + (current ? '.current' : ''), {
      role: 'treeitem', title: `Open ${e.name}\n${e.path}`, style: indent(depth),
      onclick: () => app.openPath(e.path),
      oncontextmenu: (ev) => {
        ev.preventDefault();
        const canLayer = !!app.active?.molecule?.atoms.length && !!app.layers?.addFiles;
        showContextMenu(ev.clientX, ev.clientY, [
          { label: 'Open', run: () => app.openPath(e.path) },
          canLayer ? { label: 'Open as Layer', run: () => openAsLayer(e.path) }
            : { el: () => h('button', { role: 'menuitem', disabled: true, title: 'Open a structure first: layers are drawn over it' }, h('span.check'), 'Open as Layer') },
          { sep: true },
          { label: 'Show in Explorer', run: () => api.revealInExplorer(e.path) },
        ]);
      },
    },
    h('span.fb-chev.blank'),
    h('span.fb-ico', { innerHTML: fileIcon(e.name) }),
    h('span.fb-name', {}, e.name));
  }
  function note(text, depth) { return h('div.fb-note', { style: { paddingLeft: `${6 + depth * 14 + 34}px` } }, text); }
  function renderFolder(p, name, depth, isRoot) {
    tree.append(folderRow(p, name, depth, isRoot));
    if (!isOpen(p, isRoot)) return;
    const l = listings.get(key(p));
    if (!l || l === 'loading') { tree.append(note('Loading…', depth + 1)); return; }
    if (!l.entries.length) { tree.append(note(l.exists ? 'No structure files' : 'Folder not found', depth + 1)); return; }
    for (const e of l.entries) {
      if (e.isFolder) renderFolder(e.path, e.name, depth + 1, false);
      else tree.append(fileRow(e, depth + 1));
    }
  }
  function render() {
    if (st.tab !== 'files') return;
    const scroll = root.scrollTop;
    clear(tree);
    empty.hidden = st.folders.length > 0;
    tree.hidden = !st.folders.length;
    refreshBtn.disabled = !st.folders.length;
    for (const f of st.folders) renderFolder(f, baseName(f), 0, true);
    root.scrollTop = scroll;
  }

  api.onFoldersChanged?.((folder) => reload(folder));
  app.on('doc', () => render());   // highlight the open file
  app.on('docs', () => render());

  app.files = { addFolders, removeFolder, chooseFolders, reload, setTab, folders: () => [...st.folders] };
  setTab(st.tab);
  if (st.folders.length) { watch(); reload(); }
}

/** Smoke test (VIBEVIEW_SMOKE_FILES): "<folder>[;<folder>…][|<subfolder name to expand>…]" shows the Files tab with
 *  these folders (and opens the named subfolders); ":tint" shows the Inspector at the Sidebar colour row, ":layer=<file>"
 *  adds a listed file as a layer through its right-click menu, ":menu=<file>" leaves that menu open. */
export async function smokeFiles(app, spec, log) {
  const [folders, ...open] = spec.split('|');
  try {
    app.files.setTab('files');
    await app.files.addFolders(folders.split(';').filter(Boolean));
    for (const name of open) {
      if (name === ':tint') {   // back to the Inspector, scrolled to the Sidebar colour row
        app.files.setTab('inspector');
        document.querySelector('#inspector .sidebar-tint-row')?.scrollIntoView({ block: 'center' });
        continue;
      }
      if (name.startsWith(':layer=') || name.startsWith(':menu=')) {   // Open as Layer / right-click menu of a file row
        const file = name.slice(name.indexOf('=') + 1);
        const fr = [...document.querySelectorAll('#inspector .fb-file')].find((r) => r.querySelector('.fb-name')?.textContent === file);
        if (!fr) { log(`files: no file ${file}`); continue; }
        const r = fr.getBoundingClientRect();
        fr.dispatchEvent(new MouseEvent('contextmenu', { bubbles: true, clientX: r.left + 40, clientY: r.top + r.height / 2 }));
        if (name.startsWith(':layer=')) {
          [...document.querySelectorAll('.ctxmenu button')].find((b) => b.textContent.includes('Open as Layer'))?.click();
          await new Promise((res) => setTimeout(res, 1500));
          log(`files: layers ${app.active?.layers?.length ?? 0}`);
        }
        continue;
      }
      const row = [...document.querySelectorAll('#inspector .fb-folder')].find((r) => r.querySelector('.fb-name')?.textContent === name);
      if (row) { row.click(); await new Promise((r) => setTimeout(r, 400)); } else log(`files: no subfolder ${name}`);
    }
    const n = document.querySelectorAll('#inspector .fb-file').length;
    log(`files: ${app.files.folders().length} folder(s), ${n} file rows; sidebar wash: ${getComputedStyle(document.querySelector('#inspector')).backgroundImage.slice(0, 160)}`);
    return { ok: n > 0, count: n };
  } catch (e) { log(`files failed: ${e.stack || e}`); return { ok: false, count: 0 }; }
}
