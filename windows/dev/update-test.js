'use strict';
// "Download and Install" (main/update-install.js, main/update-check.js) against a made-up GitHub on this computer:
//   npx electron dev/update-test.js
const { app, net, dialog, shell } = require('electron');
const fs = require('fs');
const os = require('os');
const path = require('path');
const http = require('http');
const crypto = require('crypto');
const childProcess = require('child_process');
const updateInstall = require('../main/update-install');
const { UpdateChecker, newestWindowsRelease } = require('../main/update-check');

let failures = 0;
const check = (name, ok, detail = '') => { console.log(`${ok ? 'PASS' : 'FAIL'}  ${name}${detail !== '' ? '  ' + detail : ''}`); if (!ok) failures++; };
const sha = (b) => crypto.createHash('sha256').update(b).digest('hex');
const base = fs.mkdtempSync(path.join(os.tmpdir(), 'vv-update-test-'));
app.setPath('userData', path.join(base, 'electron'));   // nothing of this run in the real profile
const userDir = path.join(base, 'VibeView');
fs.mkdirSync(userDir);
const leftovers = () => fs.readdirSync(userDir).filter((n) => n.startsWith('update-') && n !== 'update-check.json');

const good = crypto.randomBytes(300_000);
const other = crypto.randomBytes(300_000);
const NAME = process.arch === 'arm64' ? 'VibeView-9.0.0-arm64-installer.exe' : 'VibeView-Setup-9.0.0.exe';
const DIR = '/ClevinLiju/VibeView/releases/download/windows-v9.0.0/';

/** What the stand-in answers for the installer and for the checksum list. */
let installer = null, sums = null, releases = null;
let requests = 0;
const handler = (req, res) => {
  requests++;
  if (req.url.startsWith('/repos/')) { res.setHeader('content-type', 'application/json'); res.end(JSON.stringify(releases)); return; }
  if (req.url === DIR + 'SHA256SUMS.txt') { sums(res); return; }
  if (req.url === DIR + NAME || req.url === '/elsewhere') { installer(res, req); return; }
  res.statusCode = 404; res.end();
};
const send = (body) => (res) => { res.setHeader('content-length', body.length); res.end(body); };

