// Ramachandran plot (View ▸ Ramachandran Plot…, Inspector ▸ Biomolecule, console `ramachandran`): φ and ψ of every residue over the
// regions where the atoms of a dipeptide don't collide. A window beside the 3D view: a point shows its residue there. Engine
// protein.ramachandran (Methods+Ramachandran.swift) finds the residues and computes the regions; the angles are measured here from the
// positions on screen, so they follow a trajectory.
import { h, $, clear } from './dom.js';
import { request } from './api.js';
import { cssColour } from './colour-palette.js';
import { chartExportButton } from './chart-export.js';

const KINDS = { general: 'General', glycine: 'Glycine', proline: 'Proline', preProline: 'Before proline' };
const LEVELS = ['outside', 'outer region', 'inner region'];

/** Torsion a–b–c–d in degrees, IUPAC sign (clockwise looking along b→c is positive). */
export function torsion(a, b, c, d) {
  const u = [b.x - a.x, b.y - a.y, b.z - a.z], v = [c.x - b.x, c.y - b.y, c.z - b.z], w = [d.x - c.x, d.y - c.y, d.z - c.z];
  const cross = (p, q) => [p[1] * q[2] - p[2] * q[1], p[2] * q[0] - p[0] * q[2], p[0] * q[1] - p[1] * q[0]], dot = (p, q) => p[0] * q[0] + p[1] * q[1] + p[2] * q[2];
  const m = cross(u, v), n = cross(v, w);
  return Math.atan2(dot(cross(m, n), v) / Math.hypot(...v), dot(m, n)) * 180 / Math.PI;
}

const label = (r) => `${r.name} ${r.seq}${r.iCode}${r.chain ? ' ' + r.chain : ''}`;

