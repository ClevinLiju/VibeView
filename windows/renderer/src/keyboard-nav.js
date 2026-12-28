// The 3D view without a mouse. While the view has the focus:
//   arrows turn it, Shift+arrows move it, Alt+Left/Right roll it, + and − zoom, Home fits it (F too);
//   an atom cursor (a ring around one atom) goes to the next or previous atom (Page Down/Up), to the nearest atom that way
//   on the screen (Ctrl+arrows), along a bond that way (Ctrl+Shift+arrows) or round the atoms bonded to one (Ctrl+Page Down/Up);
//   Space and Enter do what a click on the atom does: select it, or use the active tool; Shift+F10 opens its menu.
// F6 and Shift+F6 go round the parts of the window, so the view is not a hundred Tabs away.
// The atom under the cursor, the selection, measurements and the status line are read out through an aria-live region.
// Hooks: app.viewportKey (Escape leaves the cursor first), viewport.overlayDrawers (the ring), dom events of the canvas.
import { h, $ } from './dom.js';
import { element } from './elements.js';

const ARROWS = { ArrowLeft: [-1, 0], ArrowRight: [1, 0], ArrowUp: [0, -1], ArrowDown: [0, 1] };
const TURN = 10 * Math.PI / 180, PAN = 40;   // per key press: 10°, 40 px
const SENTENCE = 60;   // ms: messages of one key press become one announcement

const plural = (n, word) => `${n} ${word}${n === 1 ? '' : 's'}`;

/** "Distance C1–O2: 1.2051 ångström" */
function measurementText(m, atoms) {
  const names = m.atoms.map((i) => `${atoms[i].symbol}${i + 1}`).join(', ');
  const kind = m.kind[0].toUpperCase() + m.kind.slice(1);
  return `${kind} ${names}: ${m.value.toFixed(m.kind === 'distance' ? 4 : 2)} ${m.kind === 'distance' ? 'ångström' : 'degrees'}`;
}

/** The atom that lies most in the direction `dir` (unit vector, y down) from `from`: near, and little to the side. */
export function atomTowards(from, dir, places, { cone = 1.75 } = {}) {
  let best = null;
  for (const p of places) {
    const dx = p.x - from.x, dy = p.y - from.y;
    const along = dx * dir[0] + dy * dir[1], side = Math.abs(dx * dir[1] - dy * dir[0]);
    if (along < 1.5 || side > cone * along) continue;
    const cost = along + 2 * side;
    if (!best || cost < best.cost) best = { index: p.index, cost };
  }
  return best ? best.index : null;
}

export class KeyboardNav {
  constructor(app) {
    this.app = app;
    this.vp = app.viewport;
    this.canvas = this.vp.renderer.domElement;
    this.cursor = null;        // { doc, molecule, index, pos, z }
    this.anchor = null;        // atom selected last (Shift+Space selects the bonds' path from it)
    this.round = null;         // { centre, k }: the walk round one atom's neighbours
    this.wrap = $('#viewport-wrap');
    this.live = h('div.sr-only', { role: 'status', 'aria-live': 'polite', 'aria-atomic': 'true' });
    this.help = h('div.sr-only', { id: 'viewport-help' }, 'Arrow keys turn the view, Shift and arrow keys move it, plus and minus zoom, Home fits it. '
      + 'Page Down and Page Up visit the atoms, Control and arrow keys go to the nearest atom in that direction, Space selects, Escape leaves. F1 lists every key.');
    document.body.append(this.live, this.help);
    const c = this.canvas;
    // "application": a screen reader passes the keys on instead of using them itself.
    for (const [k, v] of Object.entries({ role: 'application', 'aria-roledescription': '3D view', 'aria-describedby': 'viewport-help' })) c.setAttribute(k, v);
    c.addEventListener('focus', () => this.ring(c.matches(':focus-visible')));
    c.addEventListener('blur', () => this.ring(false));
    c.addEventListener('pointerdown', () => this.ring(false), true);
    (this.vp.overlayDrawers ||= []).push((ctx) => { if (ctx === this.vp.octx) this.draw(ctx); });   // not into exported images

    const next = app.viewportKey.bind(app);
    app.viewportKey = (e) => { if (!this.key(e)) next(e); };
    app.on('doc', () => this.describe());
    app.on('molecule', () => this.describe());
    app.on('selection', () => this.selectionChanged());
    app.on('measurements', (list) => this.measurementsChanged(list));
    app.on('status', (t) => { if (t) this.say(String(t)); });
    this.describe();
  }

