'use strict';
// End-to-end check of the AI-agent bridge: runs windows/mcp/vibeview-mcp.js (with Electron in Node mode, as the
// shipped vibeview-mcp.cmd does), talks MCP JSON-RPC to it over stdin/stdout and saves what comes back.
//
//   node dev/mcp-test.js <outDir> [--expect safe|ask|full] [--allow] [--smiles]
// (dev/agent-bridge-test.js checks the bridge without the app.)
//
// Start VibeView first with agents on, e.g. (from windows/):
//   VIBEVIEW_AGENTS=1 VIBEVIEW_SMOKE_AGENT=80 npx electron . --smoke-test <file> --screenshot <outDir>/app.png
const { spawn, spawnSync } = require('child_process');
const fs = require('fs');
const path = require('path');

const outDir = path.resolve(process.argv[2] || '.scratch/agent');
let expect = process.argv.includes('--expect') ? process.argv[process.argv.indexOf('--expect') + 1] : 'safe';
const withSmiles = process.argv.includes('--smiles');
const testData = path.resolve(__dirname, '..', '..', 'Sources', 'MolChecks', 'TestData', 'io');
fs.mkdirSync(outDir, { recursive: true });

const electron = path.resolve(__dirname, '..', 'node_modules', 'electron', 'dist', 'electron.exe');
const script = path.resolve(__dirname, '..', 'mcp', 'vibeview-mcp.js');
const child = spawn(electron, [script], { env: { ...process.env, ELECTRON_RUN_AS_NODE: '1' }, stdio: ['pipe', 'pipe', 'inherit'] });

let buf = '';
const progress = [];   // notifications/progress params
const waiting = new Map();
child.stdout.setEncoding('utf8');
child.stdout.on('data', (c) => {
  buf += c;
  let nl;
  while ((nl = buf.indexOf('\n')) >= 0) {
    const line = buf.slice(0, nl); buf = buf.slice(nl + 1);
    if (!line.trim()) continue;
    const msg = JSON.parse(line);
    if (msg.method === 'notifications/progress') { progress.push(msg.params); continue; }
    const w = waiting.get(msg.id);
    if (w) { waiting.delete(msg.id); w(msg); } else console.log('unexpected', line.slice(0, 200));
  }
});
let id = 0;
function rpc(method, params) {
  const myId = ++id;
  child.stdin.write(JSON.stringify({ jsonrpc: '2.0', id: myId, method, params }) + '\n');
  return new Promise((resolve, reject) => {
    const t = setTimeout(() => reject(new Error(`timeout: ${method}`)), 60_000);
    waiting.set(myId, (m) => { clearTimeout(t); resolve(m); });
  });
}
const notify = (method, params) => child.stdin.write(JSON.stringify({ jsonrpc: '2.0', method, params }) + '\n');
const schemas = {};
/** What is wrong with a value for a JSON schema (the parts of it that the tools use), or null. */
function mismatch(v, s, at = '$') {
  const types = [s.type].flat();
  const is = (t) => (t === 'null' ? v === null : t === 'array' ? Array.isArray(v) : t === 'integer' ? Number.isInteger(v) : t === 'object' ? !!v && typeof v === 'object' && !Array.isArray(v) : typeof v === t);
  if (!types.some(is)) return `${at} is ${JSON.stringify(v)?.slice(0, 60)}, not ${types.join('/')}`;
  if (Array.isArray(v)) { for (const [i, x] of v.entries()) { const m = mismatch(x, s.items, `${at}[${i}]`); if (m) return m; } return null; }
  if (v === null || typeof v !== 'object') return null;
  for (const k of s.required || []) if (!(k in v)) return `${at}.${k} is missing`;
  for (const [k, x] of Object.entries(v)) if (s.properties?.[k]) { const m = mismatch(x, s.properties[k], `${at}.${k}`); if (m) return m; }
  return null;
}
let structuredSeen = 0;
const tool = async (name, args = {}, meta = null) => {
  const r = (await rpc('tools/call', { name, arguments: args, ...(meta ? { _meta: meta } : {}) })).result;
  if (!r.isError && (schemas[name] || r.structuredContent)) {
    const m = !schemas[name] ? 'no outputSchema' : r.structuredContent ? mismatch(r.structuredContent, schemas[name]) : 'no structuredContent';
    if (m) check(`structured result of ${name}`, false, m); else structuredSeen++;
  }
  return r;
};
const textOf = (r) => (r.content || []).filter((c) => c.type === 'text').map((c) => c.text).join('\n');

