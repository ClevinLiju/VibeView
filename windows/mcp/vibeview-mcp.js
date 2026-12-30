'use strict';
// vibeview-mcp: a Model Context Protocol server (stdio, JSON-RPC 2.0) that lets AI agents drive VibeView for Windows.
// Port of the macOS Sources/VibeViewMCP/main.swift. Plain Node, no dependencies.
//
// MCP clients (Claude Code / Desktop, Gemini CLI, Codex CLI, Cursor, LM Studio…) start this program and talk to it
// over stdin/stdout. It runs with VibeView's own executable in Node mode (ELECTRON_RUN_AS_NODE=1; vibeview-mcp.cmd
// does that) or with any Node 18+. Each tool call is forwarded to the running app through its named pipe
// \\.\pipe\vibeview-agent-<user> (open while Edit ▸ AI Agents… ▸ "Allow AI agents to control VibeView" is on),
// authenticated with the token in %APPDATA%\VibeView\agent-token, which both ends prove to know without sending it. Logs go to stderr; stdout carries only protocol
// messages. If VibeView isn't running, it is started and given up to 10 s to open the pipe.

const net = require('net');
const crypto = require('crypto');
const fs = require('fs');
const os = require('os');
const path = require('path');
const { spawn } = require('child_process');

const PROTOCOL_VERSIONS = ['2025-06-18', '2025-03-26', '2024-11-05'];
const SERVER_VERSION = (() => {
  for (const p of ['../package.json', '../app.asar/package.json']) { try { return require(p).version; } catch { /* next */ } }
  return '0.6.0';
})();

const log = (s) => process.stderr.write(`[vibeview-mcp] ${s}\n`);

// ---------- app connection ----------
function userName() {
  let n = '';
  try { n = os.userInfo().username; } catch { n = process.env.USERNAME || 'user'; }
  return String(n || 'user').replace(/[^A-Za-z0-9._-]+/g, '_').slice(0, 64) || 'user';
}
/** Must match main/agent-server.js (VIBEVIEW_PIPE overrides both). */
function pipePath() {
  const p = process.env.VIBEVIEW_PIPE;
  if (p) return p.startsWith('\\\\') ? p : `\\\\.\\pipe\\${p}`;
  return process.platform === 'win32' ? `\\\\.\\pipe\\vibeview-agent-${userName()}` : path.join(os.tmpdir(), `vibeview-agent-${userName()}.sock`);
}
function userDir() {
  const base = process.env.APPDATA || path.join(os.homedir(), 'AppData', 'Roaming');
  return path.join(base, 'VibeView');
}
/** Must match main/agent-server.js (a test pipe has its own token file). */
const tokenPath = () => path.join(userDir(), process.env.VIBEVIEW_PIPE ? `agent-token-${process.env.VIBEVIEW_PIPE.replace(/[^A-Za-z0-9._-]+/g, '_')}` : 'agent-token');
function readToken() { try { return fs.readFileSync(tokenPath(), 'utf8').trim(); } catch { return ''; } }

// The app answers within 2 minutes (or says "timeout"), plus the time it may need to start and to check a command.
const REPLY_TIMEOUT_MS = 200_000;

class BridgeError extends Error {}
class Cancelled extends Error {}
// After a cancel: how long to wait for VibeView's answer before the next call may start.
const CANCEL_GRACE_MS = 2000;

function tryConnect() {
  return new Promise((resolve) => {
    const s = net.connect(pipePath());
    s.once('connect', () => resolve(s));
    s.once('error', () => resolve(null));
  });
}

/** The VibeView executable to start: VIBEVIEW_APP, else the executable running us (VibeView.exe in an install,
 *  electron.exe in development, which then needs the app folder). */
function launchCommand() {
  if (process.env.VIBEVIEW_APP) return { cmd: process.env.VIBEVIEW_APP, args: [] };
  const exe = process.execPath;
  const base = path.basename(exe).toLowerCase();
  if (base === 'vibeview.exe') return { cmd: exe, args: [] };
  if (base === 'electron.exe') return { cmd: exe, args: [path.resolve(__dirname, '..')] };
  // Plain node: look for an install next to us (resources\mcp → ..\..\VibeView.exe) or the dev Electron.
  const installed = path.resolve(__dirname, '..', '..', 'VibeView.exe');
  if (fs.existsSync(installed)) return { cmd: installed, args: [] };
  const dev = path.resolve(__dirname, '..', 'node_modules', 'electron', 'dist', 'electron.exe');
  if (fs.existsSync(dev)) return { cmd: dev, args: [path.resolve(__dirname, '..')] };
  return null;
}