  // ---------- focus ring, names ----------
  ring(on) {
    this.focused = on;
    this.wrap.classList.toggle('kb-focus', on);
    if (this.cursor) this.vp.dirty = true;
  }

  describe() {
    const d = this.app.active, n = d?.molecule.atoms.length || 0;
    this.canvas.setAttribute('aria-label', n ? `${d.name || 'Structure'}${d.summary?.formula ? `, ${d.summary.formula}` : ''}, ${plural(n, 'atom')}` : 'Empty 3D view');
    if (this.lastDoc !== d) { this.lastDoc = d; this.measured = d?.measurements?.length || 0; this.selected = d?.selection?.size || 0; this.anchor = null; this.round = null; }
  }

  // ---------- announcements ----------
  /** Reads `text` out; what is said within one key press is joined to one sentence. */
  say(text) {
    this.words = [...(this.words || []).filter((w) => w !== text), text];
    clearTimeout(this.timer);
    this.timer = setTimeout(() => {
      const t = this.words.join('. ');
      this.words = [];
      // The same text again is read again only when the region changes.
      this.live.textContent = t === this.live.textContent ? `${t}\u00a0` : t;
    }, SENTENCE);
  }

  selectionChanged() {
    const set = this.app.active?.selection, n = set?.size || 0, before = this.selected || 0;
    const key = n > 2000 ? `${n}` : [...(set || [])].join();
    if (key === this.selectionKey) return;   // sent again after an edit
    this.selectionKey = key; this.selected = n;
    if (n || before) this.say(n ? `${plural(n, 'atom')} selected` : 'Nothing selected');
  }

  measurementsChanged(list) {
    const d = this.app.active, n = list?.length || 0, before = this.measured || 0;
    this.measured = n;
    if (d && n > before) this.say(measurementText(list[n - 1], d.molecule.atoms));
  }

  /** "C3, carbon, bonded to C2, H7, H8; selected" */
  atomText(i) {
    const d = this.app.active, atoms = d.molecule.atoms, a = atoms[i];
    const name = (k) => `${atoms[k].symbol}${k + 1}`;
    const near = this.neighbours(i), residue = this.vp.residueFocus?.tag?.(i);
    let t = `${name(i)}, ${element(a.z).name.toLowerCase()}`;
    if (residue?.label) t += `, ${residue.atomName ? `${residue.atomName} of ` : ''}${residue.label}`;
    t += near.length ? `, bonded to ${near.slice(0, 8).map(name).join(', ')}${near.length > 8 ? ` and ${near.length - 8} more` : ''}` : ', no bonds';
    if (d.selection.has(i)) t += '; selected';
    return t;
  }

  // ---------- the atom cursor ----------
  neighbours(i) {
    const m = this.app.active.molecule;
    if (this.adjacency?.molecule !== m) {
      const list = m.atoms.map(() => []);
      for (const b of m.bonds) { list[b.a].push(b.b); list[b.b].push(b.a); }
      this.adjacency = { molecule: m, list };
    }
    return this.adjacency.list[i] || [];
  }

  reachable(i) { return this.vp.atomVisible(i) || !!this.vp.cartoon?.isPickable?.(i); }

  /** The cursor's atom, or null. After an edit it stays with the atom at its place (numbers may have shifted). */
  current() {
    const c = this.cursor, d = this.app.active;
    if (!c) return null;
    const atoms = d?.molecule.atoms;
    if (c.doc !== d || !atoms?.length) { this.cursor = null; return null; }
    if (c.molecule !== d.molecule) {
      const dist = (k) => this.vp.positions[k].distanceToSquared(c.pos);
      const same = c.index < atoms.length && atoms[c.index].z === c.z && dist(c.index) < 0.25;
      if (!same) {
        let best = 0;
        for (let k = 1; k < atoms.length; k++) if (dist(k) < dist(best)) best = k;
        c.index = best;
      }
      Object.assign(c, { molecule: d.molecule, z: atoms[c.index].z, pos: this.vp.positions[c.index].clone() });
      this.round = null; this.anchor = null;
    }
    if (!this.reachable(c.index)) { this.cursor = null; return null; }
    return c.index;
  }

