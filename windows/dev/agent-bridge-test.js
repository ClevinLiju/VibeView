'use strict';
// The agent bridge (main/agent-server.js) and the MCP server without the app: a stand-in window answers the requests.
// Checks the end of Full control, cancellation, progress, structured results and, if Python is there, mcp/vibeview.py.
//   node dev/agent-bridge-test.js
const fs = require('fs');
const os = require('os');
const net = require('net');
const path = require('path');
const { spawn, spawnSync } = require('child_process');

const pipe = `vv-bridge-test-${process.pid}`;
const appData = fs.mkdtempSync(path.join(os.tmpdir(), 'vv-bridge-'));
const userDir = path.join(appData, 'VibeView');
fs.mkdirSync(userDir);
Object.assign(process.env, { VIBEVIEW_PIPE: pipe, APPDATA: appData });
for (const k of ['VIBEVIEW_AGENTS', 'VIBEVIEW_AGENT_PERMISSION']) delete process.env[k];
const { AgentBridge } = require('../main/agent-server');

let failures = 0;
const check = (name, ok, detail = '') => { console.log(`${ok ? 'PASS' : 'FAIL'}  ${name}${detail !== '' ? '  ' + detail : ''}`); if (!ok) failures++; };
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const settingsFile = path.join(userDir, 'agents.json');
const onDisk = () => JSON.parse(fs.readFileSync(settingsFile, 'utf8'));
/** Calls `each` with every line of JSON from a stream. */
function lines(stream, each) {
  let buf = '';
  stream.setEncoding('utf8');
  stream.on('data', (d) => { buf += d; let nl; while ((nl = buf.indexOf('\n')) >= 0) { const l = buf.slice(0, nl); buf = buf.slice(nl + 1); if (l.trim()) each(JSON.parse(l)); } });
}
const waitFor = async (find, ms) => { for (let t = 0; t < ms; t += 10) { const m = find(); if (m) return m; await sleep(10); } return null; };

/** The window: `run {command: "slow <ms>"}` takes that long unless it is cancelled. */
function fakeApp() {
  const ipc = new Map();
  const app = { sent: [], ran: [], stopped: 0, answer: async () => true };
  const jobs = new Map();
  let turn = Promise.resolve();
  const cancelled = { error: { code: 'cancelled', message: 'cancelled' } };
  const work = async (m, job) => {
    if (m.method === 'state') return { result: { app: 'VibeView', version: '0', platform: 'windows', agent_permission: m.permission, windows: [] } };
    if (m.method === 'refused') return { result: {} };   // only shown in the console
    const ms = Number(/^slow (\d+)/.exec(m.params.command || '')?.[1] || 0);
    const end = Date.now() + ms;
    while (Date.now() < end) { if (job.cancelled) return cancelled; await sleep(20); }
    app.ran.push(m.params.command);
    return { result: { success: true, output: `did ${m.params.command} é` } };
  };
  const send = (channel, a) => {
    app.sent.push([channel, a]);
    if (channel === 'agent-cancel') { const j = jobs.get(a); if (j) { j.cancelled = true; if (j.running) app.stopped++; } }
    if (channel !== 'agent-request') return;
    const job = { cancelled: false, running: false };
    jobs.set(a.reqId, job);
    const go = async () => {
      job.running = true;
      ipc.get('agent:note')({}, a.reqId, `running ${a.params.command || a.method}`);
      ipc.get('agent:reply')({}, a.reqId, job.cancelled ? cancelled : await work(a, job));
    };
    if (a.method === 'state') go(); else turn = turn.then(go);
  };
  const win = { isDestroyed: () => false, webContents: { send } };
  app.bridge = new AgentBridge({
    userDir, logPath: path.join(userDir, 'agents.log'), getWindow: () => win, isRendererReady: () => true,
    isPackaged: false, appRoot: path.resolve(__dirname, '..'), execPath: 'x', resourcesPath: '',
    approve: (what, _reason, stop) => app.answer(what, stop), engineCheck: async (line) => app.engine?.(line) ?? null, stopCommands: () => {},
    ipcMain: { handle: (c, f) => ipc.set(c, f), on: (c, f) => ipc.set(c, f) },
  });
  app.configure = (s) => ipc.get('agent:configure')({}, s);
  return app;
}

/** One connection that shows the plain token. */
async function client() {
  const s = net.connect(`\\\\.\\pipe\\${pipe}`);
  const got = [];
  lines(s, (m) => got.push(m));
  s.on('error', () => {});
  await new Promise((r) => { s.once('connect', r); });
  const token = fs.readFileSync(path.join(userDir, `agent-token-${pipe}`), 'utf8');
  return {
    got, end: () => s.destroy(),
    send: (o, t = token) => s.write(JSON.stringify({ token: t, ...o }) + '\n'),
    reply: (id, ms = 5000) => waitFor(() => got.find((x) => x.id === id && !x.progress), ms),
  };
}

