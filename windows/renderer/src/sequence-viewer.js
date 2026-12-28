// Sequence viewer (View ▸ Sequence, Ctrl+Alt+S; console `sequence`): a strip above the 3D view with one row per chain:
// residue numbers, secondary structure and one-letter codes in the cartoon's colours, with the residues missing from the
// structure greyed out (SEQRES / _pdbx_poly_seq_scheme). Selection and hover go both ways between the strip and the 3D view.
// Data: engine protein.sequence (Methods+ProteinSequence.swift), whose groups are those of analysis.secondaryStructure.
// Only what is on screen is drawn, on one canvas, so a ribosome scrolls like a peptide.
import { h, $, clear, toast } from './dom.js';
import { request, copyText } from './api.js';
import { residueColors } from './cartoon.js';

const CELL = 11, ROW = 46, LABEL = 128, PAD = 8;   // px: residue width, row height, chain names, space after them
const RULER_Y = 9, SS_Y = 20, LETTER_Y = 28, LETTER_H = 16;
const MAX_HITS = 20000, MAX_CHIPS = 200;
const FONT = '"Segoe UI", system-ui, sans-serif';
const SS_NAMES = { H: 'α-helix', G: '3₁₀-helix', I: 'π-helix', E: 'β-strand', B: 'β-bridge', T: 'turn', L: 'loop', N: '' };
const KINDS = { protein: 'Protein', dna: 'DNA', rna: 'RNA', hybrid: 'DNA/RNA' };
const helix = (c) => c === 'H' || c === 'G' || c === 'I';
const shape = (c) => (helix(c) ? 'helix' : c === 'E' || c === 'B' ? 'strand' : c === '-' ? 'gap' : 'line');
const count = (n, what) => `${n.toLocaleString('en-US')} ${what}${n === 1 ? '' : 's'}`;

/** First index of the sorted `list` (of numbers) that is >= x. */
function lowerBound(list, x) {
  let lo = 0, hi = list.length;
  while (lo < hi) { const m = (lo + hi) >> 1; if (list[m] < x) lo = m + 1; else hi = m; }
  return lo;
}

/**
 * A motif as a regular expression: letters as they are, X (also ? or .) for any residue, [ST] for one of several.
 * In nucleic acids T and U are the same letter. Returns null for text that is no motif.
 */
export function motifPattern(text, nucleic = false) {
  const s = text.replace(/[\s-]/g, '').toUpperCase();
  if (!s || !/^(?:[A-Z?.]|\[[A-Z]+\])+$/.test(s)) return null;
  const one = (c) => (c === 'X' || c === '?' || c === '.' ? '[^·]' : nucleic && (c === 'T' || c === 'U') ? '[TU]' : c);
  const body = s.replace(/\[([A-Z]+)\]|[A-Z?.]/g, (m, set) => (set ? `[${nucleic ? set.replace(/[TU]/g, 'TU') : set}]` : one(m)));
  return { regex: new RegExp(`(?=(${body}))`, 'g'), length: s.replace(/\[[A-Z]+\]/g, 'X').length };
}

/** Every place a motif occurs, overlapping ones too: [{c, i}], and its length. */
export function findMotif(chains, text) {
  const hits = [];
  let length = 0;
  chains.forEach((ch, c) => {
    const p = motifPattern(text, ch.kind !== 'protein');
    if (!p) return;
    length = p.length;
    for (const m of ch.letters.matchAll(p.regex)) { if (hits.length >= MAX_HITS) break; hits.push({ c, i: m.index }); }
  });
  return { hits, length };
}

/** FASTA of whole chains, or of the runs of selected residues. Numbers skipped without a full sequence become "-". */
export function fasta(data, source, { chains = data.chains, selected = null } = {}) {
  const out = [];
  const record = (ch, a, b, part) => {
    const num = (i) => `${ch.seq[i] ?? '?'}${ch.iCode?.[i] ?? ''}`;
    const head = [source, `Chain ${ch.id || '?'}`, ch.name, part ? `residues ${num(a)}-${num(b)}` : null].filter(Boolean).join('|');
    out.push('>' + head, ...ch.letters.slice(a, b + 1).replace(/·/g, '-').match(/.{1,60}/g));
  };
  for (const ch of chains) {
    if (!selected) { record(ch, 0, ch.letters.length - 1, false); continue; }
    for (let i = 0, a = -1; i <= ch.letters.length; i++) {
      const on = i < ch.letters.length && ch.group[i] >= 0 && selected(ch.group[i]);
      if (on && a < 0) a = i;
      if (!on && a >= 0) { record(ch, a, i - 1, a > 0 || i < ch.letters.length); a = -1; }
    }
  }
  return out.length ? out.join('\n') + '\n' : '';
}

class SequenceViewer {
  constructor(app) {
    this.app = app; this.vp = app.viewport; this.rf = app.viewport.residueFocus;
    this.data = null; this.doc = null; this.at = new Map();   // at: residue group → {c, i}
    this.cursor = null; this.anchor = null; this.hoverGroup = -1; this.hits = []; this.hitLength = 0; this.hit = -1;
    this.sel = null; this.colours = null; this.raf = 0; this.own = false;
    this.search = h('input.sq-search', { type: 'search', placeholder: 'Find a motif or a number', spellcheck: false, 'aria-label': 'Find a motif or a residue number',
      title: 'Letters of the sequence, X for any residue, [ST] for one of several, or a number: 45, A:45. Enter: next match, Shift+Enter: previous' });
    this.found = h('span.sq-found', { 'aria-live': 'polite' });
    this.info = h('span.sq-info');
    const icon = (d) => `<svg viewBox="0 0 16 16" width="14" height="14"><path d="${d}" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round"/></svg>`;
    this.prevBtn = h('button.icon-btn', { title: 'Previous match (Shift+Enter)', innerHTML: icon('M4 10l4-4 4 4'), onclick: () => this.step(-1) });
    this.nextBtn = h('button.icon-btn', { title: 'Next match (Enter)', innerHTML: icon('M4 6l4 4 4-4'), onclick: () => this.step(1) });
    this.head = h('div.sq-head', {}, h('b', {}, 'Sequence'), this.search, this.prevBtn, this.nextBtn, this.found, this.info, h('span.grow'),
      h('button.btn.small', { title: 'Copy the selected residues, or every chain, as FASTA (Ctrl+C in the sequence)', onclick: () => this.copy() }, 'Copy FASTA'),
      h('button.icon-btn', { title: 'Hide the sequence (Ctrl+Alt+S)', 'aria-label': 'Hide the sequence', innerHTML: '&#x2715;', onclick: () => this.show(false) }));
    this.canvas = h('canvas.sq-canvas', { 'aria-hidden': 'true' });
    this.spacer = h('div.sq-spacer', {}, this.canvas);
    this.live = h('div.sq-live', { 'aria-live': 'polite' });
    this.scroll = h('div.sq-scroll', { tabindex: '0', role: 'application', 'aria-label': 'Sequence. Arrow keys move, Shift extends the selection, Space selects, Enter shows the residue in 3D, Ctrl+A selects the chain, Ctrl+C copies FASTA.' }, this.spacer);
    this.chips = h('div.sq-chips');
    this.grip = h('div.sq-grip', { title: 'Drag to resize; double-click for the default height' });
    this.tip = h('div.tooltip.sq-tip', { hidden: true });
    this.root = h('section.sq', { id: 'sequence', hidden: true, 'aria-label': 'Sequence' }, this.head, this.scroll, this.chips, this.live, this.grip);
    $('#doc-tabs').after(this.root);
    document.body.append(this.tip);
    this.wire();
  }

