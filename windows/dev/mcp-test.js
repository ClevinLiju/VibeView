'use strict';
// End-to-end check of the AI-agent bridge: runs windows/mcp/vibeview-mcp.js (with Electron in Node mode, as the
// shipped vibeview-mcp.cmd does), talks MCP JSON-RPC to it over stdin/stdout and saves what comes back.
//
//   node dev/mcp-test.js <outDir> [--expect safe|full] [--smiles]
//
// Start VibeView first with agents on, e.g. (from windows/):
//   VIBEVIEW_AGENTS=1 VIBEVIEW_SMOKE_AGENT=80 npx electron . --smoke-test <file> --screenshot <outDir>/app.png
const { spawn } = require('child_process');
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
const waiting = new Map();
child.stdout.setEncoding('utf8');
child.stdout.on('data', (c) => {
  buf += c;
  let nl;
  while ((nl = buf.indexOf('\n')) >= 0) {
    const line = buf.slice(0, nl); buf = buf.slice(nl + 1);
    if (!line.trim()) continue;
    const msg = JSON.parse(line);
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
const tool = async (name, args = {}) => (await rpc('tools/call', { name, arguments: args })).result;
const textOf = (r) => (r.content || []).filter((c) => c.type === 'text').map((c) => c.text).join('\n');

let failures = 0;
function check(name, ok, detail = '') {
  console.log(`${ok ? 'PASS' : 'FAIL'}  ${name}${detail ? '  ' + detail : ''}`);
  if (!ok) failures++;
}
const save = (name, data) => fs.writeFileSync(path.join(outDir, name), data);

(async () => {
  const init = await rpc('initialize', { protocolVersion: '2025-06-18', capabilities: {}, clientInfo: { name: 'mcp-test', version: '1' } });
  check('initialize', init.result?.serverInfo?.name === 'vibeview', `protocol ${init.result?.protocolVersion}`);
  notify('notifications/initialized', {});
  const list = await rpc('tools/list', {});
  const names = (list.result?.tools || []).map((t) => t.name);
  const want = ['vibeview_status', 'vibeview_run_command', 'vibeview_help', 'vibeview_load_smiles', 'vibeview_open_file', 'vibeview_screenshot', 'vibeview_draw_2d', 'vibeview_get_structure', 'vibeview_compare_structures'];
  check('tools/list', want.every((n) => names.includes(n)), names.join(', '));
  const unknown = await rpc('bogus/method', {});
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

  // Permission level.
  // The refused commands below write files and start jobs when they are allowed: never send them to an app that would run them.
  r = await tool('vibeview_status', {});
  const level = /agent_permission\W+(\w+)/.exec(textOf(r))?.[1];
  if (level !== (expect === 'full' ? 'full' : 'view')) { check(`permission level is ${expect}`, false, level || 'not reported'); expect = null; }
  if (expect === 'safe') for (const cmd of ['save C:\\Temp\\x.xyz', 'export image C:\\Temp\\x.png', 'xtb opt', 'close', 'convert C:\\Temp\\x.xyz pdb', 'draw C:\\Temp\\x.svg', 'info; "write" x.xyz', 'WRITE x.xyz', 'sav x.xyz', 'open \\\\192.0.2.1\\s\\x.xyz', 'layer add "//192.0.2.1/s/x.xyz"', 'orbital path xtb', 'orb path', 'x\\;sav x.xyz']) {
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

  child.stdin.end();
  console.log(failures ? `${failures} FAILED` : 'all passed');
  setTimeout(() => process.exit(failures ? 1 : 0), 200);
})().catch((e) => { console.error(e); process.exit(2); });
