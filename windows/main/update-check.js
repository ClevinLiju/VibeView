'use strict';
// Update check (macOS 45c7706: UpdateChecker.swift + MolCompute UpdateCheck.swift), Windows flavour.
//
// The Windows builds are GitHub releases tagged `windows-vX.Y.Z` on ClevinLiju/VibeView. They are not marked
// "latest" (the macOS release is), so /releases/latest can't be used: the check lists the releases and takes the
// newest non-draft, non-prerelease `windows-v*` tag, then compares it with the app version (windows/package.json).
//
// Once a day at launch (Settings ▸ General ▸ "Check for updates automatically", settings.json `checkForUpdates`)
// and from Help ▸ Check for Updates…. A newer release is offered with "Download and Install" (update-install.js; only in
// an installed VibeView, not in the portable one), "View Release" (opens the release page in the browser), Later, or Skip
// This Version. One anonymous GET of the public release list with a generic User-Agent; nothing about the user or the PC
// is sent. All questions are the main process's own message boxes, so nothing in the page, and no agent, can answer them.
//
// Test hooks: VIBEVIEW_UPDATE_AUTO=print checks at launch (also in smoke mode, ignoring the daily limit) and writes
// the result to stdout instead of asking; VIBEVIEW_UPDATE_CURRENT=0.6.0 pretends to be that version. In a development
// build VIBEVIEW_UPDATE_SERVER=http://127.0.0.1:<port> stands in for GitHub (dev/update-test.js).
const fs = require('fs');
const path = require('path');
const { atomicWrite } = require('./atomic-write');
const installer = require('./update-install');

const { REPOSITORY } = installer;
const TAG_PREFIX = 'windows-v';
const DAY_MS = 20 * 3600 * 1000;   // "once a day": macOS waits 20 h so a morning launch isn't skipped

/** Numeric components of a version ("windows-v0.6.10-beta" → [0, 6, 10]). */
function components(v) {
  let s = String(v || '').trim();
  if (s.toLowerCase().startsWith(TAG_PREFIX)) s = s.slice(TAG_PREFIX.length);
  if (/^v/i.test(s)) s = s.slice(1);
  const core = (s.match(/^[0-9.]*/) || [''])[0];
  return core.split('.').filter((x) => x !== '').map(Number).filter((n) => Number.isInteger(n));
}

/** True when `candidate` is later than `current` (0.6.10 > 0.6.9; missing parts count as 0). */
function isNewer(candidate, current) {
  const a = components(candidate), b = components(current);
  if (!a.length || !b.length) return false;
  for (let k = 0; k < Math.max(a.length, b.length); k++) {
    const x = a[k] || 0, y = b[k] || 0;
    if (x !== y) return x > y;
  }
  return false;
}