  // ---------- data ----------
  get wanted() { return !!this.app.settings.panels.sequence; }

  show(on) {
    this.app.settings.panels.sequence = on;
    this.app.saveSettingsSoon?.(); this.app.emit('panels');
    if (on) return this.refresh({ say: true });
    this.root.hidden = true; this.tip.hidden = true;
    return Promise.resolve();
  }

  async load(d) {
    const cache = d.cache;
    if (cache.sequence === undefined) cache.sequence = await request('protein.sequence', { docId: d.docId });
    return cache.sequence;
  }

  /** Loads the sequence of the active document and shows the strip, or hides it for anything without chains. */
  async refresh({ say = false } = {}) {
    const d = this.app.active, my = (this.ticket = (this.ticket || 0) + 1);
    if (!this.wanted) return;
    let data = null;
    if (d && d.molecule.atoms.some((a) => a.z === 7)) { try { data = await this.load(d); } catch (e) { console.warn('sequence:', e.message); } }
    if (my !== this.ticket || d !== this.app.active || !this.wanted) return;
    if (!data?.chains.length || data.atomCount !== d.molecule.atoms.length) {
      this.root.hidden = true; this.data = null;
      if (say) toast('This structure has no protein or nucleic acid chains.', { kind: 'warn' });
      return;
    }
    if (this.data !== data) {
      this.data = data; this.doc = d; this.cursor = this.anchor = null; this.hoverGroup = -1;
      this.prepare();
      this.find(this.search.value, { select: false });
      this.buildChips();
      this.scroll.scrollLeft = 0; this.scroll.scrollTop = 0;
    }
    this.root.hidden = false;
    this.resize(); this.recolour(); this.mirror(); this.draw();
  }

  prepare() {
    this.at = new Map();
    let longest = 0;
    this.data.chains.forEach((ch, c) => {
      const n = ch.letters.length;
      longest = Math.max(longest, n);
      ch.group.forEach((g, i) => { if (g >= 0) this.at.set(g, { c, i }); });
      ch.mod = new Set(ch.modified);
      // Numbers: the first residue and every tenth, unless the label before is too close.
      ch.ticks = []; let last = -9;
      for (let i = 0; i < n; i++) {
        const s = ch.seq[i];
        if (s == null || ch.iCode?.[i] || (i && s % 10)) continue;
        if (i - last >= (last === 0 && String(ch.seq[0]).length > 2 ? 4 : 3)) { ch.ticks.push(i); last = i; }
      }
      // Runs of one shape, for the secondary structure: starts, with the end at the next start.
      ch.runs = [];
      for (let i = 0; i < n; i++) if (!i || shape(ch.ss[i]) !== shape(ch.ss[i - 1]) || (ch.residue[i] >= 0) !== (ch.residue[i - 1] >= 0)) ch.runs.push(i);
      ch.missing = 0; for (const g of ch.group) if (g < 0) ch.missing++;
    });
    this.width = LABEL + PAD + longest * CELL + PAD; this.height = this.data.chains.length * ROW + 4;
    this.spacer.style.width = this.width + 'px'; this.spacer.style.height = this.height + 'px';
  }

  buildChips() {
    clear(this.chips);
    const { ligands, waters } = this.data;
    const chip = (text, title, groups) => h('button.sq-chip', { title, onclick: (e) => this.pickGroups(groups, e.ctrlKey), ondblclick: () => this.focus(groups[0]),
      onpointerenter: () => { if (groups.length === 1) this.hover3D(groups[0]); }, onpointerleave: () => this.hover3D(-1), dataset: { group: groups.length === 1 ? groups[0] : '' } }, text);
    if (ligands.length) this.chips.append(h('span.sq-chips-label', {}, 'Ligands'));
    for (const l of ligands.slice(0, MAX_CHIPS)) {
      this.chips.append(chip(`${l.name} ${l.seq}${l.iCode}${l.chain ? ' · ' + l.chain : ''}`, `${l.compound ? l.compound + '\n' : ''}${count(l.atoms, 'atom')}. Click: select, double-click: show in 3D`, [l.group]));
    }
    if (ligands.length > MAX_CHIPS) this.chips.append(h('span.sq-chips-label', {}, `and ${ligands.length - MAX_CHIPS} more`));
    if (waters.length) this.chips.append(h('span.sq-chips-label', {}, 'Water'));
    for (const w of waters.slice(0, 40)) this.chips.append(chip(`${w.count}${w.chain ? ' · ' + w.chain : ''}`, `${count(w.count, 'water')}${w.chain ? ` of chain ${w.chain}` : ''}. Click: select`, w.groups));
    this.chips.hidden = !ligands.length && !waters.length;
  }

  /** The cartoon's colours, as CSS, looked up when a residue is drawn. */
  recolour() {
    const d = this.vp.cartoon?.data;
    this.colours = null; this.drawn = null;
    if (!d || !this.data || d.atomCount !== this.data.atomCount) return;
    const chains = this.vp.cartoon.shownChains(), drawn = d.chain.map((c) => !chains || chains.has(c));
    const { colors } = residueColors(d, this.vp.options, drawn);
    this.colours = colors.map((c) => '#' + c.getHexString());
    this.drawn = drawn;
  }

