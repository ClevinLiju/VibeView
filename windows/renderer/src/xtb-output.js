// xtb output options (port of macOS 0.5.2 XTBOutputOptions.swift + the Output section of XTBSettingsSheet): where xtb
// runs are written and whether their .log files are removed after a successful run. Remembered in
// app.settings.xtbOutput = {folder, deleteLogs}; used by every runXTB call (xtb Settings, toolbar button).
// Default folder: the engine's (<calculations folder>\<name>-xtb-<stamp>, Settings ▸ Calculations). A chosen folder gets one <name>-xtb-<stamp> folder
// per run. Deleting logs is done by the engine (xtb.run deleteLogs; Methods+XTBOutput.swift).
import { h } from './dom.js';
import { api } from './api.js';

export function xtbOutputSettings(app) {
  return { folder: '', deleteLogs: false, ...(app.settings.xtbOutput || {}) };
}

const pad = (n) => String(n).padStart(2, '0');
function stamp(d = new Date()) {
  return `${d.getFullYear()}${pad(d.getMonth() + 1)}${pad(d.getDate())}-${pad(d.getHours())}${pad(d.getMinutes())}${pad(d.getSeconds())}`;
}
/** Folder-safe document name ("aspirin.xyz" → "aspirin"). */
export function safeRunName(name) {
  const base = String(name || 'structure').replace(/\.[^.\\/]+$/, '');
  return base.replace(/[<>:"/\\|?*\x00-\x1f]+/g, '_').replace(/[. ]+$/, '').trim().slice(0, 60) || 'structure';
}

/** Extra xtb.run parameters for a run on document `d`. */
export function xtbRunParams(app, d) {
  const o = xtbOutputSettings(app);
  const p = {};
  if (o.folder) p.directory = `${o.folder.replace(/[\\/]+$/, '')}\\${safeRunName(d?.name)}-xtb-${stamp()}`;
  if (o.deleteLogs) p.deleteLogs = true;
  return p;
}

/** "Output" section of the xtb Settings dialog. */
export function xtbOutputSection(app) {
  const o = xtbOutputSettings(app);
  const save = () => { app.settings.xtbOutput = { ...o }; app.saveSettingsSoon(); };
  const path = h('span.xo-path');
  const note = h('div.xo-note');
  const reset = h('button.btn.small', { onclick: () => { o.folder = ''; save(); upd(); } }, 'Default');
  const upd = () => {
    path.textContent = o.folder || `${app.settings.calcFolder || '%USERPROFILE%\\calcs\\vibeview'} (default)`;
    path.title = o.folder || 'Default: the calculations folder (Settings ▸ Calculations)';
    reset.hidden = !o.folder;
    note.textContent = 'Each run gets its own folder' + (o.folder ? ' inside this one.' : '.');
  };
  const choose = h('button.btn.small', { onclick: async () => {
    const r = await api.openFileDialog({ directory: true, title: 'Folder for xtb runs', defaultPath: o.folder || undefined });
    if (r?.[0]) { o.folder = r[0]; save(); upd(); }
  } }, 'Choose…');
  const del = h('input', { type: 'checkbox', checked: o.deleteLogs, onchange: () => { o.deleteLogs = del.checked; save(); } });
  upd();
  return h('div.xtb-output', {},
    h('div', { style: { fontWeight: 600, fontSize: '12px', marginTop: '8px' } }, 'Output'),
    h('div.row.xo-row', {}, h('label', {}, 'Folder'), path, h('span.grow'), choose, reset),
    note,
    h('label.check', { title: 'xtbopt.log, xtbsiman.log…; xtb.out and the optimised geometry stay' }, del, 'Delete .log files after a successful run'));
}
