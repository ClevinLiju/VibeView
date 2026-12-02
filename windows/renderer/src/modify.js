// Right-click Modify Bond / Angle / Dihedral (GaussView style; port of the macOS ModifyPanel.swift).
// Atoms come from a right-clicked bond, a bonded selection of the right size or the right-clicked atom; the
// rest are picked in the view (numbered badges on the picked atoms). A slider or a typed value previews the
// change live (engine geometry.modifyPreview, the document is untouched); OK commits it as one undo step
// (edit.apply modifyGeometry). Move: auto (the smaller end), either end with its attached atoms, or both ends;
// the atoms that will move are highlighted. "Keep measurement on screen" adds a monitor after OK.
import { h, $ } from './dom.js';
import { request } from './api.js';

const KINDS = {
  2: { title: 'Modify Bond', menu: 'Modify Bond…', unit: 'Å', digits: 4 },
  3: { title: 'Modify Angle', menu: 'Modify Angle…', unit: '°', digits: 2 },
  4: { title: 'Modify Dihedral', menu: 'Modify Dihedral…', unit: '°', digits: 2 },
};
const MOVES = ['smaller', 'last', 'first', 'both'];

/** Orders 2–4 selected atoms into a bonded chain (a–b, a–b–c, a–b–c–d); two unbonded atoms stay a distance.
 *  Same rule as MolBuild GeometryModify.chain. Returns null when the selection is not a chain. */
export function chainOf(selection, mol) {
  const atoms = [...selection].sort((a, b) => a - b);
  if (atoms.length < 2 || atoms.length > 4 || atoms.some((i) => i < 0 || i >= mol.atoms.length)) return null;
  const bonded = new Set(mol.bonds.map((b) => `${Math.min(b.a, b.b)}-${Math.max(b.a, b.b)}`));
  const isBond = (a, b) => bonded.has(`${Math.min(a, b)}-${Math.max(a, b)}`);
  const extend = (path) => {
    if (path.length === atoms.length) return path;
    for (const n of atoms) if (!path.includes(n) && isBond(path[path.length - 1], n)) { const p = extend([...path, n]); if (p) return p; }
    return null;
  };
  for (const s of atoms) { const p = extend([s]); if (p) return p; }
  return atoms.length === 2 ? atoms : null;
}

export class ModifyController {
  constructor(app) {
    this.app = app;
    this.s = null; // session: {count, atoms, docId, value, start, moving, movingAtoms, keep, ready}
    this.buildPanel();
    // Numbered badges on the picked atoms (drawn on the viewport's 2D overlay).
    const vp = app.viewport;
    (vp.overlayDrawers ||= []).push((ctx) => this.drawBadges(ctx));
    // Another edit, undo/redo or a document switch ends the session (atom indices may have changed).
    app.on('molecule', () => { if (this.s && !this.committing) this.cancel(); });
    app.on('doc', () => { if (this.s && app.active?.docId !== this.s.docId) this.cancel(); });
  }

  get active() { return !!this.s; }
  get picking() { return !!this.s && this.s.atoms.length < this.s.count; }

  /** Context-menu rows for the right-clicked target (atom/bond pick or empty space). */
  menuItems(pick) {
    const d = this.app.active; if (!d) return [];
    const mol = d.molecule;
    if (mol.atoms.length < 2) return [];
    const hitBond = pick?.kind === 'bond' && mol.bonds[pick.index] ? [mol.bonds[pick.index].a, mol.bonds[pick.index].b] : null;
    const hitAtom = pick?.kind === 'atom' ? pick.index : null;
    const chain = chainOf(d.selection, mol);
    const items = [{ sep: true }];
    for (const count of [2, 3, 4]) {
      if (mol.atoms.length < count) continue;
      let atoms = [];
      if (chain && chain.length === count) atoms = chain;
      else if (count === 2 && hitBond) atoms = hitBond;
      else if (hitAtom != null) atoms = [hitAtom];
      items.push({ label: KINDS[count].menu, run: () => this.begin(count, atoms) });
    }
    return items;
  }

