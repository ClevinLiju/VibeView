'use strict';
// Local control endpoint for AI agents (Windows port of the macOS AgentServer.swift).
//
// The MCP server (windows/mcp/vibeview-mcp.js, which Claude Code / Desktop, Gemini CLI, Codex CLI, Cursor, LM Studio
// and other MCP clients launch) talks to the running app through a named pipe, \\.\pipe\vibeview-agent-<user>.
// Off until the user turns on "Allow AI agents to control VibeView" (Edit ▸ AI Agents…), or VIBEVIEW_AGENTS=1.
//
// Only the current user can drive the app: each request carries a random token that the app writes to
// %APPDATA%\VibeView\agent-token (a folder only this user can read) every time the pipe opens; requests from programs
// that don't know it are refused. The token itself needn't cross the pipe (another account could have opened a pipe of this
// name first): `hello {nonce: c}` → {nonce: s, proof: HMAC-SHA256(token, "vibeview-app:c:s")} shows that VibeView is at the
// other end, and requests then carry "proof": HMAC-SHA256(token, "vibeview-client:c:s") instead of "token". Nothing listens on the network. With VIBEVIEW_PIPE (tests) the file is agent-token-<pipe name>, so a
// test run doesn't lock the user's own VibeView out.
//
// Wire format: one JSON object per line. Request {"id": 1, "method": "run", "params": {...}, "token": "…"};
// reply {"id": 1, "result": {...}} or {"id": 1, "error": {"code": "...", "message": "..."}}.
// With "progress": true in the request, lines {"id": 1, "progress": {"seconds": 3, "message": "…"}} come before the reply,
// one a second. {"id": 2, "method": "cancel", "params": {"id": 1}} on the same connection stops request 1: it is dropped
// while it waits (for its turn or the user's answer), and a command line stops at the command that is running, which then
// changes nothing; other requests finish. Request 1 still gets its reply ("cancelled" when it was stopped).
// Methods: ping, state, commands, run, load_smiles, open, screenshot, draw, structure, compare. Everything except
// ping and the file check of `open` runs in the renderer (renderer/src/agent.js), which owns the documents.
//
// Permission levels (enforced here, before the renderer sees a request):
//   "safe" (View & build, default): no command that writes files, starts programs, lists folders or closes documents
//   (save/write, export, convert, xtb, close, ls/dir, autoopt except `autoopt off`, draw [numbers|mono] <file>).
//   The engine's own check (MolCommand AgentPolicy.swift, `command.agentRefusal`, which knows every alias and
//   prefix) runs too when main.js passes `engineCheck`.  "ask" (Ask me): what "safe" refuses
//   is put to the user, who allows it once or not. "full" (Full control): everything.
//   Full control ends (back to "safe") when VibeView closes, after an hour, or never, as the user chose. agents.json only
//   says "full" when it never ends; an hour is kept as "fullUntil", and until VibeView closes only in memory.

const net = require('net');
const fs = require('fs');
const os = require('os');
const path = require('path');
const crypto = require('crypto');
const { atomicWrite } = require('./atomic-write');

const BLOCKED_IN_SAFE_MODE = new Set(['save', 'write', 'export', 'convert', 'xtb', 'close', 'ls', 'dir', 'name', 'identify', 'cluster']);
const AUTOOPT_NAMES = new Set(['autoopt', 'autooptimise', 'autooptimize']);
const ORBITAL_NAMES = new Set(['orbital', 'mo']);
const AUTOOPT_OFF = new Set(['off', '0', 'false']);
const DRAW_FILE_EXT = /\.(svg|png|pdf|cdxml|mol)$/i;
const LEVELS = new Set(['safe', 'ask', 'full']);
const FULL_ENDS = new Set(['close', 'hour', 'never']);
const HOUR_MS = 60 * 60_000;
const PROGRESS_MS = 1000;
const MAX_CONNECTIONS = 32;
const GREETING_TIMEOUT_MS = 30_000;   // to show the token
const IDLE_TIMEOUT_MS = 10 * 60_000;
const MAX_LOG_BYTES = 1024 * 1024;
const REQUEST_TIMEOUT_MS = 120_000;
const MAX_REQUEST_CHARS = 8 * 1024 * 1024;   // requests are small JSON lines; more than this without a line break isn't one

