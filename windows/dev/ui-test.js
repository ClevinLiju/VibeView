'use strict';
// The real app (main/main.js, the page and the engine), driven through its window the way a user would: key presses, clicks,
// menu items. Everything runs in a throwaway profile, with the window off the screen and without going online.
//   npx electron dev/ui-test.js edit|views|update        (all of them: npm test)
// VIBEVIEW_ENGINE=<exe> uses another engine; VV_UI_KEEP=<folder> writes a picture of the window after every step.
const { app, BrowserWindow, Menu, clipboard, dialog, nativeImage, shell, ipcMain } = require('electron');
const fs = require('fs');
const os = require('os');
const path = require('path');

const part = process.argv.at(-1);
process.argv = [process.argv[0], '.'];   // main.js opens the files it finds there
const DATA = path.resolve(__dirname, '../../Sources/MolChecks/TestData/io');
const TIMEOUT_S = 280;   // starting alone can take a minute on a busy computer

// ---------- a profile of its own ----------
const home = fs.realpathSync.native(fs.mkdtempSync(path.join(os.tmpdir(), 'vibeview-ui-')));
const inHome = (...p) => path.join(home, ...p);
for (const [name, dir] of [['appData', 'AppData/Roaming'], ['userData', 'AppData/Roaming/Electron'], ['sessionData', 'AppData/Roaming/Electron'], ['home', '.'], ['desktop', 'Desktop'], ['documents', 'Documents'], ['downloads', 'Downloads'], ['temp', 'AppData/Local/Temp']]) {
  fs.mkdirSync(inHome(dir), { recursive: true });
  app.setPath(name, inHome(dir));
}
for (const k of Object.keys(process.env)) if (/^VIBEVIEW_/i.test(k) && k !== 'VIBEVIEW_ENGINE') delete process.env[k];
Object.assign(process.env, {
  USERPROFILE: home, APPDATA: inHome('AppData/Roaming'), LOCALAPPDATA: inHome('AppData/Local'), TEMP: inHome('AppData/Local/Temp'), TMP: inHome('AppData/Local/Temp'),
  VIBEVIEW_MANAGED_DIR: inHome('xtb'), VIBEVIEW_FRAGMENTS_DIR: inHome('Fragments'), VIBEVIEW_CLUSTERS_DIR: inHome('Clusters'), VIBEVIEW_SSH_CONFIG: inHome('no-ssh-config'),
});
const settingsFile = inHome('AppData/Roaming/VibeView/settings.json');
fs.mkdirSync(path.dirname(settingsFile), { recursive: true });
fs.writeFileSync(settingsFile, JSON.stringify({ neverOnline: part !== 'update', checkForUpdates: false, uiTheme: 'light' }));

// ---------- results ----------
let failures = 0, step = 'start';
const say = (s) => process.stdout.write(s + '\n');
const check = (name, ok, detail = '') => { say(`${ok ? 'PASS' : 'FAIL'}  ${name}${!ok && detail !== '' ? '  ' + detail : ''}`); if (!ok) failures++; return !!ok; };
function finish() {
  say(failures ? `${part}: ${failures} failed` : `${part}: all passed`);
  try { fs.rmSync(home, { recursive: true, force: true }); } catch { /* Electron still has its folder open; the system cleans it */ }
  app.exit(failures ? 1 : 0);
}
const trouble = (what) => { say(`FAIL  no errors  while “${step}”: ${what}`); failures++; };
process.on('uncaughtException', (e) => trouble(e.stack));
process.on('unhandledRejection', (e) => trouble(e?.stack || e));
setTimeout(() => { trouble(`not finished after ${TIMEOUT_S} s`); finish(); }, TIMEOUT_S * 1000);

// ---------- what would leave the app: answered here, never shown ----------
const asked = [];          // message boxes: {message, buttons, …}
let answers = [];          // the buttons to press, first question first
const files = [];          // answers of the native Open dialog
const opened = [];         // what the shell was asked to open
dialog.showMessageBox = async (...a) => {
  const o = a.at(-1); asked.push(o);
  if (!answers.length) return { response: o.cancelId ?? 0 };
  const want = answers.shift(), i = (o.buttons || ['OK']).indexOf(want);
  if (i < 0) trouble(`“${o.message}” has no button “${want}” (${o.buttons})`);
  return { response: Math.max(0, i) };
};
let nativeDialogs = 0;
dialog.showOpenDialog = async () => { nativeDialogs++; const f = files.shift(); return { canceled: !f, filePaths: f ? [f] : [] }; };
dialog.showSaveDialog = async () => { nativeDialogs++; return { canceled: true }; };
dialog.showErrorBox = (t, m) => trouble(`${t}: ${m}`);
for (const f of ['openExternal', 'openPath']) shell[f] = async (p) => { opened.push(p); return ''; };
shell.showItemInFolder = (p) => { opened.push(p); };
let copied = null;         // what Copy Image put on the clipboard (not on the user's own)
clipboard.write = async (items) => { copied = items[0]; };
app.addRecentDocument = app.clearRecentDocuments = () => {};
BrowserWindow.prototype.show = function () { this.setSkipTaskbar(true); this.setPosition(-6000, 0); this.showInactive(); };
BrowserWindow.prototype.focus = BrowserWindow.prototype.flashFrame = BrowserWindow.prototype.setProgressBar = () => {};

