// Files browser (macOS 0.6.1 FilesBrowser): the right sidebar gets an "Inspector | Files" switch. Files lists the
// folders the user added (remembered in the settings, app.settings.files.folders) as a tree of their subfolders and
// the files VibeView can open (engine files.list = MolIO FolderListing). Click a file to open it; right-click for
// Open, Open as Layer (layers.js), Convert To, Show in Explorer, Remove Folder. Each file gets an icon for what it holds,
// tinted by program (macOS 705440a FileKind; .out/.log told apart by content in the engine's files.list), and Convert To
// writes XYZ, PDB, MOL, SDF, CML or a Gaussian/ORCA/Q-Chem input next to it (engine files.convert, never overwriting).
// Folders (or a file's folder) dropped on the pane are added. The main process watches the folders (fs.watch,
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
  hexagon: svg('<path d="M12 3l7.8 4.5v9L12 21l-7.8-4.5v-9z"/>'),
  stack: svg('<path d="M12 3l8 4-8 4-8-4z"/><path d="M4 12l8 4 8-4"/><path d="M4 16.5l8 4 8-4"/>'),
  code: svg('<path d="M9 7l-5 5 5 5M15 7l5 5-5 5"/>'),
  gridFill: svg('<circle cx="12" cy="12" r="3" fill="currentColor"/><circle cx="12" cy="12" r="8" stroke-dasharray="2.5 2.5"/>'),
  cube: svg('<path d="M12 3l8 4.5v9L12 21l-8-4.5v-9z"/><path d="M4 7.5l8 4.5 8-4.5M12 12v9"/>'),
  wave: svg('<path d="M3 12h3l2-6 3 12 3-9 2 3h5"/>'),
  trajectory: svg('<path d="M4 18c3-1 3-6 6-6s3 4 6 3 3-7 4-9"/><circle cx="4" cy="18" r="1.6"/><circle cx="20" cy="6" r="1.6"/>'),
  doc: svg('<path d="M6 3h8l4 4v14H6z"/><path d="M14 3v4h4"/>'),
};
// Program and family colours (macOS FileKind: Gaussian blue, ORCA orange, Q-Chem teal, xtb pink).
const TINT = { gaussian: '#4d73f2', orca: '#f08c00', qchem: '#12a3a3', xtb: '#e64980', xyz: '#1fa5c9', mol: '#36a852', cml: '#22b39a',
  pdb: '#8e5cd9', molden: '#c99a06', cube: '#6060e0', crystal: '#a0703c', md: '#12a3a3', other: null };
