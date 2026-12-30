'use strict';
// Spawns vibeview-engine.exe and speaks newline-delimited JSON over stdio (docs/WINDOWS_PROTOCOL.md).
const { spawn } = require('child_process');
const { EventEmitter } = require('events');
const fs = require('fs');
const path = require('path');

const DEFAULT_TIMEOUT_MS = 60_000;
// Methods that can legitimately run long. They are cancellable instead of timing out quickly.
const LONG_METHODS = new Set([
  'analysis.orbitalSurface', 'analysis.densitySurface', 'analysis.excitedDensity', 'analysis.volumeSurface', 'analysis.wavefunction',
  'analysis.localizedOrbitals', 'analysis.orbitalMakeup', 'analysis.molecularSurface', 'session.save', 'doc.save', 'doc.export', 'doc.exportAs', 'files.convert',
  'doc.attachCheckpoint', 'collection.open', 'collection.filter', 'md.probe', 'md.load', 'md.series', 'energy.read', 'doc.openText',
  'doc.open', 'doc.frameCoordinates', 'layer.load', 'layer.align', 'layer.rmsd', 'calc.parseGeometry', 'analysis.nmrReference', 'analysis.symmetry', 'analysis.symmetryElements',
  'structure.fromSMILES', 'structure.fromSketch', 'structure.build', 'protein.setAssembly', 'files.list',
  'lookup.suggest', 'lookup.structure', 'lookup.download', 'lookup.identify', 'edit.apply', 'calc.orcaVersion', 'session.load', 'command.execute',
  'analysis.dipole', 'analysis.espExtrema', 'analysis.dos', 'cube.save', 'cube.combine',
  'cluster.test', 'cluster.browse', 'cluster.submit', 'cluster.poll', 'cluster.cancel',
]);
const LONG_TIMEOUT_MS = 10 * 60_000;
// Ray-traced exports at print size and high sample counts can take longer (cancellable from the status bar).
const VERY_LONG_METHODS = new Map([['render.rayTrace', 2 * 60 * 60_000], ['autoopt.surff', 2 * 60 * 60_000],
  ['cluster.fetch', 3 * 60 * 60_000],   // large outputs over a slow line
  ['analysis.pathOrbitals', 7 * 24 * 60 * 60_000]]);   // one single point per frame, possibly DFT; cancellable

const MAX_LOG_BYTES = 20 * 1024 * 1024;   // one run's log; older lines are dropped beyond this
const STABLE_MS = 60_000;                  // an engine that ran this long doesn't count towards "keeps crashing"
const STOP_GRACE_MS = 3000;                // time to cancel jobs and exit by itself before it is killed

function newestExe(root) {
  // ..\.build-*\{debug,release}\vibeview-engine.exe (also x86_64-unknown-windows-msvc subfolders).
  let best = null;
  let dirs = [];
  try { dirs = fs.readdirSync(root).filter((d) => d.startsWith('.build')); } catch { return null; }
  for (const d of dirs) {
    const candidates = [];
    for (const cfg of ['debug', 'release']) {
      candidates.push(path.join(root, d, cfg, 'vibeview-engine.exe'));
      candidates.push(path.join(root, d, 'x86_64-unknown-windows-msvc', cfg, 'vibeview-engine.exe'));
      candidates.push(path.join(root, d, 'aarch64-unknown-windows-msvc', cfg, 'vibeview-engine.exe'));
    }
    // SwiftPM 6.x with the swift-build backend: <scratch>\out\Products\<Debug|Release>-windows-<arch>\.
    const products = path.join(root, d, 'out', 'Products');
    let pdirs = [];
    try { pdirs = fs.readdirSync(products).filter((p) => /^(debug|release)-windows/i.test(p)); } catch { /* other layout */ }
    for (const p of pdirs) candidates.push(path.join(products, p, 'vibeview-engine.exe'));
    for (const c of candidates) {
      try {
        const st = fs.statSync(c);
        if (!best || st.mtimeMs > best.mtime) best = { path: c, mtime: st.mtimeMs };
      } catch { /* missing */ }
    }
  }
  return best ? best.path : null;
}

/** Engine path resolution order: env, packaged resources, windows/engine, newest repo build. */
function resolveEnginePath({ isPackaged, resourcesPath, appRoot }) {
  const env = process.env.VIBEVIEW_ENGINE;
  if (env && fs.existsSync(env)) return { command: env, args: [] };
  if (isPackaged && resourcesPath) {
    const p = path.join(resourcesPath, 'engine', 'vibeview-engine.exe');
    if (fs.existsSync(p)) return { command: p, args: [] };
  }
  const local = path.join(appRoot, 'engine', 'vibeview-engine.exe');
  if (fs.existsSync(local)) return { command: local, args: [] };
  const built = newestExe(path.resolve(appRoot, '..'));
  if (built) return { command: built, args: [] };
  return null;
}