let win = null;
app.on('browser-window-created', (_e, w) => {
  win = w;
  w.webContents.setBackgroundThrottling(false);
  w.webContents.on('console-message', (e) => { if ((e.level === 'error' || e.level === 'warning') && !/software WebGL/.test(e.message)) trouble(`console ${e.level}: ${e.message}`); });
  w.webContents.on('render-process-gone', (_ev, d) => { trouble(`the page crashed (${d.reason})`); finish(); });
});
const ready = new Promise((r) => ipcMain.once('renderer:ready', r));
ipcMain.on('smoke:log', (_e, line) => { if (/^(error|unhandled|startup failed):?/.test(line)) trouble(line); });   // renderer/src/main.js reports uncaught errors here

// ---------- driving ----------
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
/** Runs a function in the page. `app` is the App there. */
const call = (fn, args) => `(${fn})(${['window.__vibeview', ...args.map((a) => JSON.stringify(a))].join(', ')})`;
const page = (fn, ...args) => win.webContents.executeJavaScript(call(fn, args));
/** Waits until a function in the page (or here) gives something true; false after `ms`. */
async function until(fn, args = [], ms = 15000) {
  for (const end = Date.now() + ms; ;) {
    if (await (fn.here ? fn.here() : win.webContents.executeJavaScript(`!!(${call(fn, args)})`))) return true;
    if (Date.now() > end) return false;
    await sleep(40);
  }
}
const here = (f) => ({ here: f });
async function press(key) {
  const parts = key.split('+'), keyCode = parts.pop();
  const modifiers = parts.map((m) => ({ Ctrl: 'control', Shift: 'shift', Alt: 'alt' })[m]);
  for (const type of ['keyDown', ...(keyCode === 'Enter' ? ['char'] : []), 'keyUp']) win.webContents.sendInputEvent({ type, keyCode: type === 'char' ? '\r' : keyCode, modifiers });
  await sleep(30);
}
const type = async (text) => { await win.webContents.insertText(text); await sleep(30); };
async function click(x, y) {
  for (const t of ['mouseMove', 'mouseDown', 'mouseUp']) { win.webContents.sendInputEvent({ type: t, x: Math.round(x), y: Math.round(y), button: 'left', clickCount: 1 }); await sleep(30); }
}
const plain = (label) => label.replace(/&(?!&)/g, '');
/** Chooses a menu item, e.g. menu('Edit', 'Copy As', 'XYZ'). */
function menu(...labels) {
  let item = null;
  for (const l of labels) {
    item = (item ? item.submenu : Menu.getApplicationMenu()).items.find((i) => plain(i.label) === l);
    if (!item) throw new Error(`no menu item ${labels.join(' ▸ ')}`);
  }
  item.click();
}
const atoms = () => page((a) => a.active?.molecule.atoms.length ?? -1);
const atomsAre = (n) => until((a, k) => a.active?.molecule.atoms.length === k, [n]);
const modal = () => page(() => [...document.querySelectorAll('.modal-backdrop .modal, [aria-modal="true"]')].pop()?.getAttribute('aria-label') || null);
const noModal = () => until(() => !document.querySelector('.modal-backdrop, [aria-modal="true"]'), [], 3000);
async function open(file) {
  const before = await page((a) => a.docs.length);
  win.webContents.send('open-file', path.join(DATA, file));
  const name = path.basename(file);
  return until((a, n) => a.active?.name === n && a.active.molecule.atoms.length, [name]).then((ok) => { if (!ok) trouble(`${file} did not open (${before} documents before)`); return ok; });
}
/** Buttons and fields one can see but a screen reader can't name. */
const unnamed = () => page(() => {
  const text = (id) => document.getElementById(id)?.textContent || '';
  return [...document.querySelectorAll('button, input, select, textarea, [role="button"]')]
    .filter((el) => el.getClientRects().length && getComputedStyle(el).visibility !== 'hidden' && el.type !== 'hidden')
    .filter((el) => {
      const field = /^(input|select|textarea)$/i.test(el.tagName);
      const name = el.getAttribute('aria-label') || (el.getAttribute('aria-labelledby') || '').split(' ').map(text).join(' ').trim() || [...(el.labels || [])].map((l) => l.textContent).join(' ').trim()
        || (field ? '' : el.textContent.trim()) || el.title || el.placeholder || (field && /^(button|submit|reset)$/.test(el.type) ? el.value : '');
      return !/[\p{L}\p{N}]/u.test(name);
    }).map((el) => `${el.closest('.modal, [id]')?.getAttribute('aria-label') || el.closest('[id]')?.id || ''}: ${el.outerHTML.slice(0, 110)}`);
});
let pictures = 0;
async function test(name, fn) {
  step = name;
  const before = failures, t = Date.now();
  try { await fn(); } catch (e) { check(name, false, e.stack); }
  if (failures === before) say(`PASS  ${name}  (${Date.now() - t} ms)`);
  if (process.env.VV_UI_KEEP && win && !win.isDestroyed()) {
    fs.mkdirSync(process.env.VV_UI_KEEP, { recursive: true });
    fs.writeFileSync(path.join(process.env.VV_UI_KEEP, `${part}-${String(++pictures).padStart(2, '0')}.png`), (await win.webContents.capturePage()).toPNG());
  }
}
/** Like check, but silent when it holds: for the parts of a test(). */
const must = (ok, detail) => { if (!ok) check(step, false, detail); return !!ok; };