class Plot {
  constructor(canvas, pick, hover) {
    this.canvas = canvas; this.data = null; this.kind = 'general'; this.at = null; this.pick = pick; this.hover = hover;
    this.ro = new ResizeObserver(() => this.draw()); this.ro.observe(canvas);
    this.mo = new MutationObserver(() => this.draw()); this.mo.observe(document.documentElement, { attributes: true, attributeFilter: ['data-ui-theme', 'data-palette'] });
    canvas.addEventListener('mousemove', (e) => this.point(this.near(e.offsetX, e.offsetY)));
    canvas.addEventListener('mouseleave', () => this.point(null));
    canvas.addEventListener('click', () => { if (this.at) this.pick(this.at); });
  }
  dispose() { this.ro.disconnect(); this.mo.disconnect(); }
  shown() { return this.data.residues.filter((r) => r.kind === this.kind); }
  point(r) { if (r === this.at) return; this.at = r; this.hover(r); this.draw(); }
  box(w, hgt) { const s = Math.max(60, Math.min(w - 62, hgt - 56)); return { x: 50 + Math.max(0, (w - 62 - s) / 2), y: 10, s }; }
  place(r, b) { return [b.x + (r.phi + 180) / 360 * b.s, b.y + (180 - r.psi) / 360 * b.s]; }
  near(x, y) {
    if (!this.data) return null;
    const b = this.box(this.canvas.clientWidth, this.canvas.clientHeight); let best = null, d = 100;
    for (const r of this.shown()) { const [px, py] = this.place(r, b), q = (px - x) ** 2 + (py - y) ** 2; if (q < d) { d = q; best = r; } }
    return best;
  }
  draw() {
    const w = this.canvas.clientWidth, hgt = this.canvas.clientHeight, k = window.devicePixelRatio || 1;
    if (!w || !hgt) return;
    this.canvas.width = Math.round(w * k); this.canvas.height = Math.round(hgt * k);
    const ctx = this.canvas.getContext('2d'); ctx.scale(k, k); ctx.clearRect(0, 0, w, hgt);
    if (this.data) this.paintOn(ctx, w, hgt, this.at);
  }
  /** Also draws the exported picture (chart-export.js). */
  paintOn(ctx, w, hgt, at = null) {
    const b = this.box(w, hgt), cell = b.s / 72, rows = this.data.regions[this.kind];
    const accent = cssColour('--accent') || '#2563d9', warn = cssColour('--warn') || '#b26a00', text = cssColour('--text') || '#1c1d21', dim = cssColour('--border-strong') || '#b9bec7';
    // Regions, as runs of cells: the outer one light, the inner one darker.
    ctx.save(); ctx.fillStyle = accent;
    for (const [level, alpha] of [['1', 0.13], ['2', 0.3]]) {
      ctx.globalAlpha = alpha; ctx.beginPath();
      rows.forEach((row, y) => { for (let x = 0; x < 72; x++) { if (row[x] !== level) continue; let n = 1; while (row[x + n] === level) n++; ctx.rect(b.x + x * cell, b.y + (71 - y) * cell, n * cell, cell); x += n - 1; } });
      ctx.fill();
    }
    ctx.restore();
    ctx.strokeStyle = dim; ctx.lineWidth = 1; ctx.fillStyle = text; ctx.font = '11px Segoe UI, sans-serif';
    ctx.beginPath(); ctx.moveTo(b.x + b.s / 2, b.y); ctx.lineTo(b.x + b.s / 2, b.y + b.s); ctx.moveTo(b.x, b.y + b.s / 2); ctx.lineTo(b.x + b.s, b.y + b.s / 2); ctx.stroke();
    ctx.strokeRect(b.x, b.y, b.s, b.s);
    for (const v of [-180, -90, 0, 90, 180]) {
      ctx.textAlign = 'center'; ctx.textBaseline = 'top'; ctx.fillText(String(v).replace('-', '−'), b.x + (v + 180) / 360 * b.s, b.y + b.s + 5);
      ctx.textAlign = 'right'; ctx.textBaseline = 'middle'; ctx.fillText(String(v).replace('-', '−'), b.x - 6, b.y + (180 - v) / 360 * b.s);
    }
    ctx.textAlign = 'center'; ctx.textBaseline = 'top'; ctx.fillText('φ (°)', b.x + b.s / 2, b.y + b.s + 22);
    ctx.save(); ctx.translate(b.x - 42, b.y + b.s / 2); ctx.rotate(-Math.PI / 2); ctx.textBaseline = 'middle'; ctx.fillText('ψ (°)', 0, 0); ctx.restore();
    // Points: a filled dot inside the regions, a larger square outside, so that colour is not the only sign.
    for (const r of this.shown()) {
      const [x, y] = this.place(r, b);
      ctx.beginPath(); ctx.fillStyle = r.level ? text : warn;
      if (r.level) ctx.arc(x, y, 2.6, 0, 2 * Math.PI); else ctx.rect(x - 3.5, y - 3.5, 7, 7);
      ctx.fill();
    }
    if (at) {
      const [x, y] = this.place(at, b), t = `${label(at)}  φ ${at.phi.toFixed(0)}°, ψ ${at.psi.toFixed(0)}°`.replace(/-/g, '−');
      ctx.beginPath(); ctx.arc(x, y, 7, 0, 2 * Math.PI); ctx.strokeStyle = accent; ctx.lineWidth = 2; ctx.stroke();
      const tw = ctx.measureText(t).width, tx = Math.min(Math.max(x + 12, b.x + 4), b.x + b.s - tw - 10), ty = y > b.y + 26 ? y - 20 : y + 20;
      ctx.fillStyle = cssColour('--panel') || '#fff'; ctx.fillRect(tx - 4, ty - 9, tw + 8, 18); ctx.fillStyle = text; ctx.textAlign = 'left'; ctx.textBaseline = 'middle'; ctx.fillText(t, tx, ty);
    }
  }
}

