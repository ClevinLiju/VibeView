'use strict';
// Local control endpoint for AI agents (Windows port of the macOS AgentServer.swift).
//
// The MCP server (windows/mcp/vibeview-mcp.js, which Claude Code / Desktop, Gemini CLI, Codex CLI, Cursor, LM Studio
// and other MCP clients launch) talks to the running app through a named pipe, \\.\pipe\vibeview-agent-<user>.
// Off until the user turns on "Allow AI agents to control VibeView" (Edit ▸ AI Agents…), or VIBEVIEW_AGENTS=1.
//
// Only the current user can drive the app: each request carries a random token that the app writes to
// %APPDATA%\VibeView\agent-token (a folder only this user can read) every time the pipe opens; requests without it
// are refused. Nothing listens on the network.
//
// Wire format: one JSON object per line. Request {"id": 1, "method": "run", "params": {...}, "token": "…"};
// reply {"id": 1, "result": {...}} or {"id": 1, "error": {"code": "...", "message": "..."}}.
// Methods: ping, state, commands, run, load_smiles, open, screenshot, draw, structure, compare. Everything except
// ping and the file check of `open` runs in the renderer (renderer/src/agent.js), which owns the documents.
//
// Permission levels (enforced here, before the renderer sees a request):
//   "safe" (View & build, default): no command that writes files, starts programs, lists folders or closes documents
//   (save/write, export, convert, xtb, close, ls/dir, autoopt except `autoopt off`, draw [numbers|mono] <file>).
//   The engine's own check (MolCommand AgentPolicy.swift, `command.agentRefusal`, which knows every alias and
//   prefix) runs too when main.js passes `engineRefusal`.  "full" (Full control): everything.

const net = require('net');
const fs = require('fs');
const os = require('os');
const path = require('path');
const crypto = require('crypto');

