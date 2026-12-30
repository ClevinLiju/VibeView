'use strict';
// "Download and Install" of the update check (update-check.js): downloads the installer of the new release into a folder of
// its own in the user's profile, checks it, and starts it once VibeView has quit. The user agrees twice (before the download
// and before it is started) and sees the installer's window; nothing here runs by itself, and agents have no way to it.
//
// The bytes must have the size and the SHA-256 that GitHub's API gives for the asset, and the SHA-256 in the release's
// SHA256SUMS.txt when it has one; with neither checksum nothing is installed. The file is hashed again right before it is
// started. That proves that it is the file of the release, not who made the release: that takes a signature, and the releases
// have none yet (docs/WINDOWS.md, "Signing the releases").
const fs = require('fs');
const path = require('path');
const crypto = require('crypto');
const childProcess = require('child_process');

const REPOSITORY = 'ClevinLiju/VibeView';
const HOSTS = new Set(['github.com', 'release-assets.githubusercontent.com', 'objects.githubusercontent.com']);
const MAX_INSTALLER = 500 * 1024 * 1024;
const MAX_SUMS = 1024 * 1024;
const SPARE_DISK = 100 * 1024 * 1024;
const STALL_TIMEOUT_MS = 60_000;   // no data for this long ends a download
const FOLDER = /^update-\w{6}$/;
const CANCELLED = 'cancelled';

/** This architecture's installer and the checksum list among a release's assets, or null when it can't be installed from here.
 *  `server` (development only, VIBEVIEW_UPDATE_SERVER) stands in for https://github.com. */
function installerOf(release, version, { arch = process.arch, server = null } = {}) {
  const name = arch === 'arm64' ? `VibeView-${version}-arm64-installer.exe` : arch === 'x64' ? `VibeView-Setup-${version}.exe` : null;
  const asset = (n) => {
    const a = (release.assets || []).find((x) => x?.name === n);
    if (!a || a.browser_download_url !== `${server || 'https://github.com'}/${REPOSITORY}/releases/download/${release.tag_name}/${n}`) return null;
    return { name: n, url: a.browser_download_url, size: a.size, sha256: /^sha256:([0-9a-f]{64})$/i.exec(a.digest || '')?.[1].toLowerCase() || null };
  };
  const installer = name && /^\d+(\.\d+)*$/.test(version) ? asset(name) : null;
  if (!installer || !Number.isSafeInteger(installer.size) || installer.size <= 0) return null;
  // A list that is there but can't be used must not count as "no list".
  const listed = (release.assets || []).some((x) => x?.name === 'SHA256SUMS.txt');
  return { version, installer, sums: listed ? asset('SHA256SUMS.txt') || { url: null } : null };
}

function allowed(url, server) {
  let u;
  try { u = new URL(url); } catch { return false; }
  if (server && u.origin === new URL(server).origin) return true;
  return u.protocol === 'https:' && !u.port && !u.username && HOSTS.has(u.hostname);
}

/** GETs `url` and hands its bytes to `write` one chunk after the other. Every redirect is checked before it is followed. */
function get(net, url, { server, maxBytes, signal, write }) {
  return new Promise((resolve, reject) => {
    if (!allowed(url, server)) { reject(new Error('The download address is not on GitHub.')); return; }
    const req = net.request({ url, redirect: 'manual', credentials: 'omit', cache: 'no-store' });
    let response = null, hops = 0, timer = null, ended = false;
    const end = (error) => {
      if (ended) return;
      ended = true;
      clearTimeout(timer); signal?.removeEventListener('abort', onAbort);
      if (error) { response?.destroy(error); req.abort(); reject(error); } else resolve();
    };
    const onAbort = () => end(new Error(CANCELLED));
    const alive = () => { clearTimeout(timer); timer = setTimeout(() => end(new Error('The download stopped: no data for a minute.')), STALL_TIMEOUT_MS); };
    signal?.addEventListener('abort', onAbort);
    req.setHeader('User-Agent', 'VibeView-update-check');
    req.on('redirect', (_status, _method, to) => {
      if (allowed(to, server) && ++hops <= 5) req.followRedirect();
      else end(new Error('The download was redirected to an address that is not GitHub’s.'));
    });
    req.on('error', () => end(new Error('The download failed. Check the internet connection.')));
    req.on('response', async (res) => {
      response = res;
      res.on('error', () => end(new Error('The download was cut off.')));
      if (res.statusCode !== 200) { end(new Error(`The download failed: GitHub answered HTTP ${res.statusCode}.`)); return; }
      let received = 0;
      try {
        for await (const chunk of res) {
          if (ended) return;
          alive();
          received += chunk.length;
          if (received > maxBytes) throw new Error('The download is larger than GitHub says it is.');
          await write(chunk, received);
        }
        end();
      } catch (e) { end(e); }
    });
    alive();
    req.end();
    if (signal?.aborted) onAbort();
  });
}