  // ---------- selection ----------
  /** Selected share of every residue: 1 all heavy atoms, 0.5 some. */
  mirror() {
    this.sel = new Map();
    const d = this.app.active;
    if (!this.data || !d || !this.rf.groups()) { this.updateInfo(); return; }
    this.rf.caches();
    const ag = this.rf.atomGroup, atoms = this.vp.molecule.atoms, seen = new Map();
    for (const i of d.selection) { const g = ag[i]; if (g >= 0 && atoms[i].z !== 1) seen.set(g, (seen.get(g) || 0) + 1); }
    for (const [g, n] of seen) {
      let heavy = 0; for (const i of this.rf.byGroup.get(g)) if (atoms[i].z !== 1) heavy++;
      this.sel.set(g, n >= heavy ? 1 : 0.5);
    }
    for (const b of this.chips.querySelectorAll('.sq-chip')) b.classList.toggle('on', b.dataset.group !== '' && this.sel.has(Number(b.dataset.group)));
    this.updateInfo();
  }

  updateInfo() {
    let n = 0; for (const g of this.sel?.keys() || []) if (this.at.has(g)) n++;
    this.info.textContent = n ? `${count(n, 'residue')} selected` : '';
  }

  atomsOf(groups) {
    this.rf.caches();
    const out = [];
    if (this.rf.byGroup) for (const g of groups) for (const i of this.rf.byGroup.get(g) || []) out.push(i);
    return out;
  }

  /** Residues between two cells, in reading order over the chains. */
  range(a, b) {
    if (a.c > b.c || (a.c === b.c && a.i > b.i)) [a, b] = [b, a];
    const out = [];
    for (let c = a.c; c <= b.c; c++) {
      const g = this.data.chains[c].group;
      for (let i = c === a.c ? a.i : 0; i <= (c === b.c ? b.i : g.length - 1); i++) if (g[i] >= 0) out.push(g[i]);
    }
    return out;
  }

  select(atoms) { this.own = true; try { this.app.setSelection(atoms); } finally { this.own = false; } }
  pickGroups(groups, toggle) {
    const atoms = this.atomsOf(groups);
    if (!toggle) { this.select(atoms); return; }
    const s = new Set(this.app.active.selection), all = atoms.every((i) => s.has(i));
    for (const i of atoms) if (all) s.delete(i); else s.add(i);
    this.select(s);
  }

  /** Shows a residue in 3D (residue-focus.js). */
  focus(g) { const a = this.repOf(g); if (a >= 0) this.app.focusResidue?.(a); }

  repOf(g) {
    const l = g >= 0 ? this.atomsOf([g]) : [];
    const p = this.at.get(g), r = p ? this.data.chains[p.c].residue[p.i] : -1, ca = r >= 0 ? this.vp.cartoon?.data?.ca[r] : null;
    return ca >= 0 && ca != null ? ca : l.find((i) => this.vp.molecule.atoms[i].z !== 1) ?? l[0] ?? -1;
  }

  hover3D(g) {
    this.hoverGroup = g;
    const a = this.repOf(g);
    this.vp.setHover(a >= 0 ? { kind: 'atom', index: a, atoms: this.atomsOf([g]) } : null);
    this.draw();
  }

  // ---------- finding ----------
  find(text, { select = true } = {}) {
    this.hits = []; this.hit = -1; this.found.textContent = ''; this.found.classList.remove('none');
    const t = text.trim();
    if (t && this.data) {
      const num = /^(?:([\w-]+):)?(-?\d+)([A-Za-z]?)$/.exec(t);
      if (num) {
        this.data.chains.forEach((ch, c) => { if (num[1] == null || ch.id.toUpperCase() === num[1].toUpperCase()) ch.seq.forEach((s, i) => { if (s === Number(num[2]) && (ch.iCode?.[i] || '').toUpperCase() === num[3].toUpperCase()) this.hits.push({ c, i }); }); });
        this.hitLength = 1;
      } else ({ hits: this.hits, length: this.hitLength } = findMotif(this.data.chains, t));
      this.found.classList.toggle('none', !this.hits.length);
      if (select && this.hits.length) this.step(1);
      else this.found.textContent = this.hits.length ? this.hitCount() : 'no match';
    }
    // Every cell inside a match, per chain, for drawing.
    this.marked = this.data?.chains.map(() => []) || [];
    for (const { c, i } of this.hits) this.marked[c].push(i);
    this.prevBtn.disabled = this.nextBtn.disabled = !this.hits.length;
    this.draw();
    return this.hits.length;
  }

  hitCount() { return `${this.hits.length >= MAX_HITS ? 'over ' : ''}${count(this.hits.length, 'match').replace(/matchs$/, 'matches')}`; }

  step(by) {
    const n = this.hits.length; if (!n) return;
    this.hit = ((this.hit < 0 && by < 0 ? 0 : this.hit) + by + n) % n;
    const { c, i } = this.hits[this.hit], b = { c, i: i + this.hitLength - 1 };
    this.found.textContent = `${(this.hit + 1).toLocaleString('en-US')} of ${this.hitCount()}`;
    this.cursor = { c, i }; this.anchor = { c, i };
    this.select(this.atomsOf(this.range({ c, i }, b)));
    this.reveal(b); this.reveal({ c, i });
    this.say({ c, i });
  }

  async copy() {
    if (!this.data) return;
    const chosen = [...(this.sel?.keys() || [])].some((g) => this.at.has(g));
    const text = fasta(this.data, this.source(), chosen ? { selected: (g) => this.sel.has(g) } : {});
    await copyText(text);
    this.app.status(chosen ? 'Selected residues copied as FASTA' : `${count(this.data.chains.length, 'chain')} copied as FASTA`);
  }

  source() { return this.data.entry || (this.app.active?.summary?.fileName || this.app.active?.summary?.title || 'structure').replace(/\.[^.]+$/, ''); }

  // ---------- drawing ----------
  resize() {
    const s = this.scroll;
    const full = this.height + (this.width > s.clientWidth ? s.offsetHeight - s.clientHeight : 0);
    const saved = this.app.settings.sequenceHeight;
    s.style.height = Math.min(full, saved || ROW * 3.5) + 'px';
    const w = s.clientWidth, hh = s.clientHeight, k = window.devicePixelRatio || 1;
    if (this.cw !== w || this.ch !== hh || this.ck !== k) {
      this.cw = w; this.ch = hh; this.ck = k;
      this.canvas.width = Math.round(w * k); this.canvas.height = Math.round(hh * k);
      this.canvas.style.width = w + 'px'; this.canvas.style.height = hh + 'px';
    }
  }

