'use strict';
// npm test: every test of the Electron side, two at a time. Needs the engine (scripts\windows\stage-engine.ps1, or VIBEVIEW_ENGINE).
//   node dev/test.js [name …]       only these, e.g. node dev/test.js ui-edit
const { spawn, spawnSync } = require('child_process');
const fs = require('fs');
const path = require('path');

const root = path.resolve(__dirname, '..');
const electron = require('electron');   // in Node: the path of electron.exe
const TESTS = {   // the longest first
  'ui-views': [electron, 'dev/ui-test.js', 'views'],
  'ui-edit': [electron, 'dev/ui-test.js', 'edit'],
  'ui-update': [electron, 'dev/ui-test.js', 'update'],
  'agent-bridge': [process.execPath, 'dev/agent-bridge-test.js'],
  update: [electron, 'dev/update-test.js'],
  'com-convert': [process.execPath, 'dev/com-convert-test.js'],
  'look-settings': [process.execPath, 'dev/look-settings-test.mjs'],
  'clip-peaks': [process.execPath, 'dev/clip-peaks-test.mjs'],
  ellipsoid: [process.execPath, 'dev/ellipsoid-test.mjs'],
};
const LIMIT_MS = 5 * 60_000;

let failed = 0;
const only = process.argv.slice(2);
for (const n of only) if (!TESTS[n]) { console.error(`no test ${n}; there are: ${Object.keys(TESTS).join(', ')}`); process.exit(2); }

// The files that Node runs unbundled: a syntax error there stops the app from starting.
if (!only.length) {
  for (const dir of ['main', 'mcp']) {
    for (const f of fs.readdirSync(path.join(root, dir)).filter((x) => x.endsWith('.js'))) {
      const r = spawnSync(process.execPath, ['--check', path.join(root, dir, f)], { encoding: 'utf8' });
      if (r.status) { failed++; console.log(`FAIL  ${dir}/${f}\n${r.stderr}`); }
    }
  }
}

function run(name) {
  return new Promise((resolve) => {
    const [program, ...args] = TESTS[name];
    const start = Date.now();
    let out = '';
    const p = spawn(program, args, { cwd: root, stdio: ['ignore', 'pipe', 'pipe'], timeout: LIMIT_MS });
    for (const s of [p.stdout, p.stderr]) { s.setEncoding('utf8'); s.on('data', (d) => { out += d; }); }
    p.on('error', (e) => { out += e.message; });
    p.on('close', (code) => {
      if (code) failed++;
      console.log(`${code ? 'FAIL' : 'ok  '}  ${name}  (${((Date.now() - start) / 1000).toFixed(1)} s)`);
      if (code) console.log(out.replace(/^/gm, '      '));
      resolve();
    });
  });
}

const queue = only.length ? only : Object.keys(TESTS);
const worker = async () => { for (let n; (n = queue.shift());) await run(n); };
Promise.all([worker(), worker()]).then(() => {
  console.log(failed ? `${failed} failed` : 'all passed');
  process.exit(failed ? 1 : 0);
});