// ---------- tests ----------
const parts = {
  async edit() {
    await test('an empty document at start', async () => {
      must(await atoms() === 0, `${await atoms()} atoms`);
      must(await page(() => !document.querySelector('#empty-hint').hidden), 'no hint');
    });
    await test('open a file from the menu', async () => {
      files.push(path.join(DATA, 'mol_ethanol.mol'));
      menu('File', 'Open…');
      must(await atomsAre(9), `${await atoms()} atoms`);
      must(await until(() => document.querySelector('#titlebar').textContent.includes('mol_ethanol.mol')), 'the title bar does not name it');
    });
    await test('select an atom with the mouse, delete, undo, redo', async () => {
      await sleep(400);   // the camera glides to the new molecule
      const at = await page((a) => { const p = a.viewport.project(a.viewport.positions[0]), r = document.querySelector('#viewport canvas.gl').getBoundingClientRect(); return { x: r.left + p.x, y: r.top + p.y }; });
      await click(at.x, at.y);
      must(await until((a) => a.active.selection.size === 1 && a.active.selection.has(0)), `selected: ${await page((a) => [...a.active.selection])}`);
      await page(() => document.activeElement.blur());
      await press('Delete');
      must(await until((a) => a.active.molecule.atoms.length < 9), 'Delete did nothing');
      const left = await atoms();
      menu('Edit', 'Undo');
      must(await atomsAre(9), 'undo');
      menu('Edit', 'Redo');
      must(await atomsAre(left), 'redo');
      menu('Edit', 'Undo');
      must(await atomsAre(9), 'undo again');
    });
    await test('select all, delete, undo', async () => {
      menu('Edit', 'Select All');
      must(await until((a) => a.active.selection.size === 9), 'not everything selected');
      menu('Edit', 'Delete Selection');
      must(await atomsAre(0), `${await atoms()} atoms`);
      menu('Edit', 'Undo');
      must(await atomsAre(9), `${await atoms()} atoms`);
    });
    await test('build from SMILES', async () => {
      menu('Build', 'From SMILES…');
      must(await until(() => document.activeElement?.matches('.modal input')), 'the field has no focus');
      await type('c1ccccc1O');
      must(await until(() => [...document.querySelectorAll('.modal button')].some((b) => b.textContent === 'New document' && !b.disabled)), 'the SMILES was not accepted');
      await page(() => [...document.querySelectorAll('.modal button')].find((b) => b.textContent === 'New document').click());
      must(await atomsAre(13), `${await atoms()} atoms`);   // C6H6O
      must(await page((a) => a.docs.some((d) => d.molecule.atoms.length === 9)), 'the other document is gone');
    });
    await test('a SMILES that isn’t one', async () => {
      menu('Build', 'From SMILES…');
      await until(() => document.activeElement?.matches('.modal input'));
      await type('c1ccc(');
      must(await until(() => /Not a valid SMILES/.test(document.querySelector('.modal').textContent)), 'not refused');
      await press('Escape');
      must(await noModal(), 'still open');
    });
    await test('console', async () => {
      menu('View', 'Console');
      must(await until(() => { document.querySelector('#console input')?.focus(); return document.activeElement?.closest('#console'); }), 'not shown');
      await type('select O'); await press('Enter');
      must(await until((a) => a.active.selection.size === 1), 'select O');
      await type('measure 1 2'); await press('Enter');
      must(await until(() => /1\.[34]\d*\s*Å/.test(document.querySelector('.console-out').textContent)), 'measure 1 2');
      await type('nonsense 7'); await press('Enter');
      must(await until(() => document.querySelector('.console-out .error')), 'an unknown command is no error');
    });
    const saved = inHome('Documents', 'phénol test.mol');
    await test('save under a new name', async () => {
      menu('File', 'Save As…');
      must(await until(() => document.querySelector('.save-dialog .sd-name') && !document.querySelector('.sd-list.loading')), 'no Save dialog');
      await page(() => { const n = document.querySelector('.sd-name'); n.focus(); n.select(); });
      await type(saved); await press('Enter');
      must(await until(here(() => fs.existsSync(saved))), 'no file');
      must(await until((a) => !a.active.dirty), 'still marked as changed');
      must(/^\s*13\s*13/m.test(fs.readFileSync(saved, 'utf8')), 'not 13 atoms and 13 bonds in the file');
    });
    await test('read the saved file again', async () => {
      const smiles = await page((a) => new Promise((r) => { a.consoleTap = (t) => { if (/^[cCO0-9()=1]+$/.test(t)) { a.consoleTap = null; r(t); } }; a.consoleRun('smiles'); }));
      menu('File', 'Close Document');
      must(await atomsAre(9), 'did not close');
      win.webContents.send('open-file', saved);
      must(await atomsAre(13), `${await atoms()} atoms`);
      const again = await page((a) => new Promise((r) => { a.consoleTap = (t) => { if (/^[cCO0-9()=1]+$/.test(t)) { a.consoleTap = null; r(t); } }; a.consoleRun('smiles'); }));
      must(again === smiles, `${smiles} became ${again}`);
    });
    await test('export a structure and a picture, read the structure again', async () => {
      const pdb = inHome('Documents', 'out.pdb'), png = inHome('Documents', 'out.png');
      await page((a, p) => a.consoleRun(`export structure "${p}"`), pdb);
      must(await until(here(() => fs.existsSync(pdb))), await page(() => document.querySelector('.console-out').lastChild.textContent));
      await page((a, p) => a.consoleRun(`export image "${p}" width 400`), png);
      must(await until(here(() => fs.existsSync(png))), await page(() => document.querySelector('.console-out').lastChild.textContent));
      const b = fs.readFileSync(png);
      must(b.readUInt32BE(0) === 0x89504e47 && b.readUInt32BE(16) === 400, 'not a PNG 400 wide');
      win.webContents.send('open-file', pdb);
      must(await until((a) => a.active.name === 'out.pdb' && a.active.molecule.atoms.length === 13), 'the PDB does not open');
    });
    await test('copy the view as a picture, cropped', async () => {
      const copy = async (crop, transparent) => {
        copied = null;
        await page((a, c, t) => { a.settings.exportImage2 = { width: 900, height: 700, format: 'png', transparent: t, crop: c, quality: 92 }; }, crop, transparent);
        menu('Edit', 'Copy Image');
        if (!must(await until(here(() => copied)), 'nothing on the clipboard')) return null;
        const img = nativeImage.createFromBuffer(Buffer.from(await (await copied.getType('image/png')).arrayBuffer())), { width, height } = img.getSize(), px = img.toBitmap();
        let x0 = width, x1 = -1, y0 = height, y1 = -1;
        for (let y = 0; y < height; y++) for (let x = 0; x < width; x++) if (px[4 * (y * width + x) + 3]) { x0 = Math.min(x0, x); x1 = Math.max(x1, x); y0 = Math.min(y0, y); y1 = Math.max(y1, y); }
        return { width, height, margins: [x0, y0, width - 1 - x1, height - 1 - y1] };
      };
      const whole = await copy(false, true), cut = await copy(true, true), filled = await copy(true, false);
      must(whole.width === 900 && Math.min(...whole.margins) >= 0, JSON.stringify(whole));
      must(cut.width < 900 && cut.height < whole.height && cut.margins.every((m) => m === cut.margins[0] && m > 0), JSON.stringify(cut));
      must(filled.width === cut.width && filled.height === cut.height && filled.margins.every((m) => m === 0), `a background leaves holes: ${JSON.stringify(filled)}`);
      for (const [format, raytrace] of [['jpeg', false], ['png', true]]) {
        const file = inHome('Documents', raytrace ? 'traced.png' : 'cropped.jpg');
        await page((a, t, r) => { a.settings.exportImage2 = { width: 600, height: 450, format: t, transparent: true, crop: true, quality: 92, raytrace: r, rtSamples: 4 }; a.command('file.exportImage'); }, format, raytrace);
        await page(() => document.querySelector('.modal .btn.primary').click());
        must(await until(() => document.querySelector('.save-dialog .sd-name') && !document.querySelector('.sd-list.loading')), 'no Save dialog');
        await page(() => { const n = document.querySelector('.sd-name'); n.focus(); n.select(); });
        await type(file); await press('Enter');
        if (!must(await until(here(() => fs.existsSync(file) && fs.statSync(file).size > 0), [], 30000), `no file: ${file}`)) return;
        if (process.env.VV_UI_KEEP) fs.copyFileSync(file, path.join(process.env.VV_UI_KEEP, path.basename(file)));
        const { width, height } = nativeImage.createFromBuffer(fs.readFileSync(file)).getSize();
        must(width > 50 && height > 50 && width < 600 && height < 450, `${format}: ${width}×${height} is not cropped`);
        await until(() => !document.querySelector('.modal'));
      }
    });
    await test('2D editor: move an atom, swing a branch, save the drawing', async () => {
      menu('Build', '2D Editor…');
      must(await until((a) => a.sketchEditor), 'no editor');
      must(await page((a) => a.sketchEditor.loadSMILES('CC(=O)Nc1ccc2ccccc2c1')), 'SMILES not loaded');
      await press('M');
      const model = () => page((a) => { const m = a.sketchEditor.model; return { p: m.atoms.map((x) => x.p), len: m.bonds.map((b) => Math.hypot(...[0, 1].map((k) => m.atoms[b.a].p[k] - m.atoms[b.b].p[k]))), undo: m.undoStack.length }; });
      const label = (z) => page((a, t) => { const r = [...document.querySelectorAll('.sk-canvas text')].find((e) => e.textContent === t).getBoundingClientRect(); return [r.x + r.width / 2, r.y + r.height / 2]; }, z);
      const drag = async (from, by, modifiers = []) => {
        for (const [type, k] of [['mouseMove', 0], ['mouseDown', 0], ['mouseMove', 0.5], ['mouseMove', 1], ['mouseUp', 1]]) {
          win.webContents.sendInputEvent({ type, x: Math.round(from[0] + k * by[0]), y: Math.round(from[1] + k * by[1]), button: 'left', clickCount: 1, modifiers: type === 'mouseMove' && k ? [...modifiers, 'leftButtonDown'] : modifiers });
          await sleep(30);
        }
      };
      const moved = (x, y) => x.p.filter((q, i) => Math.hypot(q[0] - y.p[i][0], q[1] - y.p[i][1]) > 0.01).length;
      const start = await model();
      await drag(await label('O'), [25, -20]);
      const one = await model();
      must(moved(start, one) === 1 && one.undo === start.undo + 1, `${moved(start, one)} atoms moved, ${one.undo - start.undo} undo steps`);
      await drag(await label('N'), [30, 30], ['shift']);
      const swung = await model();
      must(moved(one, swung) > 1 && swung.len.every((l, i) => Math.abs(l - one.len[i]) < 1e-6), `${moved(one, swung)} atoms swung, or bond lengths changed`);
      const mol = inHome('Documents', 'sketch.mol');
      await page(() => [...document.querySelectorAll('.sk-modal button')].find((b) => b.textContent === 'MOL…').click());
      must(await until(() => document.querySelector('.save-dialog .sd-name') && !document.querySelector('.sd-list.loading')), 'no Save dialog');
      await page(() => { const n = document.querySelector('.sd-name'); n.focus(); n.select(); });
      await type(mol); await press('Enter');
      must(await until(here(() => fs.existsSync(mol))), 'no file');
      const rows = fs.readFileSync(mol, 'utf8').split('\n').slice(4, 4 + swung.p.length).map((l) => [Number(l.slice(0, 10)), Number(l.slice(10, 20))]);
      must(rows.every((r, i) => Math.hypot(r[0] - 1.5 * swung.p[i][0], r[1] - 1.5 * swung.p[i][1]) < 1e-3), 'the file does not hold the drawing as it was left');
      await page((a) => a.sketchEditor.undo()); await page((a) => a.sketchEditor.undo());
      must(moved(start, await model()) === 0, 'undo does not bring the drawing back');
      await page((a) => a.sketchEditor.close());
      must(await noModal(), 'still open');
    });
    await test('2D editor: no more bonds than an atom can have, nothing on top of each other', async () => {
      await page((a) => a.command('build.sketch'));
      must(await until((a) => a.sketchEditor), 'no editor');
      // [SMILES, tool, atom (or bond, as a pair), whether the click may change the drawing]
      const wrong = await page(async (a) => {
        const out = [], ed = a.sketchEditor, m = ed.model;
        const at = (i) => (Array.isArray(i) ? [0, 1].map((k) => (m.atoms[i[0]].p[k] + m.atoms[i[1]].p[k]) / 2) : m.atoms[i].p);
        for (const [smiles, tool, i, want] of [
          ['CC(C)(C)C', 'draw', 1, false], ['CC(C)C', 'draw', 1, true], ['CC(C)(C)C', 'draw', [0, 1], false], ['CN(C)C', 'draw', 1, false], ['C[NH+](C)C', 'draw', 1, true],
          ['C[N+](C)(C)C', 'minus', 1, false], ['COC', 'bond1', 1, false], ['CF', 'bond1', 1, false], ['CS(=O)C', 'bond2', 1, true], ['CN=O', 'bond1', 1, true],
          ['CC(C)(C)C', 'ring6', 1, false], ['C[Si](C)(C)C', 'plus', 0, true]]) {
          await ed.loadSMILES(smiles); ed.setTool(tool);
          const before = m.state(), undo = m.undoStack.length;
          ed.click(at(i));
          if ((m.state() !== before) !== want || m.undoStack.length !== undo + (want ? 1 : 0)) out.push(`${tool} on ${smiles}`);
        }
        await ed.loadSMILES('CC(C)=C(C)C'); ed.setTool('draw');   // no triple bond here: back to single
        const double = m.bonds.find((b) => b.order === 2); ed.click(at([double.a, double.b]));
        if (m.bonds.some((b) => b.order !== 1)) out.push('a double bond without room for a third is stuck');
        await ed.loadSMILES('c1ccccc1.CO'); ed.setTool('move');
        const before = m.state(), c = m.atoms.findIndex((x) => x.z === 8);
        ed.drag(at(c), at(0)); if (m.state() !== before) out.push('an atom was dropped on another');
        ed.drag(at(c), [at(c)[0] + 0.3, at(c)[1] + 0.2]); if (m.state() === before) out.push('a free move was refused');
        ed.close();
        return out;
      });
      must(!wrong.length, wrong.join('; '));
      must(await noModal(), 'still open');
    });
    await test('settings are kept', async () => {
      await page((a) => { a.settings.uiTheme = 'dark'; a.saveSettingsSoon(); });
      must(await until(here(() => JSON.parse(fs.readFileSync(settingsFile, 'utf8')).uiTheme === 'dark')), 'not written');
    });
    await test('quit asks about unsaved changes', async () => {
      menu('Edit', 'Select All'); menu('Edit', 'Delete Selection');
      must(await atomsAre(0), 'not changed');
      asked.length = 0; answers = ['Cancel'];
      menu('File', 'Exit');
      must(await until(here(() => asked.some((q) => /^Save changes to /.test(q.message)))), 'no question');
      await sleep(300);
      must(win && !win.isDestroyed(), 'Cancel closed the window');
      const gone = new Promise((r) => win.once('closed', r));
      answers = Array(9).fill('Don\'t Save');
      menu('File', 'Exit');
      must(await Promise.race([gone.then(() => true), sleep(8000)]), 'the window stays open');
      win = null;
    });
  },

  async views() {
    const TABS = [
      ['orca/h2co_optfreq.out', ['Summary', 'Orbitals', 'Vibrations', 'Trajectory', 'Coordinates']],
      ['orca/h2co_tddft.out', ['UV-Vis']],
      ['orca/ethanol_nmr_sscc.out', ['NMR']],
      ['wfn/w1.fchk', ['Orbitals']],
    ];
    for (const [file, want] of TABS) {
      await test(`results of ${path.basename(file)}`, async () => {
        if (!await open(file)) return;
        await page((a) => { a.zmatrixOpen = true; a.emit('results-changed'); });
        must(await until((a, w) => w.every((l) => [...document.querySelectorAll('#results [role="tab"]')].some((t) => t.textContent === l)), [want]), `tabs: ${await page(() => [...document.querySelectorAll('#results [role="tab"]')].map((t) => t.textContent))}`);
        const labels = await page(() => [...document.querySelectorAll('#results [role="tab"]')].map((t) => t.textContent));
        for (const l of labels) {
          await page((a, name) => [...document.querySelectorAll('#results [role="tab"]')].find((t) => t.textContent === name).click(), l);
          must(await until((a, name) => document.querySelector('#results [role="tab"][aria-selected="true"]')?.textContent === name
            && document.querySelector('#results .tab-body').textContent.trim().length > 20, [l]), `${l} stays empty`);
          await sleep(250);   // what it loads and draws
          const n = await unnamed();
          must(!n.length, `${l}: no name: ${n.join(' | ')}`);
        }
      });
    }
    await test('MD trajectory', async () => {
      if (!await open('md/water_box.gro')) return;
      await page((a, f) => a.consoleRun(`traj load "${f}"`), path.join(DATA, 'md/water_box.xtc'));
      must(await until(() => document.querySelector('#results [role="tab"][aria-selected="true"]')?.textContent === 'MD'), 'no MD tab');
      await page((a) => a.consoleRun('traj off'));
    });

    await test('what is hidden stays hidden with ambient occlusion', async () => {
      if (!await open('orca/h2co_tddft.out')) return;
      const r = await page((a) => {
        const vp = a.viewport, named = (n) => vp.scene.getObjectByName(n);
        vp.setOptions({ ambientOcclusion: true });
        const arrow = named('vibeview.dipole'), before = arrow.visible;
        for (let i = 0; i < 3; i++) { vp.renderFull(); vp.renderFast(); }
        const after = arrow.visible;
        // Every other object the occlusion pass puts away: hidden and shown ones both come back as they were.
        const all = [...new Set([vp.overlayGroup, vp.surfaces, vp.layerGroup, ...vp.aoExcluded, named('vibeview.espExtrema'), named('vibeview.clip')])], was = all.map((g) => g.visible), wrong = [];
        for (const on of [false, true]) {
          for (const g of all) g.visible = on;
          vp.renderFull(); vp.renderFast();
          for (const g of all) if (g.visible !== on) wrong.push((g.name || g.type) + (on ? ' hidden' : ' shown'));
        }
        all.forEach((g, i) => { g.visible = was[i]; });
        return { ao: vp.aoOn, before, after, wrong, count: all.length };
      });
      must(r.ao && !r.before && !r.after && !r.wrong.length && r.count >= 7, JSON.stringify(r));
    });

    await test('menus fit on a small screen', async () => {
      // 1366 × 768 at 100 %: below the title bar and above the taskbar. A row of a Windows 11 menu is 22 px, a separator 7.
      const room = 768 - 44 - 48;
      const visit = (m, name) => {
        const height = m.items.filter((i) => i.visible).reduce((s, i) => s + (i.type === 'separator' ? 7 : 22), 6);
        must(height <= room, `${name} is ${height} px high; there is room for ${room}`);
        for (const i of m.items) if (i.submenu && plain(i.label) !== 'Open Recent') visit(i.submenu, `${name} ▸ ${plain(i.label)}`);
      };
      for (const i of Menu.getApplicationMenu().items) visit(i.submenu, plain(i.label));
    });

    await open('orca/h2co_optfreq.out');
    // Every menu item that ends with "…" opens something: by keyboard it closes again, and all of it has a name.
    const items = [];
    const collect = (m, trail) => { for (const i of m.items) { const t = [...trail, plain(i.label)]; if (i.submenu) collect(i.submenu, t); else if (/…$/.test(i.label) && i.enabled) items.push(t); } };
    collect(Menu.getApplicationMenu(), []);
    for (const trail of items) {
      await test(trail.join(' ▸ '), async () => {
        await page(() => document.querySelector('#viewport canvas.gl').focus());
        const native = nativeDialogs, questions = asked.length, links = opened.length;
        const look = () => page(() => {
          const d = [...document.querySelectorAll('[role="dialog"], .modal, .popover')].filter((e) => e.getClientRects().length).length;
          return d;
        });
        const before = await look();
        menu(...trail);
        let shown = false;
        for (const end = Date.now() + 6000; Date.now() < end && !shown; await sleep(40)) shown = (await look()) > before || nativeDialogs > native || asked.length > questions || opened.length > links;
        if (!must(shown, 'nothing opened')) return;
        await sleep(300);
        const n = await unnamed();
        must(!n.length, `no name: ${n.join(' | ')}`);
        for (let k = 0; k < 3 && (await look()) > before; k++) { await press('Escape'); await sleep(120); }
        must((await look()) <= before, `Escape does not close it (${await modal()})`);
        await page(() => { for (const c of document.querySelectorAll('.modal-backdrop .modal-head .close')) c.click(); });
      });
    }
    await test('command palette by keyboard', async () => {
      menu('View', 'Command Palette…');
      must(await until(() => document.activeElement?.matches('input')), 'no field with the focus');
      await type('keyboard shortcuts');
      await sleep(200); await press('Enter');
      must(await until(() => /shortcut/i.test([...document.querySelectorAll('[role="dialog"]')].pop()?.getAttribute('aria-label') || '')), `opened: ${await modal()}`);
      for (let k = 0; k < 8; k++) {
        await press('Tab');
        must(await page(() => document.activeElement === document.body || !!document.activeElement.closest('.modal')), 'Tab left the dialog');
      }
      await press('Escape');
      must(await noModal(), 'still open');
      must(await page(() => !document.querySelector('[inert]')), 'the window stays blocked');
    });
    await test('disorder and thermal ellipsoids of a crystal', async () => {
      const atom = (l, x, occ, group, u) => `${l} ${l[0]} ${x} 0.5 0.5 Uani ${occ} ${group ? 'A' : '.'} ${group || '.'}\n`;
      const cif = inHome('Documents', 'disorder.cif');
      fs.writeFileSync(cif, 'data_x\n_cell_length_a 10\n_cell_length_b 10\n_cell_length_c 10\n_cell_angle_alpha 90\n_cell_angle_beta 90\n_cell_angle_gamma 90\n'
        + 'loop_\n_atom_site_label\n_atom_site_type_symbol\n_atom_site_fract_x\n_atom_site_fract_y\n_atom_site_fract_z\n_atom_site_adp_type\n_atom_site_occupancy\n_atom_site_disorder_assembly\n_atom_site_disorder_group\n'
        + atom('C1', 0.5, 1) + atom('O1', 0.642, 0.7, 1) + atom('N1', 0.655, 0.3, 2)
        + 'loop_\n_atom_site_aniso_label\n_atom_site_aniso_U_11\n_atom_site_aniso_U_22\n_atom_site_aniso_U_33\n_atom_site_aniso_U_12\n_atom_site_aniso_U_13\n_atom_site_aniso_U_23\nC1 0.04 0.01 0.02 0 0 0\nO1 0.03 0.03 0.05 0 0 0\nN1 0.01 0.01 0.01 0.05 0 0\n');
      win.webContents.send('open-file', cif);
      must(await atomsAre(2), `major component: ${await atoms()} atoms`);
      await page(() => document.querySelector('button[title^="Show every component"]').click());
      must(await atomsAre(3), 'All');
      must(await page((a) => a.active.molecule.bonds.length === 2), 'the alternatives must not be bonded to each other');
      const pale = await page((a) => { const c = a.viewport.colors.map((x) => Math.min(x.r, x.g, x.b)); return c[2] > c[1] && c[2] > 0.3; });
      must(pale, 'the minor component is not faded');
      menu('View', 'Periodic Cell', 'Thermal Ellipsoids (on or off)');
      const axis = () => page((a) => { const m = a.viewport.atomMesh.instanceMatrix.array; return [0, 4, 8].map((o) => Math.hypot(m[o], m[o + 1], m[o + 2])).sort(); });
      const near = (v, w) => v.every((x, i) => Math.abs(x - w[i]) < 1e-4);   // √U × 1.5382
      must(near(await axis(), [0.15382, 0.21753, 0.30764]), `semi-axes ${await axis()}`);
      must(await page(() => /1 not positive definite/.test(document.body.textContent)), 'the bad tensor is not flagged');
      await page((a) => a.emit('ellipsoids-command', { on: true, probability: 0.9 }));
      must(near(await axis(), [0.25003, 0.3536, 0.50006]), `90 %: ${await axis()}`);
      must(!(await unnamed()).length, `without a name: ${await unnamed()}`);
      menu('Edit', 'Undo');
      must(await atomsAre(2), 'undo');
    });
    await test('coordinates in nm: a notice, and nothing changes unasked', async () => {
      const xyz = inHome('Documents', 'water-nm.xyz');
      fs.writeFileSync(xyz, '6\nwater\nO 0 0 0\nH 0.0757 0.0586 0\nH -0.0757 0.0586 0\nO 0 -0.29 0\nH 0.0757 -0.2314 0\nH -0.0757 -0.2314 0\n');
      win.webContents.send('open-file', xyz);
      const x = () => page((a) => a.active.molecule.atoms[1].pos[0]);
      must(await until(() => [...document.querySelectorAll('.toast')].some((t) => /look like nanometres/.test(t.textContent))), 'no notice');
      must(Math.abs(await x() - 0.0757) < 1e-9, 'changed unasked');
      await page(() => [...document.querySelectorAll('.toast button')].find((b) => b.textContent === 'Scale ×10').click());
      must(await until((a) => Math.abs(a.active.molecule.atoms[1].pos[0] - 0.757) < 1e-9 && a.active.molecule.bonds.length === 4), `after Scale ×10: ${await x()}`);
      menu('Edit', 'Undo');
      must(await until((a) => Math.abs(a.active.molecule.atoms[1].pos[0] - 0.0757) < 1e-9), 'undo');
    });
    await test('Never go online holds for the Crystallography Open Database', async () => {
      menu('Build', 'Name → Structure…');
      must(await until((a) => a.lookupDialog && document.querySelector('.lookup-status')), 'no dialog');
      await page((a) => { a.lookupDialog.lookup.setSource('cod'); });
      await page(() => { const i = document.querySelector('.modal input[type=search]'); i.focus(); i.value = ''; });
      await type('NaCl');
      must(await until(() => document.querySelector('.lookup-status').textContent === 'Press Enter to search'), 'it searches while typing');
      await press('Enter');
      must(await until(() => /never go online/.test(document.querySelector('.lookup-status').textContent)), await page(() => document.querySelector('.lookup-status').textContent));
      await press('Escape');
      must(await noModal(), 'still open');
    });
    await test('light and dark', async () => {
      const seen = {};
      for (const theme of ['light', 'dark']) {
        menu('Edit', 'Appearance…');
        must(await until(() => document.querySelector('.settings-dlg select')), 'no settings');
        await page((a, t) => { const s = [...document.querySelectorAll('.settings-dlg select')].find((x) => [...x.options].some((o) => o.value === 'dark')); s.value = t; s.dispatchEvent(new Event('change')); }, theme);
        must(await until((a, t) => document.documentElement.dataset.uiTheme === t, [theme]), theme);
        await sleep(350);
        // Light text on dark or the other way round, everywhere: no part keeps the colours of the other theme.
        seen[theme] = await page(() => {
          const lum = (c) => { const [r, g, b] = c.match(/[\d.]+/g).map(Number); return 0.2126 * r + 0.7152 * g + 0.0722 * b; };
          return Object.fromEntries(['#titlebar', '#library', '#inspector', '#results', '#statusbar', '.modal'].map((s) => [s, Math.round(lum(getComputedStyle(document.querySelector(s)).color))]));
        });
        await press('Escape');
        must(await noModal(), 'settings stay open');
      }
      for (const [s, l] of Object.entries(seen.light)) must(l < 110 && seen.dark[s] > 145, `${s}: text ${l} in light, ${seen.dark[s]} in dark`);
    });
  },

  // From the question to the start of the installer, in the running app (dev/update-test.js has the cases that must fail).
  async update() {
    const http = require('http'), crypto = require('crypto'), childProcess = require('child_process');
    const body = crypto.randomBytes(5_000_000), sha = crypto.createHash('sha256').update(body).digest('hex');
    const name = process.arch === 'arm64' ? 'VibeView-9.0.0-arm64-installer.exe' : 'VibeView-Setup-9.0.0.exe';
    let hold = true;
    const s = http.createServer((req, res) => {
      if (req.url.startsWith('/repos/')) {
        res.end(JSON.stringify([{ tag_name: 'windows-v9.0.0', html_url: 'https://github.com/ClevinLiju/VibeView/releases/tag/windows-v9.0.0', body: '', assets: [
          { name, size: body.length, digest: `sha256:${sha}`, browser_download_url: `${process.env.VIBEVIEW_UPDATE_SERVER}/ClevinLiju/VibeView/releases/download/windows-v9.0.0/${name}` }] }]));
        return;
      }
      res.setHeader('content-length', body.length);
      if (hold) res.write(body.subarray(0, 2_000_000)); else res.end(body);
    });
    await new Promise((r) => s.listen(Number(new URL(process.env.VIBEVIEW_UPDATE_SERVER).port), '127.0.0.1', r));
    const folders = () => fs.readdirSync(inHome('AppData/Roaming/VibeView')).filter((n) => /^update-\w{6}$/.test(n));
    await test('progress and Cancel in the status bar', async () => {
      answers = ['Download and Install'];
      menu('Help', 'Check for Updates…');
      must(await until(() => /9\.0\.0/.test(document.querySelector('#statusbar .act-title')?.textContent) && /^[1-9]\d*%$/.test(document.querySelector('#statusbar .activity .act-num').textContent)), 'no progress');
      await page(() => document.querySelector('#statusbar .act-cancel').click());
      must(await until(here(() => !folders().length)), 'the part file is still there');
      await sleep(200);
      must(asked.length === 1, `then asked: ${asked.at(-1).message}`);
    });
    await test('unsaved changes stop the update, then it quits and starts the installer', async () => {
      hold = false;
      await open('mol_ethanol.mol');
      menu('Edit', 'Select All'); menu('Edit', 'Delete Selection');
      await atomsAre(0);
      const started = [];
      let engineRuns = null;
      const realSpawn = childProcess.spawn;
      childProcess.spawn = (file, args, o) => {
        if (!/installer|Setup/i.test(file)) return realSpawn(file, args, o);
        started.push({ file, same: fs.readFileSync(file).equals(body), windows: BrowserWindow.getAllWindows().length });
        const p = new (require('events'))(); p.unref = () => {}; setImmediate(() => p.emit('spawn')); return p;
      };
      answers = ['Download and Install', 'Quit and Install', 'Cancel'];
      menu('Help', 'Check for Updates…');
      must(await until(here(() => asked.some((q) => /^Save changes/.test(q.message)))), 'the changes were not asked about');
      await sleep(400);
      must(!win.isDestroyed() && !started.length, 'Cancel did not stop it');
      // An ordinary quit afterwards must not start the installer that was called off.
      app.once('will-quit', () => { engineRuns = false; });
      answers = ['Download and Install', 'Quit and Install', 'Don\'t Save'];
      const over = new Promise((r) => app.once('quit', r));
      menu('Help', 'Check for Updates…');
      await Promise.race([over, sleep(12000)]);
      must(engineRuns === false, 'VibeView did not quit');
      must(started.length === 1 && started[0].same && started[0].windows === 0, JSON.stringify(started));
    });
  },
};

if (!parts[part]) { say(`usage: electron dev/ui-test.js ${Object.keys(parts).join('|')}`); app.exit(2); }
if (part === 'update') { process.env.VIBEVIEW_UPDATE_SERVER = `http://127.0.0.1:${20000 + (process.pid % 20000)}`; process.env.VIBEVIEW_UPDATE_CURRENT = '8.0.0'; }
app.on('window-all-closed', () => {});
require('../main/main.js');
ready.then(async () => {
  const dbg = win.webContents.debugger;   // the window counts as focused, so that focus and keys work
  dbg.attach('1.3');
  await dbg.sendCommand('Emulation.setFocusEmulationEnabled', { enabled: true });
  if (!await until((a) => !!(a?.active && a.engineInfo), [], 30000)) trouble('the engine did not start');
  say(`started in ${Math.round(process.uptime() * 1000)} ms`);
  await parts[part]();
  finish();
}).catch((e) => { trouble(e.stack); finish(); });