  moveTo(i, { speak = true } = {}) {
    const d = this.app.active;
    this.cursor = { doc: d, molecule: d.molecule, index: i, z: d.molecule.atoms[i].z, pos: this.vp.positions[i].clone() };
    this.reveal(i);
    this.vp.dirty = true;
    if (speak) this.say(this.atomText(i));
  }

  leave() { this.cursor = null; this.round = null; this.vp.dirty = true; }

  /** Moves the view just enough to show the atom, clear of the pills at the edges. */
  reveal(i) {
    const vp = this.vp, s = vp.project(vp.positions[i]);
    const mx = Math.min(60, vp.width / 4), my = Math.min(70, vp.height / 4);
    const dx = s.x < mx ? mx - s.x : s.x > vp.width - mx ? vp.width - mx - s.x : 0;
    const dy = s.y < my ? my - s.y : s.y > vp.height - my ? vp.height - my - s.y : 0;
    if (s.z >= 1) { vp.cancelMotion(); vp.target.copy(vp.positions[i]); vp.updateCamera(); }
    else if (dx || dy) { vp.cancelMotion(); vp.pan(dx, dy); }
  }

  /** Where the cursor starts: a selected atom, else the visible atom nearest the middle of the view. */
  start() {
    const d = this.app.active;
    if (!d?.molecule.atoms.length) { this.say('No atoms'); return null; }
    for (const i of d.selection) if (this.reachable(i)) return i;
    let best = null, least = Infinity;
    this.vp.positions.forEach((p, i) => {
      if (!this.reachable(i)) return;
      const s = this.vp.project(p), q = Math.hypot(s.x - this.vp.width / 2, s.y - this.vp.height / 2);
      if (q < least) { least = q; best = i; }
    });
    if (best == null) this.say('No visible atoms');
    return best;
  }

  /** Next or previous visible atom by number, round the end. */
  step(from, by) {
    const n = this.app.active.molecule.atoms.length;
    for (let k = 1; k <= n; k++) { const i = (((from + by * k) % n) + n) % n; if (this.reachable(i)) return i; }
    return from;
  }

  /** Round the atoms bonded to the one where the walk began. */
  stepRound(from, by) {
    if (!this.round || this.round.at !== from) this.round = { centre: from, k: by > 0 ? -1 : 0, at: from };
    const list = this.neighbours(this.round.centre).filter((i) => this.reachable(i));
    if (!list.length) { this.round = null; return null; }
    this.round.k = (this.round.k + by + list.length) % list.length;
    return (this.round.at = list[this.round.k]);
  }

  /** Atoms on the shortest way along bonds from a to b, both included; just b when there is none. */
  path(a, b) {
    const from = new Map([[a, null]]), queue = [a];
    for (let k = 0; k < queue.length && !from.has(b); k++) for (const n of this.neighbours(queue[k])) if (!from.has(n)) { from.set(n, queue[k]); queue.push(n); }
    if (!from.has(b)) return [b];
    const out = [];
    for (let i = b; i != null; i = from.get(i)) out.push(i);
    return out;
  }

  /** What a click on the atom does, with the active tool. In the Select tool it adds or removes the atom. */
  async act(i, e) {
    const app = this.app, d = app.active;
    if (app.tool === 'select' && !app.modify?.picking) {
      if (e.shiftKey) {
        const from = this.anchor != null && d.selection.has(this.anchor) ? this.anchor : i;
        app.setSelection([...d.selection, ...this.path(from, i)]);
        this.anchor = i;
      } else {
        const s = new Set(d.selection), had = s.delete(i);
        if (!had) s.add(i);
        this.anchor = had ? null : i;
        this.say(`${d.molecule.atoms[i].symbol}${i + 1} ${had ? 'not selected' : 'selected'}`);
        app.setSelection(s);
      }
      return;
    }
    const s = this.vp.project(this.vp.positions[i]), before = d.molecule;
    await app.onClick(s.x, s.y, { ctrlKey: false, shiftKey: e.shiftKey, altKey: false }, { kind: 'atom', index: i });
    // The tool may have changed the structure: the cursor stays at its place and says what is there now.
    const now = this.current();
    this.vp.dirty = true;
    if (now != null && before !== app.active?.molecule) this.say(this.atomText(now));
  }