/** {icon, tint, name} for a listed file: by the engine's detected format, else by extension (macOS FileKind). */
export function fileKind(name, format) {
  const ext = name.split('.').pop().toLowerCase();
  if (ext === 'vibeview') return { icon: IC.session, tint: 'var(--accent)', name: 'VibeView session' };
  // MD trajectories (md.js): opened with the structure found next to them
  if (['xtc', 'trr', 'dcd', 'mdcrd'].includes(ext)) return { icon: IC.trajectory, tint: TINT.md, name: { xtc: 'GROMACS XTC trajectory', trr: 'GROMACS TRR trajectory', dcd: 'DCD trajectory', mdcrd: 'AMBER trajectory' }[ext] };
  const byExt = { xyz: 'xyz', pdb: 'pdb', ent: 'pdb', cif: 'pdb', mmcif: 'pdb', mol: 'mol', sdf: 'sdf', sd: 'sdf', mol2: 'mol2', pdbqt: 'pdbqt', cml: 'cml', gjf: 'gaussianInput', com: 'gaussianInput',
    gau: 'gaussianInput', log: 'gaussianOutput', out: 'gaussianOutput', fchk: 'formattedCheckpoint', fch: 'formattedCheckpoint', cube: 'cube', cub: 'cube',
    molden: 'molden', mold: 'molden', input: 'molden', inp: 'orcaInput', orcaout: 'orcaOutput', hess: 'orcaHessian', qcin: 'qchemInput', in: 'qchemInput',
    qcout: 'qchemOutput', xtbout: 'xtbOutput', wfn: 'aimWavefunction', wfx: 'aimWavefunction', vasp: 'poscar', poscar: 'poscar', gro: 'gro',
    pwo: 'espressoOutput', pwout: 'espressoOutput', arc: 'mopacOutput', coord: 'turbomoleData', tmol: 'turbomoleData' };
  const f = format || byExt[ext] || (/^(poscar|contcar)/i.test(name) ? 'poscar' : null);
  const cif = ext === 'cif' || ext === 'mmcif';
  switch (f) {
    case 'xyz': return { icon: IC.atom, tint: TINT.xyz, name: 'XYZ structure' };
    case 'mol': return { icon: IC.hexagon, tint: TINT.mol, name: 'MDL Molfile' };
    case 'sdf': return { icon: IC.stack, tint: TINT.mol, name: 'SD file (records)' };
    case 'mol2': return { icon: IC.hexagon, tint: TINT.mol, name: 'Tripos mol2' };
    case 'pdbqt': return { icon: IC.protein, tint: TINT.pdb, name: 'AutoDock PDBQT' };
    case 'cml': return { icon: IC.code, tint: TINT.cml, name: 'Chemical Markup Language' };
    case 'pdb': return { icon: IC.protein, tint: TINT.pdb, name: cif ? 'PDBx/mmCIF' : 'Protein Data Bank' };
    case 'gaussianInput': return { icon: IC.input, tint: TINT.gaussian, name: 'Gaussian input' };
    case 'orcaInput': return { icon: IC.input, tint: TINT.orca, name: 'ORCA input' };
    case 'qchemInput': return { icon: IC.input, tint: TINT.qchem, name: 'Q-Chem input' };
    case 'gaussianOutput': return { icon: IC.output, tint: TINT.gaussian, name: format ? 'Gaussian output' : 'Output' };
    case 'orcaOutput': return { icon: IC.output, tint: TINT.orca, name: 'ORCA output' };
    case 'qchemOutput': return { icon: IC.output, tint: TINT.qchem, name: 'Q-Chem output' };
    case 'xtbOutput': return { icon: IC.output, tint: TINT.xtb, name: 'xtb output' };
    case 'gamessOutput': case 'gamessUKOutput': case 'nwchemOutput': case 'diracOutput':
      return { icon: IC.output, tint: null, name: { gamessOutput: 'GAMESS output', gamessUKOutput: 'GAMESS-UK output', nwchemOutput: 'NWChem output', diracOutput: 'DIRAC output' }[f] };
    case 'vaspOutput': case 'espressoOutput': case 'cp2kOutput': return { icon: IC.output, tint: TINT.crystal, name: { vaspOutput: 'VASP output', espressoOutput: 'Quantum ESPRESSO output', cp2kOutput: 'CP2K output' }[f] };
    case 'psi4Output': case 'mopacOutput': case 'turbomoleOutput': return { icon: IC.output, tint: null, name: { psi4Output: 'Psi4 output', mopacOutput: 'MOPAC output', turbomoleOutput: 'Turbomole output' }[f] };
    case 'turbomoleData': return { icon: IC.atom, tint: null, name: 'Turbomole data' };
    case 'formattedCheckpoint': return { icon: IC.gridFill, tint: TINT.gaussian, name: 'Formatted checkpoint' };
    case 'molden': return { icon: IC.grid, tint: TINT.molden, name: 'Molden orbitals' };
    case 'aimWavefunction': return { icon: IC.grid, tint: null, name: 'AIM wavefunction' };
    case 'cube': return { icon: IC.cube, tint: TINT.cube, name: 'Cube grid' };
    case 'orcaHessian': return { icon: IC.wave, tint: TINT.orca, name: 'ORCA Hessian' };
    case 'poscar': return { icon: IC.cube, tint: TINT.crystal, name: 'VASP POSCAR (periodic)' };
    case 'crystalCIF': return { icon: IC.cube, tint: TINT.crystal, name: 'Crystal CIF (periodic)' };
    case 'gro': return { icon: IC.trajectory, tint: TINT.md, name: 'GROMACS structure' };
    default: return { icon: IC.doc, tint: null, name: 'File' };
  }
}
/** Formats Convert To offers when the engine does not list them (mock engine). */
const DEFAULT_TARGETS = [['xyz', 'XYZ', 'xyz'], ['pdb', 'PDB', 'pdb'], ['mol', 'MDL Molfile', 'mol'], ['sdf', 'SDF', 'sdf'], ['cml', 'CML', 'cml'], ['crystalCIF', 'Crystal CIF', 'cif'], ['poscar', 'VASP POSCAR', 'vasp'],
  ['gaussianInput', 'Gaussian Input', 'gjf'], ['orcaInput', 'ORCA Input', 'inp'], ['qchemInput', 'Q-Chem Input', 'qcin']].map(([format, name, ext]) => ({ format, name, ext }));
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
  let writable = DEFAULT_TARGETS;   // engine files.list ▸ writable
  const listings = new Map();     // folder path (lower case) -> {exists, entries} | 'loading'
  const expanded = new Set();     // lower-case paths of open subfolders (root folders: st.collapsed holds the closed ones)
  const collapsedRoots = new Set((Array.isArray(st.collapsed) ? st.collapsed : []).map((p) => p.toLowerCase()));
  const key = (p) => p.toLowerCase();
  const isOpen = (p, isRoot) => (isRoot ? !collapsedRoots.has(key(p)) : expanded.has(key(p)));
  // The added folders' listings of the last run show at once at start; the engine lists them again moments later.
  const LIST_CACHE = 'vibeview.files.listings.v1';
  let listCache = {};
  try { listCache = JSON.parse(localStorage.getItem(LIST_CACHE) || '{}') || {}; } catch { listCache = {}; }
  for (const f of st.folders) { const c = listCache[key(f)]; if (c && Array.isArray(c.entries)) listings.set(key(f), { exists: !!c.exists, entries: c.entries }); }
  const keepListing = (folder, l) => {
    const roots = new Set(st.folders.map(key));
    for (const k of Object.keys(listCache)) if (!roots.has(k)) delete listCache[k];
    if (roots.has(key(folder)) && l.entries.length <= 2000) listCache[key(folder)] = { exists: l.exists, entries: l.entries };
    try { localStorage.setItem(LIST_CACHE, JSON.stringify(listCache)); } catch { /* storage full: no cache */ }
  };

  // The engine answers requests concurrently: only the newest listing of a folder counts.
  const listSeq = new Map();
  async function list(folder) {
    const k = key(folder), my = (listSeq.get(k) || 0) + 1;
    listSeq.set(k, my);
    try {
      const r = await request('files.list', { folder });
      if (listSeq.get(k) !== my) return;
      listings.set(key(folder), { exists: r.exists, locked: r.exists && r.readable === false, entries: r.entries || [] });
      keepListing(folder, listings.get(key(folder)));
      if (Array.isArray(r.writable) && r.writable.length) writable = r.writable;
    } catch (e) {
      if (listSeq.get(k) !== my) return;
      listings.set(key(folder), { exists: false, entries: [], error: e.message });
    }
  }
  /** Lists `folder` and every open folder below it again, and draws what has changed. */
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
    // Something changes on a whole drive, or where a job writes, all the time: the same list is not drawn again (a click that falls
    // into the redraw would be lost, and so would the keyboard focus).
    const shown = () => JSON.stringify(todo.map((p) => listings.get(key(p))));
    const before = shown();
    await Promise.all(todo.map(list));
    if (shown() !== before) render();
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
    if (st.tab !== 'files') setTab('files'); else render();   // (reload draws only what changed in the folders themselves)
    await reload();
  }
  async function chooseFolders() {
    const r = await api.openFileDialog({ title: 'Add a folder to the Files sidebar', directory: true });
    if (r?.length) await addFolders(r);
  }
  function removeFolder(p) {
    st.folders = st.folders.filter((f) => !samePath(f, p));
    collapsedRoots.delete(key(p));
    for (const k of [...listings.keys()]) if (under(k, p) && !st.folders.some((f) => under(k, f))) listings.delete(k);   // (another folder may still show it)
    save(); watch(); render();
  }
  async function toggle(p, isRoot) {
    if (isRoot) { if (collapsedRoots.has(key(p))) collapsedRoots.delete(key(p)); else collapsedRoots.add(key(p)); save(); }
    else if (expanded.has(key(p))) expanded.delete(key(p)); else expanded.add(key(p));
    if (isOpen(p, isRoot)) { listings.set(key(p), listings.get(key(p)) || 'loading'); render(); await list(p); }
    render();
  }
  /** Right-click ▸ Convert To: written next to the file (engine files.convert, never overwrites). */
  async function convert(e, target) {
    try {
      const r = await request('files.convert', { path: e.path, format: target.format });
      let msg = `Converted ${e.name} to ${r.name}: ${r.frames} frame${r.frames === 1 ? '' : 's'}, ${r.atoms} atoms`;
      if (['gaussianInput', 'orcaInput', 'qchemInput'].includes(r.format)) msg += ' (method and basis as last used in Calculation Setup; check them before running)';
      app.status(msg);
      const dir = e.path.replace(/[\\/][^\\/]*$/, '');
      await reload(dir);
      return r;
    } catch (err) {
      await api.messageBox({ type: 'error', message: `Couldn\u2019t convert ${e.name}`, detail: err.message });
      return null;
    }
  }
  /** "Convert To ▸" row with a flyout of the target formats. */
  function convertMenuRow(e) {
    const own = e.format;
    const targets = writable.filter((t) => t.format !== own);
    const disabled = own === 'xtbOutput' || /\.vibeview$/i.test(e.name);
    return {
      el: (close) => {
        const sub = h('div.ctxmenu.fb-submenu', { role: 'menu', hidden: true },
          ...targets.map((t) => h('button', { role: 'menuitem', onclick: (ev) => { ev.stopPropagation(); close(); convert(e, t); } },
            h('span.check'), `${t.name.replace(/\s*\([^)]*\)$/, '')} (.${t.ext})`)));   // "Protein Data Bank (.pdb)"
        const row = h('div.fb-subhost', {},
          h('button', { role: 'menuitem', 'aria-haspopup': 'true', disabled, title: disabled ? 'xtb outputs hold no structure to convert' : 'Write this file in another format next to it' },
            h('span.check'), 'Convert To', h('span.grow'), h('span.fb-subarrow', {}, '\u203a')), sub);
        let leaving = null;
        const show = () => {
          clearTimeout(leaving);
          if (disabled || !sub.hidden) return;
          sub.hidden = false;
          const r = row.getBoundingClientRect(), m = sub.getBoundingClientRect(), menuBox = row.closest('.ctxmenu').getBoundingClientRect();
          // Beside the menu: to its right, or to its left when the window has no room there. The place is given from the
          // row (position: absolute): the menu's glass makes position: fixed count from the menu, not from the window.
          const right = menuBox.right + 2, left = menuBox.left - m.width - 2;
          const x = right + m.width <= window.innerWidth - 4 || left < 4 && window.innerWidth - menuBox.right >= menuBox.left ? right : left;
          const y = Math.max(4, Math.min(r.top - 5, window.innerHeight - m.height - 4));
          sub.style.left = `${x - r.left}px`; sub.style.top = `${y - r.top}px`;
        };
        row.addEventListener('mouseenter', show);
        // Not at once: on its way to the list the pointer crosses the edge of the menu.
        row.addEventListener('mouseleave', () => { clearTimeout(leaving); leaving = setTimeout(() => { sub.hidden = true; }, 250); });
        row.firstChild.addEventListener('click', (ev) => { ev.stopPropagation(); show(); });
        return row;
      },
    };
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
    h('div', {}, 'Add a folder, or drop one here, to browse its structures and calculation outputs.'),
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
    const kind = fileKind(e.name, e.format);
    return h('div.fb-row.fb-file' + (current ? '.current' : ''), {
      role: 'treeitem', title: `${kind.name}: ${e.name}\n${e.path}`, style: indent(depth),
      onclick: () => app.openPath(e.path),
      oncontextmenu: (ev) => {
        ev.preventDefault();
        const canLayer = !!app.active?.molecule?.atoms.length && !!app.layers?.addFiles;
        showContextMenu(ev.clientX, ev.clientY, [
          { label: 'Open', run: () => app.openPath(e.path) },
          canLayer ? { label: 'Open as Layer', run: () => openAsLayer(e.path) }
            : { el: () => h('button', { role: 'menuitem', disabled: true, title: 'Open a structure first: layers are drawn over it' }, h('span.check'), 'Open as Layer') },
          convertMenuRow(e),
          { sep: true },
          { label: 'Show in Explorer', run: () => api.revealInExplorer(e.path) },
        ]);
      },
    },
    h('span.fb-chev.blank'),
    h('span.fb-ico', { innerHTML: kind.icon, style: kind.tint ? { color: kind.tint } : {} }),
    h('span.fb-name', {}, e.name));
  }
  function note(text, depth) { return h('div.fb-note', { style: { paddingLeft: `${6 + depth * 14 + 34}px` } }, text); }
  function renderFolder(p, name, depth, isRoot) {
    tree.append(folderRow(p, name, depth, isRoot));
    if (!isOpen(p, isRoot)) return;
    const l = listings.get(key(p));
    if (!l || l === 'loading') { tree.append(note('Loading…', depth + 1)); return; }
    if (!l.entries.length) { tree.append(note(l.locked ? 'You don’t have permission to open this folder' : l.exists ? 'No structure files' : 'Folder not found', depth + 1)); return; }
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

  // Drop folders on the pane to add them; a dropped file adds the folder it is in (macOS 412ed36 FilesBrowserView.onDrop).
  const hasFiles = (ev) => [...(ev.dataTransfer?.types || [])].includes('Files');
  filesPane.addEventListener('dragover', (ev) => { if (hasFiles(ev) && !ev.shiftKey) { ev.preventDefault(); filesPane.classList.add('fb-drop'); } });
  filesPane.addEventListener('dragleave', (ev) => { if (!filesPane.contains(ev.relatedTarget)) filesPane.classList.remove('fb-drop'); });
  filesPane.addEventListener('drop', async (ev) => {
    filesPane.classList.remove('fb-drop');
    if (ev.vibeviewLayerDrop || !hasFiles(ev)) return;
    ev.preventDefault(); ev.vibeviewFilesDrop = true;   // shell.js / drop-router.js leave it alone
    const paths = [...(ev.dataTransfer.files || [])].map((f) => api.pathForFile(f)).filter(Boolean);
    let kinds = [];
    try { kinds = await api.pathKinds(paths); } catch { kinds = []; }
    const folders = paths.map((pp, i) => (kinds[i] === 'folder' ? pp : pp.replace(/[\\/][^\\/]*$/, '').replace(/^[A-Za-z]:$/, '$&\\')))   // ("E:" alone is the current folder of that drive)
      .filter(Boolean);
    if (folders.length) await addFolders([...new Set(folders)]);
  });

  api.onFoldersChanged?.((folder) => reload(folder));
  app.on('doc', () => render());   // highlight the open file
  app.on('docs', () => render());

  app.files = { addFolders, removeFolder, chooseFolders, reload, setTab, folders: () => [...st.folders] };
  setTab(st.tab);
  if (st.folders.length) { watch(); reload(); }
}