function mcp() {
  const c = spawn(process.execPath, [path.resolve(__dirname, '..', 'mcp', 'vibeview-mcp.js')], { stdio: ['pipe', 'pipe', 'ignore'] });
  const got = [];
  lines(c.stdout, (m) => got.push(m));
  const send = (o) => c.stdin.write(JSON.stringify({ jsonrpc: '2.0', ...o }) + '\n');
  return {
    got, send, end: () => c.stdin.end(), reply: (id, ms = 8000) => waitFor(() => got.find((x) => x.id === id), ms),
    call: (id, name, args = {}, meta = null) => send({ id, method: 'tools/call', params: { name, arguments: args, ...(meta ? { _meta: meta } : {}) } }),
  };
}

async function fullControl() {
  const write = (s) => fs.writeFileSync(settingsFile, JSON.stringify(s));
  const level = () => { const b = fakeApp().bridge; clearInterval(b.expiryTimer); return `${b.permission} ${b.fullEnds}`; };
  check('no settings file: View & build', level() === 'safe null', level());
  for (const p of ['safe', 'ask']) { write({ enabled: true, permission: p }); check(`old file with ${p}`, level() === `${p} null`, level()); }
  write({ enabled: true, permission: 'full' }); check('old file with full: stays, without an end', level() === 'full never', level());
  write({ enabled: true, permission: 'safe', fullUntil: Date.now() + 60_000 }); check('an hour still running after a restart', level() === 'full hour', level());
  write({ enabled: true, permission: 'safe', fullUntil: Date.now() - 1 }); check('an hour that ended while closed', level() === 'safe null', level());
  write({ enabled: true, permission: 'safe', fullUntil: Date.now() + 86_400_000 }); check('more than an hour left (clock set back): ended', level() === 'safe null', level());

  write({ enabled: true, permission: 'safe' });
  const app = fakeApp(); const b = app.bridge;
  b.sync();
  await waitFor(() => b.running, 3000);
  check('listening', b.running, b.lastError || '');
  let i = await app.configure({ permission: 'full' });
  check('a new choice of Full control ends when VibeView closes', i.permission === 'full' && i.fullEnds === 'close');
  check('… and is not written down', onDisk().permission === 'safe' && !('fullUntil' in onDisk()), JSON.stringify(onDisk()));
  check('… so the next start is View & build', level() === 'safe null');
  i = await app.configure({ enabled: true });
  check('other changes keep it', i.fullEnds === 'close');
  const c = await client();
  const save = async (id) => { c.send({ id, method: 'run', params: { command: 'save x.xyz' } }); return c.reply(id); };
  check('Full control runs save', !!(await save(1))?.result);
  for (const [id, method] of [[90, 'lookup.suggest'], [91, 'lookup.download'], [92, 'lookup.structure']]) {
    c.send({ id, method, params: { query: 'NaCl', source: 'cod', id: 'cod:1000041' } });
    check(`${method} (the online databases) is out of reach of agents, even with Full control`, (await c.reply(id))?.error?.code === 'unknown_method');
  }
  b.closed();
  check('after closing, save is refused by the bridge', (await save(2))?.error?.code === 'not_allowed');
  check('… and never reaches the window', app.ran.length === 1, app.ran.join());
  i = await app.configure({ permission: 'full', fullEnds: 'hour' });
  check('after an hour: until a time on disk', i.fullEnds === 'hour' && Math.abs(i.fullUntil - Date.now() - 3_600_000) < 2000 && onDisk().permission === 'safe' && onDisk().fullUntil === i.fullUntil);
  c.send({ id: 3, method: 'state' });
  check('status says when it ends', (await c.reply(3))?.result?.full_control_ends === new Date(i.fullUntil).toISOString());
  b.closed();
  check('closing does not end the hour', b.permission === 'full');
  const now = Date.now; const perf = performance.now;
  Date.now = () => now() + 3_600_001;
  check('when the hour is over, save is refused', (await save(4))?.error?.code === 'not_allowed');
  Date.now = now;
  check('… for good, on disk too', b.permission === 'safe' && !('fullUntil' in onDisk()));
  check('… and the window was told', app.sent.at(-2)?.[0] === 'agent-status' || app.sent.some(([ch, a]) => ch === 'agent-status' && a.permission === 'safe'));
  await app.configure({ permission: 'full', fullEnds: 'hour' });
  Date.now = () => now() - 7_200_000; performance.now = () => perf.call(performance) + 3_600_001;
  check('setting the clock back does not stretch the hour', b.permission === 'safe');
  Date.now = now; delete performance.now; if (performance.now !== perf) performance.now = perf;
  await app.configure({ permission: 'full', fullEnds: 'hour' });
  b.settings.fullUntil = Date.now() + 100;
  await sleep(5400);
  check('the timer ends it without a request', app.sent.at(-1)[1].permission === 'safe');
  await app.configure({ permission: 'full', fullEnds: 'never' });
  b.closed();
  check('never: stays, on disk too', b.permission === 'full' && onDisk().permission === 'full' && level() === 'full never');
  const log = fs.readFileSync(path.join(userDir, 'agents.log'), 'utf8');
  check('the log has the four ends', (log.match(/Full control ended/g) || []).length === 4);
  await app.configure({ permission: 'safe' });
  return { app, c };
}