const BLOCKED_IN_SAFE_MODE = new Set(['save', 'write', 'export', 'convert', 'xtb', 'close', 'ls', 'dir']);
const AUTOOPT_NAMES = new Set(['autoopt', 'autooptimise', 'autooptimize']);
const AUTOOPT_OFF = new Set(['off', '0', 'false']);
const DRAW_FILE_EXT = /\.(svg|png|pdf|cdxml|mol)$/i;
const REQUEST_TIMEOUT_MS = 120_000;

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
      // Auto-optimise starts ORCA (SURFF) or keeps changing the structure: only `autoopt off` is allowed.
      || (AUTOOPT_NAMES.has(name) && !(args.length === 1 && AUTOOPT_OFF.has(args[0])));
    if (blocked) {
      return `'${raw.trim()}' writes files or runs programs, which agents can't do in View & build mode. `
        + 'The user can allow it in VibeView: Edit > AI Agents… > Agents can: Full control.';
    }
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
    this.settingsPath = path.join(o.userDir, 'agents.json');
    this.tokenPath = path.join(o.userDir, 'agent-token');
    this.settings = this.readSettings();
    this.installIPC(o.ipcMain);
  }

  readSettings() {
    let s = {};
    try { s = JSON.parse(fs.readFileSync(this.settingsPath, 'utf8')) || {}; } catch { s = {}; }
    return { enabled: s.enabled === true, permission: s.permission === 'full' ? 'full' : 'safe' };
  }

  writeSettings() {
    try { fs.mkdirSync(this.o.userDir, { recursive: true }); fs.writeFileSync(this.settingsPath, JSON.stringify(this.settings, null, 1)); } catch { /* ignore */ }
  }

  /** The setting, or VIBEVIEW_AGENTS=1 (development, tests). */
  get enabled() { return process.env.VIBEVIEW_AGENTS === '1' || this.settings.enabled; }
  /** 'safe' | 'full' (VIBEVIEW_AGENT_PERMISSION overrides, for tests). */
  get permission() {
    const env = process.env.VIBEVIEW_AGENT_PERMISSION;
    if (env === 'full' || env === 'safe') return env;
    return this.settings.permission;
  }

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
      running: this.running, error: this.lastError, pipe: pipePath(), ...this.mcpPaths(),
    };
  }

  // ---------- server ----------
  sync() { if (this.enabled) this.start(); else this.stop(); }

  start() {
    if (this.server) return;
    this.token = crypto.randomBytes(24).toString('hex');
    try {
      fs.mkdirSync(this.o.userDir, { recursive: true });
      fs.writeFileSync(this.tokenPath, this.token, { mode: 0o600 });
    } catch (e) { this.lastError = `could not write ${this.tokenPath}: ${e.message}`; return; }
    const server = net.createServer((sock) => this.serve(sock));
    server.on('error', (e) => {
      this.lastError = e.code === 'EADDRINUSE' ? `${pipePath()} is in use (another VibeView is listening)` : e.message;
      this.running = false; this.server = null;
      try { server.close(); } catch { /* ignore */ }
      this.notify();
    });
    server.listen(pipePath(), () => { this.running = true; this.lastError = null; this.notify(); });
    this.server = server;
  }

  stop() {
    if (!this.server) { this.running = false; return; }
    try { this.server.close(); } catch { /* ignore */ }
    this.server = null; this.running = false;
    try { if (fs.readFileSync(this.tokenPath, 'utf8') === this.token) fs.unlinkSync(this.tokenPath); } catch { /* ignore */ }
    this.token = null;
    this.notify();
  }

  notify() {
    const w = this.o.getWindow();
    if (w && !w.isDestroyed()) w.webContents.send('agent-status', this.info());
  }

  serve(sock) {
    sock.setEncoding('utf8');
    let buf = '';
    let chain = Promise.resolve();
    sock.on('data', (chunk) => {
      buf += chunk;
      if (buf.length > 8 * 1024 * 1024) { sock.destroy(); return; }
      let nl;
      while ((nl = buf.indexOf('\n')) >= 0) {
        const line = buf.slice(0, nl).trim();
        buf = buf.slice(nl + 1);
        if (!line) continue;
        // One request at a time per connection, answered in order.
        chain = chain.then(() => this.reply(line)).then((out) => { if (!sock.destroyed) sock.write(JSON.stringify(out) + '\n'); });
      }
    });
    sock.on('error', () => { /* client went away */ });
  }

  async reply(line) {
    let id = null;
    try {
      let msg;
      try { msg = JSON.parse(line); } catch { throw fail('bad_request', 'expected one JSON object per line'); }
      if (!msg || typeof msg !== 'object' || typeof msg.method !== 'string') throw fail('bad_request', 'expected {"id", "method", "params", "token"}');
      id = msg.id ?? null;
      if (!this.token || typeof msg.token !== 'string' || !timingSafeEqual(msg.token, this.token)) {
        throw fail('unauthorized', 'missing or wrong token (read it from %APPDATA%\\VibeView\\agent-token)');
      }
      if (!this.enabled) throw fail('disabled', 'AI agent control is off (Edit > AI Agents…)');
      const params = msg.params && typeof msg.params === 'object' ? msg.params : {};
      return { id, result: await this.handle(msg.method, params) };
    } catch (e) {
      return { id, error: { code: e.code || 'internal', message: e.message || String(e) } };
    }
  }

  async handle(method, p) {
    const permission = this.permission;
    switch (method) {
      case 'ping': return { app: 'VibeView', version: require('../package.json').version, platform: 'windows', agent_permission: permission };
      case 'run': {
        const line = typeof p.command === 'string' ? p.command : '';
        if (!line.trim()) throw fail('bad_request', 'give a command, e.g. "layer list"');
        if (permission !== 'full') {
          let refusal = safeModeRefusal(line);
          if (!refusal && this.o.engineRefusal) refusal = await this.o.engineRefusal(line).catch(() => null);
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
        let fp = p.path.trim().replace(/^~(?=$|[\\/])/, os.homedir()).replace(/^%USERPROFILE%/i, os.homedir());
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
          const fp = path.resolve(raw.trim().replace(/^~(?=$|[\\/])/, os.homedir()));
          try { if (!fs.statSync(fp).isFile()) throw new Error(); } catch { throw fail('not_found', `no such file: ${fp}`); }
          out.push(fp);
        }
        p = { ...p, paths: out };
        break;
      }
      case 'state': case 'commands': case 'load_smiles': case 'screenshot': case 'draw': case 'structure': break;
      default: throw fail('unknown_method', `unknown method ${method}`);
    }
    return this.toRenderer(method, p, permission);
  }

  /** Forwards a request to the renderer and waits for its answer (renderer/src/agent.js). */
  async toRenderer(method, params, permission) {
    for (let i = 0; i < 40 && !(this.o.getWindow() && this.o.isRendererReady()); i++) await new Promise((r) => setTimeout(r, 250));
    const w = this.o.getWindow();
    if (!w || w.isDestroyed() || !this.o.isRendererReady()) throw fail('no_window', 'VibeView is still starting; retry in a moment');
    const reqId = this.nextReq++;
    return new Promise((resolve, reject) => {
      const timer = setTimeout(() => { this.pending.delete(reqId); reject(fail('timeout', `VibeView did not answer ${method} in time`)); }, REQUEST_TIMEOUT_MS);
      this.pending.set(reqId, { resolve, reject, timer });
      w.webContents.send('agent-request', { reqId, method, params, permission });
    });
  }

  installIPC(ipcMain) {
    ipcMain.handle('agent:reply', (_e, reqId, payload) => {
      const p = this.pending.get(reqId);
      if (!p) return;
      this.pending.delete(reqId); clearTimeout(p.timer);
      if (payload && payload.error) p.reject(fail(String(payload.error.code || 'internal'), String(payload.error.message || 'failed')));
      else p.resolve(payload ? payload.result : {});
    });
    ipcMain.handle('agent:info', () => this.info());
    ipcMain.handle('agent:configure', (_e, s) => {
      if (s && typeof s === 'object') {
        if (typeof s.enabled === 'boolean') this.settings.enabled = s.enabled;
        if (s.permission === 'full' || s.permission === 'safe') this.settings.permission = s.permission;
        this.writeSettings();
        this.sync();
      }
      return this.info();
    });
  }
}

function fail(code, message) { const e = new Error(message); e.code = code; return e; }
function timingSafeEqual(a, b) {
  const x = Buffer.from(a), y = Buffer.from(b);
  return x.length === y.length && crypto.timingSafeEqual(x, y);
}

module.exports = { AgentBridge, pipePath, safeModeRefusal };