  draw() { if (!this.raf && !this.root.hidden) this.raf = requestAnimationFrame(() => { this.raf = 0; this.paint(); }); }

  theme() {
    const s = getComputedStyle(this.root), v = (n) => s.getPropertyValue(n).trim();
    return (this.colors = { text: v('--text'), text2: v('--text-2'), text3: v('--text-3'), panel: v('--panel'), border: v('--border'), accent: v('--accent'), strong: v('--border-strong'), warn: v('--warn') });
  }

  paint() {
    if (!this.data || this.root.hidden || !this.cw) return;
    const t0 = performance.now(), g = this.canvas.getContext('2d'), T = this.colors || this.theme(), { scrollLeft: sx, scrollTop: sy } = this.scroll, W = this.cw, H = this.ch;
    g.setTransform(this.ck, 0, 0, this.ck, 0, 0);
    g.clearRect(0, 0, W, H);
    const x0 = LABEL + PAD - sx, first = Math.max(0, Math.floor((LABEL - x0) / CELL)), end = Math.ceil((W - x0) / CELL);
    const rows = this.data.chains;
    const from = Math.max(0, Math.floor(sy / ROW)), to = Math.min(rows.length, Math.ceil((sy + H) / ROW));
    for (let c = from; c < to; c++) {
      const ch = rows[c], y = c * ROW - sy, n = Math.min(ch.letters.length, end);
      const dimmed = this.drawn && ch.residue.some((r) => r >= 0) && !this.drawn[ch.residue.find((r) => r >= 0)];
      ch.hiddenIn3D = dimmed;
      const colour = (i) => { const r = ch.residue[i]; return (r >= 0 && this.colours?.[r]) || T.text3; };
      g.save();
      g.beginPath(); g.rect(LABEL, y, W - LABEL, ROW); g.clip();
      g.globalAlpha = dimmed ? 0.45 : 1;
      // Numbers.
      g.font = `10px ${FONT}`; g.fillStyle = T.text3; g.textAlign = 'center'; g.textBaseline = 'alphabetic';
      for (let k = Math.max(0, lowerBound(ch.ticks, first - 4)); k < ch.ticks.length && ch.ticks[k] < n + 4; k++) g.fillText(ch.seq[ch.ticks[k]], x0 + (ch.ticks[k] + 0.5) * CELL, y + RULER_Y);
      // Secondary structure: the run that reaches into view, then on.
      for (let k = Math.max(0, lowerBound(ch.runs, first + 1) - 1); k < ch.runs.length && ch.runs[k] < n; k++) {
        const a = ch.runs[k], b = ch.runs[k + 1] ?? ch.letters.length;
        this.paintRun(g, shape(ch.ss[a]), a, b, Math.max(a, first - 1), Math.min(b, n + 1), x0, y + SS_Y, colour);
      }
      // Letters.
      const marks = this.marked?.[c] || [];
      g.font = `600 12px ${FONT}`;
      for (let i = first; i < n; i++) {
        const x = x0 + i * CELL, group = ch.group[i], state = group >= 0 ? this.sel?.get(group) : 0, letter = ch.letters[i];
        const m = marks.length ? marks[lowerBound(marks, i + 1) - 1] : undefined, inHit = m !== undefined && i < m + this.hitLength;
        if (state === 1) { g.fillStyle = T.accent; g.fillRect(x, y + LETTER_Y, CELL, LETTER_H); } else if (group >= 0) {
          g.globalAlpha = dimmed ? 0.12 : 0.3; g.fillStyle = colour(i); g.fillRect(x, y + LETTER_Y, CELL, LETTER_H); g.globalAlpha = dimmed ? 0.45 : 1;
        }
        if (state === 0.5) { g.fillStyle = T.accent; g.fillRect(x, y + LETTER_Y + LETTER_H - 3, CELL, 3); }
        if (inHit) { g.strokeStyle = T.warn; g.lineWidth = 1.5; g.beginPath(); g.moveTo(x, y + LETTER_Y - 0.5); g.lineTo(x + CELL, y + LETTER_Y - 0.5); g.moveTo(x, y + LETTER_Y + LETTER_H + 0.5); g.lineTo(x + CELL, y + LETTER_Y + LETTER_H + 0.5); g.stroke(); }
        g.fillStyle = state === 1 ? '#ffffff' : group < 0 ? T.text3 : T.text;
        if (group < 0) g.globalAlpha = 0.6;
        g.fillText(letter, x + CELL / 2, y + LETTER_Y + 12.5);
        if (group < 0) g.globalAlpha = dimmed ? 0.45 : 1;
        if (ch.mod.has(i)) { g.beginPath(); g.arc(x + CELL / 2, y + LETTER_Y + LETTER_H + 3, 1.6, 0, 7); g.fillStyle = T.warn; g.fill(); }
        if (ch.iCode?.[i]) { g.font = `9px ${FONT}`; g.fillStyle = T.text3; g.fillText(ch.iCode[i], x + CELL / 2, y + RULER_Y); g.font = `600 12px ${FONT}`; }
        if (group >= 0 && group === this.hoverGroup) { g.strokeStyle = T.text; g.lineWidth = 1.5; g.strokeRect(x + 0.75, y + LETTER_Y + 0.75, CELL - 1.5, LETTER_H - 1.5); }
        if (this.cursor?.c === c && this.cursor.i === i && document.activeElement === this.scroll) { g.strokeStyle = T.accent; g.lineWidth = 2; g.strokeRect(x - 1, y + LETTER_Y - 2, CELL + 2, LETTER_H + 4); }
      }
      g.restore();
      // Chain name.
      g.globalAlpha = dimmed ? 0.55 : 1;
      g.textAlign = 'left'; g.fillStyle = T.text; g.font = `600 12px ${FONT}`;
      const id = ch.id || '–'; g.fillText(id, PAD, y + 25);
      const w = g.measureText(id).width;
      g.font = `11px ${FONT}`; g.fillStyle = T.text2;
      g.fillText(this.fitText(g, ch.name || KINDS[ch.kind], LABEL - PAD * 2 - w - 5), PAD + w + 6, y + 25);
      g.fillStyle = T.text3; g.fillText(this.fitText(g, `${ch.letters.length.toLocaleString('en-US')}${ch.kind === 'protein' ? ' aa' : ' nt'}${ch.missing && ch.full ? `, ${ch.missing} missing` : ''}`, LABEL - PAD * 2), PAD, y + 39);
      g.globalAlpha = 1;
      if (c) { g.fillStyle = T.border; g.fillRect(0, Math.round(y), W, 1); }
    }
    g.fillStyle = T.border; g.fillRect(LABEL, 0, 1, H);
    this.lastPaintMs = performance.now() - t0;
  }

