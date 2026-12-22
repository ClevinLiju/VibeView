'use strict';
// vibeview-mcp: a Model Context Protocol server (stdio, JSON-RPC 2.0) that lets AI agents drive VibeView for Windows.
// Port of the macOS Sources/VibeViewMCP/main.swift. Plain Node, no dependencies.
//
// MCP clients (Claude Code / Desktop, Gemini CLI, Codex CLI, Cursor, LM Studio…) start this program and talk to it
// over stdin/stdout. It runs with VibeView's own executable in Node mode (ELECTRON_RUN_AS_NODE=1; vibeview-mcp.cmd
// does that) or with any Node 18+. Each tool call is forwarded to the running app through its named pipe
// \\.\pipe\vibeview-agent-<user> (open while Edit ▸ AI Agents… ▸ "Allow AI agents to control VibeView" is on),
// authenticated with the token in %APPDATA%\VibeView\agent-token. Logs go to stderr; stdout carries only protocol
// messages. If VibeView isn't running, it is started and given up to 10 s to open the pipe.

const net = require('net');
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
async function connectOrLaunch() {
  let s = await tryConnect();
  if (s) { launched = false; return s; }   // running: start it again if it is closed later
  if (!launched) {
    const lc = launchCommand();
    if (lc) {
      launched = true;
      log(`starting VibeView: ${lc.cmd}`);
      const env = { ...process.env };
      delete env.ELECTRON_RUN_AS_NODE;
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
    s = await tryConnect();
    if (s) return s;
  }
  throw new BridgeError('Can\'t reach VibeView. Open VibeView and turn on Edit > AI Agents… > "Allow AI agents to control VibeView". '
    + `(Looked for ${pipePath()}.)`);
}

let nextId = 1;
/** Sends one request and waits for its reply. Retries once while the app is starting. */
async function call(method, params = {}, retry = true) {
  const sock = await connectOrLaunch();
  const id = nextId++;
  const reply = await new Promise((resolve, reject) => {
    const timer = setTimeout(() => { reject(new BridgeError(`VibeView did not answer ${method} in time`)); sock.destroy(); }, REPLY_TIMEOUT_MS);
    sock.once('close', () => clearTimeout(timer));
    let buf = '';
    sock.setEncoding('utf8');
    sock.on('data', (c) => {
      buf += c;
      const nl = buf.indexOf('\n');
      if (nl >= 0) { sock.end(); try { resolve(JSON.parse(buf.slice(0, nl))); } catch { reject(new BridgeError('bad reply from VibeView')); } }
    });
    sock.on('error', () => reject(new BridgeError('lost the connection to VibeView')));
    sock.on('close', () => { if (buf.indexOf('\n') < 0) reject(new BridgeError('VibeView closed the connection')); });
    sock.write(JSON.stringify({ id, method, params, token: readToken() }) + '\n');
  });
  if (reply.error) {
    // The token is written as the pipe opens: right after a start it can be read a moment too early.
    if (retry && reply.error.code === 'unauthorized') { await new Promise((r) => setTimeout(r, 300)); return call(method, params, false); }
    if (retry && reply.error.code === 'no_window') { await new Promise((r) => setTimeout(r, 1500)); return call(method, params, false); }
    throw new BridgeError(reply.error.message || 'VibeView reported an error');
  }
  return reply.result || {};
}

// ---------- tools ----------
const text = (s) => ({ type: 'text', text: s });
const image = (b64) => ({ type: 'image', data: b64, mimeType: 'image/png' });
const json = (o) => JSON.stringify(o, null, 2);
const obj = (properties, required = []) => ({ type: 'object', properties, required });
const windowProp = { type: 'integer', description: 'Window (document tab) index from vibeview_status: 0 is the first tab opened, whichever is active (default: the active document).' };
const withWindow = (a, p = {}) => (a.window != null ? { ...p, window: a.window } : p);

const tools = [
  {
    name: 'vibeview_status',
    description: 'List VibeView\'s open documents: structure (atoms, formula, SMILES, charge), selection, layers with RMSD, calculation results, the agent permission level, and `busy` (computations still running, with progress 0-1). Call this first.',
    inputSchema: obj({}),
    run: async () => [text(json(await call('state')))],
  },
  {
    name: 'vibeview_run_command',
    description: 'Run VibeView command-line commands in a document (several can be separated by \';\'). Atom numbers are 1-based. '
      + 'Useful commands: open <file>; save <file>; smiles; draw <file.svg|png|pdf>; layer add <files> | align heavy|all | list | opacity <n> <0-1>; '
      + 'rmsd [heavy|all] [file]; select <atoms>; color <atoms> <colour>; style ball|stick|spacefill|wire|cartoon; label on|off [atoms|charges]; '
      + 'measure 1 2 [3] [4] (or measure distance|angle|dihedral <atoms>); addh; xtb opt; autoopt on|off [uff|surff]; orbital homo|lumo|<n>|off; orbital keep [<n>|off]; orbital look glass|solid|…; orbital iso 0.03|80%; orbital localised [on|off|ibo|pm]; vibration <n>; export image <file.png>; convert <file> <xyz|pdb|mol|sdf|cml|cif|vasp|gjf|inp|qcin>; charges [<scheme>|list|off]; cell [show|hide|wrap]; supercell 2 2 1; undo; help. '
      + 'Call vibeview_help for the full list. By default the user allows View & build only: save, export, convert, xtb, orbital path, close, ls, autoopt (except autoopt off) and '
      + 'draw <file> are refused unless they switch Edit > AI Agents… to Full control (vibeview_status shows the mode).',
    inputSchema: obj({ command: { type: 'string', description: 'e.g. "layer align heavy"' }, window: windowProp }, ['command']),
    run: async (a) => {
      const r = await call('run', withWindow(a, { command: String(a.command ?? '') }));
      const out = r.output || (r.success ? 'done' : 'failed');
      return [text(r.success ? out : 'Command failed:\n' + out)];
    },
  },
  {
    name: 'vibeview_help',
    description: 'List every VibeView command with its usage.',
    inputSchema: obj({}),
    run: async () => {
      const r = await call('commands');
      return [text((r.commands || []).map((c) => (c.summary ? `${c.usage}  — ${c.summary}` : c.usage)).join('\n'))];
    },
  },
  {
    name: 'vibeview_load_smiles',
    description: 'Build a 3D structure from a SMILES string (offline, UFF-cleaned) and show it: replace the document\'s structure, open a new document, or overlay it as a layer.',
    inputSchema: obj({ smiles: { type: 'string' }, target: { type: 'string', enum: ['replace', 'new', 'layer'], default: 'replace' }, window: windowProp }, ['smiles']),
    run: async (a) => [text(json(await call('load_smiles', withWindow(a, { smiles: String(a.smiles ?? ''), target: a.target || 'replace' }))))],
  },
  {
    name: 'vibeview_open_file',
    description: 'Open a structure or calculation file (XYZ, PDB, mmCIF, MOL/SDF, CML, Gaussian/ORCA/Q-Chem/xtb outputs, Molden, fchk, cube) in a new document, or overlay it as a layer on the active one.',
    inputSchema: obj({ path: { type: 'string', description: 'Absolute path (~ allowed).' }, as_layer: { type: 'boolean', default: false }, window: windowProp }, ['path']),
    run: async (a) => [text(json(await call('open', withWindow(a, { path: String(a.path ?? ''), as_layer: a.as_layer === true }))))],
  },
  {
    name: 'vibeview_screenshot',
    description: 'Render the 3D view of a document to a PNG image, to see what the user sees.',
    inputSchema: obj({ width: { type: 'integer', default: 1000 }, window: windowProp }),
    run: async (a) => {
      const r = await call('screenshot', withWindow(a, { width: a.width ?? 1000 }));
      if (!r.png_base64) throw new BridgeError('no image returned');
      return [image(r.png_base64)];
    },
  },
  {
    name: 'vibeview_draw_2d',
    description: '2D skeletal (ChemDraw-style) drawing of the document\'s structure, or of a SMILES if given. Returns a PNG and the SVG source.',
    inputSchema: obj({ smiles: { type: 'string', description: 'Optional; default: the document\'s structure.' }, atom_numbers: { type: 'boolean', default: false }, window: windowProp }),
    run: async (a) => {
      const p = withWindow(a);
      if (a.smiles) p.smiles = String(a.smiles);
      if (a.atom_numbers != null) p.atom_numbers = !!a.atom_numbers;
      const r = await call('draw', p);
      const out = [];
      if (r.png_base64) out.push(image(r.png_base64));
      out.push(text(`SMILES: ${r.smiles || ''}\n\nSVG:\n${r.svg || ''}`));
      return out;
    },
  },
  {
    name: 'vibeview_get_structure',
    description: 'Get the document\'s current structure (or the browsed frame) as text: xyz (default), mol, sdf, pdb, cml, gjf (3D), or smiles, cdxml (ChemDraw 2D), mol2d (2D molfile).',
    inputSchema: obj({ format: { type: 'string', default: 'xyz' }, window: windowProp }),
    run: async (a) => [text((await call('structure', withWindow(a, { format: a.format || 'xyz' }))).text || '')],
  },
  {
    name: 'vibeview_compare_structures',
    description: 'Overlay structure files as layers on the document\'s structure, superpose them (Kabsch; atoms matched by order or by bonds, symmetry-aware) and report the RMSD of each.',
    inputSchema: obj({ paths: { type: 'array', items: { type: 'string' } }, align_on: { type: 'string', enum: ['heavy', 'all'], default: 'heavy' }, window: windowProp }, ['paths']),
    run: async (a) => {
      const paths = (Array.isArray(a.paths) ? a.paths : []).map(String);
      if (!paths.length) throw new BridgeError('give at least one path');
      const r = await call('compare', withWindow(a, { paths, align_on: a.align_on === 'all' ? 'all' : 'heavy' }));
      return [text(r.output || json(r))];
    },
  },
];

// ---------- JSON-RPC loop ----------
const send = (o) => process.stdout.write(JSON.stringify(o) + '\n');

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
      reply({
        protocolVersion: PROTOCOL_VERSIONS.includes(asked) ? asked : PROTOCOL_VERSIONS[0],
        capabilities: { tools: { listChanged: false } },
        serverInfo: { name: 'vibeview', title: 'VibeView', version: SERVER_VERSION },
        instructions: 'VibeView is a Windows molecular viewer/builder. Start with vibeview_status. Build molecules with vibeview_load_smiles, '
          + 'look with vibeview_screenshot or vibeview_draw_2d, compare conformers with vibeview_compare_structures, and do anything '
          + 'else with vibeview_run_command (vibeview_help lists the commands). Atom numbers are 1-based.',
      });
      return;
    }
    case 'notifications/initialized': case 'notifications/cancelled': return;
    case 'ping': reply({}); return;
    case 'tools/list':
      reply({ tools: tools.map((t) => ({ name: t.name, description: t.description, inputSchema: t.inputSchema })) });
      return;
    case 'tools/call': {
      const tool = tools.find((t) => t.name === params.name);
      if (!tool) { fail(-32602, `unknown tool: ${params.name}`); return; }
      try {
        reply({ content: await tool.run(params.arguments && typeof params.arguments === 'object' ? params.arguments : {}), isError: false });
      } catch (e) {
        reply({ content: [text(e instanceof BridgeError ? e.message : String(e && e.message || e))], isError: true });
      }
      return;
    }
    default:
      if (hasId) fail(-32601, `method not found: ${method}`);
  }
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
      for (const m of batch) chain = chain.then(() => handle(m)).catch((e) => log(`error: ${e.stack || e}`));
    }
  });
  process.stdin.on('end', () => { chain.then(() => process.exit(0)); });
}

main();
