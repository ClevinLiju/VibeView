'use strict';
// File ▸ Convert Gaussian .com to .gjf…: Windows runs .com files as programs, so VibeView is not their default
// program. Both names hold the same text; converting writes a byte-for-byte copy called .gjf beside the original.
const fs = require('fs');
const path = require('path');

const MAX_SIZE = 32 * 1024 * 1024;

/** Why `data` is not a Gaussian input, or null. A route section is a line that starts with "#". */
function refusal(data) {
  if (!data.length) return 'the file is empty';
  let text;
  if (data[0] === 0xff && data[1] === 0xfe) text = data.toString('utf16le');
  else if (data.subarray(0, 2).toString('latin1') === 'MZ' || data.includes(0)) return 'this is a program, not a Gaussian input';
  else text = data.toString('latin1');
  return /^[ \t]*#/m.test(text.replace(/^\ufeff|^\u00ef\u00bb\u00bf/, '').replace(/\r/g, '\n')) ? null : 'no Gaussian route line (# …) found in it';
}

/** Converts one file. Returns {ok, source, output, existed} or {ok: false, source, error}. Never overwrites a file. */
function convertCom(source) {
  const fail = (error) => ({ ok: false, source, error });
  try {
    if (!/\.com$/i.test(source)) return fail('not a .com file');
    const st = fs.statSync(source);
    if (!st.isFile()) return fail('not a file');
    if (st.size > MAX_SIZE) return fail('too large for a Gaussian input');
    const data = fs.readFileSync(source);
    const why = refusal(data);
    if (why) return fail(why);
    const base = source.slice(0, -4);
    for (let n = 1; n < 1000; n++) {
      const output = n === 1 ? `${base}.gjf` : `${base} ${n}.gjf`;
      let fd;
      try { fd = fs.openSync(output, 'wx'); } catch (e) {
        if (e.code !== 'EEXIST') throw e;
        try { if (fs.statSync(output).size === data.length && fs.readFileSync(output).equals(data)) return { ok: true, source, output, existed: true }; } catch { /* a folder, or unreadable */ }
        continue;
      }
      try { fs.writeFileSync(fd, data); fs.closeSync(fd); } catch (e) {
        try { fs.closeSync(fd); } catch { /* closed */ }
        try { fs.unlinkSync(output); } catch { /* gone */ }   // our own half-written copy
        throw e;
      }
      return { ok: true, source, output, existed: false };
    }
    return fail('too many files with this name');
  } catch (e) {
    return fail(e.code === 'ENOENT' ? 'the file does not exist' : e.code === 'ENOSPC' ? 'the disk is full' : ['EPERM', 'EACCES', 'EROFS'].includes(e.code) ? `no permission to read ${path.basename(source)} or write in its folder` : e.message);
  }
}

module.exports = { convertCom };
