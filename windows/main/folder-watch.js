'use strict';
// Files browser (renderer files-browser.js): watches the folders added to the right sidebar's Files tab and tells the
// renderer, debounced, when something inside one of them changes, so its tree lists the folder again.
// The listing itself comes from the engine (files.list, Sources/MolIO/FolderListing.swift).
const fs = require('fs');
const path = require('path');

const DEBOUNCE_MS = 350;
const MAX_FOLDERS = 64;

class FolderWatcher {
  /** send(folder) is called once per burst of changes under a watched folder. */
  constructor(send) {
    this.send = send;
    this.watchers = new Map(); // normalized path -> {folder, watcher, timer}
  }

  /** Replaces the watched set with `folders` (absolute paths). Missing folders are skipped. */
  set(folders) {
    const want = new Map();
    for (const f of Array.isArray(folders) ? folders.slice(0, MAX_FOLDERS) : []) {
      if (typeof f === 'string' && f.length < 32768 && path.isAbsolute(f) && !f.includes('\0')) want.set(path.resolve(f).toLowerCase(), f);
    }
    for (const [key, w] of this.watchers) if (!want.has(key)) this.drop(key, w);
    for (const [key, folder] of want) {
      if (this.watchers.has(key)) continue;
      const entry = { folder, watcher: null, timer: null };
      // At most one message per DEBOUNCE_MS, also while files keep changing (a running job writes all the time).
      const fire = () => {
        if (entry.timer) return;
        entry.timer = setTimeout(() => { entry.timer = null; this.send(folder); }, DEBOUNCE_MS);
      };
      try {
        // Recursive watching is native on Windows (ReadDirectoryChangesW) and macOS.
        entry.watcher = fs.watch(folder, { recursive: true, persistent: false }, (_event, name) => {
          // A deleted folder reports itself (by its full path) over and over, keeping a processor busy: stop watching.
          if ((!name || path.isAbsolute(name)) && !fs.existsSync(folder)) this.drop(key, entry);
          fire();
        });
        // The folder itself vanished or became unreadable: list it once more (it shows "Folder not found").
        entry.watcher.on('error', () => { this.drop(key, entry); fire(); });
      } catch { continue; /* missing or unreadable: tried again at the next set() */ }
      this.watchers.set(key, entry);
    }
  }

  drop(key, w) {
    clearTimeout(w.timer); w.timer = null;
    try { w.watcher?.close(); } catch { /* already closed */ }
    this.watchers.delete(key);
  }

  stop() { for (const [key, w] of this.watchers) this.drop(key, w); }
}

module.exports = { FolderWatcher };
