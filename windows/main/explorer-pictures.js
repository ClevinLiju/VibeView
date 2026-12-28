'use strict';
// Settings ▸ General ▸ File Explorer: the switch of the thumbnail and preview handlers (windows/shell-extension). The
// installer registers them; the DLL reads HKCU\Software\VibeView, ExplorerPictures, each time Explorer asks it for a
// picture, and gives none when the value is 0. The portable version registers nothing and has no such setting.
const { execFile } = require('child_process');
const path = require('path');

const KEY = 'HKCU\\Software\\VibeView';
const VALUE = 'ExplorerPictures';
const CLASS = 'HKCU\\Software\\Classes\\CLSID\\{BC268142-F0C0-4376-9D93-9E3B9DBE701D}\\InprocServer32';

const regExe = path.join(process.env.SystemRoot || 'C:\\Windows', 'System32', 'reg.exe');
const reg = (args) => new Promise((resolve) => {
  execFile(regExe, args, { windowsHide: true, timeout: 10000 }, (err, stdout) => resolve({ ok: !err, text: String(stdout || '') }));
});

/** null: not installed with Explorer pictures; otherwise whether they are on. */
async function status(run = reg) {
  if (!(await run(['query', CLASS, '/ve'])).ok) return null;
  const r = await run(['query', KEY, '/v', VALUE]);
  const m = /REG_DWORD\s+0x([0-9a-f]+)/i.exec(r.text);
  return !(r.ok && m && parseInt(m[1], 16) === 0);
}

async function set(on, run = reg) {
  const r = await run(['add', KEY, '/v', VALUE, '/t', 'REG_DWORD', '/d', on ? '1' : '0', '/f']);
  if (!r.ok) throw new Error('the setting could not be saved');
  return !!on;
}

module.exports = { status, set };