  /** Starts a session with `atoms` already chosen; any shortfall is picked in the view. */
  begin(count, atoms = []) {
    const app = this.app, d = app.active; if (!d) return;
    if (this.s) this.cancel();
    const vp = app.viewport;
    // Show the structure itself (not a vibration or a trajectory frame) while it is modified.
    if (vp.vibration) vp.stopVibration();
    if (d.frame != null) vp.setDisplayedPositions(d.molecule.atoms.map((a) => a.pos));
    this.s = { count, atoms: atoms.slice(0, count), docId: d.docId, value: NaN, start: NaN, moving: 'smaller', movingAtoms: [], keep: false, ready: false, gen: 0 };
    $('#viewport-wrap')?.classList.add('modify-active');
    this.panel.hidden = false;
    vp.setPendingPicks([...this.s.atoms]);
    if (this.picking) { this.render(); app.status(`${KINDS[count].title}: click ${count - this.s.atoms.length} more atom${count - this.s.atoms.length === 1 ? '' : 's'} in the view (Esc cancels)`); vp.dirty = true; return; }
    this.startEditing();
  }

  /** Viewport click while picking: returns true when the click was used (the tool must not handle it). */
  onClick(pick) {
    if (!this.s) return false;
    if (!this.picking) return false;
    if (pick?.kind === 'atom' && !this.s.atoms.includes(pick.index)) {
      this.s.atoms.push(pick.index);
      this.app.viewport.setPendingPicks([...this.s.atoms]);
      if (!this.picking) this.startEditing(); else this.render();
    }
    return true;
  }

  async startEditing() {
    const s = this.s; if (!s) return;
    this.render();
    try {
      const r = await request('geometry.modifyPreview', { docId: s.docId, atoms: s.atoms, moving: s.moving });
      if (this.s !== s) return;
      s.value = s.start = r.value; s.movingAtoms = r.moving; s.ready = true;
      this.app.viewport.setPendingPicks([]); // the numbered badges mark the picked atoms; the highlight shows what moves
      this.app.viewport.setSelection(new Set(s.movingAtoms));
      this.app.status(`${KINDS[s.count].title}: drag the slider or type a value; highlighted atoms move`);
      this.render();
      requestAnimationFrame(() => { if (this.s === s) { this.input.focus(); this.input.select(); } });
    } catch (e) { this.app.error(KINDS[s.count].title + ' failed', e); this.cancel(); }
  }

  /** Live preview from the unmodified structure (coalesced: at most one engine request in flight). */
  async preview(v) {
    const s = this.s; if (!s || !s.ready || !Number.isFinite(v)) return;
    s.value = v; s.want = v;
    this.syncControls();
    if (s.inflight) return;
    s.inflight = true;
    try {
      while (s.want != null && this.s === s) {
        const val = s.want; s.want = null;
        const r = await request('geometry.modifyPreview', { docId: s.docId, atoms: s.atoms, moving: s.moving, value: val });
        if (this.s !== s) return;
        this.app.viewport.setPositionsFast(r.positions);
        this.app.viewport.dirty = true;
      }
    } catch (e) { this.app.status(String(e.message || e)); } finally { s.inflight = false; }
  }

  async setMoving(m) {
    const s = this.s; if (!s || !s.ready) return;
    s.moving = m; this.moveSel.value = m;
    try {
      const r = await request('geometry.modifyPreview', { docId: s.docId, atoms: s.atoms, moving: m });
      if (this.s !== s) return;
      s.movingAtoms = r.moving;
      this.app.viewport.setSelection(new Set(s.movingAtoms));
    } catch (e) { this.app.status(String(e.message || e)); }
    this.preview(s.value);
  }