  menu(i) {
    const r = this.canvas.getBoundingClientRect();
    const s = i == null ? { x: this.vp.width / 2, y: this.vp.height / 2 } : this.vp.project(this.vp.positions[i]);
    this.app.contextMenu({ clientX: r.left + s.x + 14, clientY: r.top + s.y + 14, keyboard: true }, i == null ? null : { kind: 'atom', index: i });
  }

  // ---------- keys ----------
  /** Handles a key of the focused 3D view; false: not one of these. */
  key(e) {
    if (e.metaKey || e.target !== this.canvas) return false;
    const done = () => { e.preventDefault(); e.stopPropagation(); if (!this.focused) this.ring(true); return true; };
    const vp = this.vp, dir = ARROWS[e.key], ctrl = e.ctrlKey, shift = e.shiftKey, alt = e.altKey;
    const go = (next) => {   // moves the cursor, or shows it when there is none yet
      const at = this.current();
      const to = at == null ? this.start() : next(at);
      if (to != null) this.moveTo(to);
      return to;
    };

    if (dir && !ctrl) {
      if (alt) {
        if (!dir[0]) return false;
        vp.roll(dir[0] * TURN);
      } else if (shift) vp.pan(dir[0] * PAN, dir[1] * PAN);
      else vp.rotate(dir[0] * TURN / 0.008, dir[1] * TURN / 0.008);   // 0.008 rad per pixel of a drag
      return done();
    }
    if (dir && ctrl && !alt) {
      this.round = null;
      go((at) => {
        const place = (i) => ({ index: i, ...vp.project(vp.positions[i]) });
        const others = shift ? this.neighbours(at) : vp.positions.map((_, i) => i);
        const to = atomTowards(vp.project(vp.positions[at]), dir, others.filter((i) => i !== at && this.reachable(i)).map(place).filter((p) => p.z < 1), { cone: shift ? 6 : 1.75 });
        if (to == null) this.say(shift ? 'No bond that way' : 'No atom that way');
        return to;
      });
      return done();
    }
    if ((e.key === 'PageDown' || e.key === 'PageUp') && !alt) {
      const by = e.key === 'PageDown' ? 1 : -1;
      if (ctrl) go((at) => { const to = this.stepRound(at, by); if (to == null) this.say('No bonds'); return to; });
      else {
        this.round = null;
        const to = go((at) => this.step(at, by));
        if (shift && to != null) { this.anchor = to; this.app.setSelection([...this.app.active.selection, to]); }
      }
      return done();
    }
    if (e.key === 'ContextMenu' || (e.key === 'F10' && shift && !ctrl && !alt)) { this.menu(this.current()); return done(); }
    if (ctrl || alt) return false;
    if (e.key === 'Home') { vp.fit(); return done(); }
    const at = this.current();
    if (at == null) return false;
    if (e.key === 'End') { vp.cancelMotion(); vp.target.copy(vp.positions[at]); vp.updateCamera(); return done(); }
    if (e.key === 'Escape' && !this.app.modify?.active && !this.app.pending.length) { this.leave(); this.say('Left the atoms'); return done(); }
    if (e.key === 'Enter' && ((this.app.tool === 'gauge' && this.app.pending.length >= 2) || (this.app.modify?.active && !this.app.modify.picking))) return false;   // keeps the measurement or the change
    if (e.key === ' ' || e.key === 'Enter') { if (!e.repeat) this.act(at, e).catch((err) => this.app.error('Could not use the tool', err)); return done(); }
    return false;
  }