let launched = false;
async function connectOrLaunch(ctx) {
  let s = await tryConnect();
  if (s) { launched = false; return s; }   // running: start it again if it is closed later
  if (!launched) {
    const lc = launchCommand();
    if (lc) {
      launched = true;
      log(`starting VibeView: ${lc.cmd}`);
      ctx?.progress('starting VibeView');
      const env = { ...process.env };
      delete env.ELECTRON_RUN_AS_NODE;
      // A client's config must not change how VibeView runs (the development app, which has arguments, keeps them for tests).
      if (!lc.args.length) for (const k of Object.keys(env)) if (/^(VIBEVIEW_.*|NODE_OPTIONS)$/i.test(k)) delete env[k];
      const failed = (e) => log(`could not start VibeView: ${e.message}`);
      try {
        const p = spawn(lc.cmd, lc.args, { detached: true, stdio: 'ignore', env, windowsHide: false });
        p.on('error', failed);   // a missing program is reported here; unhandled, it would end this server
        p.unref();
      } catch (e) { failed(e); }
    }
  }
  for (let i = 0; i < 40; i++) {
    await new Promise((r) => setTimeout(r, 250));
    if (ctx?.cancelled) throw new Cancelled();
    s = await tryConnect();
    if (s) return s;
  }
  throw new BridgeError('Can\'t reach VibeView. Open VibeView and turn on Edit > AI Agents… > "Allow AI agents to control VibeView". '
    + `(Looked for ${pipePath()}.)`);
}

const hmac = (key, text) => crypto.createHmac('sha256', key).update(text).digest('hex');
let nextId = 1;
/** Sends one request and waits for its reply. Retries once while the app is starting. `ctx` is the tool call it belongs
 *  to: it hears about progress and can cancel. */
async function call(ctx, method, params = {}, retry = true) {
  if (ctx.cancelled) throw new Cancelled();
  const sock = await connectOrLaunch(ctx);
  if (ctx.cancelled) { sock.destroy(); throw new Cancelled(); }
  const id = nextId++;
  const token = readToken();
  const c = crypto.randomBytes(24).toString('hex');
  const reply = await new Promise((resolve, reject) => {
    let greeted = false;
    const timer = setTimeout(() => { reject(new BridgeError(`VibeView did not answer ${method} in time`)); sock.destroy(); }, REPLY_TIMEOUT_MS);
    let buf = '';
    let proof = '';
    const onCancel = ctx.onCancel = () => {
      if (!greeted) { sock.destroy(); reject(new Cancelled()); return; }
      sock.write(JSON.stringify({ id: nextId++, method: 'cancel', params: { id }, proof }) + '\n');
      setTimeout(() => { sock.destroy(); reject(new Cancelled()); }, CANCEL_GRACE_MS).unref();
    };
    // A second try may have taken over by the time this connection is closed.
    sock.once('close', () => { clearTimeout(timer); if (ctx.onCancel === onCancel) ctx.onCancel = null; });
    sock.setEncoding('utf8');
    const answer = (line) => {
      let msg;
      try { msg = JSON.parse(line); } catch { sock.end(); reject(new BridgeError('bad reply from VibeView')); return; }
      if (greeted) {
        if (msg.id !== id) return;   // the answer to a cancel
        if (msg.progress) { ctx.progress(msg.progress.message); return; }
        sock.end(); resolve(msg);
        return;
      }
      // First the program at the other end shows that it knows the token: another account can open a pipe of this name.
      const s = msg?.result?.nonce;
      if (!token || typeof s !== 'string' || msg.result.proof !== hmac(token, `vibeview-app:${c}:${s}`)) {
        sock.end();
        resolve({ error: { code: 'unauthorized', message: `The program answering on ${pipePath()} is not this user's VibeView, so nothing was sent to it. Close other copies of VibeView and turn agents off and on in Edit > AI Agents….` } });
        return;
      }
      greeted = true;
      proof = hmac(token, `vibeview-client:${c}:${s}`);
      sock.write(JSON.stringify({ id, method, params, proof, ...(ctx.wantsProgress ? { progress: true } : {}) }) + '\n');
    };
    sock.on('data', (chunk) => {
      buf += chunk;
      let nl;
      while ((nl = buf.indexOf('\n')) >= 0) { const line = buf.slice(0, nl); buf = buf.slice(nl + 1); answer(line); }
    });
    sock.on('error', () => reject(new BridgeError('lost the connection to VibeView')));
    sock.on('close', () => reject(new BridgeError('VibeView closed the connection')));   // no effect once answered
    sock.write(JSON.stringify({ id: 0, method: 'hello', params: { nonce: c } }) + '\n');
  });
  if (ctx.cancelled) throw new Cancelled();
  if (reply.error) {
    // The token is written as the pipe opens: right after a start it can be read a moment too early.
    if (retry && reply.error.code === 'unauthorized') { await new Promise((r) => setTimeout(r, 300)); return call(ctx, method, params, false); }
    if (retry && reply.error.code === 'no_window') { await new Promise((r) => setTimeout(r, 1500)); return call(ctx, method, params, false); }
    throw new BridgeError(reply.error.message || 'VibeView reported an error');
  }
  return reply.result || {};
}

