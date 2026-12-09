// In-app Save dialog (macOS save sheet look): a name field with the extension, a format popup when there is a choice,
// and a compact folder browser (places, breadcrumb, folder list with files of other types greyed, New Folder).
// Every save in the app goes through saveFileDialog(opts) with the options of Electron's showSaveDialog
// ({title, defaultPath, filters, kind?}); it resolves with the chosen absolute path or null. The main process lists
// folders read-only (savefs:*) and puts the chosen path on its write allowlist (savefs:choose), as the native dialog
// did. Settings ▸ General ▸ "Use Windows file dialogs for saving" (app.settings.nativeSaveDialogs) and any failure
// fall back to the native dialog. The last folder is remembered per kind (the first filter's extension, or opts.kind).
import { h, clear } from './dom.js';
import { api } from './api.js';

let appRef = null;
let current = null;   // the open dialog's handle (one at a time)

/** Called once at start (main.js) so the dialog can read and remember settings and the active document's folder. */
export function installSaveDialog(app) { appRef = app; }

const SEP = '\\';
const isAbs = (p) => /^[a-zA-Z]:[\\/]/.test(p) || /^[\\/]{2}[^\\/?.]/.test(p);
const normSlashes = (p) => String(p).replace(/\//g, SEP);
const lower = (p) => normSlashes(p).replace(/[\\]+$/, '').toLowerCase();
const samePath = (a, b) => !!a && !!b && lower(a) === lower(b);
const join = (dir, name) => (dir.endsWith(SEP) ? dir : dir + SEP) + name;
const dirname = (p) => { const s = normSlashes(p).replace(/[\\]+$/, ''); const i = s.lastIndexOf(SEP); if (i < 0) return ''; const d = s.slice(0, i); return /^[a-zA-Z]:$/.test(d) ? d + SEP : d; };
const basename = (p) => normSlashes(p).replace(/[\\]+$/, '').split(SEP).pop() || p;
const extOf = (n) => { const m = /\.([^.\\/]+)$/.exec(n); return m ? m[1].toLowerCase() : ''; };
const stemOf = (n) => n.replace(/\.[^.\\/]+$/, '');

const ICON = {
  folder: '<svg viewBox="0 0 20 16"><path d="M1.5 3.2c0-.9.7-1.7 1.7-1.7h4.2l1.8 1.8h7.6c.9 0 1.7.8 1.7 1.7v8.3c0 .9-.8 1.7-1.7 1.7H3.2c-1 0-1.7-.8-1.7-1.7z"/></svg>',
  file: '<svg viewBox="0 0 16 20"><path d="M2.5 1.5h7.2l4 4v12.2c0 .5-.4.8-.8.8H2.5c-.4 0-.8-.3-.8-.8V2.3c0-.5.4-.8.8-.8z"/><path d="M9.5 1.5v4.2h4.2"/></svg>',
  home: '<svg viewBox="0 0 20 20"><path d="M3 9.5L10 3l7 6.5M5 8v9h4v-5h2v5h4V8"/></svg>',
  desktop: '<svg viewBox="0 0 20 20"><rect x="2.5" y="3.5" width="15" height="10" rx="1.5"/><path d="M7 17h6M10 13.5V17"/></svg>',
  documents: '<svg viewBox="0 0 20 20"><path d="M5 2.5h7l3.5 3.5v11.5H5z"/><path d="M8 9.5h5M8 12.5h5M8 15h3"/></svg>',
  downloads: '<svg viewBox="0 0 20 20"><circle cx="10" cy="10" r="7.5"/><path d="M10 5.5v8M6.8 10.5L10 13.7l3.2-3.2"/></svg>',
  drive: '<svg viewBox="0 0 20 20"><rect x="2.5" y="6" width="15" height="8" rx="2"/><circle cx="14" cy="10" r="0.9"/></svg>',
  clock: '<svg viewBox="0 0 20 20"><circle cx="10" cy="10" r="7.5"/><path d="M10 5.5V10l3 2"/></svg>',
  doc: '<svg viewBox="0 0 20 20"><path d="M3 6a1.5 1.5 0 0 1 1.5-1.5h3.5l1.8 1.8h5.7A1.5 1.5 0 0 1 17 7.8v7.7a1.5 1.5 0 0 1-1.5 1.5h-11A1.5 1.5 0 0 1 3 15.5z"/><path d="M8 11.5h4"/></svg>',
  back: '<svg viewBox="0 0 20 20"><path d="M12.5 4.5L7 10l5.5 5.5"/></svg>',
  fwd: '<svg viewBox="0 0 20 20"><path d="M7.5 4.5L13 10l-5.5 5.5"/></svg>',
  up: '<svg viewBox="0 0 20 20"><path d="M4.5 12.5L10 7l5.5 5.5"/></svg>',
  newFolder: '<svg viewBox="0 0 20 20"><path d="M2 5.5a1.5 1.5 0 0 1 1.5-1.5h3.7l1.6 1.6h7.7A1.5 1.5 0 0 1 18 7.1v8.4a1.5 1.5 0 0 1-1.5 1.5h-13A1.5 1.5 0 0 1 2 15.5z"/><path d="M10 9v5M7.5 11.5h5"/></svg>',
  chev: '<svg viewBox="0 0 10 10"><path d="M3.5 2l3 3-3 3"/></svg>',
};
const icon = (name, cls = '') => h('span.sd-ico' + (cls ? '.' + cls : ''), { innerHTML: ICON[name], 'aria-hidden': 'true' });

const fmtSize = (n) => (n < 1024 ? `${n} bytes` : n < 1024 ** 2 ? `${(n / 1024).toFixed(n < 10240 ? 1 : 0)} KB` : n < 1024 ** 3 ? `${(n / 1024 ** 2).toFixed(1)} MB` : `${(n / 1024 ** 3).toFixed(1)} GB`);
function fmtDate(ms) {
  if (!ms) return '';
  const d = new Date(ms); const now = new Date();
  const time = d.toLocaleTimeString('en-GB', { hour: '2-digit', minute: '2-digit' });
  if (d.toDateString() === now.toDateString()) return `Today ${time}`;
  const y = new Date(now); y.setDate(now.getDate() - 1);
  if (d.toDateString() === y.toDateString()) return `Yesterday ${time}`;
  return `${d.toLocaleDateString('en-GB', { day: 'numeric', month: 'short', year: 'numeric' })} ${time}`;
}

// ---------- settings ----------
const settings = () => appRef?.settings || {};
const useNative = () => settings().nativeSaveDialogs === true;
function rememberFolder(kind, dir) {
  const s = appRef?.settings; if (!s) return;
  s.saveFolders = { ...(s.saveFolders || {}), [kind]: dir, _last: dir };
  s.recentSaveFolders = [dir, ...(s.recentSaveFolders || []).filter((d) => !samePath(d, dir))].slice(0, 6);
  appRef.saveSettingsSoon?.();
}

/** The dialog's options → the filters to offer: [{name, extensions}], with `all` for '*'. */
function formatsOf(filters) {
  const list = (Array.isArray(filters) ? filters : []).map((f) => ({
    name: String(f.name || ''), extensions: (f.extensions || []).map((e) => String(e).toLowerCase().replace(/^\./, '')),
  })).filter((f) => f.extensions.length);
  return list.map((f) => ({ ...f, all: f.extensions.includes('*') }));
}

/** Save dialog: resolves with the chosen absolute path or null. Falls back to the native dialog when asked to or on failure. */
export async function saveFileDialog(opts = {}) {
  if (useNative() || !api.listFolder) return api.saveFileDialog(opts);
  if (current) { current.focus(); return null; }   // one at a time (e.g. Ctrl+S pressed while it is open)
  try {
    return await openSaveDialog(opts);
  } catch (e) {
    console.error('in-app save dialog failed, using the Windows dialog', e);
    current?.dispose();
    return api.saveFileDialog(opts);
  }
}

async function openSaveDialog(opts) {
  const formats = formatsOf(opts.filters);
  const real = formats.filter((f) => !f.all);
  const kind = String(opts.kind || real[0]?.extensions[0] || 'file');
  const places = await api.savePlaces();
  const doc = appRef?.active?.path || null;

  // Start folder and name: an absolute defaultPath wins, then the last folder for this kind, then the last one used,
  // then the active document's folder, then Documents.
  const def = opts.defaultPath ? normSlashes(opts.defaultPath) : '';
  let name = def ? basename(def) : (real[0] ? `untitled.${real[0].extensions[0]}` : 'untitled');
  const saved = settings().saveFolders || {};
  const candidates = [def && isAbs(def) ? dirname(def) : null, saved[kind], saved._last, doc ? dirname(doc) : null, places.documents, places.home];
  const kinds = await api.pathKinds(candidates.filter(Boolean));
  let startDir = candidates.filter(Boolean).find((_c, i) => kinds[i] === 'folder') || places.home;

  let fmtIndex = Math.max(0, formats.findIndex((f) => !f.all && f.extensions.includes(extOf(name))));
  return new Promise((resolve) => {
    let dir = startDir; let listing = []; let seq = 0;
    const history = []; let future = [];
    let sort = { key: 'name', dir: 1 };
    let selected = null;   // name of the highlighted row
    let sheet = null;      // the overwrite / new folder sheet while it is open
    let done = false;

    // ----- controls -----
    const nameIn = h('input.sd-name', { type: 'text', value: name, spellcheck: false, 'aria-label': 'File name',
      title: 'File name, or a full path (C:\\folder\\name.ext); a folder path opens that folder' });
    const fmtSel = formats.length > 1 ? h('select.sd-format', { 'aria-label': 'Format' },
      ...formats.map((f, i) => h('option', { value: i, selected: i === fmtIndex }, f.all ? 'All files' : `${f.name} (${f.extensions.map((e) => '.' + e).join(', ')})`))) : null;
    const backBtn = h('button.sd-nav', { title: 'Back (Alt+Left)', innerHTML: ICON.back, onclick: () => goBack() });
    const fwdBtn = h('button.sd-nav', { title: 'Forward (Alt+Right)', innerHTML: ICON.fwd, onclick: () => goForward() });
    const upBtn = h('button.sd-nav', { title: 'Enclosing folder (Alt+Up)', innerHTML: ICON.up, onclick: () => goUp() });
    const crumbs = h('div.sd-crumbs');
    const newBtn = h('button.btn.small.sd-new', { title: 'New Folder (Ctrl+Shift+N)', onclick: () => newFolder() }, icon('newFolder'), 'New Folder');
    const side = h('nav.sd-side');
    const listHead = h('div.sd-head');
    const list = h('div.sd-list', { tabindex: 0, role: 'listbox', 'aria-label': 'Folder contents' });
    const note = h('span.sd-note');
    const saveBtn = h('button.btn.primary', { onclick: () => submit() }, 'Save');
    const cancelBtn = h('button.btn', { onclick: () => finish(null) }, 'Cancel');
    const nativeBtn = h('button.link.sd-native', { title: 'Choose the place with the standard Windows Save dialog instead', onclick: async () => {
      const o = { ...opts, defaultPath: join(dir, nameIn.value.trim() || name) };
      finish(undefined);   // closes without resolving
      resolve(await api.saveFileDialog(o));
    } }, 'Windows Dialog…');

    const title = opts.title || 'Save As';
    const dialog = h('div.modal.save-dialog', { role: 'dialog', 'aria-label': title },
      h('div.modal-head', {}, h('h2', {}, title)),
      h('div.sd-top', {},
        h('label.sd-label', {}, 'Save As:'), nameIn,
        fmtSel ? h('label.sd-label', {}, 'Format:') : null, fmtSel),
      h('div.sd-bar', {}, backBtn, fwdBtn, upBtn, crumbs, newBtn),
      h('div.sd-browser', {}, side, h('div.sd-main', {}, listHead, list)),
      h('div.modal-foot', {}, nativeBtn, note, cancelBtn, saveBtn));
    const backdrop = h('div.modal-backdrop.save-backdrop', {}, dialog);
    backdrop.addEventListener('mousedown', (e) => { if (e.target === backdrop) e.preventDefault(); });   // a sheet: clicks outside do nothing

    const currentFormat = () => formats[fmtIndex] || null;
    const accepts = (fname) => {
      const f = currentFormat();
      if (!f || f.all) return true;
      return f.extensions.includes(extOf(fname));
    };
    const setNote = (text, kindCls = '') => { note.textContent = text || ''; note.className = 'sd-note' + (kindCls ? ' ' + kindCls : ''); };

    // ----- sidebar -----
    function renderSide() {
      clear(side);
      const item = (label, path, ico, tip) => h('button.sd-place' + (samePath(path, dir) ? '.on' : ''), { title: tip || path, onclick: () => navigate(path) }, icon(ico), h('span', {}, label));
      const sect = (label, items) => (items.length ? [h('div.sd-sect', {}, label), ...items] : []);
      const fav = [];
      if (places.home) fav.push(item('Home', places.home, 'home', 'Your user folder'));
      if (places.desktop) fav.push(item('Desktop', places.desktop, 'desktop'));
      if (places.documents) fav.push(item('Documents', places.documents, 'documents'));
      if (places.downloads) fav.push(item('Downloads', places.downloads, 'downloads'));
      const known = [places.home, places.desktop, places.documents, places.downloads].filter(Boolean);
      const here = doc && !known.some((k) => samePath(k, dirname(doc))) ? [item(basename(dirname(doc)), dirname(doc), 'doc', `Folder of ${basename(doc)}`)] : [];
      const recent = (settings().recentSaveFolders || []).filter((d) => !known.some((k) => samePath(k, d)) && !(doc && samePath(d, dirname(doc)))).slice(0, 5)
        .map((d) => item(basename(d) || d, d, 'clock'));
      const drives = (places.drives || []).map((d) => item(d.replace(/\\$/, ''), d, 'drive', `Drive ${d}`));
      side.append(...sect('Favourites', fav), ...sect('This Document', here), ...sect('Recent', recent), ...sect('Drives', drives));
    }

    // ----- breadcrumb: from Home when inside it (shown as "Home", not the user name), else from the drive -----
    function renderCrumbs() {
      clear(crumbs);
      const parts = []; let rest = dir;
      const home = places.home;
      if (home && (samePath(dir, home) || lower(dir).startsWith(lower(home) + SEP))) {
        parts.push({ label: 'Home', path: home, ico: 'home' });
        rest = dir.slice(home.replace(/[\\]+$/, '').length);
        let acc = home.replace(/[\\]+$/, '');
        for (const c of rest.split(SEP).filter(Boolean)) { acc += SEP + c; parts.push({ label: c, path: acc }); }
      } else {
        const m = /^([a-zA-Z]:)\\?(.*)$/.exec(dir) || /^(\\\\[^\\]+\\[^\\]+)\\?(.*)$/.exec(dir);
        const root = m ? m[1] : dir; let acc = root;
        parts.push({ label: root, path: /^[a-zA-Z]:$/.test(root) ? root + SEP : root, ico: 'drive' });
        for (const c of (m ? m[2] : '').split(SEP).filter(Boolean)) { acc += SEP + c; parts.push({ label: c, path: acc }); }
      }
      parts.forEach((p, i) => {
        if (i) crumbs.append(icon('chev', 'sd-sep'));
        crumbs.append(h('button.sd-crumb' + (i === parts.length - 1 ? '.on' : ''), { title: p.path, onclick: () => navigate(p.path) }, p.ico ? icon(p.ico) : null, h('span', {}, p.label)));
      });
      requestAnimationFrame(() => { crumbs.scrollLeft = crumbs.scrollWidth; });
      backBtn.disabled = !history.length; fwdBtn.disabled = !future.length; upBtn.disabled = !dirname(dir) || samePath(dirname(dir), dir);
    }

    // ----- folder list -----
    function renderHead() {
      clear(listHead);
      const col = (key, label, cls) => h('button.sd-col.' + cls + (sort.key === key ? '.on' : ''), {
        onclick: () => { sort = { key, dir: sort.key === key ? -sort.dir : (key === 'name' ? 1 : -1) }; renderHead(); renderList(); },
      }, label, sort.key === key ? h('span.sd-arrow', {}, sort.dir > 0 ? '▲' : '▼') : null);
      listHead.append(col('name', 'Name', 'c-name'), col('mtime', 'Date Modified', 'c-date'), col('size', 'Size', 'c-size'));
    }
    const rows = () => [...list.querySelectorAll('.sd-row:not(.off)')];
    function renderList() {
      clear(list);
      const sorted = [...listing].sort((a, b) => {
        if (a.dir !== b.dir) return a.dir ? -1 : 1;
        const v = sort.key === 'name' ? a.name.localeCompare(b.name, undefined, { numeric: true, sensitivity: 'base' }) : (a[sort.key] - b[sort.key]) || a.name.localeCompare(b.name);
        return v * sort.dir;
      });
      if (!sorted.length) { list.append(h('div.sd-empty', {}, 'This folder is empty')); return; }
      for (const e of sorted) {
        const off = !e.dir && !accepts(e.name);
        const row = h('div.sd-row' + (e.dir ? '.dir' : '.file') + (off ? '.off' : '') + (e.name === selected ? '.on' : ''), {
          role: 'option', title: off ? `${e.name} (another file type)` : e.name, dataset: { name: e.name },
          onclick: () => { if (off) return; select(e.name); if (!e.dir) { nameIn.value = e.name; syncFormatToName(); } },
          ondblclick: () => { if (off) return; if (e.dir) navigate(join(dir, e.name)); else { nameIn.value = e.name; submit(); } },
        }, h('span.c-name', {}, icon(e.dir ? 'folder' : 'file', e.dir ? 'fold' : 'doc'), h('span.sd-fname', {}, e.name)),
        h('span.c-date', {}, fmtDate(e.mtime)), h('span.c-size', {}, e.dir ? '—' : fmtSize(e.size)));
        list.append(row);
      }
    }
    function select(n, scroll = false) {
      selected = n;
      for (const r of list.querySelectorAll('.sd-row')) r.classList.toggle('on', r.dataset.name === n);
      if (scroll) list.querySelector('.sd-row.on')?.scrollIntoView({ block: 'nearest' });
    }

    async function navigate(target, { push = true, select: sel = null } = {}) {
      const to = normSlashes(target);
      const my = ++seq;
      list.classList.add('loading');
      try {
        const r = await api.listFolder(to);
        if (my !== seq) return;
        if (push && !samePath(r.path, dir)) { history.push(dir); future = []; }
        dir = r.path; listing = r.entries || []; selected = sel;
        setNote('');
      } catch (e) {
        if (my !== seq) return;
        setNote(`Can’t open ${basename(to) || to}: ${/EPERM|EACCES/.test(e.message) ? 'access denied' : /ENOENT/.test(e.message) ? 'not found' : 'unavailable'}`, 'err');
        return false;
      } finally { if (my === seq) list.classList.remove('loading'); }
      renderSide(); renderCrumbs(); renderList();
      if (sel) select(sel, true);
      return true;
    }
    const goBack = () => { if (!history.length) return; future.push(dir); navigate(history.pop(), { push: false }); };
    const goForward = () => { if (!future.length) return; history.push(dir); navigate(future.pop(), { push: false }); };
    const goUp = () => { const p = dirname(dir); if (p && !samePath(p, dir)) navigate(p, { select: basename(dir) }); };

    // ----- name ↔ format -----
    function syncFormatToName() {
      if (!fmtSel) return;
      const e = extOf(nameIn.value.trim());
      const f = currentFormat();
      if (!e || (f && (f.all || f.extensions.includes(e)))) return;
      const i = formats.findIndex((x) => !x.all && x.extensions.includes(e));
      if (i >= 0) { fmtIndex = i; fmtSel.value = String(i); renderList(); }
    }
    fmtSel?.addEventListener('change', () => {
      fmtIndex = Number(fmtSel.value);
      const f = currentFormat();
      const n = nameIn.value.trim();
      if (f && !f.all && n && !f.extensions.includes(extOf(n))) {
        const isKnown = formats.some((x) => !x.all && x.extensions.includes(extOf(n)));
        nameIn.value = (isKnown ? stemOf(n) : n) + '.' + f.extensions[0];
      }
      renderList();
    });
    nameIn.addEventListener('input', () => setNote(''));
    nameIn.addEventListener('change', syncFormatToName);

    // ----- sheets (overwrite question, new folder name): inside the dialog, dropping from its top edge -----
    function openSheet(content, buttons, { onKey, focus } = {}) {
      closeSheet();
      const el = h('div.sd-sheet', { role: 'alertdialog' }, content, h('div.sd-sheet-btns', {}, ...buttons));
      const shade = h('div.sd-shade', {}, el);
      dialog.append(shade);
      sheet = { el: shade, onKey };
      setTimeout(() => (focus || el.querySelector('input') || el.querySelector('.btn.primary'))?.focus(), 0);
      return sheet;
    }
    function closeSheet() { if (sheet) { sheet.el.remove(); sheet = null; } }

    function confirmReplace(path) {
      return new Promise((res) => {
        const answer = (v) => { closeSheet(); res(v); if (!v) nameIn.focus(); };
        const keep = h('button.btn', { onclick: () => answer(false) }, 'Cancel');   // focused, so Enter never replaces by accident
        openSheet([
          h('div.sd-sheet-title', {}, `“${basename(path)}” already exists. Do you want to replace it?`),
          h('div.sd-sheet-text', {}, `A file with the same name already exists in “${basename(dirname(path)) || dirname(path)}”. Replacing it will overwrite its current contents.`),
        ], [keep, h('button.btn.primary.danger', { onclick: () => answer(true) }, 'Replace')],
        { focus: keep, onKey: (e) => { if (e.key === 'Escape') { answer(false); return true; } return false; } });
      });
    }

    function newFolder() {
      const input = h('input.sd-name', { type: 'text', value: 'New folder', spellcheck: false, 'aria-label': 'Folder name' });
      const err = h('div.sd-sheet-text.err');
      const create = async () => {
        const n = input.value.trim(); if (!n) return;
        try {
          const p = await api.makeFolder(dir, n);
          closeSheet(); await navigate(p); nameIn.focus();
        } catch (e) { err.textContent = /EEXIST/.test(e.message) ? 'A folder or file with that name already exists.' : /EPERM|EACCES/.test(e.message) ? 'You don’t have permission to create a folder here.' : e.message.replace(/^Error invoking remote method '[^']+': (Error: )?/, ''); }
      };
      openSheet([h('div.sd-sheet-title', {}, 'New Folder'), h('div.sd-sheet-text', {}, `In “${basename(dir) || dir}”`), input, err],
        [h('button.btn', { onclick: () => { closeSheet(); nameIn.focus(); } }, 'Cancel'), h('button.btn.primary', { onclick: create }, 'Create')],
        { onKey: (e) => { if (e.key === 'Escape') { closeSheet(); nameIn.focus(); return true; } if (e.key === 'Enter') { create(); return true; } return false; } });
      setTimeout(() => input.select(), 0);
    }

    // ----- save -----
    let submitting = false;
    async function submit() {
      if (submitting || sheet) return;
      let n = nameIn.value.trim().replace(/^"(.*)"$/, '$1');
      if (!n) { setNote('Type a file name.', 'err'); nameIn.focus(); return; }
      submitting = true;
      try {
        // A typed path: absolute, or relative to the folder shown (sub\name.xyz). "~" is the home folder.
        n = normSlashes(n).replace(/^~(?=\\|$)/, places.home || '~');
        if (/^[a-zA-Z]:$/.test(n)) n += SEP;
        const target = isAbs(n) ? n : join(dir, n);
        const [k] = await api.pathKinds([target]);
        if (k === 'folder') {   // a folder: go there and keep the file name
          if (await navigate(target)) nameIn.value = name;
          nameIn.focus(); nameIn.setSelectionRange(0, stemOf(nameIn.value).length);
          return;
        }
        let file = basename(target);
        if (!file || /[<>:"|?*]/.test(file) || /[. ]$/.test(file)) { setNote('That name can’t be used for a file.', 'err'); return; }
        const f = currentFormat();
        if (f && !f.all && !formats.some((x) => !x.all && x.extensions.includes(extOf(file)))) file = `${file}.${f.extensions[0]}`;
        const folder = dirname(target);
        const [fk] = await api.pathKinds([folder]);
        if (fk !== 'folder') { setNote(`The folder “${folder}” doesn’t exist.`, 'err'); return; }
        const full = join(folder, file);
        const [ek] = await api.pathKinds([full]);
        if (ek === 'folder') { setNote(`“${file}” is a folder.`, 'err'); return; }
        if (ek === 'file' && !(await confirmReplace(full))) return;
        const chosen = await api.chooseSavePath(full);
        rememberFolder(kind, folder);
        finish(chosen);
      } catch (e) {
        setNote(String(e.message || e).replace(/^Error invoking remote method '[^']+': (Error: )?/, ''), 'err');
      } finally { submitting = false; }
    }

    // ----- keys (window capture: before other dialogs' Escape handlers and the app's shortcuts) -----
    function onKey(e) {
      if (!backdrop.isConnected) return;
      const open = document.querySelectorAll('.modal-backdrop');
      if (open[open.length - 1] !== backdrop) return;
      if (sheet) {
        if (sheet.onKey?.(e)) { e.preventDefault(); e.stopImmediatePropagation(); }
        else if (e.key === 'Escape' || e.key === 'Enter') e.stopImmediatePropagation();
        return;
      }
      const inName = e.target === nameIn;
      const inList = e.target instanceof Node && (e.target === list || list.contains(e.target));
      const stop = () => { e.preventDefault(); e.stopImmediatePropagation(); };
      if (e.key === 'Escape') { stop(); finish(null); return; }
      if (e.altKey && e.key === 'ArrowLeft') { stop(); goBack(); return; }
      if (e.altKey && e.key === 'ArrowRight') { stop(); goForward(); return; }
      if (e.altKey && e.key === 'ArrowUp') { stop(); goUp(); return; }
      if (e.ctrlKey && e.shiftKey && (e.key === 'N' || e.key === 'n')) { stop(); newFolder(); return; }
      if (e.key === 'Enter') {
        if (e.target instanceof HTMLButtonElement && !e.target.classList.contains('primary')) return;   // a focused button acts itself
        if (inList && selected) {
          const ent = listing.find((x) => x.name === selected);
          stop();
          if (ent?.dir) navigate(join(dir, ent.name)); else submit();
          return;
        }
        if (inName || inList || e.target === saveBtn || e.target === fmtSel) { stop(); submit(); }
        return;
      }
      if (inList && (e.key === 'ArrowDown' || e.key === 'ArrowUp' || e.key === 'Home' || e.key === 'End')) {
        stop();
        const rs = rows(); if (!rs.length) return;
        let i = rs.findIndex((r) => r.dataset.name === selected);
        i = e.key === 'Home' ? 0 : e.key === 'End' ? rs.length - 1 : e.key === 'ArrowDown' ? Math.min(rs.length - 1, i + 1) : Math.max(0, i < 0 ? 0 : i - 1);
        const n = rs[i].dataset.name; select(n, true);
        const ent = listing.find((x) => x.name === n);
        if (ent && !ent.dir) { nameIn.value = ent.name; syncFormatToName(); }
        return;
      }
      if (inList && e.key === 'Backspace') { stop(); goUp(); }
    }
    window.addEventListener('keydown', onKey, true);

    function finish(value) {
      if (done) return; done = true;
      window.removeEventListener('keydown', onKey, true);
      backdrop.remove();
      current = null;
      if (value !== undefined) resolve(value);
    }

    current = {
      dialog, focus: () => nameIn.focus(), dispose: () => finish(undefined),
      get dir() { return dir; }, setName: (v) => { nameIn.value = v; syncFormatToName(); }, navigate, submit, cancel: () => finish(null), newFolder,
      sheetButton: (label) => [...dialog.querySelectorAll('.sd-sheet .btn')].find((b) => b.textContent === label),
      hasSheet: () => !!sheet,
    };

    document.body.append(backdrop);
    renderHead();
    navigate(dir, { push: false }).then((okNav) => {
      if (okNav === false && !samePath(dir, places.home) && places.home) navigate(places.home, { push: false });
    });
    renderSide(); renderCrumbs();
    setTimeout(() => { nameIn.focus(); nameIn.setSelectionRange(0, stemOf(nameIn.value).length || nameIn.value.length); }, 0);
  });
}

/** The open Save dialog's handle (smoke tests), or null. */
export const activeSaveDialog = () => current;

/**
 * Smoke hook (VIBEVIEW_SMOKE_SAVE="<mode>|<folder>"): `show` opens the dialog on that folder and leaves it for the
 * screenshot; `replace` leaves the overwrite sheet open; `newfolder` the New Folder sheet; `test` saves a file
 * through the dialog into the folder, checks Cancel at the overwrite sheet, Cancel/Esc of the dialog, then Replace.
 */
export async function smokeSaveDialog(app, spec, log) {
  const [mode, rawDir] = String(spec).split('|');
  const folder = normSlashes(rawDir || '');
  const wait = (ms) => new Promise((r) => setTimeout(r, ms));
  const settle = async () => { for (let i = 0; i < 40 && (!current || current.dialog.querySelector('.sd-list.loading')); i++) await wait(50); await wait(150); };
  const filters = [{ name: 'XYZ', extensions: ['xyz'] }, { name: 'MDL Molfile', extensions: ['mol'] }, { name: 'PDB', extensions: ['pdb'] }, { name: 'VibeView session', extensions: ['vibeview'] }];
  if (mode === 'show' || mode === 'replace' || mode === 'newfolder') {
    const existing = mode === 'replace' ? (await api.listFolder(folder)).entries.find((e) => !e.dir && /\.xyz$/i.test(e.name))?.name : null;
    saveFileDialog({ title: 'Save As', defaultPath: join(folder, existing || 'water.xyz'), filters });
    await settle();
    if (mode === 'replace') { current?.submit(); await wait(400); }
    if (mode === 'newfolder') { current?.newFolder(); await wait(300); }
    const rowsN = document.querySelectorAll('.save-dialog .sd-row').length;
    log?.(`save dialog ${mode}: ${current?.dir} rows ${rowsN} sheet ${current?.hasSheet()}`);
    return { ok: !!current && rowsN > 0 && (mode === 'show' || current.hasSheet()) };
  }
  // mode 'test'
  const results = [];
  const check = (label, cond) => { results.push(`${label} ${cond ? 'ok' : 'FAILED'}`); return cond; };
  let ok = true;
  const target = join(folder, 'save-dialog-test.csv');
  const csvFilters = [{ name: 'CSV', extensions: ['csv'] }];
  // 1. save a new file (name typed without the extension)
  let p = saveFileDialog({ title: 'Export', defaultPath: 'x.csv', filters: csvFilters });
  await settle();
  await current.navigate(folder); await settle();
  current.setName('save-dialog-test'); current.submit();
  let r = await Promise.race([p, wait(4000).then(() => 'timeout')]);
  ok = check('save', samePath(r, target)) && ok;
  if (r && r !== 'timeout') { await api.writeTextFile(r, 'a,b\n1,2\n'); ok = check('written', (await api.pathKinds([r]))[0] === 'file') && ok; }
  // 2. same name again: the overwrite sheet appears, Cancel keeps the dialog, Escape cancels it
  p = saveFileDialog({ title: 'Export', defaultPath: target, filters: csvFilters });
  await settle(); current.submit(); await wait(400);
  ok = check('overwrite sheet', current?.hasSheet()) && ok;
  current?.sheetButton('Cancel')?.click(); await wait(150);
  ok = check('sheet cancel keeps dialog', !!current && !current.hasSheet()) && ok;
  window.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true }));
  r = await Promise.race([p, wait(2000).then(() => 'timeout')]);
  ok = check('escape cancels', r === null) && ok;
  // 3. Replace
  p = saveFileDialog({ title: 'Export', defaultPath: target, filters: csvFilters });
  await settle(); current.submit(); await wait(400);
  current?.sheetButton('Replace')?.click();
  r = await Promise.race([p, wait(3000).then(() => 'timeout')]);
  ok = check('replace', samePath(r, target)) && ok;
  if (r && r !== 'timeout') await api.writeTextFile(r, 'a,b\n3,4\n');
  // 4. New Folder, then a full typed path into it; Cancel button resolves null
  p = saveFileDialog({ title: 'Export', defaultPath: target, filters: csvFilters });
  await settle();
  const sub = join(folder, 'New folder');
  if ((await api.pathKinds([sub]))[0] !== 'folder') { current.newFolder(); await wait(200); current.sheetButton('Create')?.click(); await settle(); } else { await current.navigate(sub); await settle(); }
  ok = check('new folder', samePath(current?.dir, sub)) && ok;
  current.setName(join(sub, 'typed-path.csv')); current.submit();
  r = await Promise.race([p, wait(3000).then(() => 'timeout')]);
  ok = check('typed path', samePath(r, join(sub, 'typed-path.csv'))) && ok;
  if (r && r !== 'timeout') await api.writeTextFile(r, 'x\n');
  p = saveFileDialog({ title: 'Export', defaultPath: 'y.csv', filters: csvFilters });
  await settle();
  ok = check('remembered folder', samePath(current?.dir, sub)) && ok;
  current?.dialog.querySelector('.modal-foot .btn:not(.primary)')?.click();
  r = await Promise.race([p, wait(2000).then(() => 'timeout')]);
  ok = check('cancel button', r === null) && ok;
  log?.(`save dialog test: ${results.join(', ')}`);
  return { ok };
}