  // ---------- the ring ----------
  draw(ctx) {
    const i = this.current();
    if (i == null) return;
    const vp = this.vp, p = vp.positions[i], s = vp.project(p);
    if (s.z >= 1) return;
    const depth = vp.camera.isPerspectiveCamera ? p.clone().sub(vp.camera.position).dot(vp.camera.getWorldDirection(p.clone())) : vp.distance;
    const r = Math.max(9, vp.atomRadius(vp.molecule.atoms[i].z) / (vp.worldPerPixelAtTarget() * depth / vp.distance) + 5);
    // Dark, light and accent rings: it shows on any background and any atom colour.
    const on = this.focused ? 1 : 0.45;
    ctx.save();
    for (const [width, colour] of [[7, `rgba(0,0,0,${0.55 * on})`], [5, `rgba(255,255,255,${on})`], [2.5, `rgba(0,103,232,${on})`]]) {
      ctx.lineWidth = width; ctx.strokeStyle = colour;
      ctx.beginPath(); ctx.arc(s.x, s.y, r, 0, 2 * Math.PI); ctx.stroke();
    }
    ctx.restore();
  }
}

// ---------- parts of the window (F6) ----------
const PARTS = [['3D view', '#viewport'], ['Results', '#results'], ['Console', '#console'], ['Inspector', '#inspector'], ['Title bar', '#titlebar'], ['Library', '#library']];
const FOCUSABLE = 'button:not(:disabled), input:not(:disabled), select:not(:disabled), textarea:not(:disabled), [tabindex="0"]';

/** The next part (by = 1) or the previous one (−1); each part gives the focus back to the control that had it. */
function installParts(app) {
  const nav = app.keyboardNav, last = new Map();
  const shown = (el) => el?.isConnected && el.getClientRects().length > 0;
  document.addEventListener('focusin', (e) => { const p = PARTS.find(([, sel]) => e.target.closest?.(sel)); if (p) last.set(p[1], e.target); });
  window.addEventListener('keydown', (e) => {
    if (e.key !== 'F6' || e.ctrlKey || e.altKey || e.metaKey || document.querySelector('.modal-backdrop')) return;
    e.preventDefault();
    const by = e.shiftKey ? -1 : 1, at = PARTS.findIndex(([, sel]) => document.activeElement?.closest?.(sel));
    for (let k = 1; k <= PARTS.length; k++) {
      const [name, sel] = PARTS[((at < 0 && by < 0 ? 0 : at) + by * k + PARTS.length * 2) % PARTS.length];
      const root = $(sel);
      if (!shown(root)) continue;
      const kept = last.get(sel);
      const el = sel === '#viewport' ? nav.canvas : shown(kept) ? kept : [...root.querySelectorAll(FOCUSABLE)].find(shown);
      if (!el) continue;
      el.focus();
      if (el === nav.canvas) nav.ring(true);
      nav.say(name);
      return;
    }
  });
}

// ---------- names for controls ----------
/** Many rows are a <label> (or a caption) followed by its control: this ties the two together for screen readers, and
 *  gives buttons that show only a symbol the first line of their tooltip as the name. */
function nameControls(root) {
  const control = 'input:not([type="hidden"]), select, textarea';
  const all = (sel) => [...(root.matches?.(sel) ? [root] : []), ...root.querySelectorAll(sel)];
  for (const l of all('label:not([for]), .ins-k, .field-label')) {
    if (l.closest('label') !== l && l.closest('label')) continue;
    if (l.querySelector(control)) continue;
    const next = l.nextElementSibling, c = next?.matches(control) ? next : next?.matches('label') ? null : next?.querySelector(control);
    if (c && !c.hasAttribute('aria-label') && !c.labels?.length && l.textContent.trim()) c.setAttribute('aria-label', l.textContent.trim());
  }
  for (const c of all('button[title], input[title], select[title]')) {
    if (c.hasAttribute('aria-label') || c.labels?.length || (c.tagName === 'BUTTON' && /[\p{L}\p{N}]/u.test(c.textContent))) continue;
    c.setAttribute('aria-label', c.title.split('\n')[0]);
  }
}

function installNames() {
  let added = [];
  const run = () => { const list = added; added = []; for (const el of list) if (el.isConnected) nameControls(el); };
  new MutationObserver((records) => {
    if (!added.length) setTimeout(run, 0);
    for (const r of records) for (const n of r.addedNodes) if (n.nodeType === 1 && n.tagName !== 'TR') added.push(n);
  }).observe(document.body, { childList: true, subtree: true });
  nameControls(document.body);
}