  /** Shortened in the middle: the ends of "HEMOGLOBIN SUBUNIT ALPHA" and "… BETA" are what tells them apart. */
  fitText(g, text, width) {
    if (g.measureText(text).width <= width) return text;
    const cut = (n) => text.slice(0, Math.ceil(n / 2)).trimEnd() + '…' + text.slice(text.length - Math.floor(n / 2)).trimStart();
    let lo = 0, hi = text.length;
    while (lo < hi) { const m = (lo + hi + 1) >> 1; if (g.measureText(cut(m)).width <= width) lo = m; else hi = m - 1; }
    return lo > 1 ? cut(lo) : '';
  }

  /** One run a..<b of the secondary structure, of which from..<to is on screen. */
  paintRun(g, kind, a, b, from, to, x0, y, colour) {
    if (kind === 'gap') return;
    const X = (i) => x0 + i * CELL;
    if (kind === 'helix') {
      // Slanted bars, one per residue: the ribbon of a helix seen from the side.
      for (let i = from; i < to; i++) { g.fillStyle = colour(i); g.beginPath(); g.moveTo(X(i) + 1, y + 5); g.lineTo(X(i) + 5, y + 5); g.lineTo(X(i + 1) + 1, y - 5); g.lineTo(X(i + 1) - 3, y - 5); g.closePath(); g.fill(); }
      return;
    }
    if (kind === 'strand') {
      const tip = X(b), base = Math.max(X(a), tip - 1.6 * CELL);   // arrowhead at the C-terminal end
      for (let i = from; i < to; i++) { const l = X(i), r = Math.min(X(i + 1), base); if (r > l) { g.fillStyle = colour(i); g.fillRect(l, y - 2.5, r - l + 0.3, 5); } }
      if (to > b - 2) { g.fillStyle = colour(b - 1); g.beginPath(); g.moveTo(base, y - 5.5); g.lineTo(tip, y); g.lineTo(base, y + 5.5); g.closePath(); g.fill(); }
      return;
    }
    for (let i = from; i < to; i++) { g.fillStyle = colour(i); g.fillRect(X(i), y - 0.75, CELL + 0.3, 1.5); }
  }

  // ---------- pointer and keys ----------
  /** Cell under a pointer event: {c, i}, {c, label: true}, or null. `clamp`: the nearest cell while dragging. */
  cellAt(e, clamp = false) {
    if (!this.data) return null;
    const r = this.scroll.getBoundingClientRect(), x = e.clientX - r.left, y = e.clientY - r.top + this.scroll.scrollTop;
    let c = Math.floor(y / ROW);
    if (clamp) c = Math.max(0, Math.min(this.data.chains.length - 1, c));
    if (c < 0 || c >= this.data.chains.length || (!clamp && (x > this.cw || e.clientY - r.top > this.ch))) return null;
    if (x < LABEL && !clamp) return { c, label: true };
    const n = this.data.chains[c].letters.length, i = Math.floor((Math.max(x, LABEL) - LABEL - PAD + this.scroll.scrollLeft) / CELL);
    if (clamp) return { c, i: Math.max(0, Math.min(n - 1, i)) };
    return i >= 0 && i < n ? { c, i } : null;
  }

  reveal({ c, i }) {
    const s = this.scroll, x = LABEL + PAD + i * CELL, y = c * ROW, room = CELL * 6;
    if (x - s.scrollLeft < LABEL + room) s.scrollLeft = x - LABEL - room; else if (x - s.scrollLeft > this.cw - room) s.scrollLeft = x - this.cw + room;
    if (y < s.scrollTop) s.scrollTop = y; else if (y + ROW > s.scrollTop + this.ch) s.scrollTop = y + ROW - this.ch;
  }

  describe({ c, i }) {
    const ch = this.data.chains[c], name = ch.names[i], num = ch.seq[i] == null ? '' : ` ${ch.seq[i]}${ch.iCode?.[i] ?? ''}`, where = ch.id ? ` · ${ch.id}` : '';
    if (!name) return { title: num ? `${num.trim()}${where}` : `Gap${where}`, sub: 'number skipped in the file' };
    const bits = [];
    if (ch.mod.has(i)) bits.push(ch.letters[i] === 'X' ? 'non-standard residue' : `modified ${ch.letters[i]}`);
    if (ch.group[i] < 0) bits.push('not in the structure (unresolved)');
    else if (SS_NAMES[ch.ss[i]]) bits.push(SS_NAMES[ch.ss[i]]);
    if (ch.hiddenIn3D) bits.push('chain not shown in 3D');
    return { title: `${name}${num}${where}`, sub: bits.join(', ') };
  }

  say(cell) { const t = this.describe(cell), g = this.data.chains[cell.c].group[cell.i]; this.live.textContent = `${t.title}${t.sub ? ', ' + t.sub : ''}${this.sel?.get(g) === 1 ? ', selected' : ''}`; }

  showTip(e, cell) {
    if (!cell || cell.label) {
      const ch = cell && this.data.chains[cell.c];
      this.tip.hidden = !ch;
      if (ch) this.setTip(e, `Chain ${ch.id || '–'}`, [ch.name || KINDS[ch.kind], ch.missing && ch.full ? `${ch.missing} of ${count(ch.letters.length, 'residue')} not in the structure` : count(ch.letters.length - (ch.full ? 0 : ch.missing), 'residue'), ch.hiddenIn3D ? 'not shown in 3D: outside the assembly' : ''].filter(Boolean).join(' · '));
      return;
    }
    const t = this.describe(cell); this.setTip(e, t.title, t.sub);
  }

  setTip(e, title, sub) {
    clear(this.tip).append(h('b', {}, title), sub ? h('span.dim', {}, ' ' + sub) : '');
    this.tip.hidden = false;
    this.tip.style.left = Math.min(e.clientX + 12, window.innerWidth - this.tip.offsetWidth - 8) + 'px';
    this.tip.style.top = e.clientY + 18 + 'px';
  }