  /** Typed value: validated like macOS (distance > 0.3 Å, 0° < angle < 180°). */
  submitText() {
    const s = this.s; if (!s || !s.ready) return false;
    const v = Number(this.input.value.trim().replace(',', '.'));
    let msg = null;
    if (!Number.isFinite(v) || this.input.value.trim() === '') msg = 'Type a number';
    else if (s.count === 2 && !(v > 0.3)) msg = 'Distance must be above 0.3 Å';
    else if (s.count === 3 && !(v > 0 && v < 180)) msg = 'Angle must be between 0° and 180°';
    if (msg) { this.app.status(msg); this.syncControls(); return false; }
    this.preview(s.count === 4 ? ((v + 540) % 360) - 180 : v);
    return true;
  }

  async commit() {
    const s = this.s; if (!s) return;
    if (!s.ready) { this.cancel(); return; }
    if (this.input.value.trim() !== this.format(s.value) && !this.submitText()) return;
    const atoms = s.atoms.slice(), keep = s.keep;
    const unchanged = Math.abs(s.value - s.start) < 1e-9;
    this.committing = true;
    try {
      this.end();
      if (unchanged) { this.restore(); }
      else {
        const r = await this.app.edit({ type: 'modifyGeometry', atoms, value: s.value, moving: s.moving }, { keepSelection: true, message: `${KINDS[s.count].title}: ${this.format(s.value)} ${KINDS[s.count].unit}` });
        if (!r) return;
      }
    } finally { this.committing = false; }
    if (keep) this.app.addMeasurement(atoms);
  }

  cancel() {
    if (!this.s) return;
    const wasReady = this.s.ready;
    this.end();
    if (wasReady) this.restore();
  }

  /** Puts the document's own coordinates back on screen (after a preview). */
  restore() {
    const d = this.app.active; if (!d) return;
    this.app.viewport.setDisplayedPositions(d.molecule.atoms.map((a) => a.pos));
  }

  end() {
    const s = this.s; if (!s) return;
    this.s = null;
    this.panel.hidden = true;
    $('#viewport-wrap')?.classList.remove('modify-active');
    const vp = this.app.viewport, d = this.app.active;
    vp.setPendingPicks([]);
    if (d) vp.setSelection(d.selection);
    vp.dirty = true;
  }

  // ---------- panel ----------
  buildPanel() {
    this.titleEl = h('span.md-title');
    this.atomsEl = h('div.md-atoms');
    this.hintEl = h('div.md-hint');
    this.slider = h('input.md-slider', { type: 'range', oninput: () => this.preview(Number(this.slider.value)) });
    this.input = h('input.md-value', { type: 'text', inputmode: 'decimal', spellcheck: false, dataset: { decimal: '1' }, title: 'Type a value and press Enter to preview it' });
    this.input.addEventListener('keydown', (e) => {
      e.stopPropagation();
      if (e.key === 'Enter') { e.preventDefault(); if (e.ctrlKey) this.commit(); else this.submitText(); }
      else if (e.key === 'Escape') { e.preventDefault(); this.cancel(); }
    });
    this.input.addEventListener('change', () => this.submitText());
    this.unitEl = h('span.md-unit');
    this.moveSel = h('select.md-move', { onchange: () => this.setMoving(this.moveSel.value) });
    this.keepBox = h('input', { type: 'checkbox', onchange: () => { if (this.s) this.s.keep = this.keepBox.checked; } });
    this.editRows = h('div.md-edit', {},
      h('div.md-row', {}, this.slider, this.input, this.unitEl),
      h('label.md-field', {}, h('span', {}, 'Move'), this.moveSel),
      h('div.md-hint', {}, 'Highlighted atoms move; the rest stay fixed.'),
      h('label.md-keep', { title: 'After OK, the value stays labelled in the view and is listed in the measurements panel' }, this.keepBox, 'Keep measurement on screen'));
    this.okBtn = h('button.primary', { onclick: () => this.commit() }, 'OK');
    this.panel = h('div.modify-panel', { hidden: true, onkeydown: (e) => { if (e.key === 'Escape') { e.stopPropagation(); this.cancel(); } } },
      h('div.md-head', {}, this.titleEl, h('span.grow'), h('button.icon-btn', { title: 'Cancel (Esc)', innerHTML: '&#x2715;', onclick: () => this.cancel() })),
      this.atomsEl, this.hintEl, this.editRows,
      h('div.md-buttons', {}, h('button', { onclick: () => this.cancel() }, 'Cancel'), this.okBtn));
    $('#viewport-wrap')?.append(this.panel);
  }