function userName() {
  let n = '';
  try { n = os.userInfo().username; } catch { n = process.env.USERNAME || 'user'; }
  return String(n || 'user').replace(/[^A-Za-z0-9._-]+/g, '_').slice(0, 64) || 'user';
}

/** The pipe the app listens on (VIBEVIEW_PIPE overrides; must match vibeview-mcp.js). */
function pipePath() {
  const p = process.env.VIBEVIEW_PIPE;
  if (p) return p.startsWith('\\\\') ? p : `\\\\.\\pipe\\${p}`;
  return process.platform === 'win32' ? `\\\\.\\pipe\\vibeview-agent-${userName()}` : path.join(os.tmpdir(), `vibeview-agent-${userName()}.sock`);
}

/** Name of the token file in %APPDATA%\VibeView (must match vibeview-mcp.js). */
function tokenFileName() {
  const p = process.env.VIBEVIEW_PIPE;
  return p ? `agent-token-${p.replace(/[^A-Za-z0-9._-]+/g, '_')}` : 'agent-token';
}

/** The commands of a line as the window runs them (renderer agent.js splitCommands: at ';' and line breaks outside
 *  quotes, where a backslash escapes only inside quotes). */
function splitCommands(line) {
  const parts = []; let cur = ''; let q = null;
  for (let i = 0; i < line.length; i++) {
    const c = line[i];
    if (q) { if (c === '\\' && i + 1 < line.length) { cur += c + line[++i]; continue; } if (c === q) q = null; cur += c; continue; }
    if (c === '"' || c === '\'') { q = c; cur += c; continue; }
    if (c === ';' || c === '\n') { if (cur.trim()) parts.push(cur.trim()); cur = ''; continue; }
    cur += c;
  }
  if (cur.trim()) parts.push(cur.trim());
  return parts;
}

/**
 * Why a command line is refused in View & build mode (null = allowed). Deliberately conservative: the line is split
 * at every ';' and line break (also inside quotes), so each command the engine would see starts one of the pieces;
 * the first word of each piece (quotes and backslashes removed) is checked against the blocked names and aliases.
 */