  wire() {
    const s = this.scroll, app = this.app;
    let drag = null, raf = 0;
    const apply = () => {
      raf = 0;
      if (!drag) return;
      const atoms = this.atomsOf(this.range(drag.from, drag.to));
      if (drag.mode === 'set') { this.select(atoms); return; }
      const out = new Set(drag.base);
      for (const i of atoms) if (drag.mode === 'add') out.add(i); else out.delete(i);
      this.select(out);
    };
    s.addEventListener('pointerdown', (e) => {
      if (e.button !== 0) return;
      const cell = this.cellAt(e);
      if (!cell) { const r = s.getBoundingClientRect(); if (e.clientX - r.left < this.cw && e.clientY - r.top < this.ch && !e.ctrlKey && !e.shiftKey) this.select([]); return; }
      e.preventDefault(); s.focus({ preventScroll: true });
      const last = (c) => this.data.chains[c].letters.length - 1;
      const from = cell.label ? { c: cell.c, i: 0 } : cell, to = cell.label ? { c: cell.c, i: last(cell.c) } : cell;
      const start = e.shiftKey && this.anchor ? this.anchor : from, g = this.data.chains[cell.c].group[from.i];
      const on = e.ctrlKey && (cell.label ? this.range(from, to).every((k) => this.sel.get(k) === 1) : this.sel.get(g) === 1);
      drag = { from: start, to, mode: e.ctrlKey ? (on ? 'remove' : 'add') : 'set', base: [...app.active.selection], x: e.clientX, y: e.clientY, label: cell.label, moved: false };
      if (!e.shiftKey) this.anchor = from;
      this.cursor = from;
      s.setPointerCapture(e.pointerId);
      apply(); this.say(from); this.draw();
    });
    s.addEventListener('pointermove', (e) => {
      if (!drag) {
        const cell = this.cellAt(e);
        this.showTip(e, cell);
        const g = cell && !cell.label ? this.data.chains[cell.c].group[cell.i] : -1;
        if (g !== this.hoverGroup) this.hover3D(g);
        return;
      }
      if (!drag.moved && Math.hypot(e.clientX - drag.x, e.clientY - drag.y) < 4) return;
      drag.moved = true; this.tip.hidden = true;
      // Dragging past an edge scrolls.
      const r = s.getBoundingClientRect(), x = e.clientX - r.left, y = e.clientY - r.top;
      if (x > this.cw - 12) s.scrollLeft += CELL * 2; else if (x < LABEL + 6 && !drag.label) s.scrollLeft -= CELL * 2;
      if (y > this.ch - 4) s.scrollTop += 12; else if (y < 4) s.scrollTop -= 12;
      const to = this.cellAt(e, true);
      if (drag.label) to.i = this.data.chains[to.c].letters.length - 1;
      if (to.c === drag.to.c && to.i === drag.to.i) return;
      drag.to = to; this.cursor = to;
      if (!raf) raf = requestAnimationFrame(apply);
    });
    const end = () => { if (drag && raf) { cancelAnimationFrame(raf); apply(); } drag = null; };
    s.addEventListener('pointerup', end); s.addEventListener('pointercancel', end);
    s.addEventListener('pointerleave', () => { this.tip.hidden = true; if (this.hoverGroup >= 0 && !drag) this.hover3D(-1); });
    s.addEventListener('dblclick', (e) => { const cell = this.cellAt(e); if (cell && !cell.label) this.focus(this.data.chains[cell.c].group[cell.i]); });
    s.addEventListener('scroll', () => { this.tip.hidden = true; this.draw(); });
    s.addEventListener('wheel', (e) => {
      // One row, or Shift: the wheel runs along the sequence.
      if (!e.deltaX && (e.shiftKey || this.height <= this.ch + 1)) { s.scrollLeft += e.deltaY; e.preventDefault(); }
    }, { passive: false });
    s.addEventListener('focus', () => this.draw()); s.addEventListener('blur', () => this.draw());
    s.addEventListener('keydown', (e) => this.key(e));
    let typing = 0;
    this.search.addEventListener('input', () => { clearTimeout(typing); typing = setTimeout(() => this.find(this.search.value, { select: false }), 120); });
    this.search.addEventListener('keydown', (e) => {
      if (e.key === 'Enter') { e.preventDefault(); clearTimeout(typing); if (this.hit < 0) this.find(this.search.value); else this.step(e.shiftKey ? -1 : 1); } else if (e.key === 'Escape') { e.preventDefault(); this.search.value = ''; this.find(''); s.focus(); }
      e.stopPropagation();
    });
    // Height.
    this.grip.addEventListener('pointerdown', (e) => {
      this.grip.setPointerCapture(e.pointerId);
      const y0 = e.clientY, h0 = s.offsetHeight;
      const move = (ev) => { app.settings.sequenceHeight = Math.round(Math.max(ROW + 6, Math.min(window.innerHeight * 0.5, h0 + ev.clientY - y0))); this.resize(); this.paint(); };
      const up = () => { this.grip.removeEventListener('pointermove', move); this.grip.removeEventListener('pointerup', up); app.saveSettingsSoon?.(); };
      this.grip.addEventListener('pointermove', move); this.grip.addEventListener('pointerup', up);
    });
    this.grip.addEventListener('dblclick', () => { app.settings.sequenceHeight = 0; app.saveSettingsSoon?.(); this.resize(); this.draw(); });
    new ResizeObserver(() => { if (!this.root.hidden && this.data) { this.resize(); this.draw(); } }).observe(this.root);

    // The rest of the app.
    let t = 0;
    const soon = () => { clearTimeout(t); t = setTimeout(() => this.refresh(), 60); };
    app.on('doc', soon); app.on('molecule', soon);
    app.on('selection', () => {
      if (this.root.hidden || !this.data) return;
      this.mirror(); this.draw();
      // A selection made elsewhere scrolls into view when none of it is.
      if (this.own || !this.sel.size) return;
      const cells = [...this.sel.keys()].map((g) => this.at.get(g)).filter(Boolean);
      if (cells.length && !cells.some((p) => this.onScreen(p))) this.reveal(cells.reduce((a, b) => (b.c < a.c || (b.c === a.c && b.i < a.i) ? b : a)));
    });
    app.on('options', () => { if (!this.root.hidden) { this.recolour(); this.draw(); } });
    app.on('ui-theme', () => { this.colors = null; this.draw(); });
    // The cartoon's data comes with its own request.
    const setData = this.vp.cartoon.setData.bind(this.vp.cartoon);
    this.vp.cartoon.setData = (d) => { setData(d); if (!this.root.hidden) { this.recolour(); this.mirror(); this.draw(); } };
    const updateHover = app.updateHover.bind(app);
    app.updateHover = (x, y) => {
      updateHover(x, y);
      if (this.root.hidden) return;
      const hv = this.vp.hover, g = hv?.kind === 'atom' ? this.rf.tag(hv.index)?.group ?? -1 : -1;
      if (g !== this.hoverGroup) { this.hoverGroup = g; this.draw(); }
    };
    $('#viewport').addEventListener('pointerleave', () => { if (this.hoverGroup >= 0) { this.hoverGroup = -1; this.draw(); } });
  }