/** Smoke test (VIBEVIEW_SMOKE_FILES): "<folder>[;<folder>…][|<subfolder name to expand>…]" shows the Files tab with
 *  these folders (and opens the named subfolders); ":tint" shows the Inspector at the Sidebar colour row, ":layer=<file>"
 *  adds a listed file as a layer through its right-click menu, ":menu=<file>" leaves that menu open, ":convert=<file>>fmt"
 *  converts it through Convert To (fmt = engine format, e.g. sdf), ":submenu=<file>" leaves the Convert To flyout open. */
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
      if (name.startsWith(':layer=') || name.startsWith(':menu=') || name.startsWith(':convert=') || name.startsWith(':submenu=')) {   // Open as Layer / right-click menu of a file row
        const [file, fmt] = name.slice(name.indexOf('=') + 1).split('>');
        const fr = [...document.querySelectorAll('#inspector .fb-file')].find((r) => r.querySelector('.fb-name')?.textContent === file);
        if (!fr) { log(`files: no file ${file}`); continue; }
        const r = fr.getBoundingClientRect();
        fr.dispatchEvent(new MouseEvent('contextmenu', { bubbles: true, clientX: r.left + 40, clientY: r.top + r.height / 2 }));
        if (name.startsWith(':convert=') || name.startsWith(':submenu=')) {
          const host = document.querySelector('.ctxmenu .fb-subhost');
          host?.dispatchEvent(new MouseEvent('mouseenter'));
          if (name.startsWith(':convert=')) {
            const items = [...document.querySelectorAll('.ctxmenu .fb-submenu button')];
            const b = items.find((x) => x.textContent.includes(`(.${fmt})`)) || items.find((x) => x.textContent.toLowerCase().includes(fmt));
            if (!b) log(`files: no Convert To target ${fmt}`); else { b.click(); await new Promise((res) => setTimeout(res, 1500)); }
            log(`files: converted ${file} → ${fmt}`);
          } else {
            const m = document.querySelector('.ctxmenu').getBoundingClientRect(), s = host.querySelector('.fb-submenu').getBoundingClientRect(), row = host.getBoundingClientRect();
            const beside = Math.min(Math.abs(s.left - m.right), Math.abs(m.left - s.right)) < 4, level = s.top <= row.top && s.bottom >= row.bottom;
            const inside = s.left >= 0 && s.top >= 0 && s.right <= window.innerWidth && s.bottom <= window.innerHeight;
            log(`files: Convert To targets ${host.querySelectorAll('.fb-submenu button').length}, ${s.left < m.left ? 'left' : 'right'} of the menu; beside it ${beside}, level with its row ${level}, inside the window ${inside}`);
          }
        }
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
