'use strict';
// Crash reporting (macOS 7432581 CrashReporting / MolCompute CrashReport): after VibeView quit unexpectedly, or a part
// of it crashed (the window's renderer, the GPU process, the Swift engine), the next launch offers to report it on
// GitHub. "Report on GitHub…" opens a new issue in the browser with the version, Windows and a short log excerpt
// filled in (title prefixed "[Windows]", labels crash + windows), and copies the full report to the clipboard. The
// user reviews and edits the issue there; nothing is sent unless they submit it. User name, profile folder and
// computer name are scrubbed from everything. Help ▸ Report a Problem… opens an issue any time; Settings ▸ General ▸
// "Offer to report crashes on GitHub" (settings.json offerCrashReports) turns the offer off.
//
// How a crash is noticed:
//   - running.marker (main.js, also used by window restore) is still there at start: the last run never quit cleanly
//     (main process crash, killed, power loss…).
//   - crash-events.jsonl in %APPDATA%\VibeView: one line per crash during a run (render-process-gone,
//     child-process-gone, the engine exiting unexpectedly, an uncaught exception in the main process). Read and
//     cleared at the next start.
//   - Electron's crashReporter keeps minidumps locally (uploadToServer: false) in app.getPath('crashDumps'); the report
//     says one was written, "Show Report" opens the text and the folder, but dumps are never attached automatically.
//
// Testing: VIBEVIEW_CRASH_AUTO=print writes the headline and issue link to stdout instead of asking;
// VIBEVIEW_CRASH_DIR=dir keeps the state files in `dir` instead of %APPDATA%\VibeView.
const fs = require('fs');
const os = require('os');
const path = require('path');
const { atomicWrite } = require('./atomic-write');

const REPOSITORY = 'ClevinLiju/VibeView';
const MAX_URL = 7500;   // browsers and GitHub reject very long links (same limit as macOS)

// ---------- pure helpers (also used by dev/crash-test.js) ----------

/** Exit code; Windows NTSTATUS crash codes also in hex ("3221225477 = 0xC0000005", access violation). */
function fmtCode(c) {
  if (c == null) return '?';
  const n = Number(c);
  return Number.isInteger(n) && (n > 0xFFFF || n < 0) ? `${n} = 0x${(n >>> 0).toString(16).toUpperCase()}` : String(c);
}

function escapeRe(s) { return s.replace(/[.*+?^${}()|[\]\\]/g, '\\$&'); }