// ---------- tools ----------
const text = (s) => ({ type: 'text', text: s });
const image = (b64) => ({ type: 'image', data: b64, mimeType: 'image/png' });
const json = (o) => JSON.stringify(o, null, 2);
/** A result as JSON: text for every client, and structured (outputSchema) for those that take it. */
const data = (o, shown = json(o)) => ({ content: [text(shown)], structuredContent: o });
const obj = (properties, required = []) => ({ type: 'object', properties, required });
const windowProp = { type: 'integer', description: 'Window (document tab) index from vibeview_status: 0 is the first tab opened, whichever is active (default: the active document).' };
const withWindow = (a, p = {}) => (a.window != null ? { ...p, window: a.window } : p);

/** Hints for clients (MCP tool annotations): which tools only look, and which can change or write something. */
const LOOKS = { readOnlyHint: true, openWorldHint: false };
const BUILDS = { readOnlyHint: false, destructiveHint: false, openWorldHint: false };
const ACTS = { readOnlyHint: false, destructiveHint: true, openWorldHint: true };
const int = { type: 'integer' }, num = { type: 'number' }, str = { type: 'string' }, bool = { type: 'boolean' };
const orNull = (t) => ({ ...t, type: [t.type, 'null'] });
const list = (items) => ({ type: 'array', items });
const layerOut = obj({
  layer: int, name: str, atoms: orNull(int), opacity: num, visible: bool,
  rmsd: { type: 'number', description: 'Å' }, heavy_rmsd: { type: 'number', description: 'Å, without hydrogens' }, aligned_on: str, matched_atoms: int, problem: str,
}, ['layer', 'name']);
/** What the tools with structuredContent return (fields may be added later). */
const OUTPUT = {
  vibeview_status: obj({
    app: str, version: str, platform: str, agent_permission: str,
    full_control_ends: { type: 'string', description: '"when VibeView closes", "never" or the time (ISO 8601)' },
    windows: list(obj({
      window: int, title: str, file: orNull(str), active: bool, atoms: int, formula: str, charge: num, multiplicity: int, smiles: str,
      selection: { type: 'array', items: int, description: '1-based atom numbers' }, style: str, frame: orNull(int), layers: list(layerOut),
      trajectory: obj({ file: str, frames: int, frame: int }),
      calculation: obj({ program: orNull(str), frames: int, normal_modes: int, orbitals: int, excited_states: int }),
    }, ['window', 'title', 'active', 'atoms'])),
    busy: list(obj({ task: str, progress: { type: 'number', description: '0-1' } }, ['task'])),
  }, ['app', 'version', 'agent_permission', 'windows']),
  vibeview_run_command: obj({ success: bool, output: str }, ['success', 'output']),
  vibeview_help: obj({ commands: list(obj({ name: str, usage: str, summary: str }, ['usage'])) }, ['commands']),
  vibeview_load_smiles: obj({ built: { ...orNull(str), description: 'Molecular formula' }, atoms: orNull(int), where: str, output: str }, ['atoms', 'where']),
  vibeview_open_file: obj({ opened: str, window: int, atoms: int, formula: str, added: { type: 'integer', description: 'Layers added (as_layer)' }, layers: { type: 'integer', description: 'Layers in the document now (as_layer)' } }),
  vibeview_get_results: obj({
    name: str, file: orNull(str), program: orNull(str), level_of_theory: orNull(str), solvation: orNull(str), formula: str, charge: orNull(num), multiplicity: orNull(int),
    energy: { type: ['number', 'null'], description: 'Electronic energy, Hartree (of the frequency calculation when there is one)' },
    normal_termination: orNull(bool), optimization_converged: orNull(bool),
    missing: { type: 'array', items: str, description: 'Values the file does not give' }, notes: { type: 'array', items: str, description: 'Read these before using the values' },
    step_energies: { type: 'array', items: num, description: 'Hartree' },
    dipole_debye: obj({ vector: list(num), magnitude: num }),
    thermochemistry: obj({ temperature: num, pressure_atm: num, frequency_scale: num, quasi_rrho: bool, zero_point_energy: orNull(num), enthalpy: orNull(num), gibbs_free_energy: orNull(num), entropy_cal_per_mol_K: orNull(num) }),
    vibrations: list(obj({ mode: int, wavenumber: { type: 'number', description: 'cm-1, unscaled; negative: imaginary' }, ir_intensity: orNull(num), raman_activity: orNull(num), symmetry: orNull(str), vcd_rotational_strength: { type: 'number', description: '1e-44 esu^2 cm^2 (VCD jobs)' } }, ['mode', 'wavenumber'])),
    frontier_orbitals: list(obj({ spin: str, homo_eV: orNull(num), lumo_eV: orNull(num), gap_eV: orNull(num) }, ['spin'])),
    excited_states: list(obj({ state: int, energy_eV: num, wavelength_nm: num, oscillator_strength: orNull(num), multiplicity: orNull(str),
      rotatory_strength_length: { type: 'number', description: '1e-40 erg esu cm/G, length gauge' }, rotatory_strength_velocity: { type: 'number', description: '1e-40 erg esu cm/G, velocity gauge' } }, ['state', 'energy_eV'])),
    atomic_charges: { type: 'object', description: 'Per scheme, one charge per atom', additionalProperties: list(num) },
  }, ['name', 'energy', 'missing', 'notes']),
  vibeview_compare_structures: obj({ added: int, output: str, layers: list(layerOut) }, ['added', 'layers']),
};
const ANNOTATIONS = {
  vibeview_status: LOOKS, vibeview_help: LOOKS, vibeview_screenshot: LOOKS, vibeview_draw_2d: LOOKS, vibeview_get_structure: LOOKS, vibeview_get_results: LOOKS,
  vibeview_load_smiles: BUILDS, vibeview_open_file: BUILDS, vibeview_compare_structures: BUILDS,
};