export const ramachandranCSV = (data) => ['Chain,Number,Residue,Class,Phi (°),Psi (°),Region',
  ...data.residues.map((r) => `"${r.chain}",${r.seq}${r.iCode},${r.name},${KINDS[r.kind]},${r.phi.toFixed(1)},${r.psi.toFixed(1)},${LEVELS[r.level]}`)].join('\r\n') + '\r\n';

/** Angles and levels at the positions on screen. */
export function measure(data, P) {
  const cell = (a) => Math.max(0, Math.min(71, Math.floor((a + 180) / data.step)));
  for (const r of data.residues) {
    const [a, b, c, d, e] = r.atoms.map((i) => P[i]), s = r.mirrored ? -1 : 1;
    r.phi = torsion(a, b, c, d); r.psi = torsion(b, c, d, e);
    r.level = Number(data.regions[r.kind][cell(s * r.psi)][cell(s * r.phi)]);
  }
}

let win = null;

export async function openRamachandran(app) {
  if (win) { const w = win; w.root.focus(); await w.load(); return w; }
  const vp = app.viewport, canvas = h('canvas');
  let doc = null, ticket = 0, version = -1;
  const focus = (r) => { if (doc === app.active) app.focusResidue?.(r.atoms[2]); };
  const plot = new Plot(canvas, focus, (r) => vp.setHover(r && doc === app.active ? { kind: 'atom', index: r.atoms[2], atoms: vp.residueFocus.residueAtoms(r.atoms[2]) } : null));
  const kind = h('select', { 'aria-label': 'Residues', onchange: () => { plot.kind = kind.value; plot.point(null); plot.draw(); } });
  const note = h('div.lg-note'), live = h('span.sq-live', { role: 'status' }), empty = h('div.lg-empty', { hidden: true });
  const holder = h('div.rm-plot', { tabindex: '0', role: 'img', 'aria-label': 'Ramachandran plot. Arrow keys go through the residues, Enter shows one in 3D.', onkeydown: (e) => {
    if (!plot.data) return;
    const list = plot.shown(), i = list.indexOf(plot.at), step = { ArrowRight: 1, ArrowDown: 1, ArrowLeft: -1, ArrowUp: -1 }[e.key];
    if (step && list.length) { e.preventDefault(); plot.point(list[(Math.max(i, step < 0 ? 0 : -1) + step + list.length) % list.length]); live.textContent = label(plot.at); }
    else if (e.key === 'Enter' && plot.at) { e.preventDefault(); focus(plot.at); }
  } }, canvas);
  const root = h('div.lg-window', { role: 'dialog', 'aria-label': 'Ramachandran plot', tabindex: '-1' },
    h('div.lg-head', {}, h('b', {}, 'Ramachandran Plot'), kind, h('span.grow'), h('button.icon-btn', { title: 'Close (Esc)', 'aria-label': 'Close', innerHTML: '&#x2715;', onclick: () => close() })),
    holder, live, empty, note, h('div.lg-foot', {}, h('span.grow'), chartExportButton(plot, { name: () => `${String(doc?.name || 'structure').replace(/\.[^.]+$/, '')}-ramachandran`, csv: () => ramachandranCSV(plot.data), title: 'Save the plot as a picture (PNG, SVG) or the angles of all residues (CSV)' })));
  const show = () => {
    const n = plot.data ? plot.data.residues.length : 0, out = n ? plot.data.residues.filter((r) => !r.level).length : 0;
    note.textContent = n ? `${n} residues, ${out} outside the regions. The regions are approximate: where the atoms of a dipeptide touch (contact limits of Ramachandran and Sasisekharan, 1968), not a validation score.` : '';
    plot.draw();
  };
  async function load() {
    const d = app.active, my = ++ticket;
    if (!d) { close(); return; }
    let data = null, problem = '';
    try { data = await request('protein.ramachandran', { docId: d.docId }); } catch (e) { problem = e.message; }
    if (my !== ticket || !win) return;
    doc = d; plot.at = null; version = -1;
    plot.data = data?.residues.length ? data : null;
    empty.textContent = problem || 'This structure has no protein chain of three or more residues.';
    empty.hidden = !!plot.data; holder.hidden = !plot.data;
    const has = Object.keys(KINDS).filter((k) => plot.data?.residues.some((r) => r.kind === k));
    if (!has.includes(plot.kind)) plot.kind = has[0] || 'general';
    clear(kind).append(...has.map((k) => h('option', { value: k, selected: k === plot.kind }, `${KINDS[k]} (${plot.data.residues.filter((r) => r.kind === k).length})`)));
    follow(); show();
  }
  const follow = () => {
    if (!plot.data || doc !== app.active || version === vp.positionsVersion || vp.positions.length !== doc.molecule.atoms.length) return;
    version = vp.positionsVersion; measure(plot.data, vp.positions); show();
  };
  let t = 0;
  const changed = () => { clearTimeout(t); t = setTimeout(load, 120); };
  const offs = [...['molecule', 'doc'].map((n) => app.on(n, changed)), vp.onFrame(follow)];
  root.addEventListener('keydown', (e) => { if (e.key === 'Escape') { e.preventDefault(); e.stopPropagation(); close(); } });
  function close() {
    if (!win) return;
    win = null; clearTimeout(t); ticket++;
    for (const off of offs) off();
    plot.dispose(); vp.setHover(null); root.remove(); $('#viewport canvas')?.focus();
  }
  root.querySelector('.lg-head').addEventListener('pointerdown', (e) => {
    if (e.button !== 0 || e.target.closest('select, button')) return;
    const b = root.getBoundingClientRect(), dx = e.clientX - b.left, dy = e.clientY - b.top;
    const move = (ev) => { root.style.left = Math.max(0, Math.min(window.innerWidth - 80, ev.clientX - dx)) + 'px'; root.style.top = Math.max(0, Math.min(window.innerHeight - 40, ev.clientY - dy)) + 'px'; };
    const up = () => { window.removeEventListener('pointermove', move); window.removeEventListener('pointerup', up); };
    window.addEventListener('pointermove', move); window.addEventListener('pointerup', up);
  });
  win = { root, load, close, plot };
  document.body.append(root);
  const v = $('#viewport-wrap').getBoundingClientRect(), wide = Math.min(460, Math.max(380, v.width * 0.45));
  Object.assign(root.style, { width: wide + 'px', left: Math.max(8, v.right - wide - 12) + 'px', top: v.top + 12 + 'px', height: Math.max(360, Math.min(v.height - 24, wide + 90)) + 'px' });
  await load();
  root.focus({ preventScroll: true });
  return win;
}

/** Console `ramachandran [list | close]`. */
export function installRamachandran(app) {
  const prev = app.consoleIntercept;
  app.consoleIntercept = async (line, print) => {
    const [word, what = ''] = line.trim().toLowerCase().split(/\s+/);
    if (word !== 'ramachandran' || line.includes(';')) return prev ? prev(line, print) : false;
    if (!['', 'list', 'close'].includes(what)) { print('usage: ramachandran [list | close]', 'error'); return true; }
    if (what === 'close') { win?.close(); return true; }
    const w = await openRamachandran(app), data = w?.plot.data;
    if (!data) { w?.close(); print('the structure has no protein chain of three or more residues', 'error'); return true; }
    const out = data.residues.filter((r) => !r.level);
    print(`${data.residues.length} residues, ${out.length} outside the regions${out.length ? ': ' + out.map(label).join(', ') : ''}`, 'success');
    if (what === 'list') print(data.residues.map((r) => `${label(r)}  φ ${r.phi.toFixed(1)}  ψ ${r.psi.toFixed(1)}  ${KINDS[r.kind].toLowerCase()}, ${LEVELS[r.level]}`).join('\n'));
    return true;
  };
}