/** Replaces the profile folder, user name and computer name in `text` (any slash style, any case). */
function scrub(text, { home = os.homedir(), user = safeUser(), host = safeHost(), extraHomes = [] } = {}) {
  let t = String(text ?? '');
  const homes = new Set();
  for (const h of [home, process.env.USERPROFILE, ...extraHomes]) {
    if (!h || h.length < 4) continue;
    homes.add(h.replace(/\//g, '\\')); homes.add(h.replace(/\\/g, '/'));
    homes.add(h.replace(/\\/g, '\\\\'));   // JSON-escaped
  }
  for (const h of [...homes].sort((a, b) => b.length - a.length)) t = t.replace(new RegExp(escapeRe(h), 'gi'), '~');
  // Any other spelling of a profile folder: the short name in %TEMP% (C:\Users\JANEDO~1), %20 in file URLs, other users,
  // user names too short to replace everywhere.
  t = t.replace(/[a-z]:[\\/]{1,2}users[\\/]{1,2}(?!(?:public|default|all users)\b)[^\\/:*?"<>|\s]+/gi, '~');
  if (user && user.length > 2) t = t.replace(new RegExp(escapeRe(user), 'gi'), 'USER');
  if (host && host.length > 2) t = t.replace(new RegExp(escapeRe(host), 'gi'), 'COMPUTER');
  return t;
}
function safeUser() { try { return os.userInfo().username || process.env.USERNAME || ''; } catch { return process.env.USERNAME || ''; } }
function safeHost() { try { return os.hostname() || ''; } catch { return ''; } }

/** "Windows 11 Home 10.0.26300 (x64)". */
function windowsVersion() {
  let name = '';
  try { name = os.version?.() || ''; } catch { name = ''; }
  return `${name ? name + ' ' : ''}${os.release()} (${process.arch})`.trim();
}

/** GitHub "new issue" link; "+" and "&" in the values survive (encodeURIComponent). */
function newIssueURL({ repository = REPOSITORY, title = '', body = '', labels = [] } = {}) {
  // toWellFormed: text cut in the middle of an emoji or rare character makes encodeURIComponent throw.
  const enc = (s) => encodeURIComponent(String(s).toWellFormed());
  const q = [`title=${enc(title)}`, `body=${enc(body)}`];
  if (labels.length) q.push(`labels=${enc(labels.join(','))}`);
  return `https://github.com/${repository}/issues/new?${q.join('&')}`;
}

/** One line for the issue title (without the "[Windows]" prefix). */
function headline(report) {
  const ev = report.events?.[0];
  if (ev) {
    if (ev.kind === 'engine') return `Crash: the engine stopped (exit code ${fmtCode(ev.exitCode)})`;
    if (ev.kind === 'renderer') return `Crash: the window's renderer process (${ev.reason || 'gone'})`;
    if (ev.kind === 'child') return `Crash: the ${ev.type || 'child'} process (${ev.reason || 'gone'})`;
    if (ev.kind === 'exception') return `Crash: ${String(ev.message || 'uncaught exception').split('\n')[0].slice(0, 120)}`;
  }
  return 'Crash: VibeView quit unexpectedly';
}

function describeEvent(e) {
  const when = e.time ? `${e.time} ` : '';
  switch (e.kind) {
    case 'engine': return `${when}engine exited unexpectedly: code ${fmtCode(e.exitCode)}${e.signal ? ` signal ${e.signal}` : ''}`;
    case 'renderer': return `${when}renderer process gone: ${e.reason || '?'} (exit code ${fmtCode(e.exitCode)})`;
    case 'child': return `${when}${e.type || 'child'} process gone${e.name ? ` (${e.name})` : ''}: ${e.reason || '?'} (exit code ${fmtCode(e.exitCode)})`;
    case 'exception': return `${when}uncaught exception in the main process: ${String(e.message || '').split('\n')[0].slice(0, 300)}`;
    default: return `${when}${e.kind || 'event'}`;
  }
}

/** Markdown for the issue body. `logLines` are scrubbed already; fewer are kept when the link gets too long. */
function issueBody(report, { logLines = 30 } = {}) {
  let s = '**What were you doing when VibeView quit?**\n\n<!-- e.g. opened a .mol file, pressed Undo three times… -->\n\n';
  s += '**Details**\n\n';
  s += `- VibeView for Windows: ${report.version || 'development build'}\n`;
  s += `- Windows: ${report.windows || windowsVersion()}\n`;
  if (report.electron) s += `- Electron: ${report.electron}\n`;
  if (report.when) s += `- When: ${report.when}\n`;
  s += `- What happened: ${report.unexpectedQuit ? 'the app did not quit normally' : 'a part of the app crashed and was restarted'}\n`;
  for (const e of (report.events || []).slice(0, 6)) s += `- ${scrub(describeEvent(e))}\n`;
  if (report.dumps) s += `- Crash dump${report.dumps > 1 ? 's' : ''} written locally (not attached): ${report.dumps}\n`;
  const log = (report.log || []).slice(-logLines);
  if (log.length) s += `\n**Engine log (last ${log.length} lines)**\n\n\`\`\`\n${log.join('\n')}\n\`\`\`\n`;
  s += '\n<!-- The full report is on your clipboard (user name and folders hidden): paste it below if you\'re happy to share it. -->\n';
  return s;
}

/** The issue link for a crash, shortened (fewer log lines) to stay under MAX_URL characters. */
function crashIssueURL(report, { repository = REPOSITORY, maxLength = MAX_URL } = {}) {
  const title = `[Windows] ${headline(report)}`;
  const labels = ['crash', 'windows'];
  for (let n = 30; n >= 0; n -= 5) {
    const u = newIssueURL({ repository, title, body: issueBody(report, { logLines: n }), labels });
    if (u.length <= maxLength) return u;
  }
  return newIssueURL({ repository, title, body: issueBody({ ...report, log: [], events: (report.events || []).slice(0, 2) }), labels });
}

/** Plain-text full report (clipboard, "Show Report"). */
function fullReport(report) {
  let s = `VibeView for Windows crash report\n\n${headline(report)}\n\n`;
  s += `VibeView: ${report.version || 'development build'}\nWindows: ${report.windows || windowsVersion()}\n`;
  if (report.electron) s += `Electron: ${report.electron}\n`;
  if (report.when) s += `When: ${report.when}\n`;
  s += `Unexpected quit: ${report.unexpectedQuit ? 'yes' : 'no'}\n`;
  if (report.events?.length) s += `\nEvents:\n${report.events.map((e) => '  ' + scrub(describeEvent(e))).join('\n')}\n`;
  if (report.dumps) s += `\nCrash dumps (kept on this computer, not attached): ${report.dumps}\n`;
  if (report.fullLog?.length) s += `\nEngine log (${report.fullLog.length} lines):\n${report.fullLog.join('\n')}\n`;
  return s;
}

/** Last `n` lines of a text file, scrubbed. */
function tail(file, n) {
  try {
    const st = fs.statSync(file);
    const fd = fs.openSync(file, 'r');
    const len = Math.min(st.size, 256 * 1024);
    const buf = Buffer.alloc(len);
    fs.readSync(fd, buf, 0, len, st.size - len);
    fs.closeSync(fd);
    return buf.toString('utf8').split(/\r?\n/).filter(Boolean).slice(-n).map((l) => scrub(l).slice(0, 300));
  } catch { return []; }
}

// ---------- the app side ----------

class CrashReporting {
  /**
   * @param {{userDir: string, logDir: string, crashedLastRun: boolean, smoke: boolean, version: string,
   *          currentLog: () => string|null, settingsPath: string}} o
   */
  constructor(o) {
    this.o = o;
    this.dir = process.env.VIBEVIEW_CRASH_DIR || o.userDir;
    this.eventsPath = path.join(this.dir, 'crash-events.jsonl');
    this.lastPath = path.join(this.dir, 'crash-last.json');
    this.reportPath = path.join(this.dir, 'crash-report.txt');
    this.printOnly = (process.env.VIBEVIEW_CRASH_AUTO || '').toLowerCase() === 'print';
    this.active = !o.smoke || this.printOnly;
    this.checked = false;
    this.pending = null;
    if (!this.active) return;
    // The last run's events, then a fresh file for this run.
    let events = [];
    try { events = fs.readFileSync(this.eventsPath, 'utf8').split(/\r?\n/).filter(Boolean).map((l) => { try { return JSON.parse(l); } catch { return null; } }).filter(Boolean); } catch { /* none */ }
    try { fs.unlinkSync(this.eventsPath); } catch { /* none */ }
    const unexpectedQuit = !!o.crashedLastRun || (this.printOnly && process.env.VIBEVIEW_CRASH_UNEXPECTED === '1');
    if (unexpectedQuit || events.length) this.pending = this.makeReport({ unexpectedQuit, events });
  }

  /** Starts Electron's crash reporter (local minidumps only). Call before app ready. */
  static startDumps(crashReporter) {
    try { crashReporter.start({ uploadToServer: false, compress: true }); } catch { /* unsupported */ }
  }

  /** A crash during this run (kept for the next start). */
  record(e) {
    if (!this.active) return;
    const line = JSON.stringify({ time: new Date().toISOString(), ...e }) + '\n';
    try { fs.mkdirSync(this.dir, { recursive: true }); fs.appendFileSync(this.eventsPath, line); } catch { /* read-only */ }
  }

  /** Hooks: renderer / child processes gone, the engine stopping unexpectedly, uncaught exceptions. */
  watch({ app, engine }) {
    app.on('render-process-gone', (_e, _wc, d) => { if (d?.reason !== 'clean-exit') this.record({ kind: 'renderer', reason: d?.reason, exitCode: d?.exitCode }); });
    app.on('child-process-gone', (_e, d) => {
      if (!d || ['clean-exit', 'killed'].includes(d.reason)) return;
      this.record({ kind: 'child', type: d.type, name: d.name || d.serviceName, reason: d.reason, exitCode: d.exitCode });
    });
    engine.on('crashed', (d) => this.record({ kind: 'engine', exitCode: d?.code, signal: d?.signal, log: d?.logPath || null }));
    process.on('uncaughtException', (err) => {
      this.record({ kind: 'exception', message: scrub(String(err?.stack || err)).slice(0, 2000) });
      // Same as Electron's default: show it; the marker stays, so the next start knows.
      try { require('electron').dialog.showErrorBox('VibeView', `A JavaScript error occurred in the main process:\n\n${scrub(String(err?.stack || err))}`); } catch { /* headless */ }
    });
  }

  offerEnabled() {
    try { const s = JSON.parse(fs.readFileSync(this.o.settingsPath, 'utf8')); return s.offerCrashReports !== false; } catch { return true; }
  }
  setOfferEnabled(on) {
    try {
      let s = {};
      try { s = JSON.parse(fs.readFileSync(this.o.settingsPath, 'utf8')); } catch { s = {}; }
      s.offerCrashReports = !!on;
      atomicWrite(this.o.settingsPath, JSON.stringify(s, null, 1));
    } catch { /* read-only */ }
  }

  dumpCount(since) {
    try {
      const { app } = require('electron');
      const dir = app.getPath('crashDumps');
      let n = 0;
      const walk = (d, depth) => {
        for (const f of fs.readdirSync(d, { withFileTypes: true })) {
          const p = path.join(d, f.name);
          if (f.isDirectory() && depth < 3) walk(p, depth + 1);
          else if (/\.dmp$/i.test(f.name) && (!since || fs.statSync(p).mtimeMs >= since)) n++;
        }
      };
      walk(dir, 0);
      return n;
    } catch { return 0; }
  }

  /** The newest engine log other than this run's (the run that crashed), or the one an event names. */
  previousLog(events) {
    const named = events.map((e) => e.log).filter((p) => p && fs.existsSync(p)).pop();
    if (named) return named;
    try {
      const cur = this.o.currentLog?.();
      const logs = fs.readdirSync(this.o.logDir).filter((f) => /^engine-.*\.log$/.test(f)).map((f) => path.join(this.o.logDir, f))
        .filter((p) => !cur || path.resolve(p).toLowerCase() !== path.resolve(cur).toLowerCase()).sort();
      return logs.pop() || null;
    } catch { return null; }
  }

  makeReport({ unexpectedQuit, events }) {
    const log = this.previousLog(events);
    const when = events[0]?.time || (log ? (() => { try { return fs.statSync(log).mtime.toISOString(); } catch { return null; } })() : null);
    const since = when ? Date.parse(when) - 6 * 3600 * 1000 : null;
    return {
      version: this.o.version, windows: windowsVersion(), electron: process.versions.electron, when,
      unexpectedQuit, events, dumps: this.dumpCount(since),
      log: log ? tail(log, 30) : [], fullLog: log ? tail(log, 400) : [],
    };
  }

  /** Called once by the renderer after the window-restore question (macOS: after the restore alert). */
  async checkAtLaunch(win) {
    if (this.checked || !this.active) return null;
    this.checked = true;
    const r = this.pending;
    if (!r) return null;
    this.remember(r);
    if (this.printOnly) {
      process.stdout.write(`crash-report: [Windows] ${headline(r)}\n${crashIssueURL(r)}\n`);
      return { offered: true, printed: true };
    }
    if (!this.offerEnabled()) return { offered: false };
    const disableOffer = await this.offer(r, win);
    // The renderer owns settings.json: it stores the choice (otherwise its next save would undo it).
    return { offered: true, disableOffer };
  }

  remember(r) {
    try { fs.mkdirSync(this.dir, { recursive: true }); fs.writeFileSync(this.lastPath, JSON.stringify({ time: new Date().toISOString(), report: r })); } catch { /* read-only */ }
  }

  async offer(r, win) {
    const { dialog } = require('electron');
    const res = await dialog.showMessageBox(win || undefined, {
      type: 'warning', title: 'VibeView',
      message: r.unexpectedQuit ? 'VibeView quit unexpectedly last time' : 'A part of VibeView crashed last time',
      detail: 'Reporting it helps get it fixed. Report on GitHub opens a new issue in your browser with the version, '
        + 'Windows and a short log excerpt filled in (your user name and folders are hidden), and copies the full report '
        + 'to the clipboard. Nothing is sent until you submit the issue; you can read and edit everything first, and add '
        + `what you were doing when it happened.\n\n${headline(r)}`,
      buttons: ['Report on GitHub…', 'Not Now', 'Show Report'], defaultId: 0, cancelId: 1, noLink: true,
      checkboxLabel: "Don't offer to report crashes", checkboxChecked: false,
    });
    if (res.checkboxChecked) this.setOfferEnabled(false);
    if (res.response === 0) this.report(r);
    else if (res.response === 2) this.show(r);
    return !!res.checkboxChecked;
  }

  /** Copies the full report and opens the pre-filled issue. */
  report(r) {
    const { clipboard, shell } = require('electron');
    try { clipboard.writeText(fullReport(r)).catch(() => {}); } catch { /* no clipboard */ }
    shell.openExternal(crashIssueURL(r));
  }

  /** Writes the full report to crash-report.txt and opens it (and the dumps folder when there are dumps). */
  show(r) {
    const { shell, app } = require('electron');
    try { fs.mkdirSync(this.dir, { recursive: true }); fs.writeFileSync(this.reportPath, fullReport(r).replace(/\n/g, '\r\n')); shell.openPath(this.reportPath); } catch { /* read-only */ }
    if (r.dumps) { try { shell.openPath(app.getPath('crashDumps')); } catch { /* none */ } }
  }

  /** Help ▸ Report a Problem…: offers the last crash when it is recent, else a blank issue with the details. */
  async reportProblem(win) {
    const { dialog, shell } = require('electron');
    let last = null;
    try { const j = JSON.parse(fs.readFileSync(this.lastPath, 'utf8')); if (Date.now() - Date.parse(j.time) < 3 * 86400 * 1000) last = j.report; } catch { last = null; }
    if (last) {
      const res = await dialog.showMessageBox(win || undefined, {
        type: 'question', title: 'VibeView', message: 'Include the last crash?',
        detail: `VibeView crashed recently: ${headline(last)}`, buttons: ['Report the Crash', 'Something Else', 'Cancel'], defaultId: 0, cancelId: 2, noLink: true,
      });
      if (res.response === 2) return;
      if (res.response === 0) { this.report(last); return; }
    }
    const body = '**What happened, and what did you expect?**\n\n<!-- steps to reproduce, and the file if it\'s about opening one -->\n\n'
      + `**Details**\n\n- VibeView for Windows: ${this.o.version || 'development build'}\n- Windows: ${windowsVersion()}\n`;
    shell.openExternal(newIssueURL({ title: '[Windows] ', body, labels: ['windows'] }));
  }
}

module.exports = { CrashReporting, scrub, newIssueURL, crashIssueURL, issueBody, headline, fullReport, windowsVersion, REPOSITORY };
