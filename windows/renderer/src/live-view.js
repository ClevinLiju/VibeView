// Live view of a running optimisation: a small card over the 3D view with the step, the energy and its curve, and the
// geometry of the newest step shown in place. Read from the job's own output lines (job.log events), so nothing extra
// runs. The document isn't changed: the job's result replaces it when the job has finished, as before.
import { h } from './dom.js';
import { api } from './api.js';

const NUM = '-?\\d+\\.\\d+(?:[eE][-+]?\\d+)?';
const XYZ_ROW = new RegExp(`^\\s*([A-Za-z]{1,2})[a-z:]*\\s+(${NUM})\\s+(${NUM})\\s+(${NUM})`);
const GAUSSIAN_ROW = new RegExp(`^\\s*\\d+\\s+\\d+\\s+-?\\d+\\s+(${NUM})\\s+(${NUM})\\s+(${NUM})\\s*$`);

/** Reads geometries and energies from output lines: xtb's xtbopt.log, ORCA's and Gaussian's main output. */
export class StepReader {
  constructor() { this.steps = 0; this.coords = null; this.energies = []; this.block = null; this.inputFrame = false; }

  /** One line (`file`: the job file it was added to, or null for the program's own output). True when something new was read. */
  feed(line, file = null) {
    if (file && /xtbopt\.log$/i.test(file)) return this.xtb(line);
    let m;
    if ((m = /FINAL SINGLE POINT ENERGY\s+(-?\d+\.\d+)/.exec(line) || /SCF Done:\s+E\([^)]*\)\s*=\s*(-?\d+\.\d+)/.exec(line))) return this.energy(Number(m[1]));
    if (/^\s*CARTESIAN COORDINATES \(ANGSTROEM\)/.test(line)) { this.block = { row: XYZ_ROW, at: 2, rows: [] }; return false; }
    if ((m = /^\s*(Input|Standard) orientation:/.exec(line))) {
      // Gaussian turns the standard orientation as it goes; the input orientation stays put.
      if (m[1] === 'Input') this.inputFrame = true;
      this.block = m[1] === 'Input' || !this.inputFrame ? { row: GAUSSIAN_ROW, at: 1, rows: [] } : null;
      return false;
    }
    if (!this.block) return false;
    m = this.block.row.exec(line);
    if (m) { this.block.rows.push(m.slice(this.block.at, this.block.at + 3).map(Number)); return false; }
    if (!this.block.rows.length) return false;   // rules and headings above the first row
    const rows = this.block.rows; this.block = null;
    return this.geometry(rows);
  }

  xtb(line) {
    const b = this.block;
    if (!b) { const n = /^\s*(\d+)\s*$/.exec(line); if (n && Number(n[1]) > 0) this.block = { n: Number(n[1]), comment: null, rows: [] }; return false; }
    if (b.comment == null) { b.comment = line; return false; }
    const m = XYZ_ROW.exec(line);
    if (!m) { this.block = null; return false; }
    b.rows.push(m.slice(2, 5).map(Number));
    if (b.rows.length < b.n) return false;
    this.block = null;
    this.geometry(b.rows);
    const e = /energy:\s*(-?\d+\.\d+)/i.exec(b.comment);
    if (e) this.energy(Number(e[1]));
    return true;
  }

  geometry(rows) { this.coords = rows; this.steps += 1; return true; }
  energy(e) { if (Number.isFinite(e)) this.energies.push(e); return Number.isFinite(e); }
}

/** The energies as an SVG curve (relative; the axis has no numbers). */
function curve(E, w = 150, hgt = 34) {
  const last = E.slice(-200);
  const lo = Math.min(...last), hi = Math.max(...last), span = hi - lo || 1;
  const pts = last.map((e, i) => `${(2 + (i * (w - 4)) / Math.max(1, last.length - 1)).toFixed(1)},${(2 + ((hi - e) * (hgt - 4)) / span).toFixed(1)}`).join(' ');
  return `<svg width="${w}" height="${hgt}" viewBox="0 0 ${w} ${hgt}" aria-hidden="true"><polyline points="${pts}" fill="none" stroke="var(--accent)" stroke-width="1.5" stroke-linejoin="round"/></svg>`;
}

export function installLiveView(app) {
  const live = new Map();   // jobId → {reader, molecule, shown}
  const title = h('div.live-title'), text = h('div.live-text'), plot = h('div.live-plot');
  const follow = h('input', { type: 'checkbox', checked: true, onchange: () => { if (follow.checked) draw(); else restore(); } });
  const card = h('div.live-card', { hidden: true }, title, text, plot, h('label.check', {}, follow, 'Show the geometry'));
  document.querySelector('#viewport-wrap')?.append(card);

  const jobOf = (d) => [...live.keys()].reverse().find((id) => d && app.jobs.get(id)?.docId === d.docId);
  let displaced = null;   // the document whose view shows a step instead of its own geometry
  function restore() {
    const d = displaced; displaced = null;
    if (d && d === app.active && d.frame == null) app.viewport.setDisplayedPositions(d.molecule.atoms.map((a) => a.pos));
  }
  function draw() {
    const d = app.active; const id = jobOf(d); const s = live.get(id);
    card.hidden = !s || s.reader.steps < 2;   // a single point has one geometry
    if (card.hidden) return;
    const r = s.reader; const e = r.energies.at(-1);
    title.textContent = app.jobs.get(id).title;
    text.textContent = `Step ${r.steps}${e != null ? ` · ${e.toFixed(6)} Eh` : ''}`;
    plot.innerHTML = r.energies.length > 1 ? curve(r.energies) : '';
    // An edit since the start: the steps belong to another structure.
    if (follow.checked && r.coords && d.molecule === s.molecule && d.frame == null && !d.md && r.coords.length === d.molecule.atoms.length
        && app.viewport.setDisplayedPositions(r.coords)) displaced = d;
  }
  let due = false;
  const drawSoon = () => { if (!due) { due = true; setTimeout(() => { due = false; draw(); }, 150); } };

  app.on('job-log', (j, p) => {
    if (!j.docId || j.done) return;
    let s = live.get(j.jobId);
    if (!s) live.set(j.jobId, s = { reader: new StepReader(), molecule: app.docs.find((x) => x.docId === j.docId)?.molecule });
    if (p.stream !== 'stderr' && s.reader.feed(String(p.line ?? ''), p.file)) drawSoon();
  });
  app.on('job', (j) => { if (j.done && live.delete(j.jobId)) { card.hidden = true; restore(); } });
  app.on('docs', () => { displaced = null; drawSoon(); });   // another tab draws its own geometry

  // Taskbar: the newest activity's progress, or "working" while calculations run.
  let shown;
  const progress = () => {
    const a = app.activity?.items.at(-1);
    const f = a?.fraction ?? (a || [...app.jobs.values()].some((j) => !j.done && !j.remote) ? -1 : null);
    const v = f == null || f < 0 ? f : Math.round(f * 50) / 50;
    if (v !== shown) { shown = v; api.setProgress?.(v).catch(() => {}); }
  };
  for (const ev of ['activity', 'job', 'jobs']) app.on(ev, progress);
}