async function cancelAndProgress(app, c) {
  c.send({ id: 10, method: 'run', params: { command: 'slow 2300' }, progress: true });
  const r = await c.reply(10);
  const p = c.got.filter((m) => m.id === 10 && m.progress);
  check('progress once a second, then the reply', p.length === 2 && p[1].progress.seconds === 2 && /slow/.test(p[0].progress.message) && !!r.result, JSON.stringify(p));
  c.send({ id: 11, method: 'run', params: { command: 'slow 1200' } });
  await c.reply(11);
  check('no progress lines unless asked for', !c.got.some((m) => m.id === 11 && m.progress));
  c.send({ id: 12, method: 'run', params: { command: 'slow 5000' } });
  c.send({ id: 13, method: 'run', params: { command: 'second' } });
  await sleep(200);
  c.send({ id: 14, method: 'cancel', params: { id: 13 } });
  c.send({ id: 15, method: 'cancel', params: { id: 12 } }, 'wrong token');
  await sleep(300);
  check('cancel needs the token', (await c.reply(15))?.error?.code === 'unauthorized' && !c.got.some((m) => m.id === 12));
  const other = await client();
  other.send({ id: 1, method: 'cancel', params: { id: 12 } });
  check('another connection cannot cancel it', (await other.reply(1))?.result?.found === false);
  other.end();
  const t0 = Date.now();
  c.send({ id: 16, method: 'cancel', params: { id: 12 } });
  check('a running command stops', (await c.reply(12))?.error?.code === 'cancelled' && Date.now() - t0 < 1000 && app.stopped === 1, `${Date.now() - t0} ms`);
  check('a waiting one never starts', (await c.reply(13))?.error?.code === 'cancelled' && !app.ran.includes('second'));
  await app.configure({ permission: 'ask' });
  app.ran.length = 0;
  let closed = false;
  app.answer = (_w, stop) => new Promise((res) => { stop.addEventListener('abort', () => { closed = true; res(true); }); });   // "allowed" too late
  c.send({ id: 17, method: 'run', params: { command: 'save x.xyz' }, progress: true });
  await sleep(1300);
  check('progress says that the user is asked', /user/.test(c.got.find((m) => m.id === 17)?.progress?.message || ''));
  c.send({ id: 18, method: 'cancel', params: { id: 17 } });
  check('cancelling takes the question away and runs nothing', (await c.reply(17))?.error?.code === 'cancelled' && closed && !app.ran.length);
  await app.configure({ permission: 'safe' });
}