function safeModeRefusal(line) {
  for (const raw of String(line).split(/[;\r\n]/)) {
    const words = raw.trim().split(/\s+/).filter(Boolean).map((w) => w.replace(/["'\\]/g, ''));
    const name = (words[0] || '').toLowerCase();
    if (!name) continue;
    const args = words.slice(1).map((w) => w.toLowerCase());
    const blocked = BLOCKED_IN_SAFE_MODE.has(name)
      || (name === 'draw' && args.some((w) => DRAW_FILE_EXT.test(w)))
      // `orbital path` runs xtb, ORCA or Gaussian at every point.
      || (ORBITAL_NAMES.has(name) && args[0] === 'path' && args[1] !== 'off')
      // Auto-optimise starts ORCA (SURFF) or keeps changing the structure: only `autoopt off` is allowed.
      || (AUTOOPT_NAMES.has(name) && !(args.length === 1 && AUTOOPT_OFF.has(args[0])));
    if (blocked) {
      return `'${raw.trim()}' writes files, runs programs or goes online, which agents can't do in View & build mode. `
        + 'The user can allow it in VibeView: Edit > AI Agents… > Agents can: Full control.';
    }
  }
  return null;
}

/**
 * A path on another computer in a command or parameter, or null. Opening one signs in there with the user's account, so
 * an agent misled by a text it read could give a stranger the password hash. WSL folders are on this computer.
 */
function networkPath(text) {
  const t = String(text).replace(/["']/g, '');
  // Any control character may count as white space for the program that reads the path, and an accent goes with the space before it.
  for (const { index } of t.matchAll(/(?<=(?:^|[\p{Z}\p{C};=])\p{M}*)(?:[\\/]{2}|[\\/]\?\?[\\/])/gu)) {
    const rest = t.slice(index);
    if (!/^[\\/]{2}wsl(?:\.localhost|\$)[\\/]/i.test(rest) || /[\\/]\.\.(?:[\\/\p{Z}\p{C};]|$)/u.test(rest)) return rest.split(/[\p{Z}\p{C};]/u, 1)[0];
  }
  return null;
}

class AgentBridge {
  /**
   * @param {object} o
   * @param {string} o.userDir %APPDATA%\VibeView
   * @param {() => Electron.BrowserWindow|null} o.getWindow
   * @param {() => boolean} o.isRendererReady
   * @param {Electron.IpcMain} o.ipcMain
   * @param {string} o.appRoot windows/ (dev) or resources/app.asar (packaged)
   * @param {boolean} o.isPackaged
   * @param {string} o.resourcesPath
   * @param {string} o.execPath
   */
  constructor(o) {
    this.o = o;
    this.server = null;
    this.running = false;
    this.lastError = null;
    this.token = null;
    this.pending = new Map(); // reqId -> {resolve, timer}
    this.nextReq = 1;
    this.sockets = new Set();
    this.settingsPath = path.join(o.userDir, 'agents.json');
    this.tokenPath = path.join(o.userDir, tokenFileName());
    this.settings = this.readSettings();
    this.watchExpiry();
    this.installIPC(o.ipcMain);
  }

  readSettings() {
    let s = {};
    try { s = JSON.parse(fs.readFileSync(this.settingsPath, 'utf8')) || {}; } catch { s = {}; }
    const out = { enabled: s.enabled === true, permission: LEVELS.has(s.permission) ? s.permission : 'safe', fullEnds: null, fullUntil: null };
    // Files of VibeView 0.8.1 and earlier say "full" too, and it never ended there.
    if (out.permission === 'full') out.fullEnds = 'never';
    const left = Number(s.fullUntil) - Date.now();
    if (left > 0 && left <= HOUR_MS) this.grantHour(out, left);   // more than an hour: the clock was set back
    return out;
  }

  /** What still holds once Full control has ended goes into "permission", so any version that reads the file is right. */
  writeSettings() {
    const { enabled, permission, fullEnds, fullUntil } = this.settings;
    const s = { enabled, permission: permission === 'full' && fullEnds !== 'never' ? 'safe' : permission, ...(permission === 'full' && fullEnds === 'hour' ? { fullUntil } : {}) };
    try { fs.mkdirSync(this.o.userDir, { recursive: true }); atomicWrite(this.settingsPath, JSON.stringify(s, null, 1)); } catch { /* ignore */ }
  }

  // ---------- the end of Full control ----------
  grantHour(settings, ms) {
    Object.assign(settings, { permission: 'full', fullEnds: 'hour', fullUntil: Date.now() + ms });
    this.fullDeadline = performance.now() + ms;   // also ends in time when the clock is set back
  }

  /** Back to View & build when the hour is over. */
  expire() {
    const s = this.settings;
    if (s.permission === 'full' && s.fullEnds === 'hour' && (Date.now() >= s.fullUntil || performance.now() >= this.fullDeadline)) this.endFull('the hour is over');
  }

  endFull(why) {
    if (this.settings.permission !== 'full' || this.settings.fullEnds === 'never') return;
    Object.assign(this.settings, { permission: 'safe', fullEnds: null, fullUntil: null });
    this.writeSettings();
    this.watchExpiry();
    this.log(`Full control ended: ${why}`);
    this.notify();
  }

  /** VibeView was closed (it may stay without a window until its calculations are done). */
  closed() { if (this.settings.fullEnds === 'close') this.endFull('VibeView was closed'); }

  /** Looks every few seconds while there is a time limit (one long timer would be late after the computer slept). */
  watchExpiry() {
    clearInterval(this.expiryTimer);
    this.expiryTimer = this.settings.permission === 'full' && this.settings.fullEnds === 'hour' ? setInterval(() => this.expire(), 5000) : null;
    this.expiryTimer?.unref?.();
  }

  /** The setting, or VIBEVIEW_AGENTS=1 (development, tests). */
  get enabled() { return process.env.VIBEVIEW_AGENTS === '1' || this.settings.enabled; }
  /** 'safe' | 'ask' | 'full' (VIBEVIEW_AGENT_PERMISSION overrides, for tests). */
  get permission() {
    const env = process.env.VIBEVIEW_AGENT_PERMISSION;
    if (LEVELS.has(env)) return env;
    this.expire();   // never by the timer alone
    return this.settings.permission;
  }
  /** When Full control ends: 'close', 'hour' (with fullUntil), 'never'; null in the other modes and when the variable sets it. */
  get fullEnds() { return this.permission === 'full' && !LEVELS.has(process.env.VIBEVIEW_AGENT_PERMISSION) ? this.settings.fullEnds : null; }

  /** The MCP server shipped with the app: resources\mcp in an install, windows\mcp in development. */
  mcpPaths() {
    const dir = this.o.isPackaged ? path.join(this.o.resourcesPath, 'mcp') : path.join(this.o.appRoot, 'mcp');
    return {
      script: path.join(dir, 'vibeview-mcp.js'),
      launcher: path.join(dir, 'vibeview-mcp.cmd'),
      exe: this.o.execPath,
    };
  }

  info() {
    return {
      enabled: this.enabled, envForced: process.env.VIBEVIEW_AGENTS === '1', permission: this.permission,
      fullEnds: this.fullEnds, fullUntil: this.fullEnds === 'hour' ? this.settings.fullUntil : null,
      running: this.running, error: this.lastError, pipe: pipePath(), ...this.mcpPaths(),
    };
  }

  // ---------- server ----------
  sync() { if (this.enabled) this.start(); else this.stop(); }

  start() {
    if (this.server) return;
    const server = net.createServer((sock) => this.serve(sock));
    const giveUp = (message) => {
      try { server.close(); } catch { /* ignore */ }
      if (this.server !== server) return;   // stopped meanwhile
      this.lastError = message; this.running = false; this.server = null; this.token = null;
      this.notify();
    };
    server.on('error', (e) => giveUp(e.code === 'EADDRINUSE' ? `${pipePath()} is in use (another VibeView is listening)` : e.message));
    server.listen(pipePath(), () => {
      if (this.server !== server) return;
      // Only once the pipe is ours: writing it earlier replaced the token of the VibeView that already listens.
      const token = crypto.randomBytes(24).toString('hex');
      try {
        fs.mkdirSync(this.o.userDir, { recursive: true });
        fs.writeFileSync(this.tokenPath, token, { mode: 0o600 });
      } catch (e) { giveUp(`could not write ${this.tokenPath}: ${e.message}`); return; }
      this.token = token;
      this.running = true; this.lastError = null; this.notify();
    });
    this.server = server;
  }

  stop() {
    if (!this.server) { this.running = false; return; }
    try { this.server.close(); } catch { /* ignore */ }
    this.server = null; this.running = false;
    // Clients still connected keep the pipe name in use, and turning agents on again would fail.
    for (const s of this.sockets) s.destroy();
    this.sockets.clear();
    try { if (fs.readFileSync(this.tokenPath, 'utf8') === this.token) fs.unlinkSync(this.tokenPath); } catch { /* ignore */ }
    this.token = null;
    this.notify();
  }

  notify() {
    const w = this.o.getWindow();
    if (w && !w.isDestroyed()) w.webContents.send('agent-status', this.info());
  }

  serve(sock) {
    if (this.sockets.size >= MAX_CONNECTIONS) { sock.destroy(); return; }
    sock.setTimeout(GREETING_TIMEOUT_MS, () => sock.destroy());
    this.sockets.add(sock);
    sock.on('close', () => this.sockets.delete(sock));
    sock.setEncoding('utf8');
    let buf = '';
    let chain = Promise.resolve();
    const conn = { proof: null, sock, jobs: new Set() };   // proof: what this client must show after its hello
    const write = (o) => { if (sock.writable) sock.write(JSON.stringify(o) + '\n'); };
    sock.on('data', (chunk) => {
      buf += chunk;
      if (buf.length > MAX_REQUEST_CHARS) { sock.destroy(); return; }
      let nl;
      while ((nl = buf.indexOf('\n')) >= 0) {
        const line = buf.slice(0, nl).trim();
        buf = buf.slice(nl + 1);
        if (!line) continue;
        let msg = null;
        try { msg = JSON.parse(line); } catch { /* answered by reply */ }
        if (msg?.method === 'cancel') { write(this.cancelJob(msg, conn)); continue; }   // doesn't wait for its turn
        // One request at a time per connection, answered in order.
        const job = { id: msg?.id ?? null, stop: new AbortController(), note: '', write };
        conn.jobs.add(job);
        chain = chain.then(() => this.reply(msg, conn, job)).then(write).catch(() => { sock.destroy(); }).finally(() => conn.jobs.delete(job));
      }
    });
    sock.on('error', () => { /* client went away */ });
  }

  /** Whether a request shows that its sender knows the token. */
  trusted(msg, conn) {
    const known = (a, b) => typeof a === 'string' && !!b && timingSafeEqual(a, b);
    return !!this.token && (known(msg.proof, conn.proof) || known(msg.token, this.token));
  }

  cancelJob(msg, conn) {
    const id = msg.id ?? null;
    if (!this.trusted(msg, conn)) return { id, error: { code: 'unauthorized', message: 'missing or wrong token' } };
    const jobs = [...conn.jobs].filter((j) => j.id != null && j.id === msg.params?.id);
    for (const j of jobs) j.stop.abort();
    return { id, result: { found: jobs.length > 0 } };
  }

  async reply(msg, conn, job) {
    let id = null;
    let ticker = null;
    try {
      if (!msg) throw fail('bad_request', 'expected one JSON object per line');
      if (typeof msg !== 'object' || typeof msg.method !== 'string') throw fail('bad_request', 'expected {"id", "method", "params", "token"}');
      id = msg.id ?? null;
      if (msg.method === 'hello' && this.token) {
        const c = msg.params?.nonce;
        if (typeof c !== 'string' || !/^[0-9a-f]{32,128}$/i.test(c)) throw fail('bad_request', 'hello needs a random hex nonce');
        const s = crypto.randomBytes(24).toString('hex');
        conn.proof = hmac(this.token, `vibeview-client:${c}:${s}`);
        return { id, result: { nonce: s, proof: hmac(this.token, `vibeview-app:${c}:${s}`) } };
      }
      if (!this.trusted(msg, conn)) {
        throw fail('unauthorized', 'missing or wrong token (read it from %APPDATA%\\VibeView\\agent-token)');
      }
      conn.sock.setTimeout(IDLE_TIMEOUT_MS);
      if (!this.enabled) throw fail('disabled', 'AI agent control is off (Edit > AI Agents…)');
      const params = msg.params && typeof msg.params === 'object' ? msg.params : {};
      if (msg.progress === true && id != null) {
        const started = Date.now();
        ticker = setInterval(() => job.write({ id, progress: { seconds: Math.round((Date.now() - started) / 1000), message: job.note } }), PROGRESS_MS);
      }
      let outcome = 'ok';
      try {
        if (job.stop.signal.aborted) throw fail('cancelled', 'cancelled before it started');
        return { id, result: await this.handle(msg.method, params, job) };
      } catch (e) { outcome = e.code || 'error'; throw e; } finally { this.record(msg.method, params, outcome); }
    } catch (e) {
      return { id, error: { code: e.code || 'internal', message: e.message || String(e) } };
    } finally { clearInterval(ticker); }
  }

  /** logs\\agents.log: what agents asked for, and whether it was done. */
  record(method, p, outcome) {
    if (!this.o.logPath || method === 'ping' || method === 'state' || method === 'commands') return;
    const what = p.command ?? p.path ?? p.paths ?? p.smiles ?? p.format ?? '';
    this.log(`[${this.permission}] ${method} ${JSON.stringify(what).slice(0, 2000)} ${outcome}`);
  }

  log(text) {
    if (!this.o.logPath) return;
    try {
      fs.mkdirSync(path.dirname(this.o.logPath), { recursive: true });
      try { if (fs.statSync(this.o.logPath).size > MAX_LOG_BYTES) fs.renameSync(this.o.logPath, this.o.logPath + '.old'); } catch { /* new */ }
      fs.appendFileSync(this.o.logPath, `${new Date().toISOString()} ${text}\n`);
    } catch { /* no log */ }
  }

  /** Ask me: the user's answer, one question at a time. */
  async approved(what, reason, job) {
    const stop = job.stop.signal;
    job.note = 'waiting for the user to answer in VibeView';
    const answer = (this.asking || Promise.resolve()).then(() => (this.permission === 'ask' && this.o.approve && !stop.aborted ? this.o.approve(what, reason, stop) : false)).catch(() => false);
    this.asking = answer;
    const ok = await answer;
    job.note = '';
    if (stop.aborted) throw fail('cancelled', 'cancelled before it started');
    return ok;
  }

  /** What View & build says about a command line: why it is refused, and a path on another computer in it (or null). */
  async checkLine(line) {
    let refusal = safeModeRefusal(line), far = networkPath(line);
    // The engine's parser and the window split a line slightly differently (a backslash before ';', rare white space), so it
    // checks the whole line and every command the window would run.
    if (this.o.engineCheck) {
      for (const l of new Set([line, ...splitCommands(line)])) {
        let r;
        try { r = await this.o.engineCheck(l); } catch (e) {
          // Not checked means not allowed.
          throw fail('unavailable', `the command could not be checked (${e.message}); try again`);
        }
        refusal ||= r?.refusal || null;
        far ||= r?.networkPath || null;
      }
    }
    return { refusal, far };
  }

  async handle(method, p, job) {
    const mode = this.permission;
    let permission = mode === 'full' ? 'full' : 'safe';   // what this request may do
    let refusal = null;
    if (permission !== 'full') {
      const texts = [p.command, p.path, ...(Array.isArray(p.paths) ? p.paths : [])].filter((t) => typeof t === 'string');
      let far = texts.map((t) => networkPath(t.trim())).find(Boolean);
      if (method === 'run' && typeof p.command === 'string' && p.command.trim()) {
        const c = await this.checkLine(p.command);
        refusal = c.refusal; far ||= c.far;
      }
      if (far) {
        const ok = mode === 'ask' && await this.approved(`${method} ${texts.join('\n')}`, 'This opens files on another computer: Windows signs in there with your account.', job);
        // A yes is for that computer only: a command that also writes files or runs programs is asked about below.
        if (!ok) throw fail('not_allowed', `${far} is on another computer, which agents can't open ${mode === 'ask' ? 'unless the user allows it' : 'in View & build mode'}. The user can open it in VibeView.`);
      }
    }
    switch (method) {
      case 'ping': return { app: 'VibeView', version: require('../package.json').version, platform: 'windows', agent_permission: mode };
      case 'run': {
        const line = typeof p.command === 'string' ? p.command : '';
        if (!line.trim()) throw fail('bad_request', 'give a command, e.g. "layer list"');
        if (permission !== 'full') {
          if (refusal && mode === 'ask' && await this.approved(line.trim(), 'View & build does not allow this command: it writes files, runs programs, goes online, lists folders or closes documents.', job)) { permission = 'full'; break; }
          if (refusal && mode === 'ask') refusal = 'The user did not allow this command. Ask them before you try it again.';
          if (refusal) {
            // Shown in the console and the status bar, like every agent action.
            this.toRenderer('refused', { command: line, message: refusal, window: p.window }, permission).catch(() => {});
            throw fail('not_allowed', refusal);
          }
        }
        break;
      }
      case 'open': {
        if (typeof p.path !== 'string' || !p.path.trim()) throw fail('bad_request', 'give a path');
        let fp = p.path.trim().replace(/^~(?=$|[\\/])/, () => os.homedir()).replace(/^%USERPROFILE%/i, () => os.homedir());
        if (!path.isAbsolute(fp)) throw fail('bad_request', `give an absolute path (got ${p.path})`);
        fp = path.resolve(fp);
        let st = null;
        try { st = fs.statSync(fp); } catch { /* missing */ }
        if (!st || !st.isFile()) throw fail('not_found', `no such file: ${fp}`);
        p = { ...p, path: fp };
        break;
      }
      case 'compare': {
        const paths = Array.isArray(p.paths) ? p.paths.filter((x) => typeof x === 'string' && x.trim()) : [];
        if (!paths.length) throw fail('bad_request', 'give at least one path');
        const out = [];
        for (const raw of paths) {
          let fp = raw.trim().replace(/^~(?=$|[\\/])/, () => os.homedir());
          if (!path.isAbsolute(fp)) throw fail('bad_request', `give absolute paths (got ${raw})`);
          fp = path.resolve(fp);
          try { if (!fs.statSync(fp).isFile()) throw new Error(); } catch { throw fail('not_found', `no such file: ${fp}`); }
          out.push(fp);
        }
        p = { ...p, paths: out };
        break;
      }
      case 'state': case 'commands': case 'load_smiles': case 'screenshot': case 'draw': case 'structure': case 'results': break;
      default: throw fail('unknown_method', `unknown method ${method}`);
    }
    const result = await this.toRenderer(method, p, method === 'state' ? mode : permission, job);
    const ends = method === 'state' ? this.fullEnds : null;
    if (ends) result.full_control_ends = ends === 'close' ? 'when VibeView closes' : ends === 'hour' ? new Date(this.settings.fullUntil).toISOString() : 'never';
    return result;
  }

  /** Forwards a request to the renderer and waits for its answer (renderer/src/agent.js). */
  async toRenderer(method, params, permission, job = null) {
    for (let i = 0; i < 40 && !(this.o.getWindow() && this.o.isRendererReady()); i++) await new Promise((r) => setTimeout(r, 250));
    const w = this.o.getWindow();
    if (!w || w.isDestroyed() || !this.o.isRendererReady()) throw fail('no_window', 'VibeView is still starting; retry in a moment');
    const stop = job?.stop.signal;
    if (stop?.aborted) throw fail('cancelled', 'cancelled before it started');
    const reqId = this.nextReq++;
    const cancel = () => { if (!w.isDestroyed()) w.webContents.send('agent-cancel', reqId); };   // the page answers: stopped or done
    stop?.addEventListener('abort', cancel, { once: true });
    return new Promise((resolve, reject) => {
      const timer = setTimeout(() => { this.pending.delete(reqId); reject(fail('timeout', `VibeView did not answer ${method} in time`)); }, REQUEST_TIMEOUT_MS);
      this.pending.set(reqId, { resolve, reject, timer, job });
      w.webContents.send('agent-request', { reqId, method, params, permission });
    }).finally(() => stop?.removeEventListener('abort', cancel));
  }

  /** The window's page is gone (crashed, reloading, closed): nobody will answer what it was asked. */
  dropPending(message = 'the VibeView window closed before it answered') {
    for (const [, p] of this.pending) { clearTimeout(p.timer); p.reject(fail('no_window', message)); }
    this.pending.clear();
  }

  installIPC(ipcMain) {
    ipcMain.handle('agent:reply', (_e, reqId, payload) => {
      const p = this.pending.get(reqId);
      if (!p) return;
      this.pending.delete(reqId); clearTimeout(p.timer);
      if (payload && payload.error) p.reject(fail(String(payload.error.code || 'internal'), String(payload.error.message || 'failed')));
      else p.resolve(payload ? payload.result : {});
    });
    ipcMain.on('agent:note', (_e, reqId, note) => { const job = this.pending.get(reqId)?.job; if (job) job.note = String(note ?? '').slice(0, 200); });
    ipcMain.handle('agent:stopCommands', () => this.o.stopCommands?.());
    ipcMain.handle('agent:info', () => this.info());
    ipcMain.handle('agent:configure', (_e, s) => {
      if (s && typeof s === 'object') {
        if (typeof s.enabled === 'boolean') this.settings.enabled = s.enabled;
        if (LEVELS.has(s.permission) && (s.permission !== this.permission || FULL_ENDS.has(s.fullEnds))) {
          Object.assign(this.settings, { permission: s.permission, fullEnds: null, fullUntil: null });
          if (s.permission === 'full') {
            if (s.fullEnds === 'hour') this.grantHour(this.settings, HOUR_MS);
            else this.settings.fullEnds = s.fullEnds === 'never' ? 'never' : 'close';
          }
          this.watchExpiry();
        }
        this.writeSettings();
        this.sync();
        this.notify();
      }
      return this.info();
    });
  }
}

function fail(code, message) { const e = new Error(message); e.code = code; return e; }
const hmac = (key, text) => crypto.createHmac('sha256', key).update(text).digest('hex');
function timingSafeEqual(a, b) {
  const x = Buffer.from(a), y = Buffer.from(b);
  return x.length === y.length && crypto.timingSafeEqual(x, y);
}

module.exports = { AgentBridge, pipePath, safeModeRefusal };