  onScreen({ c, i }) {
    const x = LABEL + PAD + i * CELL - this.scroll.scrollLeft, y = c * ROW - this.scroll.scrollTop;
    return x >= LABEL && x < this.cw - CELL && y > -ROW / 2 && y < this.ch - ROW / 2;
  }

  key(e) {
    if (!this.data || e.altKey) return;
    const chains = this.data.chains, cur = this.cursor || { c: 0, i: 0 }, len = (c) => chains[c].letters.length;
    let to = null;
    const page = Math.max(1, Math.floor((this.cw - LABEL) / CELL) - 4);
    switch (e.key) {
      case 'ArrowLeft': to = { c: cur.c, i: cur.i - (e.ctrlKey ? 10 : 1) }; break;
      case 'ArrowRight': to = { c: cur.c, i: this.cursor ? cur.i + (e.ctrlKey ? 10 : 1) : 0 }; break;
      case 'ArrowUp': to = { c: cur.c - 1, i: cur.i }; break;
      case 'ArrowDown': to = { c: cur.c + 1, i: cur.i }; break;
      case 'PageUp': to = { c: cur.c, i: cur.i - page }; break;
      case 'PageDown': to = { c: cur.c, i: cur.i + page }; break;
      case 'Home': to = { c: e.ctrlKey ? 0 : cur.c, i: 0 }; break;
      case 'End': to = { c: e.ctrlKey ? chains.length - 1 : cur.c, i: Infinity }; break;
      case ' ': this.pickGroups([chains[cur.c].group[cur.i]].filter((g) => g >= 0), true); this.anchor = cur; this.say(cur); break;
      case 'Enter': this.focus(chains[cur.c].group[cur.i]); break;
      case 'Escape': if (this.rf.active()) this.rf.clear(); else if (this.app.active?.selection.size) this.select([]); else $('#viewport canvas')?.focus(); break;
      case 'a': case 'A': if (!e.ctrlKey || e.shiftKey) return; this.select(this.atomsOf(this.range({ c: cur.c, i: 0 }, { c: cur.c, i: len(cur.c) - 1 }))); break;
      case 'c': case 'C': if (!e.ctrlKey || e.shiftKey) return; this.copy(); break;
      case 'f': case 'F': if (!e.ctrlKey || e.shiftKey) return; this.search.focus(); this.search.select(); break;
      default: return;
    }
    e.preventDefault(); e.stopPropagation();
    if (!to) { this.draw(); return; }
    to.c = Math.max(0, Math.min(chains.length - 1, to.c)); to.i = Math.max(0, Math.min(len(to.c) - 1, to.i));
    this.cursor = to;
    if (e.shiftKey) { this.anchor ||= cur; this.select(this.atomsOf(this.range(this.anchor, to))); } else {
      this.anchor = to;
      this.hover3D(chains[to.c].group[to.i]);
    }
    this.reveal(to); this.say(to); this.draw();
  }
}

export function installSequenceViewer(app) {
  const sv = new SequenceViewer(app);
  app.sequenceViewer = sv;
  if (sv.wanted) sv.refresh();
  const prev = app.consoleIntercept;
  app.consoleIntercept = async (line, print) => {
    const words = line.trim().split(/\s+/);
    if (!/^seq(uence)?$/i.test(words[0] || '') || line.includes(';')) return prev ? prev(line, print) : false;
    const what = (words[1] || (sv.wanted && !sv.root.hidden ? 'hide' : 'show')).toLowerCase(), rest = words.slice(2);
    if (what === 'hide' || what === 'off') { await sv.show(false); print('sequence hidden', 'success'); return true; }
    if (!['show', 'on', 'fasta', 'find'].includes(what) || (what === 'find' && !rest.length)) { print('usage: sequence [show|hide|fasta [chain]|find <motif>] (X in a motif stands for any residue)', 'error'); return true; }
    const d = app.active;
    let data = null;
    try { data = d ? await sv.load(d) : null; } catch (e) { print(e.message, 'error'); return true; }
    if (!data?.chains.length) { print('this structure has no protein or nucleic acid chains', 'error'); return true; }
    if (what === 'fasta') {
      const chains = rest[0] ? data.chains.filter((c) => c.id.toUpperCase() === rest[0].toUpperCase()) : data.chains;
      if (!chains.length) { print(`no chain ${rest[0]} (there is ${data.chains.map((c) => c.id).join(', ')})`, 'error'); return true; }
      const source = data.entry || (d.summary?.fileName || d.summary?.title || 'structure').replace(/\.[^.]+$/, '');
      print(fasta(data, source, { chains }).trimEnd(), 'success');
      return true;
    }
    await sv.show(true);
    if (what === 'find') {
      const motif = rest.join('');
      sv.search.value = motif;
      const n = sv.find(motif);
      const at = sv.hits.slice(0, 20).map(({ c, i }) => { const ch = data.chains[c]; return `${ch.id ? ch.id + ':' : ''}${ch.seq[i] ?? '?'}${ch.iCode?.[i] ?? ''} ${ch.letters.slice(i, i + sv.hitLength)}`; });
      print(n ? `${sv.hitCount()}: ${at.join(', ')}${n > at.length ? ', …' : ''}` : `no match for ${motif}`, n ? 'success' : 'error');
    } else print(data.chains.map((c) => `chain ${c.id || '–'}: ${count(c.letters.length, 'residue')}${c.name ? `, ${c.name}` : ''}`).join('\n'), 'success');
    return true;
  };
}