const tools = [
  {
    name: 'vibeview_status',
    description: 'List VibeView\'s open documents: structure (atoms, formula, SMILES, charge), selection, layers with RMSD, calculation results, the agent permission level, and `busy` (computations still running, with progress 0-1). Call this first.',
    inputSchema: obj({}),
    run: async (_a, ctx) => data(await call(ctx, 'state')),
  },
  {
    name: 'vibeview_run_command',
    description: 'Run VibeView command-line commands in a document (several can be separated by \';\'). Atom numbers are 1-based. '
      + 'Useful commands: open <file>; save <file>; smiles; draw <file.svg|png|pdf>; layer add <files> | align heavy|all | list | opacity <n> <0-1>; '
      + 'rmsd [heavy|all] [file]; select <atoms>; color <atoms> <colour>; style ball|stick|spacefill|wire|cartoon; label on|off [atoms|charges]; '
      + 'measure 1 2 [3] [4] (or measure distance|angle|dihedral <atoms>); addh; xtb opt; autoopt on|off [uff|surff]; orbital homo|lumo|<n>|off; orbital keep [<n>|off]; orbital look glass|solid|…; orbital iso 0.03|80%; orbital localised [on|off|ibo|pm]; vibration <n>; export image <file.png>; convert <file> <xyz|pdb|mol|sdf|cml|cif|vasp|gjf|inp|qcin>; charges [<scheme>|list|off]; cell [show|hide|wrap]; supercell 2 2 1; undo; help. '
      + 'Call vibeview_help for the full list. By default the user allows View & build only: save, export, convert, xtb, orbital path, close, ls, name, autoopt (except autoopt off) and '
      + 'draw <file> are refused unless they switch Edit > AI Agents… to Full control, or to Ask me, where VibeView asks them about each one (vibeview_status shows the mode).',
    inputSchema: obj({ command: { type: 'string', description: 'e.g. "layer align heavy"' }, window: windowProp }, ['command']),
    run: async (a, ctx) => {
      const r = await call(ctx, 'run', withWindow(a, { command: String(a.command ?? '') }));
      const out = r.output || (r.success ? 'done' : 'failed');
      return data({ success: !!r.success, output: String(r.output || '') }, r.success ? out : 'Command failed:\n' + out);
    },
  },
  {
    name: 'vibeview_help',
    description: 'List every VibeView command with its usage.',
    inputSchema: obj({}),
    run: async (_a, ctx) => {
      const r = await call(ctx, 'commands');
      return data({ commands: r.commands || [] }, (r.commands || []).map((c) => (c.summary ? `${c.usage}  — ${c.summary}` : c.usage)).join('\n'));
    },
  },
  {
    name: 'vibeview_load_smiles',
    description: 'Build a 3D structure from a SMILES string (offline, UFF-cleaned) and show it: replace the document\'s structure, open a new document, or overlay it as a layer.',
    inputSchema: obj({ smiles: { type: 'string' }, target: { type: 'string', enum: ['replace', 'new', 'layer'], default: 'replace' }, window: windowProp }, ['smiles']),
    run: async (a, ctx) => data(await call(ctx, 'load_smiles', withWindow(a, { smiles: String(a.smiles ?? ''), target: a.target || 'replace' }))),
  },
  {
    name: 'vibeview_open_file',
    description: 'Open a structure or calculation file (XYZ, PDB, mmCIF, MOL/SDF, CML, Gaussian/ORCA/Q-Chem/xtb outputs, Molden, fchk, cube) in a new document, or overlay it as a layer on the active one.',
    inputSchema: obj({ path: { type: 'string', description: 'Absolute path (~ allowed).' }, as_layer: { type: 'boolean', default: false }, window: windowProp }, ['path']),
    run: async (a, ctx) => data(await call(ctx, 'open', withWindow(a, { path: String(a.path ?? ''), as_layer: a.as_layer === true }))),
  },
  {
    name: 'vibeview_screenshot',
    description: 'Render the 3D view of a document to a PNG image, to see what the user sees.',
    inputSchema: obj({ width: { type: 'integer', default: 1000 }, window: windowProp }),
    run: async (a, ctx) => {
      const r = await call(ctx, 'screenshot', withWindow(a, { width: a.width ?? 1000 }));
      if (!r.png_base64) throw new BridgeError('no image returned');
      return { content: [image(r.png_base64)] };
    },
  },
  {
    name: 'vibeview_draw_2d',
    description: '2D skeletal (ChemDraw-style) drawing of the document\'s structure, or of a SMILES if given. Returns a PNG and the SVG source.',
    inputSchema: obj({ smiles: { type: 'string', description: 'Optional; default: the document\'s structure.' }, atom_numbers: { type: 'boolean', default: false }, window: windowProp }),
    run: async (a, ctx) => {
      const p = withWindow(a);
      if (a.smiles) p.smiles = String(a.smiles);
      if (a.atom_numbers != null) p.atom_numbers = !!a.atom_numbers;
      const r = await call(ctx, 'draw', p);
      const out = [];
      if (r.png_base64) out.push(image(r.png_base64));
      out.push(text(`SMILES: ${r.smiles || ''}\n\nSVG:\n${r.svg || ''}`));
      return { content: out };
    },
  },
  {
    name: 'vibeview_get_structure',
    description: 'Get the document\'s current structure (or the browsed frame) as text: xyz (default), mol, sdf, pdb, cml, gjf (3D), or smiles, cdxml (ChemDraw 2D), mol2d (2D molfile).',
    inputSchema: obj({ format: { type: 'string', default: 'xyz' }, window: windowProp }),
    run: async (a, ctx) => ({ content: [text((await call(ctx, 'structure', withWindow(a, { format: a.format || 'xyz' }))).text || '')] }),
  },
  {
    name: 'vibeview_get_results',
    description: 'The results of the document\'s calculation as JSON: electronic energy, ZPE, H and G (Hartree), vibrations, frontier orbitals, excited states, dipole, atomic charges, level of theory. `missing` and `notes` say what the file lacks and what to be careful about.',
    inputSchema: obj({
      temperature: { type: 'number', default: 298.15, description: 'K' }, pressure: { type: 'number', default: 1, description: 'atm' },
      frequency_scale: { type: 'number', default: 1 }, quasi_rrho: { type: 'boolean', default: false, description: 'Quasi-RRHO entropy for low frequencies' }, window: windowProp,
    }),
    run: async (a, ctx) => data(await call(ctx, 'results', withWindow(a, { temperature: a.temperature, pressure: a.pressure, frequency_scale: a.frequency_scale, quasi_rrho: a.quasi_rrho }))),
  },
  {
    name: 'vibeview_compare_structures',
    description: 'Overlay structure files as layers on the document\'s structure, superpose them (Kabsch; atoms matched by order or by bonds, symmetry-aware) and report the RMSD of each.',
    inputSchema: obj({ paths: { type: 'array', items: { type: 'string' } }, align_on: { type: 'string', enum: ['heavy', 'all'], default: 'heavy' }, window: windowProp }, ['paths']),
    run: async (a, ctx) => {
      const paths = (Array.isArray(a.paths) ? a.paths : []).map(String);
      if (!paths.length) throw new BridgeError('give at least one path');
      const r = await call(ctx, 'compare', withWindow(a, { paths, align_on: a.align_on === 'all' ? 'all' : 'heavy' }));
      return data(r, r.output || json(r));
    },
  },
];