function mockEngine(appRoot) {
  return { command: process.execPath, args: [path.join(appRoot, 'dev', 'mock-engine.js')], env: { ELECTRON_RUN_AS_NODE: '1' }, mock: true };
}

class EngineClient extends EventEmitter {
  /**
   * @param {{resolve: () => ({command, args, env?, mock?}|null), logDir: string}} opts
   */
  constructor(opts) {
    super();
    this.opts = opts;
    this.proc = null;
    this.nextId = 1;
    this.pending = new Map();
    this.startedAt = 0;
    this.restarts = 0;
    this.stopping = false;
    this.info = null;
    this.target = null;
    this.logStream = null;
    this.logBytes = 0;
    this.openLog();
  }

  openLog() {
    try {
      fs.mkdirSync(this.opts.logDir, { recursive: true });
      const stamp = new Date().toISOString().replace(/[:.]/g, '-');
      this.logPath = path.join(this.opts.logDir, `engine-${stamp}.log`);
      this.logStream = fs.createWriteStream(this.logPath, { flags: 'a' });
      this.logStream.on('error', () => { this.logStream = null; });   // disk full, folder gone: run without a log
      // Keep the 10 newest logs.
      const old = fs.readdirSync(this.opts.logDir).filter((f) => f.startsWith('engine-')).sort();
      for (const f of old.slice(0, Math.max(0, old.length - 10))) {
        try { fs.unlinkSync(path.join(this.opts.logDir, f)); } catch { /* in use */ }
      }
    } catch { this.logStream = null; }
  }

  log(line) {
    if (!this.logStream) return;
    const text = `[${new Date().toISOString()}] ${line}\n`;
    this.logBytes += text.length;
    if (this.logBytes > MAX_LOG_BYTES) {
      // Start the file over (the stream appends, so it continues at the new end).
      try { fs.truncateSync(this.logPath, 0); } catch { /* keep writing */ }
      this.logBytes = text.length;
      this.logStream.write('(older lines dropped)\n');
    }
    this.logStream.write(text);
  }

  start() {
    this.target = this.opts.resolve();
    if (!this.target) {
      this.emit('status', { state: 'missing', message: 'vibeview-engine.exe was not found. Set VIBEVIEW_ENGINE or build the engine.' });
      return false;
    }
    this.log(`starting ${this.target.command} ${this.target.args.join(' ')}`);
    const env = { ...process.env, ...(this.target.env || {}) };
    let proc;
    try {
      proc = spawn(this.target.command, [...this.target.args, '--stdio'], {
        stdio: ['pipe', 'pipe', 'pipe'], windowsHide: true, env,
      });
    } catch (e) {
      this.emit('status', { state: 'failed', message: String(e.message || e) });
      return false;
    }
    this.proc = proc;
    this.startedAt = Date.now();
    // Pieces of the line being received. Joined once, at its line break: a surface or an open result can be one line of
    // 100 MB, and searching the growing text again for every piece took minutes. Per process, so what a crashed
    // engine left half-written never runs into its successor's first line.
    let parts = [];
    proc.stdout.on('data', (chunk) => {
      let from = 0; let nl;
      while ((nl = chunk.indexOf(10, from)) >= 0) {
        parts.push(chunk.subarray(from, nl));
        const line = parts.length === 1 ? parts[0] : Buffer.concat(parts);
        parts = []; from = nl + 1;
        this.onLine(line);
      }
      if (from < chunk.length) parts.push(chunk.subarray(from));
    });
    proc.stderr.setEncoding('utf8');
    proc.stderr.on('data', (chunk) => { for (const l of chunk.split(/\r?\n/)) if (l) this.log(`stderr: ${l}`); });
    proc.on('error', (e) => {
      this.log(`spawn error: ${e.message}`);
      // The program could not be started (missing, blocked): there will be no 'exit', so nothing would ever answer.
      if (proc.pid == null && proc === this.proc) {
        this.proc = null;
        this.rejectAll('The engine could not be started.');
        if (!this.stopping) this.emit('status', { state: 'failed', message: `The engine could not be started: ${e.message}` });
      }
    });
    proc.on('exit', (code, signal) => this.onExit(proc, code, signal));
    proc.stdin.on('error', (e) => this.log(`stdin error: ${e.message}`));
    this.emit('status', { state: 'running', mock: !!this.target.mock, path: this.target.command });
    return true;
  }