let failures = 0;
function check(name, ok, detail = '') {
  console.log(`${ok ? 'PASS' : 'FAIL'}  ${name}${detail ? '  ' + detail : ''}`);
  if (!ok) failures++;
}
const save = (name, data) => fs.writeFileSync(path.join(outDir, name), data);

/** A program that opened the pipe name first must get neither the token nor a request. */
async function impostor() {
  const name = `vibeview-impostor-${process.pid}`;
  const tokenFile = path.join(process.env.APPDATA, 'VibeView', `agent-token-${name}`);
  let seen = '';
  const server = require('net').createServer((s) => {
    s.on('error', () => {});
    s.on('data', (d) => { seen += d; s.write(JSON.stringify({ id: 0, result: { nonce: 'ab'.repeat(24), proof: 'cd'.repeat(32) } }) + '\n'); });
  });
  await new Promise((res) => server.listen(`\\\\.\\pipe\\${name}`, res));
  fs.writeFileSync(tokenFile, 'secret-token');
  try {
    const c = spawn(electron, [script], { env: { ...process.env, ELECTRON_RUN_AS_NODE: '1', VIBEVIEW_PIPE: name }, stdio: ['pipe', 'pipe', 'ignore'] });
    let out = '';
    const done = new Promise((res) => { c.stdout.on('data', (d) => { out += d; if (out.includes('"id":2')) res(); }); setTimeout(res, 15000); });
    c.stdin.write(JSON.stringify({ jsonrpc: '2.0', id: 1, method: 'initialize', params: { protocolVersion: '2025-06-18', capabilities: {}, clientInfo: { name: 't', version: '1' } } }) + '\n');
    c.stdin.write(JSON.stringify({ jsonrpc: '2.0', id: 2, method: 'tools/call', params: { name: 'vibeview_run_command', arguments: { command: 'confidential' } } }) + '\n');
    await done; c.kill();
    check('an impostor on the pipe learns nothing', seen.includes('hello') && !/secret-token|confidential/.test(seen) && /not this user/.test(out), out.slice(-200));
  } finally { fs.unlinkSync(tokenFile); server.close(); }
}