// ---------- JSON-RPC loop ----------
const send = (o) => process.stdout.write(JSON.stringify(o) + '\n');

let protocol = PROTOCOL_VERSIONS[0];
/** Structured results came with protocol 2025-06-18. */
const structured = () => protocol >= '2025-06-18';
/** Tool calls that are waiting or running, by JSON-RPC id. */
const calls = new Map();

/** One tool call: progress(message) tells the client how it goes (if it asked), cancel() stops it. */
function callContext(params) {
  const token = params?._meta?.progressToken;
  const wantsProgress = typeof token === 'string' || typeof token === 'number';
  const started = Date.now();
  let last = 0;
  return {
    cancelled: false, onCancel: null, wantsProgress,
    progress(message) {
      if (!wantsProgress || this.cancelled) return;
      last = Math.max(last + 0.1, (Date.now() - started) / 1000);   // seconds; must grow with each notification
      send({ jsonrpc: '2.0', method: 'notifications/progress', params: { progressToken: token, progress: Math.round(last * 10) / 10, message: message || 'working' } });
    },
    cancel() { if (!this.cancelled) { this.cancelled = true; this.onCancel?.(); } },
  };
}

async function handle(msg) {
  if (!msg || typeof msg !== 'object') return;
  const id = msg.id;
  const hasId = id !== undefined && id !== null;
  const method = typeof msg.method === 'string' ? msg.method : '';
  const params = msg.params && typeof msg.params === 'object' ? msg.params : {};
  const reply = (result) => { if (hasId) send({ jsonrpc: '2.0', id, result }); };
  const fail = (code, message) => { if (hasId) send({ jsonrpc: '2.0', id, error: { code, message } }); };

  switch (method) {
    case 'initialize': {
      const asked = typeof params.protocolVersion === 'string' ? params.protocolVersion : PROTOCOL_VERSIONS[0];
      protocol = PROTOCOL_VERSIONS.includes(asked) ? asked : PROTOCOL_VERSIONS[0];
      reply({
        protocolVersion: protocol,
        capabilities: { tools: { listChanged: false } },
        serverInfo: { name: 'vibeview', title: 'VibeView', version: SERVER_VERSION },
        instructions: 'VibeView is a Windows molecular viewer/builder. Start with vibeview_status. Build molecules with vibeview_load_smiles, '
          + 'look with vibeview_screenshot or vibeview_draw_2d, compare conformers with vibeview_compare_structures, and do anything '
          + 'else with vibeview_run_command (vibeview_help lists the commands). Atom numbers are 1-based.',
      });
      return;
    }
    case 'notifications/initialized': return;
    case 'ping': reply({}); return;
    case 'tools/list':
      reply({ tools: tools.map((t) => ({ name: t.name, description: t.description, inputSchema: t.inputSchema, annotations: ANNOTATIONS[t.name] || ACTS,
        ...(structured() && OUTPUT[t.name] ? { outputSchema: OUTPUT[t.name] } : {}) })) });
      return;
    case 'tools/call': {
      const tool = tools.find((t) => t.name === params.name);
      if (!tool) { fail(-32602, `unknown tool: ${params.name}`); return; }
      const ctx = calls.get(id) || callContext(params);
      if (ctx.cancelled) return;   // a cancelled call gets no answer
      try {
        const r = await tool.run(params.arguments && typeof params.arguments === 'object' ? params.arguments : {}, ctx);
        if (ctx.cancelled) return;
        reply({ content: r.content, ...(structured() && r.structuredContent ? { structuredContent: r.structuredContent } : {}), isError: false });
      } catch (e) {
        if (ctx.cancelled) return;
        reply({ content: [text(e instanceof BridgeError ? e.message : String(e && e.message || e))], isError: true });
      }
      return;
    }
    default:
      if (hasId) fail(-32601, `method not found: ${method}`);
  }
}