  /** One line from the engine (bytes, without the line break). */
  onLine(bytes) {
    let msg;
    try {
      const line = bytes.toString('utf8').trim();   // throws beyond V8's longest string (about 512 MB)
      if (!line) return;
      msg = JSON.parse(line);
    } catch (e) {
      this.log(`unreadable stdout line (${bytes.length} bytes, ${e.message}): ${bytes.toString('utf8', 0, 500)}`);
      return;
    }
    if (!msg || typeof msg !== 'object') return;
    if (msg.event) {
      if (msg.event === 'engine.log') this.log(`engine.log ${msg.params?.level}: ${msg.params?.text}`);
      this.emit('event', msg.event, msg.params || {});
    } else if (msg.id != null && this.pending.has(msg.id)) {
      const p = this.pending.get(msg.id);
      this.pending.delete(msg.id);
      clearTimeout(p.timer);
      if (msg.error) p.reject(Object.assign(new Error(msg.error.message || msg.error.code), { code: msg.error.code || 'internal' }));
      else p.resolve(msg.result ?? {});
    }
  }

  rejectAll(message) {
    for (const [, p] of this.pending) {
      clearTimeout(p.timer);
      p.reject(Object.assign(new Error(message), { code: 'internal' }));
    }
    this.pending.clear();
  }

  onExit(proc, code, signal) {
    if (proc !== this.proc) return;
    this.log(`engine exited code=${code} signal=${signal}`);
    this.proc = null;
    this.rejectAll('The engine stopped while handling this request.');
    if (this.stopping) return;
    this.emit('crashed', { code, signal, logPath: this.logPath });   // crash-report.js keeps it for the next start
    if (Date.now() - this.startedAt > STABLE_MS) this.restarts = 0;   // a crash now and then is not a crash loop
    this.restarts += 1;
    if (this.restarts > 5) {
      this.emit('status', { state: 'failed', message: `The engine keeps crashing (exit code ${code}). See the log: ${this.logPath}` });
      return;
    }
    this.emit('status', { state: 'restarting', message: `The engine stopped unexpectedly (exit code ${code}) and was restarted. Your documents are being reopened; calculations that were running have stopped.` });
    setTimeout(() => { if (!this.stopping && this.start()) this.emit('restarted'); }, 500 * this.restarts);
  }

  request(method, params = {}, { timeoutMs } = {}) {
    return new Promise((resolve, reject) => {
      if (!this.proc) {
        reject(Object.assign(new Error('The engine is not running.'), { code: 'not_installed' }));
        return;
      }
      const id = this.nextId++;
      const ms = timeoutMs ?? VERY_LONG_METHODS.get(method) ?? (LONG_METHODS.has(method) ? LONG_TIMEOUT_MS : DEFAULT_TIMEOUT_MS);
      const timer = setTimeout(() => {
        if (!this.pending.has(id)) return;
        this.pending.delete(id);
        this.write({ id: this.nextId++, method: 'cancel', params: { id } });
        reject(Object.assign(new Error(`${method} timed out after ${Math.round(ms / 1000)} s`), { code: 'timeout' }));
      }, ms);
      this.pending.set(id, { resolve, reject, timer, method });
      this.emit('request-id', id, method);
      this.write({ id, method, params });
    });
  }

  /** Returns the id that the next request will use (so the renderer can cancel it). */
  peekNextId() { return this.nextId; }

  cancel(id) {
    if (this.pending.has(id)) this.write({ id: this.nextId++, method: 'cancel', params: { id } });
  }

  write(obj) {
    if (!this.proc) return;
    try { this.proc.stdin.write(JSON.stringify(obj) + '\n'); } catch (e) { this.log(`write failed: ${e.message}`); }
  }

  /**
   * Stops the engine and, with it, every job: requests are cancelled and its input closed, which makes it cancel its
   * jobs and exit; if it is still there after a few seconds it is killed (its job objects then take ORCA, Gaussian and
   * xtb down too). Resolves once the process is gone.
   */
  stop() {
    if (this.stopped) return this.stopped;
    this.stopping = true;
    const p = this.proc;
    this.stopped = (!p || p.exitCode !== null ? Promise.resolve() : new Promise((resolve) => {
      const kill = setTimeout(() => { this.log('engine did not exit in time; killing it'); try { p.kill(); } catch { /* gone */ } }, STOP_GRACE_MS);
      const giveUp = setTimeout(resolve, STOP_GRACE_MS + 2000);
      p.once('exit', () => { clearTimeout(kill); clearTimeout(giveUp); resolve(); });
      for (const id of [...this.pending.keys()]) this.cancel(id);
      try { p.stdin.end(); } catch { /* closed */ }
    })).then(() => { const s = this.logStream; this.logStream = null; s?.end(); });
    return this.stopped;
  }
}

module.exports = { EngineClient, resolveEnginePath, mockEngine };