/** View ▸ Sequence and the palette. */
export function toggleSequence(app) { const sv = app.sequenceViewer; return sv.show(!(sv.wanted && !sv.root.hidden)); }

/** Smoke check (VIBEVIEW_SMOKE_SEQUENCE), steps separated by ";": show, find:<motif>, drag:<chain>:<a>-<b>, hover:<chain>:<n>,
 *  focus:<chain>:<n>, keys, 3d:<spec> (a selection made in 3D), scroll:<cells>, fasta, big:<residues>. */
export async function smokeSequence(app, spec, log) {
  const sv = app.sequenceViewer, wait = (ms) => new Promise((r) => setTimeout(r, ms));
  for (let k = 0; k < 80 && !app.viewport.residueFocus.groups(); k++) await wait(100);
  await sv.show(true); await wait(200);
  if (!sv.data) { log('sequence: no chains'); return { ok: false }; }
  for (const c of sv.data.chains.slice(0, 6)) log(`sequence: chain ${c.id} ${c.kind} "${c.name || ''}" ${c.letters.length} residues, ${c.missing} without atoms, ${c.modified.length} modified: ${c.letters.slice(0, 60)}`);
  log(`sequence: ${sv.data.chains.length} chains, ${sv.data.ligands.length} ligands, ${sv.data.waters.reduce((n, w) => n + w.count, 0)} waters`);
  let ok = true;
  const cellOf = (chain, num) => { const c = sv.data.chains.findIndex((x) => x.id === chain), i = c < 0 ? -1 : sv.data.chains[c].seq.indexOf(Number(num)); return i < 0 ? null : { c, i }; };
  const point = ({ c, i }) => { sv.reveal({ c, i }); const r = sv.scroll.getBoundingClientRect(); return { clientX: r.left + LABEL + PAD + (i + 0.5) * CELL - sv.scroll.scrollLeft, clientY: r.top + c * ROW + LETTER_Y + 6 - sv.scroll.scrollTop }; };
  const fire = (type, p, o = {}) => sv.scroll.dispatchEvent(new PointerEvent(type, { ...p, button: 0, pointerId: 1, bubbles: true, ...o }));
  const capture = sv.scroll.setPointerCapture; sv.scroll.setPointerCapture = () => {};   // made-up pointers cannot be captured
  for (const step of spec.split(';').map((s) => s.trim()).filter(Boolean)) {
    const [what, ...a] = step.split(':');
    if (what === 'find') { const n = sv.find(a[0]); sv.search.value = a[0]; ok = n > 0 && ok; log(`sequence: find ${a[0]}: ${sv.found.textContent}, ${app.active.selection.size} atoms selected`); } else if (what === 'drag') {
      const [x, y] = a[1].split('-').map((n) => cellOf(a[0], n));
      fire('pointerdown', point(x)); fire('pointermove', point(y)); await wait(60); fire('pointerup', point(y)); await wait(60);
      log(`sequence: dragged ${a.join(':')}: ${sv.info.textContent}, ${app.active.selection.size} atoms`); ok = app.active.selection.size > 0 && ok;
    } else if (what === 'hover' || what === 'focus') {
      const cell = cellOf(a[0], a[1]); fire('pointermove', point(cell)); await wait(60);
      log(`sequence: hover "${sv.tip.textContent}", 3D hover atom ${app.viewport.hover?.index}`); ok = !!app.viewport.hover && ok;
      if (what === 'focus') { sv.scroll.dispatchEvent(new MouseEvent('dblclick', point(cell))); await wait(700); log(`sequence: focus ${app.viewport.residueFocus.state?.tag.label}`); ok = app.viewport.residueFocus.active() && ok; }
    } else if (what === '3d') {
      app.setSelection(app.viewport.residueFocus.residueAtoms(Number(a[0]) - 1)); await wait(60);
      log(`sequence: selected in 3D → ${[...sv.sel.keys()].map((g) => { const p = sv.at.get(g); return p ? `${sv.describe(p).title}${sv.onScreen(p) ? '' : ' (off screen)'}` : `group ${g}`; }).join(', ')}`); ok = sv.sel.size === 1 && ok;
    } else if (what === 'keys') {
      const key = (k, o = {}) => sv.scroll.dispatchEvent(new KeyboardEvent('keydown', { key: k, bubbles: true, cancelable: true, ...o }));
      sv.cursor = sv.anchor = null; sv.select([]); sv.scroll.focus();
      key('ArrowRight'); key('ArrowRight'); for (let k = 0; k < 4; k++) key('ArrowRight', { shiftKey: true }); await wait(60);
      log(`sequence: keys: ${sv.info.textContent}; "${sv.live.textContent}"`); ok = sv.info.textContent.startsWith('5 ') && ok;
      key('End'); log(`sequence: End → "${sv.live.textContent}"`);
    } else if (what === 'scroll') { sv.scroll.scrollLeft = Number(a[0]) * CELL; await wait(80); log(`sequence: painted in ${sv.lastPaintMs.toFixed(1)} ms`); } else if (what === 'fasta') log(fasta(sv.data, sv.source()).split('\n').slice(0, 4).join(' / ')); else if (what === 'big') {
      // Many long chains, made up: only the drawing is tested.
      const n = Number(a[0]), per = 2000, chains = [];
      for (let k = 0; k < n; k += per) chains.push({ id: `C${chains.length}`, kind: 'protein', name: null, full: false, letters: 'ACDEFGHIKLMNPQRSTVWY'.repeat(per / 20), names: Array(per).fill('ALA'), seq: Array.from({ length: per }, (_, i) => i + 1), iCode: null, group: Array(per).fill(0), residue: Array(per).fill(-1), ss: 'HHHHHHHHLLEEEEELLLLL'.repeat(per / 20), modified: [] });
      const t0 = performance.now(); sv.data = { ...sv.data, chains }; sv.prepare(); const t1 = performance.now(); const hits = sv.find('NP', { select: false }); const t2 = performance.now(); sv.resize();
      sv.scroll.scrollLeft = 900 * CELL; sv.scroll.scrollTop = 4 * ROW; await wait(100);
      log(`sequence: ${n} residues: prepared in ${(t1 - t0).toFixed(1)} ms, ${hits} matches in ${(t2 - t1).toFixed(1)} ms, painted in ${sv.lastPaintMs.toFixed(1)} ms`); ok = sv.lastPaintMs < 16 && ok;
    }
    await wait(80);
  }
  sv.scroll.setPointerCapture = capture;
  return { ok };
}