async function main() {
  const listen = (s) => new Promise((r) => s.listen(0, '127.0.0.1', () => r(`http://127.0.0.1:${s.address().port}`)));
  const s1 = http.createServer(handler), s2 = http.createServer(handler);
  const server = await listen(s1), foreign = await listen(s2);

  const release = ({ tag = 'windows-v9.0.0', digest = `sha256:${sha(good)}`, size = good.length, list = false, url = null, name = NAME } = {}) => ({
    tag_name: tag, html_url: `https://github.com/ClevinLiju/VibeView/releases/tag/${tag}`, body: 'Notes', assets: [
      { name, size, digest, browser_download_url: url || `${server}/ClevinLiju/VibeView/releases/download/${tag}/${name}` },
      ...(list ? [{ name: 'SHA256SUMS.txt', size: 100, browser_download_url: `${server}${DIR}SHA256SUMS.txt` }] : []),
    ] });
  /** Downloads that release; resolves to {update} or {error}. */
  const get = async (r, o = {}) => {
    const target = newestWindowsRelease([r], server)?.install;
    if (!target) return { error: 'no installer' };
    try { return { update: await updateInstall.download({ net, target, userDir, server, ...o }) }; } catch (e) { return { error: e.message }; }
  };
  const refused = async (name, r, pattern, o) => {
    const { error, update } = await get(r, o);
    check(name, !update && pattern.test(error) && !leftovers().length, error || 'was accepted');
  };

  // ---------- the file ----------
  installer = send(good);
  let r = await get(release());
  check('good file, digest only', !!r.update && fs.readFileSync(r.update.file).equals(good) && path.dirname(path.dirname(r.update.file)) === userDir, r.error);
  sums = send(Buffer.from(`${sha(other)}  VibeView-9.0.0-x64.zip\n${sha(good)}  ${NAME}\n`));
  r = await get(release({ list: true }));
  check('good file, digest and list', !!r.update && leftovers().length === 1, r.error);   // the one before is gone
  r = await get(release({ list: true, digest: null }));
  check('good file, list only', !!r.update, r.error);
  const seen = [];
  await get(release(), { onProgress: (n, total) => seen.push(n / total) });
  check('progress', seen.length > 0 && seen.at(-1) === 1 && seen.every((x, i) => !i || x >= seen[i - 1]));
  updateInstall.cleanUp(userDir);
  check('clean up', !leftovers().length);

  installer = send(other);
  await refused('wrong hash', release(), /checksum/);
  installer = send(good.subarray(0, 1000));
  await refused('truncated, honest length', release(), /incomplete/);
  installer = (res) => { res.setHeader('content-length', good.length); res.write(good.subarray(0, 100_000), () => res.destroy()); };
  await refused('truncated, connection cut', release(), /cut off|failed/);
  installer = (res) => { res.write(good); res.end(good); };
  await refused('longer than announced', release(), /larger/);
  installer = (res) => { res.statusCode = 500; res.end(good); };
  await refused('server error', release(), /HTTP 500/);
  await refused('no checksum anywhere', release({ digest: null }), /no checksum/);
  await refused('unknown kind of digest', release({ digest: 'md5:abc' }), /no checksum/);
  await refused('too large', release({ size: 600 * 1024 * 1024 }), /larger/);
  installer = send(good);
  await refused('disk full', release(), /disk space/, { freeBytes: () => 1e6 });
  sums = send(Buffer.from(`${sha(other)}  ${NAME}\n`));
  await refused('digest and list disagree', release({ list: true }), /don’t agree/);
  sums = send(Buffer.from(`${sha(good)}  another.exe\n`));
  await refused('not in the list', release({ list: true }), /missing/);
  sums = (res) => { res.statusCode = 404; res.end(); };
  await refused('list can’t be read', release({ list: true }), /HTTP 404/);

  // ---------- addresses ----------
  installer = (res, req) => { if (req.url === '/elsewhere') send(good)(res); else { res.statusCode = 302; res.setHeader('location', '/elsewhere'); res.end(); } };
  r = await get(release());
  check('redirect on the same server', !!r.update, r.error);
  updateInstall.cleanUp(userDir);
  installer = (res, req) => { if (req.url === '/elsewhere') send(good)(res); else { res.statusCode = 302; res.setHeader('location', `${foreign}/elsewhere`); res.end(); } };
  requests = 0;
  await refused('redirect to a foreign host', release(), /redirected/);
  check('the foreign host was not asked', requests === 1, requests);
  installer = (res) => { res.statusCode = 302; res.setHeader('location', DIR + NAME); res.end(); };
  await refused('endless redirect', release(), /redirected|failed/);
  await refused('file of another repository', release({ url: `${server}/Someone/VibeView/releases/download/windows-v9.0.0/${NAME}` }), /no installer/);
  await refused('file of another architecture', release({ name: process.arch === 'arm64' ? 'VibeView-Setup-9.0.0.exe' : 'VibeView-9.0.0-arm64-installer.exe' }), /no installer/);
  const { allowed } = updateInstall._test;
  check('GitHub’s addresses only', allowed('https://github.com/a') && allowed('https://release-assets.githubusercontent.com/a?b') && !allowed('http://github.com/a')
    && !allowed('https://github.com.example.org/a') && !allowed('https://github.com:444/a') && !allowed('https://github.com@example.org/a') && !allowed('https://gist.githubusercontent.com/a')
    && !allowed('file:///c:/a') && !allowed(`${server}/a`));

  // ---------- cancel ----------
  installer = (res) => { res.setHeader('content-length', good.length); res.write(good.subarray(0, 100_000)); };   // and no more
  const stop = new AbortController();
  await refused('cancelled', release(), /^cancelled$/, { signal: stop.signal, onProgress: () => stop.abort() });
  await refused('cancelled before the first byte', release(), /^cancelled$/, { signal: AbortSignal.timeout(300), onProgress: () => {} });

  // ---------- start ----------
  const started = [];
  const realSpawn = childProcess.spawn;
  childProcess.spawn = (file, args) => { started.push([file, args]); const p = new (require('events'))(); p.unref = () => {}; setImmediate(() => p.emit('spawn')); return p; };
  installer = send(good);
  const { update } = await get(release());
  await updateInstall.start(update);
  check('started', started.length === 1 && started[0][0] === update.file);
  fs.writeFileSync(update.file, other);
  const swapped = await updateInstall.start(update).then(() => null, (e) => e.message);
  check('swapped after the check', /changed/.test(swapped) && started.length === 1, swapped);
  childProcess.spawn = realSpawn;

  // ---------- the questions ----------
  const asked = [];
  let answers = [];
  dialog.showMessageBox = async (_win, o) => { asked.push(o); return { response: o.buttons.indexOf(answers.shift()) }; };
  const opened = [];
  shell.openExternal = async (u) => { opened.push(u); };
  process.env.VIBEVIEW_UPDATE_SERVER = server;
  let quits = [], offline = false;
  const checker = (current, o = {}) => {
    process.env.VIBEVIEW_UPDATE_CURRENT = current;
    return new UpdateChecker({ userDir, settingsPath: path.join(userDir, 'settings.json'), version: '9.0.0', smoke: false, isPackaged: false, neverOnline: () => offline, quitThen: (run) => quits.push(run), ...o });
  };
  const run = async (c, ...a) => { asked.length = 0; quits = []; answers = a; await c.check({ manual: true, win: null }); };
  updateInstall.cleanUp(userDir);
  releases = [release()];
  let c = checker('8.0.0');
  await run(c, 'Download and Install', 'Quit and Install');
  check('downloads, asks again, quits', asked.length === 2 && quits.length === 1 && leftovers().length === 1, asked.map((o) => o.message).join(' | '));
  check('says that it is not signed', /not signed/.test(asked[1]?.detail));
  requests = 0;
  await run(c, 'Download and Install', 'Not Now');
  check('“Not Now” keeps the file and starts nothing', quits.length === 0 && requests === 1 && leftovers().length === 1, `${requests} requests`);
  installer = send(other); updateInstall.cleanUp(userDir);
  await run(c, 'Download and Install', 'Close');
  check('a bad file is reported and never offered', asked.length === 2 && /checksum/.test(asked[1].detail) && quits.length === 0 && !leftovers().length);
  await run(c, 'View Release');
  check('view release', opened.length === 1 && opened[0].endsWith('/windows-v9.0.0') && asked.length === 1);
  await run(checker('9.0.0'));
  check('same version', asked.length === 1 && /up to date/.test(asked[0].message));
  await run(checker('10.0.0'));
  check('older version is never offered', asked.length === 1 && /up to date/.test(asked[0].message));
  // An installed copy ignores the stand-in, and one without an uninstaller is the portable one.
  const packaged = checker('8.0.0', { isPackaged: true });
  check('installed app: no other server', packaged.server === null);
  check('portable or already newer: no installer', !packaged.canInstall({ version: '9.0.1', install: {} }) && !packaged.canInstall({ version: '9.0.0', install: {} }));
  delete process.env.VIBEVIEW_UPDATE_SERVER;
  c = checker('8.0.0');
  check('development build: no installer', !c.canInstall({ version: '9.0.0', install: {} }));
  offline = true; requests = 0;
  process.env.VIBEVIEW_UPDATE_SERVER = server;
  await run(checker('8.0.0'));
  check('never go online', asked.length === 1 && /never go online/.test(asked[0].message) && requests === 0);
  s1.closeAllConnections(); s2.closeAllConnections();
}

app.whenReady().then(main).catch((e) => { console.log(`FAIL  ${e.stack}`); failures++; }).finally(() => {
  try { fs.rmSync(base, { recursive: true, force: true }); } catch { /* Electron still has its folder open */ }
  console.log(failures ? `${failures} failed` : 'update: all passed');
  app.exit(failures ? 1 : 0);
});