/** Takes a message as it arrives: a cancellation acts at once, the rest waits for its turn. */
function accept(m, enqueue) {
  if (m?.method === 'notifications/cancelled') { calls.get(m.params?.requestId)?.cancel(); return; }
  if (m?.method === 'tools/call' && m.id != null) {
    const ctx = callContext(m.params);
    calls.set(m.id, ctx);
    enqueue(() => handle(m).finally(() => { if (calls.get(m.id) === ctx) calls.delete(m.id); }));
  } else enqueue(() => handle(m));
}

function main() {
  const argv = process.argv.slice(2);
  if (argv.includes('--version')) { process.stdout.write(`vibeview-mcp ${SERVER_VERSION}\n`); return; }
  if (argv.includes('--help')) {
    process.stdout.write(`vibeview-mcp ${SERVER_VERSION}: MCP server (stdio) for VibeView for Windows.\n`
      + 'Configure your MCP client to run this program; turn on VibeView > Edit > AI Agents….\n'
      + `Pipe: ${pipePath()} (override with VIBEVIEW_PIPE). Token: ${tokenPath()}.\n`);
    return;
  }
  log(`ready (pipe ${pipePath()})`);
  let buf = '';
  // Requests are handled in order (a client that pipelines calls gets answers in the same order).
  let chain = Promise.resolve();
  process.stdin.setEncoding('utf8');
  process.stdin.on('data', (chunk) => {
    buf += chunk;
    let nl;
    while ((nl = buf.indexOf('\n')) >= 0) {
      const line = buf.slice(0, nl).trim();
      buf = buf.slice(nl + 1);
      if (!line) continue;
      let msg;
      try { msg = JSON.parse(line); } catch { send({ jsonrpc: '2.0', id: null, error: { code: -32700, message: 'parse error' } }); continue; }
      const batch = Array.isArray(msg) ? msg : [msg];
      for (const m of batch) accept(m, (run) => { chain = chain.then(run).catch((e) => log(`error: ${e.stack || e}`)); });
    }
  });
  process.stdin.on('end', () => { chain.then(() => process.exit(0)); });
}

main();