(async () => {
  const init = await rpc('initialize', { protocolVersion: '2025-06-18', capabilities: {}, clientInfo: { name: 'mcp-test', version: '1' } });
  check('initialize', init.result?.serverInfo?.name === 'vibeview', `protocol ${init.result?.protocolVersion}`);
  notify('notifications/initialized', {});
  const list = await rpc('tools/list', {});
  const names = (list.result?.tools || []).map((t) => t.name);
  for (const t of list.result?.tools || []) if (t.outputSchema) schemas[t.name] = t.outputSchema;
  const want = ['vibeview_status', 'vibeview_run_command', 'vibeview_help', 'vibeview_load_smiles', 'vibeview_open_file', 'vibeview_screenshot', 'vibeview_draw_2d', 'vibeview_get_structure', 'vibeview_get_results', 'vibeview_compare_structures'];
  check('tools/list', want.every((n) => names.includes(n)), names.join(', '));
  const unknown = await rpc('bogus/method', {});
  const hints = Object.fromEntries((list.result?.tools || []).map((x) => [x.name, x.annotations]));
  check('tool hints', hints.vibeview_status?.readOnlyHint === true && hints.vibeview_run_command?.destructiveHint === true);
  check('unknown method -> -32601', unknown.error?.code === -32601);

  let r = await tool('vibeview_status');
  save('status-1.json', textOf(r));
  const st = JSON.parse(textOf(r) || '{}');
  check('status', !r.isError && Array.isArray(st.windows), `permission: ${st.agent_permission}; ${st.windows?.length} window(s)`);

  r = await tool('vibeview_open_file', { path: path.join(testData, 'xtb', 'xtbopt.xyz') });
  check('open_file', !r.isError, textOf(r).replace(/\s+/g, ' '));
  r = await tool('vibeview_open_file', { path: path.join(testData, 'nope.xyz') });
  check('open_file (missing) is an error', r.isError === true, textOf(r));

  if (withSmiles) {
    r = await tool('vibeview_load_smiles', { smiles: 'C[C@@H](N)C(=O)O', target: 'new' });
    check('load_smiles', !r.isError, textOf(r).replace(/\s+/g, ' ').slice(0, 200));
  }

  r = await tool('vibeview_run_command', { command: 'info; select 1-3' });
  check('run_command', !r.isError && !/Command failed/.test(textOf(r)), textOf(r).replace(/\n/g, ' | ').slice(0, 200));
  save('run-info.txt', textOf(r));

  r = await tool('vibeview_screenshot', { width: 800 });
  const img = (r.content || []).find((c) => c.type === 'image');
  check('screenshot', !!img && img.data.length > 1000, img ? `${Math.round(img.data.length * 0.75 / 1024)} KB` : textOf(r));
  if (img) save('screenshot.png', Buffer.from(img.data, 'base64'));

  r = await tool('vibeview_draw_2d', {});
  const d2 = (r.content || []).find((c) => c.type === 'image');
  check('draw_2d', !r.isError && /<svg/.test(textOf(r)), textOf(r).split('\n')[0]);
  if (d2) save('draw2d.png', Buffer.from(d2.data, 'base64'));
  r = await tool('vibeview_draw_2d', { smiles: 'c1ccccc1O', atom_numbers: true });
  const d3 = (r.content || []).find((c) => c.type === 'image');
  check('draw_2d (SMILES)', !r.isError && !!d3, textOf(r).split('\n')[0]);
  if (d3) save('draw2d-phenol.png', Buffer.from(d3.data, 'base64'));

  for (const fmt of ['xyz', 'mol', 'sdf', 'pdb', 'cml', 'gjf', 'smiles', 'cdxml', 'mol2d']) {
    r = await tool('vibeview_get_structure', { format: fmt });
    const t = textOf(r);
    check(`get_structure ${fmt}`, !r.isError && t.length > 0, t.split('\n')[0].slice(0, 70));
    save(`structure.${fmt === 'smiles' ? 'smi' : fmt === 'mol2d' ? '2d.mol' : fmt}`, t);
  }

  r = await tool('vibeview_compare_structures', { paths: [path.join(testData, 'xyz_traj.xyz')], align_on: 'heavy' });
  check('compare_structures', !r.isError, textOf(r).replace(/\n/g, ' | ').slice(0, 220));

  r = await tool('vibeview_open_file', { path: path.join(testData, 'orca', 'h2co_optfreq.out') });
  const calcWindow = r.structuredContent?.window;
  r = await tool('vibeview_get_results', { window: calcWindow });
  const calc = r.structuredContent || {};
  check('get_results: energies', !r.isError && Math.abs(calc.energy + 114.35633986) < 1e-6 && Math.abs(calc.thermochemistry?.gibbs_free_energy + 114.35084956) < 1e-6, `E ${calc.energy}, G ${calc.thermochemistry?.gibbs_free_energy}`);
  check('get_results: vibrations and orbitals', calc.vibrations?.length === 6 && calc.frontier_orbitals?.[0]?.gap_eV > 0, `${calc.vibrations?.length} modes, gap ${calc.frontier_orbitals?.[0]?.gap_eV}`);
  r = await tool('vibeview_get_results', { window: calcWindow, temperature: 400 });
  check('get_results: other temperature', r.structuredContent?.thermochemistry?.gibbs_free_energy < calc.thermochemistry?.gibbs_free_energy, String(r.structuredContent?.thermochemistry?.gibbs_free_energy));
  r = await tool('vibeview_get_results', { window: calcWindow, temperature: -5 });
  check('get_results: bad temperature is refused', r.isError, textOf(r).slice(0, 80));
  r = await tool('vibeview_open_file', { path: path.join(testData, 'orca', 'h2co_tddft.out') });
  r = await tool('vibeview_get_results', { window: r.structuredContent?.window });
  check('get_results: excited states', r.structuredContent?.excited_states?.[0]?.state === 1 && r.structuredContent?.missing?.length > 0, JSON.stringify(r.structuredContent?.excited_states?.[0]));

  // Permission level.
  // The refused commands below write files and start jobs when they are allowed: never send them to an app that would run them.
  r = await tool('vibeview_status', {});
  const level = /agent_permission\W+(\w+)/.exec(textOf(r))?.[1];
  if (level !== (expect === 'safe' ? 'view' : expect)) { check(`permission level is ${expect}`, false, level || 'not reported'); expect = null; }
  if (expect === 'safe') for (const cmd of ['save C:\\Temp\\x.xyz', 'export image C:\\Temp\\x.png', 'xtb opt', 'close', 'convert C:\\Temp\\x.xyz pdb', 'draw C:\\Temp\\x.svg', 'info; "write" x.xyz', 'WRITE x.xyz', 'sav x.xyz', 'open \\\\192.0.2.1\\s\\x.xyz', 'layer add "//192.0.2.1/s/x.xyz"', 'orbital path xtb', 'orb path', 'x\\;sav x.xyz', 'name', 'identify', 'open C:\\Temp\\*']) {
    r = await tool('vibeview_run_command', { command: cmd });
    if (expect === 'safe') check(`safe mode refuses: ${cmd}`, r.isError === true && /View & build/i.test(textOf(r)), textOf(r).slice(0, 80));
  }
  if (expect === 'full') {
    const target = path.join(outDir, 'full-control-save.xyz');
    try { fs.unlinkSync(target); } catch { /* none */ }
    r = await tool('vibeview_run_command', { command: `save "${target}"` });
    await new Promise((res) => setTimeout(res, 500));
    check('full control allows: save', !r.isError && fs.existsSync(target), textOf(r).slice(0, 100));
  }
  if (expect === 'full') for (const cmd of [`save "${path.join(outDir, 'x.bat')}" xyz`, 'save "%APPDATA%/VibeView/x.xyz"'.replace('%APPDATA%', process.env.APPDATA.replace(/\\/g, '/'))]) {
    r = await tool('vibeview_run_command', { command: cmd });
    check(`full control refuses: ${cmd}`, /agents can't write/.test(textOf(r)), textOf(r).slice(0, 100));
  }
  // Ask me: --allow must match the app's VIBEVIEW_AGENT_ANSWER.
  if (expect === 'ask') {
    const allow = process.argv.includes('--allow');
    const target = path.join(outDir, 'ask-save.xyz');
    try { fs.unlinkSync(target); } catch { /* none */ }
    r = await tool('vibeview_run_command', { command: `info; save "${target}"` });
    check(`ask mode, ${allow ? 'allowed' : 'not allowed'}: save`, fs.existsSync(target) === allow && !!r.isError === !allow, textOf(r).slice(0, 100));
    r = await tool('vibeview_run_command', { command: 'measure 1 2' });
    check('ask mode runs harmless commands without asking', !r.isError, textOf(r).slice(0, 80));
  }
  // Cancellation and progress, on a build that takes a while.
  if (withSmiles) {
    const slow = { command: `smiles '${'CC(C)C(=O)N'.repeat(20)}C' new` };
    let t0 = Date.now();
    r = await tool('vibeview_run_command', slow, { progressToken: 'p1' });
    const whole = Date.now() - t0;
    check('progress notifications while a command runs', !r.isError && progress.length >= Math.floor(whole / 1000) - 1 && progress.every((p) => p.progressToken === 'p1'), `${whole} ms, ${progress.length}: ${progress.at(-1)?.message?.slice(0, 40) || ''}`);
    const silent = (method, params) => { const my = ++id; child.stdin.write(JSON.stringify({ jsonrpc: '2.0', id: my, method, params }) + '\n'); return my; };
    const before = JSON.parse(textOf(await tool('vibeview_status'))).windows.length;
    t0 = Date.now();
    const a = silent('tools/call', { name: 'vibeview_run_command', arguments: slow });
    const b = silent('tools/call', { name: 'vibeview_run_command', arguments: { command: `smiles 'CCO' new` } });
    await new Promise((res) => setTimeout(res, Math.min(300, whole / 3)));
    notify('notifications/cancelled', { requestId: b });
    notify('notifications/cancelled', { requestId: a, reason: 'test' });
    r = await tool('vibeview_status');
    const took = Date.now() - t0;
    const after = JSON.parse(textOf(r)).windows;
    check('cancelled commands change nothing', after.length === before && took < Math.max(whole, 1000), `${took} ms instead of ${whole}`);
  }
  if (spawnSync('python', ['--version']).status === 0) {
    const py = (...args) => { const p = spawnSync('python', [path.resolve(__dirname, '..', 'mcp', 'vibeview.py'), ...args], { encoding: 'utf8', timeout: 60_000 }); return { ok: p.status === 0, out: (p.stdout || '').trim(), err: (p.stderr || '').trim() }; };
    let p = py('status');
    check('python: status', p.ok && JSON.parse(p.out).app === 'VibeView', p.err);
    p = py('smiles', 'c1ccccc1O', '--target', 'new'); check('python: smiles', p.ok && /C6H6O, 13 atoms/.test(p.out), p.out + p.err);
    p = py('results'); check('python: a molecule without a calculation has no results', !p.ok && /no calculation results/.test(p.err), p.out + p.err);
    p = py('structure', 'xyz'); check('python: structure', p.ok && /^13\s/.test(p.out), p.err);
    p = py('run', 'measure 1 2'); check('python: run', p.ok && /\d/.test(p.out), p.out + p.err);
    p = py('run', 'nosuchcommand'); check('python: a failed command is an error', !p.ok && p.err.length > 0, p.err.slice(0, 80));
    const png = path.join(outDir, 'python.png'), svg = path.join(outDir, 'python.svg');
    p = py('screenshot', png, '--width', '600'); check('python: screenshot', p.ok && fs.readFileSync(png).subarray(1, 4).toString() === 'PNG', p.err);
    p = py('draw', svg); check('python: draw', p.ok && fs.readFileSync(svg, 'utf8').includes('<svg'), p.err);
    if (expect === 'safe') { p = py('run', 'save C:/Temp/x.xyz'); check('python: safe mode refuses save', !p.ok && /View & build/.test(p.err), p.err.slice(0, 80)); }
  } else console.log('SKIP  Python client: no python');
  await impostor();
  r = await tool('vibeview_run_command', { command: 'draw' });
  check('safe mode allows: draw', !/View & build/i.test(textOf(r)), textOf(r).slice(0, 80));

  r = await tool('vibeview_screenshot', { width: 1e9 });
  check('screenshot width is limited', !r.isError && (r.content || []).some((c) => c.type === 'image'), textOf(r).slice(0, 80));
  r = await tool('vibeview_get_structure', { window: 99 });
  check('unknown window is an error', r.isError === true, textOf(r));

  r = await tool('vibeview_help');
  check('help', !r.isError && /layer/.test(textOf(r)), `${textOf(r).split('\n').length} lines`);
  save('help.txt', textOf(r));

  r = await tool('vibeview_status');
  save('status-2.json', textOf(r));
  check('status after', !r.isError, `${JSON.parse(textOf(r)).windows.length} window(s)`);

  check('structured results fit their schemas', structuredSeen >= 5, `${structuredSeen} results`);
  child.stdin.end();
  console.log(failures ? `${failures} FAILED` : 'all passed');
  setTimeout(() => process.exit(failures ? 1 : 0), 200);
})().catch((e) => { console.error(e); process.exit(2); });