  name(i) {
    const a = this.app.active?.molecule.atoms[i];
    return a ? `${a.symbol}${i + 1}` : '?';
  }

  format(v) { return Number.isFinite(v) ? v.toFixed(KINDS[this.s?.count || 2].digits) : ''; }

  range(s) {
    if (s.count === 2) return { min: 0.5, max: Math.max(5, (Number.isFinite(s.start) ? s.start : 1.5) * 2), step: 0.001 };
    if (s.count === 3) return { min: 1, max: 179, step: 0.1 };
    return { min: -180, max: 180, step: 0.1 };
  }

  render() {
    const s = this.s; if (!s) return;
    const k = KINDS[s.count];
    this.titleEl.textContent = k.title;
    // "1 O3 · 2 C1 · 3 ?" — the numbers match the badges on the atoms in the view.
    this.atomsEl.textContent = Array.from({ length: s.count }, (_, j) => `${j + 1} ${j < s.atoms.length ? this.name(s.atoms[j]) : '?'}`).join('  ·  ');
    const left = s.count - s.atoms.length;
    this.hintEl.textContent = left > 0 ? `Click ${left} more atom${left === 1 ? '' : 's'} in the view.` : (s.ready ? '' : 'Measuring…');
    this.hintEl.hidden = !this.hintEl.textContent;
    this.editRows.hidden = left > 0 || !s.ready;
    this.okBtn.hidden = !s.ready;
    this.unitEl.textContent = k.unit;
    const first = this.name(s.atoms[0]), last = this.name(s.atoms[s.count - 1]);
    const labels = { smaller: 'Auto: whichever end is smaller', last: `${last} and its attached atoms`, first: `${first} and its attached atoms`, both: 'Both ends, half each' };
    this.moveSel.replaceChildren(...MOVES.map((m) => h('option', { value: m, selected: m === s.moving }, labels[m])));
    this.moveSel.value = s.moving;
    this.keepBox.checked = s.keep;
    if (s.ready) { const r = this.range(s); Object.assign(this.slider, { min: r.min, max: r.max, step: r.step }); }
    this.syncControls();
    this.app.viewport.dirty = true;
  }

  syncControls() {
    const s = this.s; if (!s || !s.ready) return;
    const r = this.range(s);
    this.slider.value = String(Math.min(r.max, Math.max(r.min, s.value)));
    if (document.activeElement !== this.input) this.input.value = this.format(s.value);
  }

  drawBadges(ctx) {
    const s = this.s; if (!s || !s.atoms.length) return;
    const vp = this.app.viewport;
    ctx.save();
    ctx.font = '700 11px "Segoe UI", system-ui, sans-serif';
    ctx.textAlign = 'center'; ctx.textBaseline = 'middle';
    s.atoms.forEach((i, j) => {
      const p = vp.positions[i]; if (!p) return;
      const q = vp.project(p); if (q.z >= 1) return;
      const x = q.x + 12, y = q.y - 12;
      ctx.fillStyle = '#d99a00'; ctx.strokeStyle = 'rgba(0,0,0,0.45)'; ctx.lineWidth = 1;
      ctx.beginPath(); ctx.arc(x, y, 8, 0, Math.PI * 2); ctx.fill(); ctx.stroke();
      ctx.fillStyle = '#ffffff'; ctx.fillText(String(j + 1), x, y + 0.5);
    });
    ctx.restore();
  }
}