/** The SHA-256 of `name` in a sha256sum list, or null. */
function sumFor(text, name) {
  for (const line of text.split(/\r?\n/)) {
    const m = /^([0-9a-f]{64}) [ *](.+)$/i.exec(line);
    if (m && m[2] === name) return m[1].toLowerCase();
  }
  return null;
}

/** Deletes earlier downloads (the installer of the last update can't delete itself). */
function cleanUp(userDir) {
  let names = [];
  try { names = fs.readdirSync(userDir); } catch { /* no profile yet */ }
  for (const n of names) if (FOLDER.test(n)) { try { fs.rmSync(path.join(userDir, n), { recursive: true, force: true }); } catch { /* still running */ } }
}

/** Downloads and checks the installer of `target` (installerOf). Resolves to what `start` takes; leaves nothing behind when it fails. */
async function download({ net, target, userDir, server = null, signal, onProgress = () => {}, freeBytes = freeSpace }) {
  const { installer, sums, version } = target;
  if (installer.size > MAX_INSTALLER) throw new Error('The installer is larger than any release of VibeView.');
  if (!installer.sha256 && !sums) throw new Error('The release has no checksum, so the installer can’t be checked.');
  let sha256 = installer.sha256;
  if (sums) {
    const parts = [];
    if (!sums.url) throw new Error('The checksum list of the release can’t be used.');
    await get(net, sums.url, { server, signal, maxBytes: MAX_SUMS, write: (c) => { parts.push(c); } });
    const listed = sumFor(Buffer.concat(parts).toString('utf8'), installer.name);
    if (!listed) throw new Error('The installer is missing from the release’s checksum list.');
    if (sha256 && sha256 !== listed) throw new Error('The two checksums of the release don’t agree.');
    sha256 = listed;
  }
  fs.mkdirSync(userDir, { recursive: true });
  cleanUp(userDir);
  if (freeBytes(userDir) < installer.size + SPARE_DISK) throw new Error(`There isn’t enough free disk space (${Math.ceil((installer.size + SPARE_DISK) / 1048576)} MB are needed).`);
  const folder = fs.mkdtempSync(path.join(userDir, 'update-'));
  let out = null;
  try {
    const file = path.join(folder, installer.name);
    const hash = crypto.createHash('sha256');
    let received = 0;
    out = await fs.promises.open(file, 'wx');
    await get(net, installer.url, { server, signal, maxBytes: installer.size, write: async (chunk, n) => {
      hash.update(chunk); await out.writeFile(chunk);
      received = n; onProgress(n, installer.size);
    } });
    await out.close(); out = null;
    if (received !== installer.size) throw new Error('The download is incomplete.');
    if (hash.digest('hex') !== sha256) throw new Error('The checksum of the installer is wrong, so it was deleted.');
    if (signal?.aborted) throw new Error(CANCELLED);
    return { version, file, size: installer.size, sha256 };
  } catch (e) {
    await out?.close().catch(() => {});
    try { fs.rmSync(folder, { recursive: true, force: true, maxRetries: 3 }); } catch { /* removed by the next download */ }
    throw e.code === 'ENOSPC' ? new Error('The disk is full.') : e;
  }
}

function freeSpace(dir) { const s = fs.statfsSync(dir); return s.bavail * s.bsize; }

/** Starts a downloaded installer, if it is still the file that was checked. Resolves once it runs. */
async function start({ file, size, sha256 }) {
  const st = fs.lstatSync(file);
  const hash = crypto.createHash('sha256');
  if (st.isFile() && st.size === size) for await (const chunk of fs.createReadStream(file)) hash.update(chunk);
  if (hash.digest('hex') !== sha256) throw new Error('The downloaded installer has changed since it was checked.');
  await new Promise((resolve, reject) => {
    // --updated: electron-builder's installers keep the folder and the shortcuts as they are.
    const p = childProcess.spawn(file, ['--updated'], { cwd: path.dirname(file), detached: true, stdio: 'ignore' });
    p.once('error', reject);
    p.once('spawn', () => { p.unref(); resolve(); });
  });
}

module.exports = { installerOf, download, start, cleanUp, REPOSITORY, _test: { allowed } };
