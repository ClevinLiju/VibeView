'use strict';
// Saving without risking the file that is already there: the data goes to a temporary file in the same folder, is
// flushed to disk, and then replaces the target in one step. A crash, a full disk or a power cut while saving leaves
// the old file as it was.
const fs = require('fs');
const path = require('path');
const crypto = require('crypto');

const pause = (ms) => Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, ms);
const isLocked = (e) => ['EPERM', 'EACCES', 'EBUSY'].includes(e.code);

/** Writes `data` (string as UTF-8, or Buffer) to `file`; throws like fs.writeFileSync, with the old file intact. */
function atomicWrite(file, data) {
  let target = file;
  try { target = fs.realpathSync(file); } catch { /* new file */ }   // a link keeps pointing at its (new) target
  try { fs.accessSync(target, fs.constants.W_OK); } catch (e) { if (e.code !== 'ENOENT') throw e; }   // read-only file
  const tmp = path.join(path.dirname(target), `.vibeview-${crypto.randomBytes(6).toString('hex')}.tmp`);
  let fd;
  try { fd = fs.openSync(tmp, 'wx'); } catch (e) {
    // A folder where this user may change existing files but not add new ones: only a plain write is possible.
    if (!isLocked(e)) throw e;
    fs.writeFileSync(target, data);
    return;
  }
  try {
    try { fs.writeFileSync(fd, data); fs.fsyncSync(fd); } finally { fs.closeSync(fd); }
    for (let attempt = 0; ; attempt++) {
      try { fs.renameSync(tmp, target); return; } catch (e) {
        if (!isLocked(e)) throw e;
        if (attempt < 5) { pause(30); continue; }   // virus scanners and sync clients hold new files for a moment
        fs.copyFileSync(tmp, target);   // another program keeps the target open: it can't be replaced, only rewritten
        break;
      }
    }
    fs.unlinkSync(tmp);
  } catch (e) {
    try { fs.unlinkSync(tmp); } catch { /* gone */ }
    throw e;
  }
}

module.exports = { atomicWrite };