/** Ask me, and a path on another computer: a yes is for that computer, not for writing files as well. */
async function askMe(app, c) {
  await app.configure({ permission: 'ask' });
  const asked = [];
  const run = async (id, command, ...answers) => {
    asked.length = 0; app.ran.length = 0;
    app.answer = async (what) => { asked.push(what); return answers.shift() ?? false; };
    c.send({ id, method: 'run', params: { command } });
    const r = await c.reply(id);
    return { ok: !!r?.result, code: r?.error?.code, ran: app.ran.length, asked: asked.length, permission: app.sent.filter(([ch]) => ch === 'agent-request').at(-1)[1].permission };
  };
  const far = '\\\\server\\share\\x';
  let r = await run(40, `open ${far}.xyz`, true);
  check('Ask me: after a yes a file on another computer opens, with the rights of View & build', r.ok && r.ran === 1 && r.asked === 1 && r.permission === 'safe', JSON.stringify(r));
  r = await run(41, `export image ${far}.png`, true, false);
  check('… writing there is a second question, and a no counts', r.code === 'not_allowed' && r.asked === 2 && r.ran === 0, JSON.stringify(r));
  r = await run(42, `export image ${far}.png`, true, true);
  check('… and a yes to both runs it', r.ok && r.asked === 2 && r.ran === 1 && r.permission === 'full', JSON.stringify(r));
  r = await run(43, `open ${far}.xyz`, false);
  check('… a no to the first opens nothing', r.code === 'not_allowed' && r.asked === 1 && r.ran === 0, JSON.stringify(r));
  // Only the engine's parser sees the path.
  app.engine = (line) => ({ refusal: null, networkPath: line.includes('odd') ? '\\\\odd\\share' : null });
  r = await run(45, 'open odd', false);
  check('… a path that only the engine finds is asked about as well', r.code === 'not_allowed' && r.asked === 1 && r.ran === 0, JSON.stringify(r));
  await app.configure({ permission: 'safe' });
  r = await run(44, `open ${far}.xyz`, true);
  check('View & build refuses it without asking', r.code === 'not_allowed' && r.asked === 0 && r.ran === 0, JSON.stringify(r));
  r = await run(46, 'open odd', true);
  check('… and what only the engine finds', r.code === 'not_allowed' && r.asked === 0 && r.ran === 0, JSON.stringify(r));
  app.engine = null;
  // However it is written: the engine takes more characters for white space than JavaScript does.
  const other = ['open\u0085\\\\s\\x', 'open \u0301\\\\s\\x', 'open \u200d\\\\s\\x', 'open //s/x', 'open "\\\\s\\x y"', 'open \\\\?\\UNC\\s\\x', 'open \\??\\UNC\\s\\x', 'layer add a.xyz //s/x',
    'open \\\\wsl$\\u\\..\\..\\s\\x', 'open "\\\\wsl$\\u v\\..\\..\\s\\x"', 'open a.xyz;open //s/x', 'open\u3000//s/x'];
  const here = ['open C:\\\\d\\\\x.xyz', 'open a//b.xyz', "smiles 'F/C=C\\\\F'", "smiles 'C(\\\\F)=C/F'", 'open \\\\wsl.localhost\\u\\x.xyz', 'open //wsl$/u/x.xyz', 'open cafe\u0301//x.xyz', 'measure 1 2'];
  let k = 100; const wrong = [];
  for (const line of other) if ((await run(k++, line)).code !== 'not_allowed') wrong.push(line);
  for (const line of here) if (!(await run(k++, line)).ok) wrong.push(line);
  check('View & build tells paths on another computer from those here', wrong.length === 0, JSON.stringify(wrong));
  // The window splits the lines that it runs itself: it must see no path on another computer that the check doesn't.
  const { consoleWords } = await import('../renderer/src/console-words.js');
  const words = consoleWords('layer add "C:\\my files\\a.xyz" \'b c.xyz\' it\'s.xyz d"e.xyz');
  check('quotes round a word keep its spaces', words.join('|') === 'layer|add|C:\\my files\\a.xyz|b c.xyz|it\'s.xyz|d"e.xyz', words.join('|'));
  const missed = [];
  for (const q of ['"', "'"]) for (const p of ['//s/x', '\\\\s\\x', '\\??\\UNC\\s\\x']) {
    for (const line of [`layer add ${q}a${q}${p}`, `layer add ${q}a b${q}${p}`, `layer add ${q}${q}${p}`, `rmsd ${q}${p} y${q}`, `rmsd a${q}${p}${q}`, `layer add ${q}a${p}`]) {
      if (consoleWords(line).some((w) => /^[\\/](?:[\\/]|\?\?)/.test(w)) && (await run(k++, line)).code !== 'not_allowed') missed.push(line);
    }
  }
  check('… and the window opens nothing there unseen', missed.length === 0, JSON.stringify(missed));
}