/** The newest Windows release in GitHub's release list JSON (array), or null. */
function newestWindowsRelease(list, server = null) {
  if (!Array.isArray(list)) return null;
  let best = null;
  for (const r of list) {
    if (!r || r.draft || r.prerelease || typeof r.tag_name !== 'string' || !r.tag_name.toLowerCase().startsWith(TAG_PREFIX)) continue;
    const version = r.tag_name.slice(TAG_PREFIX.length).replace(/^v/i, '');
    if (!components(version).length || typeof r.html_url !== 'string' || !/^https:\/\/github\.com\//.test(r.html_url)) continue;
    if (best && !isNewer(version, best.version)) continue;
    best = { version, tag: r.tag_name, pageURL: r.html_url, install: installer.installerOf(r, version, { server }), notes: String(r.body || ''), published: r.published_at || null };
  }
  return best;
}

/** The first few lines of release notes, plain enough for a message box (UpdateCheck.summary). */
function summary(notes, maxLines = 6, maxLength = 500) {
  const lines = String(notes || '').replace(/\r/g, '').split('\n').map((l) => l.trim())
    .filter((l) => l && !l.startsWith('<!--'))
    .map((l) => l.replace(/^#+/, '').replace(/\*\*/g, '').trim());
  let out = lines.slice(0, maxLines).join('\n');
  if (out.length > maxLength) out = out.slice(0, maxLength) + '…';
  else if (lines.length > maxLines) out += '\n…';
  return out;
}

async function fetchReleases({ timeoutMs = 10000, server = null } = {}) {
  const url = `${server || 'https://api.github.com'}/repos/${REPOSITORY}/releases?per_page=50`;
  const ctl = new AbortController();
  const t = setTimeout(() => ctl.abort(), timeoutMs);
  try {
    let doFetch = globalThis.fetch;
    try { const { net } = require('electron'); if (net?.fetch) doFetch = net.fetch.bind(net); } catch { /* plain Node (tests) */ }
    const res = await doFetch(url, { signal: ctl.signal, headers: { Accept: 'application/vnd.github+json', 'User-Agent': 'VibeView-update-check' } });
    if (res.status === 404) return [];
    if (!res.ok) throw new Error(`GitHub answered HTTP ${res.status}`);
    return await res.json();
  } catch (e) {
    if (e?.name === 'AbortError') throw new Error('GitHub did not answer in time.');
    if (/HTTP \d+/.test(e?.message || '')) throw e;
    throw new Error("GitHub couldn't be reached. Check the internet connection.");
  } finally { clearTimeout(t); }
}

class UpdateChecker {
  /** @param {{userDir: string, settingsPath: string, version: string, smoke: boolean, isPackaged: boolean, neverOnline?: () => boolean,
   *   quitThen?: (run: () => Promise<void>) => void, onProgress?: (p: {version: string, received: number, total: number}|null) => void}} o
   *  quitThen: the usual way of quitting, with its questions; `run` is called once VibeView has quit, or never. */
  constructor(o) {
    this.o = o;
    this.statePath = path.join(o.userDir, 'update-check.json');
    this.printOnly = (process.env.VIBEVIEW_UPDATE_AUTO || '').toLowerCase() === 'print';
    this.server = o.isPackaged ? null : process.env.VIBEVIEW_UPDATE_SERVER || null;
    this.downloading = null;   // AbortController
    this.downloaded = null;    // update-install.js download()
  }

  /** The running version; nil for development builds (unless VIBEVIEW_UPDATE_CURRENT stands in). */
  currentVersion() {
    if (process.env.VIBEVIEW_UPDATE_CURRENT) return process.env.VIBEVIEW_UPDATE_CURRENT;
    return this.o.isPackaged ? this.o.version : null;
  }

  /** Whether this copy can be updated by the installer: the portable one and development builds have no uninstaller. */
  canInstall(r) {
    if (!r.install) return false;
    if (!this.o.isPackaged) return !!this.server;
    return isNewer(r.version, this.o.version) && fs.existsSync(path.join(path.dirname(process.execPath), 'Uninstall VibeView.exe'));
  }

  enabled() {
    try { return JSON.parse(fs.readFileSync(this.o.settingsPath, 'utf8')).checkForUpdates !== false; } catch { return true; }
  }

  readState() { try { return JSON.parse(fs.readFileSync(this.statePath, 'utf8')) || {}; } catch { return {}; } }
  writeState(patch) {
    try { fs.mkdirSync(this.o.userDir, { recursive: true }); atomicWrite(this.statePath, JSON.stringify({ ...this.readState(), ...patch }, null, 1)); } catch { /* read-only profile */ }
  }

  /** Once at launch, a few seconds after the window is up (after the restore and crash questions). */
  scheduleAtLaunch(getWindow, delayMs = 8000) {
    if (this.scheduled) return;   // renderer:ready again after a reload
    this.scheduled = true;
    if (!this.o.smoke) installer.cleanUp(this.o.userDir);   // the installer of the last update
    if (!this.printOnly && (this.o.smoke || !this.enabled() || !this.currentVersion())) return;
    if (!this.printOnly) {
      const last = Date.parse(this.readState().lastCheck || '');
      const age = Date.now() - last;
      if (age >= 0 && age < DAY_MS) return;   // a time in the future (the clock was wrong) doesn't count
    }
    setTimeout(() => { this.check({ manual: false, win: getWindow() }).catch(() => {}); }, this.printOnly ? 0 : delayMs);
  }

  /** Checks now. `manual`: also reports "up to date" and errors, and ignores a skipped version. */
  async check({ manual, win }) {
    const { dialog } = require('electron');
    const info = (message, detail) => dialog.showMessageBox(win || undefined, { type: 'info', title: 'VibeView', message, detail, buttons: ['OK'], noLink: true });
    const current = this.currentVersion();
    if (this.o.neverOnline?.()) { if (manual) await info('VibeView is set to never go online', 'Turn that off in Settings ▸ General ▸ Confidential to check for updates.'); return null; }
    if (this.downloading) { if (manual) await info('An update is being downloaded', 'The status bar shows how far it is.'); return null; }
    if (!current) { if (manual) await info('This is a development build', 'Updates are checked in the installed app.'); return null; }
    let r;
    try {
      r = newestWindowsRelease(await fetchReleases({ server: this.server }), this.server);
      this.writeState({ lastCheck: new Date().toISOString() });   // not when offline: the next start tries again
    } catch (e) {
      if (this.printOnly) process.stdout.write(`update-check: failed ${e.message}\n`);
      if (manual) await info("Couldn't check for updates", e.message);
      return null;
    }
    const newer = !!r && isNewer(r.version, current);
    if (this.printOnly) {
      process.stdout.write(`update-check: current ${current}, latest ${r ? r.version : 'none'}, newer ${newer}\n${r ? r.pageURL : ''}\n`);
      return r;
    }
    if (!r) { if (manual) await info('No Windows releases found', ''); return null; }
    if (!newer) { if (manual) await info('VibeView is up to date', `You have the newest version, ${current}.`); return r; }
    if (!manual && this.readState().skippedVersion === r.version) return r;
    await this.offer(r, current, win);
    return r;
  }

  async offer(r, current, win) {
    const { dialog, shell } = require('electron');
    const notes = summary(r.notes);
    const canInstall = this.canInstall(r);
    const asset = process.arch === 'arm64' ? `VibeView-${r.version}-arm64-installer.exe` : `VibeView-Setup-${r.version}.exe`;
    const how = canInstall
      ? `“Download and Install” gets the installer (${Math.round(r.install.installer.size / 1048576)} MB) from this release on GitHub, checks it, and asks again before it starts.`
      : `The release page has the installer (${asset}); run it to update.`;
    const res = await dialog.showMessageBox(win || undefined, {
      type: 'info', title: 'VibeView',
      message: `VibeView ${r.version} for Windows is available`,
      detail: `You have ${current}. ${how}` + (notes ? `\n\n${notes}` : ''),
      buttons: [...(canInstall ? ['Download and Install'] : []), 'View Release', 'Later', 'Skip This Version'], defaultId: 0, cancelId: canInstall ? 2 : 1, noLink: true,
    });
    const answer = res.response - (canInstall ? 1 : 0);
    if (answer < 0) await this.install(r, win);
    else if (answer === 0) shell.openExternal(r.pageURL);
    else if (answer === 2) this.writeState({ skippedVersion: r.version });
  }

  /** Downloads and checks the installer, asks once more, then quits VibeView in the usual way and starts it. */
  async install(r, win) {
    const { dialog, net } = require('electron');
    if (this.downloading) return;
    const ask = (o) => dialog.showMessageBox(win && !win.isDestroyed() ? win : undefined, { title: 'VibeView', noLink: true, ...o });
    if (this.downloaded?.version !== r.version || !fs.existsSync(this.downloaded.file)) {
      this.downloading = new AbortController();
      const { signal } = this.downloading;
      let percent = 0;
      try {
        this.downloaded = null;
        this.o.onProgress?.({ version: r.version, received: 0, total: r.install.installer.size });
        this.downloaded = await installer.download({ net, target: r.install, userDir: this.o.userDir, server: this.server, signal,
          onProgress: (received, total) => {
            if (this.o.neverOnline?.()) this.cancelDownload();   // switched on meanwhile
            const p = Math.floor((100 * received) / total);
            if (p !== percent) { percent = p; this.o.onProgress?.({ version: r.version, received, total }); }
          } });
      } catch (e) {
        if (signal.aborted) return;
        const res = await ask({ type: 'error', message: 'The update was not installed', detail: `${e.message}\n\nVibeView was not changed. The release page has the installer too.`,
          buttons: ['View Release', 'Close'], defaultId: 1, cancelId: 1 });
        if (res.response === 0) require('electron').shell.openExternal(r.pageURL);
        return;
      } finally { this.downloading = null; this.o.onProgress?.(null); }
    }
    const update = this.downloaded;
    const res = await ask({ type: 'question', message: `Quit VibeView and install version ${r.version}?`,
      detail: `The installer is downloaded, and its size and checksum are the ones GitHub gives for this release. The installer is not signed with a certificate, so Windows can’t confirm who made it.\n\nVibeView asks about unsaved documents and running calculations before it quits; then the installer opens.`,
      buttons: ['Quit and Install', 'Not Now'], defaultId: 0, cancelId: 1 });
    if (res.response === 0) this.o.quitThen?.(() => installer.start(update));
  }

  /** The Cancel button of the download, and quitting. */
  cancelDownload() { this.downloading?.abort(); }
}

module.exports = { UpdateChecker, components, isNewer, newestWindowsRelease, summary, REPOSITORY };