export function buildModify(app) {
  app.modify = new ModifyController(app);
  return app.modify;
}

/**
 * Smoke-test hook (VIBEVIEW_SMOKE_MEASURE=modify:<bond|angle|dihedral>[,value=<v>][,move=<mode>][,pick][,commit]).
 * Starts a session on the first bonded heavy-atom chain of the active document; "pick" prefills only the
 * first atom (shows the picking state), "value" previews that value, "commit" presses OK and checks the result.
 */
export async function smokeModify(app, spec, log) {
  const d = app.active; if (!d) return { ok: false };
  const parts = spec.replace(/^modify:?/, '').split(',').filter(Boolean);
  const kind = parts.find((p) => ['bond', 'angle', 'dihedral'].includes(p)) || 'dihedral';
  const opt = Object.fromEntries(parts.filter((p) => p.includes('=')).map((p) => p.split('=')));
  const count = { bond: 2, angle: 3, dihedral: 4 }[kind];
  const mol = d.molecule;
  const nb = mol.atoms.map(() => []);
  for (const b of mol.bonds) { nb[b.a].push(b.b); nb[b.b].push(b.a); }
  const heavy = (i) => mol.atoms[i].z !== 1;
  let chain = null;
  for (const b of mol.bonds) {
    if (chain) break;
    for (const [x, y] of [[b.a, b.b], [b.b, b.a]]) {
      if (!heavy(x) || !heavy(y)) continue;
      const a = nb[x].filter((i) => i !== y).sort((p, q) => heavy(q) - heavy(p))[0];
      const e = nb[y].filter((i) => i !== x && i !== a).sort((p, q) => heavy(q) - heavy(p))[0];
      if (a != null && e != null) { chain = [a, x, y, e]; break; }
    }
  }
  if (!chain) return { ok: false };
  const atoms = count === 4 ? chain : count === 3 ? chain.slice(0, 3) : chain.slice(1, 3);
  const m = app.modify;
  const wait = (ms) => new Promise((r) => setTimeout(r, ms));
  // The context menu must offer the three items for a bonded selection.
  app.setSelection(new Set(atoms));
  const menu = m.menuItems({ kind: 'atom', index: atoms[0] }).filter((x) => x.label);
  log(`modify: menu ${menu.map((x) => x.label).join(', ')}`);
  if (parts.includes('pick')) {
    m.begin(count, [atoms[0]]);
    for (const i of atoms.slice(1, -1)) m.onClick({ kind: 'atom', index: i });
    await wait(300);
    log(`modify: picking ${m.s.atoms.length}/${count}`);
    return { ok: m.picking && menu.length === 3 };
  }
  m.begin(count, atoms);
  for (let k = 0; k < 50 && !m.s?.ready; k++) await wait(50);
  if (!m.s?.ready) return { ok: false };
  const start = m.s.value;
  if (opt.move) await m.setMoving(opt.move);
  const target = opt.value != null ? Number(opt.value) : (count === 2 ? start + 0.3 : count === 3 ? start + 10 : 60);
  m.input.value = String(target); m.submitText();
  await wait(500);
  log(`modify: ${kind} ${atoms.map((i) => i + 1).join('-')} start ${start.toFixed(3)} → ${target}; moving ${m.s.movingAtoms.map((i) => i + 1).join(',')}`);
  if (!parts.includes('commit')) return { ok: menu.length === 3 };
  m.keepBox.checked = true; m.s.keep = true;
  await m.commit();
  await wait(300);
  const v = app.measureValue(app.active.molecule, atoms).value;
  log(`modify: committed, now ${v.toFixed(4)}; monitors ${app.active.measurements.length}`);
  return { ok: Math.abs(v - target) < 1e-3 && !m.active };
}