async function mcpServer(app) {
  const m = mcp();
  m.send({ id: 1, method: 'initialize', params: { protocolVersion: '2025-06-18' } }); await m.reply(1);
  m.send({ id: 2, method: 'tools/list' });
  const withSchema = (await m.reply(2)).result.tools.filter((t) => t.outputSchema).map((t) => t.name);
  check('outputSchema on the tools that return JSON', withSchema.length === 7, withSchema.join(' '));
  m.call('a', 'vibeview_run_command', { command: 'slow 2300' }, { progressToken: 'tok' });
  const r = await m.reply('a');
  const notes = m.got.filter((x) => x.method === 'notifications/progress').map((x) => x.params);
  check('structuredContent', r.result.structuredContent?.success === true && r.result.structuredContent.output === r.result.content[0].text);
  check('progress notifications grow', notes.length === 2 && notes.every((n) => n.progressToken === 'tok') && notes[1].progress > notes[0].progress, JSON.stringify(notes));
  app.ran.length = 0;
  m.call(20, 'vibeview_run_command', { command: 'slow 6000' });
  m.call(21, 'vibeview_run_command', { command: 'queued' });
  m.call(22, 'vibeview_run_command', { command: 'after' });
  await sleep(400);
  for (const requestId of [21, 20, 999]) m.send({ method: 'notifications/cancelled', params: { requestId } });
  const next = await m.reply(22, 4000);
  check('MCP: cancelled calls stop, get no answer, and the next one runs', !!next && !m.got.some((x) => x.id === 20 || x.id === 21) && app.ran.join() === 'after', app.ran.join());
  m.end();
  const old = mcp();
  old.send({ id: 1, method: 'initialize', params: { protocolVersion: '2025-03-26' } }); await old.reply(1);
  old.send({ id: 2, method: 'tools/list' }); old.call(3, 'vibeview_status');
  const list = await old.reply(2); const status = await old.reply(3);
  check('older protocols: neither schema nor structured results', !list.result.tools.some((t) => t.outputSchema) && !status.result.structuredContent && !!status.result.content[0].text);
  old.end();
}

async function pythonClient(app, c) {
  // Without Python, Windows has a stand-in of that name that opens the Store, or waits for ever.
  if (spawnSync('python', ['--version'], { timeout: 10_000 }).status !== 0) { console.log('SKIP  Python client: no python'); return; }
  const file = path.resolve(__dirname, '..', 'mcp', 'vibeview.py');
  const py = (args, env = {}) => new Promise((res) => {
    const p = spawn('python', args, { env: { ...process.env, PYTHONDONTWRITEBYTECODE: '1', PYTHONUTF8: '1', PYTHONPATH: path.dirname(file), ...env } });
    let out = '', err = '';
    p.stdout.on('data', (d) => { out += d; }); p.stderr.on('data', (d) => { err += d; });
    p.on('close', (code) => res({ code, out: out.trim(), err: err.trim() }));
  });
  let r = await py([file, 'status']);
  check('python status', r.code === 0 && JSON.parse(r.out).app === 'VibeView', r.err);
  r = await py([file, 'run', 'hello']); check('python run', r.code === 0 && r.out === 'did hello é', r.out + r.err);
  r = await py([file, 'run', 'save x.xyz']); check('python: a refusal is an error', r.code === 1 && /View & build/.test(r.err), r.err.slice(0, 90));
  r = await py(['-c', 'import vibeview\nn=[]\nprint(vibeview.VibeView(progress=lambda s,m:n.append((s,m))).run("slow 2300"),n)']);
  check('python progress', r.code === 0 && /\(2, 'running slow 2300'\)/.test(r.out), r.out + r.err);
  app.ran.length = 0;
  r = await py(['-c', 'import vibeview\ntry: vibeview.VibeView(timeout=0.5).run("slow 4000")\nexcept vibeview.VibeViewError as e: print(e.code)']);
  c.send({ id: 30, method: 'run', params: { command: 'free' } });
  check('python timeout cancels the request', r.out === 'timeout' && !!(await c.reply(30, 1500))?.result && app.ran.join() === 'free', r.out + r.err);
  r = await py([file, 'status'], { VIBEVIEW_PIPE: 'vv-nobody' }); check('python: not running', r.code === 1 && /not listening/.test(r.err), r.err);
  // Somebody else's pipe learns neither the token nor the request.
  const name = `${pipe}-impostor`; let seen = '';
  const server = net.createServer((s) => { s.on('error', () => {}); s.on('data', (d) => { seen += d; s.write(JSON.stringify({ id: 0, result: { nonce: 'ab'.repeat(24), proof: 'cd'.repeat(32) } }) + '\n'); }); });
  await new Promise((res) => { server.listen(`\\\\.\\pipe\\${name}`, res); });
  fs.writeFileSync(path.join(userDir, `agent-token-${name}`), 'secret-token');
  r = await py([file, 'run', 'confidential'], { VIBEVIEW_PIPE: name });
  check('python: an impostor on the pipe learns nothing', r.code === 1 && seen.includes('hello') && !/secret-token|confidential/.test(seen), r.err);
  server.close();
}

(async () => {
  const { app, c } = await fullControl();
  await cancelAndProgress(app, c);
  await askMe(app, c);
  await mcpServer(app);
  await pythonClient(app, c);
  c.end(); app.bridge.stop();
  fs.rmSync(appData, { recursive: true, force: true });
  console.log(failures ? `${failures} FAILED` : 'all passed');
  process.exit(failures ? 1 : 0);
})().catch((e) => { console.error(e); process.exit(2); });
