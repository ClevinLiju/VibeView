'use strict';
// node dev/com-convert-test.js: checks of main/com-convert.js in a temporary folder.
const fs = require('fs'); const os = require('os'); const path = require('path'); const assert = require('assert');
const { convertCom } = require('../main/com-convert');
const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'vibeview-com-'));
const file = (n, d) => { const p = path.join(dir, n); fs.writeFileSync(p, d); return p; };
const job = '%chk=w.chk\r\n#p HF/STO-3G opt=modredundant\r\n\r\nwater é\r\n\r\n0 1\r\nO 0 0 0\r\n\r\n--Link1--\r\n# freq\r\n';
try {
  const src = file('my job.COM', job);
  const r = convertCom(src);
  assert(r.ok && !r.existed && r.output === path.join(dir, 'my job.gjf'));
  assert(fs.readFileSync(r.output).equals(Buffer.from(job)) && fs.readFileSync(src).equals(Buffer.from(job)));
  assert(convertCom(src).existed, 'converted before');
  const other = file('b.com', job); file('b.gjf', 'keep me');
  assert.strictEqual(convertCom(other).output, path.join(dir, 'b 2.gjf'));
  assert.strictEqual(fs.readFileSync(path.join(dir, 'b.gjf'), 'utf8'), 'keep me');
  assert(convertCom(file('u16.com', Buffer.from('\ufeff# HF\n\nt\n\n0 1\nH 0 0 0\n', 'utf16le'))).ok);
  assert(convertCom(file('bom.com', '\ufeff# HF\n')).ok && convertCom(file('cr.com', '%mem=1GB\r# HF\r')).ok);
  for (const [n, d] of [['mz.com', 'MZ\x90 # x'], ['bin.com', Buffer.from([0xeb, 0x10, 0, 35])], ['empty.com', ''], ['text.com', 'hello'], ['x.exe', '# HF']]) {
    const f = convertCom(file(n, d)); assert(!f.ok && f.error, n);
  }
  fs.mkdirSync(path.join(dir, 'd.com'));
  assert(!convertCom(path.join(dir, 'd.com')).ok && !convertCom(path.join(dir, 'missing.com')).ok);
  assert.deepStrictEqual(fs.readdirSync(dir).filter((f) => /\.gjf$/.test(f)).sort(), ['b 2.gjf', 'b.gjf', 'bom.gjf', 'cr.gjf', 'my job.gjf', 'u16.gjf']);
  console.log('com-convert: all passed');
} finally { fs.rmSync(dir, { recursive: true }); }