export function installKeyboardNav(app) { app.keyboardNav = new KeyboardNav(app); installParts(app); installNames(); }

// ---------- smoke test ----------
/** Controls of the main window that a screen reader could not name or whose focus does not show. */
function unnamedControls() {
  const text = (id) => document.getElementById(id)?.textContent || '';
  const list = [...document.querySelectorAll('#app button, #app input, #app select, #app textarea, #app [tabindex="0"], #app [role="button"]')]
    .filter((el) => !el.disabled && el.getClientRects().length && getComputedStyle(el).visibility !== 'hidden');
  const describe = (el) => `${el.closest('[id]')?.id || ''}/${el.parentElement?.textContent.trim().slice(0, 30) || ''}/${el.tagName.toLowerCase()}${el.id ? `#${el.id}` : ''}${typeof el.className === 'string' && el.className ? `.${el.className.trim().split(/\s+/).join('.')}` : ''}`;
  const unnamed = [], plain = [];
  for (const el of list) {
    const label = el.getAttribute('aria-label') || (el.getAttribute('aria-labelledby') || '').split(' ').map(text).join(' ').trim()
      || [...(el.labels || [])].map((l) => l.textContent).join(' ').trim() || (/^(input|select|textarea)$/i.test(el.tagName) ? '' : el.textContent.trim())
      || el.title || el.placeholder || '';
    if (!/[\p{L}\p{N}]/u.test(label)) unnamed.push(describe(el));
  }
  const look = (el) => { const c = getComputedStyle(el), p = el.parentElement ? getComputedStyle(el.parentElement) : c; return [c.outlineStyle, c.outlineWidth, c.boxShadow, c.borderColor, c.backgroundColor, p.boxShadow, p.borderColor].join('|'); };
  const canvas = document.querySelector('#viewport canvas.gl');
  for (const el of list) {
    if (el === canvas) continue;
    canvas.focus();
    const before = look(el);
    el.focus({ preventScroll: true });
    if (document.activeElement === el && look(el) === before) plain.push(describe(el));
  }
  canvas.focus();
  return { count: list.length, unnamed, plain };
}

/** VIBEVIEW_SMOKE_KEYS: real key presses, e.g. "tab-to-view,PageDown,Space,Ctrl+Right"; "audit" also checks the names and
 *  the focus of every control; "expect:C2" fails unless the last announcement contains the text. */
export async function smokeKeys(app, spec, log, press) {
  const wait = (ms) => new Promise((r) => setTimeout(r, ms));
  const nav = app.keyboardNav;
  let ok = true;
  for (const step of spec.split(',').map((x) => x.trim()).filter(Boolean)) {
    if (step === 'tab-to-view') {
      let n = 0;
      while (document.activeElement !== nav.canvas && n++ < 400) { await press('Tab'); await wait(15); }
      const reached = document.activeElement === nav.canvas && nav.focused;
      log(`keys: ${reached ? `the 3D view has the focus ring after ${n} × Tab` : `Tab never reached the 3D view (${document.activeElement?.tagName})`}`);
      ok = ok && reached;
    } else if (step === 'audit') {
      const a = unnamedControls();
      log(`keys: ${a.count} controls; without a name: ${a.unnamed.join(' ') || 'none'}; focus not visible: ${a.plain.join(' ') || 'none'}`);
      ok = ok && !a.unnamed.length && !a.plain.length;
    } else if (step.startsWith('tool:')) app.setTool(step.slice(5));
    else if (step.startsWith('expect:')) {
      const want = step.slice(7), got = nav.live.textContent;
      if (!got.includes(want)) { ok = false; log(`keys: expected “${want}”`); }
    } else {
      await press(step);
      await wait(SENTENCE + 90);
      const i = nav.current();
      log(`keys: ${step} → ${i == null ? 'no cursor' : `atom ${i + 1}`}, ${app.active?.selection.size || 0} selected; said “${nav.live.textContent.trim()}”`);
    }
  }
  return { ok };
}
