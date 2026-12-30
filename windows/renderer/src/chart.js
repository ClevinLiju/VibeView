// Canvas charts drawn by hand: spectra (sticks + broadened curve), line profiles, orbital level diagrams.

import { cssColour } from './colour-palette.js';

const css = (name) => cssColour(name) || '#888';
/** Attributes of the page that change the colours read by css(): theme, colour-blind-safe palette, high contrast. */
const COLOUR_ATTRIBUTES = ['data-ui-theme', 'data-palette', 'data-contrast'];

function niceStep(range, target = 6) {
  const raw = range / target; const p = Math.pow(10, Math.floor(Math.log10(raw))); const f = raw / p;
  return (f < 1.5 ? 1 : f < 3 ? 2 : f < 7 ? 5 : 10) * p;
}

/** Sets the canvas backing store to its CSS size × DPR and returns a 2D context in CSS pixels. */
function prepare(canvas) {
  const dpr = window.devicePixelRatio || 1;
  const w = Math.max(10, canvas.clientWidth), hgt = Math.max(10, canvas.clientHeight);
  if (canvas.width !== Math.round(w * dpr) || canvas.height !== Math.round(hgt * dpr)) { canvas.width = Math.round(w * dpr); canvas.height = Math.round(hgt * dpr); }
  const ctx = canvas.getContext('2d');
  ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
  ctx.clearRect(0, 0, w, hgt);
  return { ctx, w, h: hgt };
}

export class XYChart {
  /**
   * opts: {onPick(stick), xLabel, yLabel, formatX(x), zoom}. zoom: true, or {get() → [lo, hi], set([lo, hi]|null), full() → [lo, hi]}
   * when the owner keeps the window (nmr.js). Ctrl+wheel zooms around the pointer, the wheel and dragging move a zoomed
   * plot, a double click shows everything again (as in the orbital diagram).
   */
  constructor(canvas, opts = {}) {
    this.canvas = canvas; this.opts = opts;
    this.data = null; this.selected = null; this.hoverX = null;
    canvas.addEventListener('mousemove', (e) => { this.hoverX = e.offsetX; this.hoverY = e.offsetY; this.draw(); });
    canvas.addEventListener('mouseleave', () => { this.hoverX = null; this.draw(); });
    canvas.addEventListener('click', (e) => { if (this.dragged) return; const s = this.stickAt(e.offsetX); if (s && this.opts.onPick) this.opts.onPick(s); });
    this.view = null; // zoomed x range [lo, hi], null: everything
    if (opts.zoom) this.installZoom(opts.zoom === true ? { get: () => this.view || this.fullRange(), set: (r) => { this.view = r; this.draw(); }, full: () => this.fullRange() } : opts.zoom);
    const ro = new ResizeObserver(() => this.draw());
    ro.observe(canvas);
    const mo = new MutationObserver(() => { if (this.data) this.draw(); });
    mo.observe(document.documentElement, { attributes: true, attributeFilter: COLOUR_ATTRIBUTES });
    this.ro = { disconnect: () => { ro.disconnect(); mo.disconnect(); } };
  }
  /**
   * data: {x: Float32Array, y: Float32Array, sticks: [{x, height, label, sourceIndex}], xLabel, yLabel, reversed, line: bool, markers: bool,
   *   yRange: [lo, hi] (fixed y axis, e.g. [0, 105] for %T), baseline: y the sticks and the fill start from (default 0; 100 for %T),
   *   sticksAbsolute: bool (draw stick heights as given instead of scaling them to the curve maximum),
   *   overlay: {x, y, peaks: bool} (a measured spectrum in the same axes, drawn over the curve; peaks: as sticks),
   *   behind: [Float32Array] (more curves on the same x, drawn faintly behind the curve: the single conformers of a mean),
   *   integrals: [{x: [], y: [0…1]}] (NMR integral steps, in the upper part of the plot), labels: [{x, text}] (above the peaks),
   *   legend: [{text, faint: bool, color}] (the mean and its conformers; the curves below),
   *   curves: [{y: Float32Array, color, fill: bool}] (more curves on the same x, in colours of their own: dos.js),
   *   marks: [{x, text}] (dashed upright lines), points: [{x, y, label}] (dots, for a scatter plot),
   *   peaks: [{x, y, text}] (values written at the peaks, the tallest first: peak-labels.js)}
   * Values below zero (circular dichroism) get their own half of the plot and a zero line.
   */
  set(data) { this.data = data; this.draw(); }

  fullRange() { const v = this.view; this.view = null; const b = this.data ? this.bounds() : { xmin: 0, xmax: 1 }; this.view = v; return [b.xmin, b.xmax]; }
  installZoom({ get, set, full }) {
    const canvas = this.canvas;
    const apply = (lo, hi) => {
      const [a, b] = full(), span = Math.min(b - a, Math.max((b - a) / 2000, hi - lo));
      if (span >= (b - a) * 0.999) { set(null); return; }
      const c = Math.min(b - span / 2, Math.max(a + span / 2, (lo + hi) / 2));
      set([c - span / 2, c + span / 2]);
    };
    const zoomed = () => { const [a, b] = full(), [lo, hi] = get(); return hi - lo < (b - a) * 0.999; };
    canvas.addEventListener('wheel', (e) => {
      if (!this.data || (!e.ctrlKey && !zoomed())) return;
      e.preventDefault();
      const [lo, hi] = get(), lay = this.layout();
      const dy = (e.deltaMode === 1 ? 16 : 1) * (Math.abs(e.deltaX) > Math.abs(e.deltaY) ? e.deltaX : e.deltaY);
      if (e.ctrlKey) {
        const f = Math.exp(Math.max(-0.5, Math.min(0.5, dy * 0.0015)));
        const at = Math.min(hi, Math.max(lo, this.pxToX(e.offsetX, this.bounds(), lay)));
        apply(at - (at - lo) * f, at + (hi - at) * f);
      } else { const dx = (dy / 400) * (hi - lo) * (this.data.reversed ? -1 : 1); apply(lo + dx, hi + dx); }
    }, { passive: false });
    let drag = null;
    canvas.addEventListener('pointerdown', (e) => { this.dragged = false; if (e.button === 0 && this.data && zoomed()) { drag = { x: e.offsetX, view: get() }; canvas.setPointerCapture(e.pointerId); } });
    canvas.addEventListener('pointermove', (e) => {
      if (!drag || (!this.dragged && Math.abs(e.offsetX - drag.x) < 4)) return;
      this.dragged = true; canvas.style.cursor = 'grabbing';
      const [lo, hi] = drag.view, dx = ((e.offsetX - drag.x) / this.layout().pw) * (hi - lo) * (this.data?.reversed ? 1 : -1);
      apply(lo + dx, hi + dx);
    });
    const end = () => { drag = null; canvas.style.cursor = ''; };
    canvas.addEventListener('pointerup', end); canvas.addEventListener('pointercancel', end);
    canvas.addEventListener('dblclick', () => { if (zoomed()) set(null); });
  }
  select(sourceIndex) { this.selected = sourceIndex; this.draw(); }

  bounds() {
    const d = this.data;
    let xmin = Infinity, xmax = -Infinity, ymax = 0, ymin = 0;
    const xs = d.x || [], ys = d.y || [];
    for (let i = 0; i < xs.length; i++) { xmin = Math.min(xmin, xs[i]); xmax = Math.max(xmax, xs[i]); ymax = Math.max(ymax, ys[i]); ymin = Math.min(ymin, ys[i]); }
    for (const s of d.sticks || []) { xmin = Math.min(xmin, s.x); xmax = Math.max(xmax, s.x); }
    for (const c of [...(d.behind || []), ...(d.curves || []).map((k) => k.y)]) for (let i = 0; i < c.length; i++) { ymax = Math.max(ymax, c[i]); ymin = Math.min(ymin, c[i]); }
    if (d.xRange) [xmin, xmax] = d.xRange;
    if (this.view) [xmin, xmax] = this.view;
    if (!Number.isFinite(xmin)) { xmin = 0; xmax = 1; }
    if (xmax - xmin < 1e-9) { xmin -= 1; xmax += 1; }
    let stickMax = 0, stickMin = 0;
    for (const s of d.sticks || []) { stickMax = Math.max(stickMax, s.height); stickMin = Math.min(stickMin, s.height); }
    // A spectrum with values below zero (energy profiles have them too, and keep their own scale).
    const signed = Math.min(ymin, stickMin) < 0 && !!(d.sticks?.length || d.behind || d.curves);
    return { xmin, xmax, ymin, ymax: ymax || (signed ? -0.06 * ymin : 1), stickMax: stickMax || (signed ? -0.06 * stickMin : 1), stickMin, signed };
  }

  layout() {
    const { w, h } = this.exportSize || { w: this.canvas.clientWidth, h: this.canvas.clientHeight };
    const L = 58, R = 14, T = 12, B = 36;
    return { L, R, T, B, pw: Math.max(10, w - L - R), ph: Math.max(10, h - T - B) };
  }

  xToPx(x, b, lay) {
    const t = (x - b.xmin) / (b.xmax - b.xmin);
    return lay.L + (this.data.reversed ? 1 - t : t) * lay.pw;
  }
  pxToX(px, b, lay) {
    let t = (px - lay.L) / lay.pw; if (this.data.reversed) t = 1 - t;
    return b.xmin + t * (b.xmax - b.xmin);
  }

  /** The measured spectrum over the computed one. */
  drawOverlay(ctx, o, b, lay, yPx, base) {
    ctx.save();
    ctx.strokeStyle = css('--measured'); ctx.lineWidth = o.peaks ? 2 : 1.5; ctx.lineJoin = 'round';
    ctx.beginPath();
    for (let i = 0; i < o.x.length; i++) {
      const px = this.xToPx(o.x[i], b, lay), py = yPx(o.y[i]);
      if (o.peaks) { ctx.moveTo(px, yPx(base)); ctx.lineTo(px, py); } else if (i) ctx.lineTo(px, py); else ctx.moveTo(px, py);
    }
    ctx.stroke();
    ctx.restore();
  }

  /** NMR integrals: rising steps over the signals, the tallest a third of the plot high. */
  drawIntegrals(ctx, steps, b, lay) {
    ctx.save();
    ctx.strokeStyle = css('--measured'); ctx.lineWidth = 1.3; ctx.lineJoin = 'round';
    const texts = [], boxes = [];
    for (const s of steps) {
      ctx.beginPath();
      s.x.forEach((x, i) => { const px = this.xToPx(x, b, lay), py = lay.T + lay.ph * (0.62 - 0.34 * s.y[i]); i ? ctx.lineTo(px, py) : ctx.moveTo(px, py); });
      ctx.stroke();
      if (s.text && lay.ph > 60) {   // the number of protons, at the end of the step
        const px = this.xToPx(s.x[s.x.length - 1], b, lay), py = lay.T + lay.ph * (0.62 - 0.34 * s.y[s.y.length - 1]);
        if (px > lay.L && px < lay.L + lay.pw - 14) { ctx.font = '11px "Segoe UI", sans-serif'; ctx.textAlign = 'left'; ctx.textBaseline = 'middle'; ctx.fillStyle = css('--measured'); const up = texts.some((t) => Math.abs(t - px) < 24) ? 13 : 0; texts.push(px); ctx.fillText(s.text, px + 3, py - up); boxes.push([px - 8, py - up - 7, px + 5 + ctx.measureText(s.text).width, py - up + 7]); }
      }
    }
    ctx.restore();
    return boxes;
  }

  /** Texts at the top of the plot, on up to three rows; one that would cover another is left out (zooming in brings it back). */
  drawLabels(ctx, labels, b, lay) {
    ctx.save();
    ctx.font = '11px "Segoe UI", sans-serif'; ctx.fillStyle = css('--text'); ctx.textAlign = 'center'; ctx.textBaseline = 'top';
    const rows = Array.from({ length: Math.max(1, Math.min(3, Math.floor((lay.ph * 0.4) / 14))) }, () => []);
    this.labelRows = rows;
    for (const l of labels) {
      if (l.x < b.xmin || l.x > b.xmax) continue;
      const half = ctx.measureText(l.text).width / 2 + 4;
      const px = Math.min(lay.L + lay.pw - half, Math.max(lay.L + half, this.xToPx(l.x, b, lay)));
      const row = rows.findIndex((r) => r.every(([a, z]) => px + half < a || px - half > z));
      if (row < 0) continue;
      rows[row].push([px - half, px + half]);
      ctx.fillText(l.text, px, lay.T + 4 + row * 14);
    }
    ctx.restore();
  }

  /** Values at the peaks, tallest first, beyond the tip (below it where the curve points down). One that would cover another text
   *  moves outwards on a thin line, or is left out when there is no room. */
  drawPeaks(ctx, peaks, b, lay, yPx, base, taken) {
    ctx.save();
    ctx.font = '11px "Segoe UI", sans-serif'; ctx.textAlign = 'center'; ctx.textBaseline = 'middle'; ctx.lineWidth = 1;
    const placed = [...taken], right = lay.L + lay.pw, bottom = lay.T + lay.ph;
    for (const p of peaks) {
      if (p.x < b.xmin || p.x > b.xmax) continue;
      const px = this.xToPx(p.x, b, lay), py = Math.min(bottom, Math.max(lay.T, yPx(p.y))), down = p.y < base ? 1 : -1;
      const half = ctx.measureText(p.text).width / 2 + 2, cx = Math.min(right - half, Math.max(lay.L + half, px));
      // Beyond the tip, up to four rows away; else beside it.
      for (const [x, k] of [[cx, 0], [cx, 1], [cx, 2], [cx, 3], [px + half + 3, -1], [px - half - 3, -1], [px + half + 3, -2], [px - half - 3, -2]]) {
        const y = k < 0 ? py - down * (13 * -k - 9) : py + down * (9 + 13 * k), box = [x - half, y - 7, x + half, y + 7];
        if (box[1] < lay.T || box[3] > bottom || box[0] < lay.L || box[2] > right) continue;
        if (placed.some((o) => box[0] < o[2] && box[2] > o[0] && box[1] < o[3] && box[3] > o[1])) continue;
        placed.push(box);
        if (k > 0) { ctx.strokeStyle = css('--text-3'); ctx.beginPath(); ctx.moveTo(px, py + down * 2); ctx.lineTo(px, y - down * 7); ctx.stroke(); }
        ctx.fillStyle = css('--text'); ctx.fillText(p.text, x, y);
        break;
      }
    }
    ctx.restore();
  }

  /** The legend, in the corner where the curve leaves more room: an upper one, or a lower one when the bands point down (%T). */
  drawLegend(ctx, lines, b, lay, yPx) {
    ctx.save();
    ctx.font = '11px "Segoe UI", sans-serif'; ctx.textBaseline = 'middle'; ctx.textAlign = 'left';
    let w = Math.max(...lines.map((l) => ctx.measureText(l.text).width)) + 34;
    const hgt = lines.length * 14 + 6;
    const down = this.data.baseline > 0;
    let y = lay.T + 5 + (this.data.labels?.length ? 14 * (this.labelRows?.filter((r) => r.length).length || 0) : 0);
    if (w > lay.pw * 0.6 || y + hgt > lay.T + lay.ph * 0.6) {   // no room: one line, with the numbers alone when they fit
      const all = lines[0].text + (lines[0].short ? `: ${lines[0].short}` : '');
      lines = [{ ...lines[0], text: ctx.measureText(all).width + 34 < lay.pw * 0.9 ? all : lines[0].text }];
    }
    w = Math.max(...lines.map((l) => ctx.measureText(l.text).width)) + 34;
    if (down) y = lay.T + lay.ph - lines.length * 14 - 5;
    // How near the curve comes to that edge between two places, as a distance.
    const free = (from, to) => { let y = Infinity; const d = this.data; for (let i = 0; i < (d.x?.length || 0); i++) { const px = this.xToPx(d.x[i], b, lay); if (px >= from && px <= to) { const at = yPx(d.y[i]); y = Math.min(y, down ? lay.T + lay.ph - at : at); } } return y; };
    const right = lay.L + lay.pw;
    const x = free(lay.L, lay.L + w) > free(right - w, right) ? lay.L + 6 : right - w;
    // A plate, so that the text stays readable over a curve.
    ctx.globalAlpha = 0.8; ctx.fillStyle = css('--panel'); ctx.fillRect(x - 3, y - 2, w - 2, lines.length * 14 + 4);
    lines.forEach((l, i) => {
      const py = y + 7 + i * 14;
      ctx.strokeStyle = l.color || (l.faint ? css('--text-2') : css('--accent')); ctx.lineWidth = l.faint ? 1 : 2; ctx.globalAlpha = l.faint ? 0.6 : 1;
      ctx.beginPath(); ctx.moveTo(x, py); ctx.lineTo(x + 16, py); ctx.stroke();
      ctx.globalAlpha = 1; ctx.fillStyle = css('--text'); ctx.fillText(l.text, x + 22, py);
    });
    ctx.restore();
    return [x - 3, y - 2, x + w - 5, y + lines.length * 14 + 2];
  }

  stickAt(px) {
    if (!this.data?.sticks?.length) return null;
    const b = this.bounds(), lay = this.layout();
    let best = null, bd = 8;
    for (const s of this.data.sticks) { const d = Math.abs(this.xToPx(s.x, b, lay) - px); if (d < bd) { bd = d; best = s; } }
    return best;
  }

  draw() {
    const { ctx, w, h } = prepare(this.canvas);
    this.paint(ctx, w, h);
  }
  /** Draws on another context of w × h (PNG and SVG export: chart-export.js), without the pointer's readout. */
  paintOn(ctx, w, h) {
    const hover = this.hoverX;
    this.exportSize = { w, h }; this.hoverX = null;
    try { this.paint(ctx, w, h); } finally { this.exportSize = null; this.hoverX = hover; }
  }

  paint(ctx, w, h) {
    const d = this.data;
    const text = css('--text-2'), grid = css('--border'), accent = css('--accent');
    if (!d) { ctx.fillStyle = text; ctx.font = '12px "Segoe UI"'; ctx.textAlign = 'center'; ctx.fillText('No data', w / 2, h / 2); return; }
    const b = this.bounds(), lay = this.layout();
    const hasCurve = !!(d.x && d.x.length);
    // Sticks without a curve span the plot themselves; otherwise the larger of the two directions sets their scale.
    const low = hasCurve ? b.ymin : b.stickMin;
    const y0 = d.yRange ? d.yRange[0] : b.signed ? low * (d.peaks?.length ? 1.2 : 1.08) : Math.min(0, low);
    const base = d.baseline ?? 0;
    const yScale = (y, max) => lay.T + lay.ph - ((y - y0) / (max - y0)) * lay.ph;
    // grid + axes
    ctx.font = '11px "Segoe UI", sans-serif'; ctx.fillStyle = text; ctx.strokeStyle = grid; ctx.lineWidth = 1;
    const step = niceStep(b.xmax - b.xmin, Math.max(3, Math.floor(lay.pw / 80)));
    ctx.textAlign = 'center'; ctx.textBaseline = 'top';
    for (let x = Math.ceil(b.xmin / step) * step; x <= b.xmax + 1e-9; x += step) {
      const px = this.xToPx(x, b, lay);
      ctx.beginPath(); ctx.moveTo(px + 0.5, lay.T); ctx.lineTo(px + 0.5, lay.T + lay.ph); ctx.stroke();
      ctx.fillText(Math.abs(step) >= 1 ? x.toFixed(0) : x.toFixed(Math.max(0, -Math.floor(Math.log10(step)))), px, lay.T + lay.ph + 4);
    }
    // Room above the peaks for the rows of labels.
    const head = d.labels?.length ? Math.min(0.4 * lay.ph, 14 * Math.max(1, Math.min(3, Math.floor((lay.ph * 0.4) / 14))) + 6) : d.peaks?.length ? Math.min(0.2 * lay.ph, 18) : 0;
    const ymaxCurve = d.yRange ? d.yRange[1] : (hasCurve ? b.ymax * 1.08 : b.stickMax * 1.08) * (lay.ph / Math.max(1, lay.ph - head));
    const ystep = niceStep(ymaxCurve - y0, 4);
    ctx.textAlign = 'right'; ctx.textBaseline = 'middle';
    for (let y = Math.ceil(y0 / ystep) * ystep; y <= ymaxCurve + 1e-9; y += ystep) {
      const py = yScale(y, ymaxCurve);
      ctx.globalAlpha = 0.5; ctx.beginPath(); ctx.moveTo(lay.L, py + 0.5); ctx.lineTo(lay.L + lay.pw, py + 0.5); ctx.stroke(); ctx.globalAlpha = 1;
      ctx.fillText(Math.abs(ystep) >= 1 ? y.toFixed(0) : y.toPrecision(2), lay.L - 6, py);
    }
    ctx.strokeStyle = css('--border-strong'); ctx.strokeRect(lay.L + 0.5, lay.T + 0.5, lay.pw, lay.ph);
    if (b.signed) { const py = yScale(0, ymaxCurve); ctx.beginPath(); ctx.moveTo(lay.L, py); ctx.lineTo(lay.L + lay.pw, py); ctx.stroke(); }
    ctx.textAlign = 'center'; ctx.textBaseline = 'bottom'; ctx.fillText(d.xLabel || '', lay.L + lay.pw / 2, h - 2);
    ctx.save(); ctx.translate(12, lay.T + lay.ph / 2); ctx.rotate(-Math.PI / 2); ctx.textBaseline = 'middle'; ctx.fillText(d.yLabel || '', 0, 0); ctx.restore();
    ctx.save(); ctx.beginPath(); ctx.rect(lay.L, lay.T, lay.pw, lay.ph); ctx.clip();
    if (hasCurve && d.behind) {
      ctx.strokeStyle = text; ctx.globalAlpha = 0.45; ctx.lineWidth = 1;
      for (const c of d.behind) {
        ctx.beginPath();
        for (let i = 0; i < d.x.length; i++) { const px = this.xToPx(d.x[i], b, lay), py = yScale(c[i], ymaxCurve); i ? ctx.lineTo(px, py) : ctx.moveTo(px, py); }
        ctx.stroke();
      }
      ctx.globalAlpha = 1;
    }
    if (hasCurve) for (const c of d.curves || []) {
      ctx.strokeStyle = ctx.fillStyle = c.color; ctx.lineWidth = 1.5; ctx.beginPath();
      for (let i = 0; i < d.x.length; i++) { const px = this.xToPx(d.x[i], b, lay), py = yScale(c.y[i], ymaxCurve); i ? ctx.lineTo(px, py) : ctx.moveTo(px, py); }
      if (!c.fill) { ctx.stroke(); continue; }
      ctx.lineTo(this.xToPx(d.x[d.x.length - 1], b, lay), yScale(base, ymaxCurve)); ctx.lineTo(this.xToPx(d.x[0], b, lay), yScale(base, ymaxCurve)); ctx.closePath();
      ctx.globalAlpha = 0.22; ctx.fill(); ctx.globalAlpha = 1;
    }
    for (const m of d.marks || []) {
      const px = this.xToPx(m.x, b, lay);
      ctx.strokeStyle = text; ctx.lineWidth = 1; ctx.setLineDash([4, 3]); ctx.beginPath(); ctx.moveTo(px, lay.T); ctx.lineTo(px, lay.T + lay.ph); ctx.stroke(); ctx.setLineDash([]);
    }
    // sticks (scaled to the curve height so both read together; one scale for up and down)
    const sticks = d.sticks || [];
    const stickScale = hasCurve && !d.sticksAbsolute ? Math.max(b.ymax, -b.ymin) / Math.max(b.stickMax, -b.stickMin) : 1;
    for (const s of sticks) {
      const px = this.xToPx(s.x, b, lay);
      const on = this.selected != null && s.sourceIndex === this.selected;
      ctx.strokeStyle = on ? css('--err') : (d.stickColor || 'rgba(120,126,138,0.85)'); ctx.lineWidth = on ? 2.5 : 1.3;
      ctx.beginPath(); ctx.moveTo(px, yScale(base, ymaxCurve)); ctx.lineTo(px, yScale(s.height * stickScale, ymaxCurve)); ctx.stroke();
    }
    // curve
    if (hasCurve) {
      ctx.strokeStyle = accent; ctx.lineWidth = 1.8; ctx.beginPath();
      for (let i = 0; i < d.x.length; i++) { const px = this.xToPx(d.x[i], b, lay), py = yScale(d.y[i], ymaxCurve); i ? ctx.lineTo(px, py) : ctx.moveTo(px, py); }
      ctx.stroke();
      if (d.markers) {
        ctx.fillStyle = accent;
        // Past 400 points the dots merge into a band and cost a path each on every playback frame: only the
        // selected point keeps its dot (macOS b7559fa).
        const many = d.x.length > 400;
        const errCol = css('--err');
        for (let i = 0; i < d.x.length; i++) {
          if (many && i !== this.selected) continue;
          const px = this.xToPx(d.x[i], b, lay), py = yScale(d.y[i], ymaxCurve);
          const on = this.selected === i;
          ctx.beginPath(); ctx.arc(px, py, on ? 5 : 3, 0, Math.PI * 2); ctx.fillStyle = on ? errCol : accent; ctx.fill();
        }
      }
      if (!d.line) {
        ctx.globalAlpha = 0.12; ctx.fillStyle = accent; ctx.lineTo(this.xToPx(d.x[d.x.length - 1], b, lay), yScale(base, ymaxCurve)); ctx.lineTo(this.xToPx(d.x[0], b, lay), yScale(base, ymaxCurve)); ctx.closePath(); ctx.fill(); ctx.globalAlpha = 1;
      }
    }
    if (d.overlay) this.drawOverlay(ctx, d.overlay, b, lay, (y) => yScale(y, ymaxCurve), base);
    const steps = d.integrals ? this.drawIntegrals(ctx, d.integrals, b, lay) : [];
    for (const p of d.points || []) { ctx.fillStyle = p.color || accent; ctx.beginPath(); ctx.arc(this.xToPx(p.x, b, lay), yScale(p.y, ymaxCurve), 3.5, 0, Math.PI * 2); ctx.fill(); }
    ctx.restore();
    const taken = [...steps];
    if (d.labels) { this.drawLabels(ctx, d.labels, b, lay); this.labelRows.forEach((r, k) => { for (const [a, z] of r) taken.push([a, lay.T + 3 + 14 * k, z, lay.T + 17 + 14 * k]); }); }
    if (d.legend) taken.push(this.drawLegend(ctx, d.legend, b, lay, (y) => yScale(y, ymaxCurve)));
    if (d.peaks) this.drawPeaks(ctx, d.peaks, b, lay, (y) => yScale(y, ymaxCurve), base, taken);
    // hover readout
    if (this.hoverX != null && this.hoverX > lay.L && this.hoverX < lay.L + lay.pw) {
      ctx.strokeStyle = css('--text-3'); ctx.setLineDash([3, 3]); ctx.beginPath(); ctx.moveTo(this.hoverX + 0.5, lay.T); ctx.lineTo(this.hoverX + 0.5, lay.T + lay.ph); ctx.stroke(); ctx.setLineDash([]);
      const x = this.pxToX(this.hoverX, b, lay);
      const s = this.stickAt(this.hoverX);
      const fx = this.opts.formatX || ((v) => v.toFixed(1)); // opts.formatX: hover readout of x (nmr.js: δ with 2 decimals)
      const label = s ? `${s.label || fx(s.x)} · ${s.height.toPrecision(4)}` : fx(x);
      ctx.font = '11px "Segoe UI"'; const tw = ctx.measureText(label).width + 10;
      const bx = Math.min(this.hoverX + 6, lay.L + lay.pw - tw);
      ctx.fillStyle = css('--raised'); ctx.strokeStyle = css('--border'); ctx.fillRect(bx, lay.T + 4, tw, 18); ctx.strokeRect(bx + 0.5, lay.T + 4.5, tw, 18);
      ctx.fillStyle = css('--text'); ctx.textAlign = 'left'; ctx.textBaseline = 'middle'; ctx.fillText(label, bx + 5, lay.T + 13);
    }
  }
}

/**
 * Orbital energy-level diagram (analysis.orbitals columns). Energy axis in eV with ticks, degenerate levels side
 * by side, occupied / virtual colours, electron arrows (α ↑, β ↓; both in a restricted column), HOMO/LUMO labels
 * and the gap, a hover tooltip, the selected orbital highlighted and an overview strip of every level on the right.
 * Wheel scrolls the energy window, Ctrl+wheel zooms around the pointer, dragging pans, double-click recentres on
 * the HOMO–LUMO gap. onPick(level, column, orbitalIndex).
 */
export class LevelDiagram {
  constructor(canvas, onPick) {
    this.canvas = canvas; this.onPick = onPick;
    this.columns = []; this.selected = null; this.hover = null; this.hits = [];
    this.window = null;  // displayed [eMin, eMax] in eV
    this.target = null;  // window the animation moves towards
    this.full = null;    // [eMin, eMax] of every level
    this.mouse = null;
    this._raf = 0;
    const pos = (e) => { const r = canvas.getBoundingClientRect(); return { x: e.clientX - r.left, y: e.clientY - r.top }; };
    let drag = null; // {y0, w0, moved, mini}
    canvas.addEventListener('pointerdown', (e) => {
      if (e.button !== 0 || !this.window) return;
      const p = pos(e), lay = this.layout();
      canvas.setPointerCapture(e.pointerId);
      const mini = p.x >= lay.miniX - 3;
      drag = { y0: p.y, w0: [...this.window], moved: false, mini };
      if (mini) this.centerAt(this.miniToE(p.y, lay), false);
    });
    canvas.addEventListener('pointermove', (e) => {
      const p = pos(e);
      this.mouse = p;
      if (drag) {
        const lay = this.layout();
        if (drag.mini) { this.centerAt(this.miniToE(p.y, lay), false); return; }
        if (!drag.moved && Math.abs(p.y - drag.y0) < 4) return;
        drag.moved = true; canvas.style.cursor = 'grabbing';
        const de = ((p.y - drag.y0) / lay.ph) * (drag.w0[1] - drag.w0[0]);
        this.setWindow([drag.w0[0] + de, drag.w0[1] + de], false);
        return;
      }
      const hit = this.hitAt(p.x, p.y);
      canvas.style.cursor = hit ? 'pointer' : p.x >= this.layout().miniX - 3 ? 'ns-resize' : 'grab';
      this.hover = hit;
      this.draw();
    });
    const end = (e) => {
      if (!drag) return;
      const d = drag; drag = null; canvas.style.cursor = '';
      if (!d.moved && !d.mini && e.type === 'pointerup') {
        const p = pos(e); const hit = this.hitAt(p.x, p.y);
        if (hit) this.onPick(hit.level, hit.column, hit.orbital);
      }
    };
    canvas.addEventListener('pointerup', end);
    canvas.addEventListener('pointercancel', end);
    canvas.addEventListener('mouseleave', () => { this.mouse = null; this.hover = null; this.draw(); });
    canvas.addEventListener('dblclick', () => this.resetView());
    canvas.addEventListener('wheel', (e) => {
      if (!this.window) return;
      e.preventDefault();
      const lay = this.layout();
      const base = this.target || this.window;
      const dy = e.deltaMode === 1 ? e.deltaY * 16 : e.deltaMode === 2 ? e.deltaY * lay.ph : e.deltaY;
      if (e.ctrlKey) {
        const p = pos(e);
        const f = Math.exp(Math.max(-0.5, Math.min(0.5, dy * 0.0015)));
        const at = Math.max(base[0], Math.min(base[1], this.yToE(p.y, lay, base)));
        this.setWindow([at - (at - base[0]) * f, at + (base[1] - at) * f], true);
      } else {
        const de = -(dy / lay.ph) * (base[1] - base[0]) * 0.45; // wheel down = lower energies
        this.setWindow([base[0] + de, base[1] + de], true);
      }
    }, { passive: false });
    this.ro = new ResizeObserver(() => this.draw()); this.ro.observe(canvas);
    // Theme switches change the CSS tokens the drawing reads.
    this.mo = new MutationObserver(() => this.draw());
    this.mo.observe(document.documentElement, { attributes: true, attributeFilter: [...COLOUR_ATTRIBUTES, 'class', 'style'] });
  }
  dispose() { this.ro.disconnect(); this.mo.disconnect(); cancelAnimationFrame(this._raf); }

  set(columns) {
    this.columns = columns || [];
    const all = this.columns.flatMap((c) => c.levels);
    this.full = all.length ? [Math.min(...all.map((l) => l.energyEV)), Math.max(...all.map((l) => l.energyEV))] : null;
    this.window = this.target = this.home = null;
    this.resetView(false);
  }
  /** HOMO/LUMO energies over all columns (highest HOMO, lowest LUMO). */
  frontier() {
    let homo = null, lumo = null;
    for (const c of this.columns) for (const l of c.levels) {
      if (l.isHOMO && (homo == null || l.energyEV > homo)) homo = l.energyEV;
      if (l.isLUMO && (lumo == null || l.energyEV < lumo)) lumo = l.energyEV;
    }
    return { homo, lumo };
  }
  /** Default view: centred on the HOMO–LUMO gap, showing a few levels on either side. */
  resetView(animate = true) {
    if (!this.full) { this.window = null; this.draw(); return; }
    const { homo, lumo } = this.frontier();
    let w;
    if (homo != null && lumo != null) {
      const gap = Math.max(0.2, lumo - homo), c = (homo + lumo) / 2;
      const half = gap / 2 + Math.max(3.5, gap * 0.5);
      w = [c - half, c + half];
    } else {
      const pad = Math.max(1, (this.full[1] - this.full[0]) * 0.05);
      w = [this.full[0] - pad, this.full[1] + pad];
    }
    this.home = w;
    this.setWindow(w, animate && !!this.window);
  }
  limits() {
    const span = this.full ? this.full[1] - this.full[0] : 10;
    const pad = Math.max(2, span * 0.08);
    const lo = (this.full ? this.full[0] : -10) - pad, hi = (this.full ? this.full[1] : 0) + pad;
    // the default (gap-centred) window always fits, so a level at the edge of the data never sits on the border
    return { lo: this.home ? Math.min(lo, this.home[0]) : lo, hi: this.home ? Math.max(hi, this.home[1]) : hi, minRange: 0.25 };
  }
  clamp(w) {
    const { lo, hi, minRange } = this.limits();
    let [a, b] = w; let r = Math.max(minRange, Math.min(hi - lo, b - a));
    const c = (a + b) / 2; a = c - r / 2; b = c + r / 2;
    if (a < lo) { b += lo - a; a = lo; }
    if (b > hi) { a -= b - hi; b = hi; }
    return [a, b];
  }
  /** Moves the window, smoothly when `animate`. */
  setWindow(w, animate = true) {
    const t = this.clamp(w);
    if (!animate || !this.window) { this.window = t; this.target = null; cancelAnimationFrame(this._raf); this._raf = 0; this.draw(); return; }
    this.target = t;
    if (this._raf) return;
    const step = () => {
      if (!this.target) { this._raf = 0; return; }
      const [a, b] = this.window, [ta, tb] = this.target;
      const k = 0.28, eps = (tb - ta) * 0.002;
      const na = a + (ta - a) * k, nb = b + (tb - b) * k;
      if (Math.abs(na - ta) < eps && Math.abs(nb - tb) < eps) { this.window = this.target; this.target = null; this._raf = 0; }
      else { this.window = [na, nb]; this._raf = requestAnimationFrame(step); }
      this.draw();
    };
    this._raf = requestAnimationFrame(step);
  }
  zoom(f) { const w = this.target || this.window; if (!w) return; const c = (w[0] + w[1]) / 2, r = (w[1] - w[0]) / 2 * f; this.setWindow([c - r, c + r]); }
  pan(fraction) { const w = this.target || this.window; if (!w) return; const de = (w[1] - w[0]) * fraction; this.setWindow([w[0] + de, w[1] + de]); }
  centerAt(e, animate = true) { const w = this.target || this.window; if (!w) return; const r = (w[1] - w[0]) / 2; this.setWindow([e - r, e + r], animate); }
  /** Scrolls (smoothly) so that energy `e` sits inside the window, away from the edges. */
  ensureVisible(e) {
    const w = this.target || this.window; if (!w || e == null) return;
    const m = (w[1] - w[0]) * 0.12;
    if (e < w[0] + m) this.setWindow([e - m, e - m + (w[1] - w[0])]);
    else if (e > w[1] - m) this.setWindow([e + m - (w[1] - w[0]), e + m]);
  }
  /** sel: {orbital, spin: 'alpha'|'beta'} or null. */
  setSelected(sel) { this.selected = sel; this.draw(); }

  layout() {
    const w = this.canvas.clientWidth, h = this.canvas.clientHeight;
    const L = 50, T = this.columns.length > 1 ? 24 : 14, B = 10, miniW = 8;
    const miniX = w - miniW - 6;
    const R = miniW + 14;
    return { w, h, L, T, B, R, miniX, miniW, pw: Math.max(10, w - L - R), ph: Math.max(10, h - T - B) };
  }
  eToY(e, lay, win = this.window) { return lay.T + (1 - (e - win[0]) / (win[1] - win[0])) * lay.ph; }
  yToE(y, lay, win = this.window) { return win[0] + (1 - (y - lay.T) / lay.ph) * (win[1] - win[0]); }
  miniRange() { const l = this.limits(); return [l.lo, l.hi]; }
  miniToE(y, lay) { const [a, b] = this.miniRange(); return a + (1 - (y - lay.T) / lay.ph) * (b - a); }
  hitAt(x, y) {
    let best = null, bd = 7;
    for (const hh of this.hits) {
      if (x < hh.x0 - 3 || x > hh.x1 + 3) continue;
      const d = Math.abs(y - hh.y);
      if (d < bd) { bd = d; best = hh; }
    }
    return best;
  }
  isSelected(col, lv, orbital) {
    const s = this.selected;
    return !!s && (s.spin === 'beta') === (col.spin === 'beta') && (orbital != null ? s.orbital === orbital : lv.orbitalIndices.includes(s.orbital));
  }

  draw() {
    const { ctx, w, h } = prepare(this.canvas);
    const dpr = window.devicePixelRatio || 1;
    const snap = (v) => (Math.round(v * dpr) + 0.5) / dpr; // centre of a device pixel: crisp 1-px lines
    this.hits = [];
    const C = {
      text: css('--text'), text2: css('--text-2'), text3: css('--text-3'), border: css('--border'), strong: css('--border-strong'),
      occ: css('--accent'), virt: css('--err'), soft: css('--accent-soft'), raised: css('--raised'), panel: css('--panel'),
    };
    const font = (px, weight = '') => `${weight ? weight + ' ' : ''}${px}px "Segoe UI Variable Text", "Segoe UI", sans-serif`;
    if (!this.columns.length || !this.window) {
      ctx.fillStyle = C.text3; ctx.font = font(12); ctx.textAlign = 'center'; ctx.textBaseline = 'middle';
      ctx.fillText('No orbitals', w / 2, h / 2); return;
    }
    const lay = this.layout();
    const win = this.window; const [e0, e1] = win;
    const Y = (e) => this.eToY(e, lay);

    // ---- energy axis: major ticks with labels and faint grid lines, minor ticks ----
    const major = niceStep(e1 - e0, Math.max(3, Math.floor(lay.ph / 42)));
    const lead = Math.round(major / Math.pow(10, Math.floor(Math.log10(major))));
    const minor = major / (lead === 2 ? 4 : 5);
    const digits = Math.max(0, -Math.floor(Math.log10(major) + 1e-9));
    ctx.lineWidth = 1;
    ctx.strokeStyle = C.border; ctx.globalAlpha = 0.55;
    for (let e = Math.ceil(e0 / major) * major; e <= e1 + 1e-9; e += major) {
      const y = snap(Y(e)); ctx.beginPath(); ctx.moveTo(lay.L, y); ctx.lineTo(lay.L + lay.pw, y); ctx.stroke();
    }
    ctx.globalAlpha = 1;
    ctx.strokeStyle = C.strong;
    ctx.beginPath(); ctx.moveTo(snap(lay.L), lay.T); ctx.lineTo(snap(lay.L), lay.T + lay.ph); ctx.stroke();
    ctx.beginPath();
    for (let e = Math.ceil(e0 / minor) * minor; e <= e1 + 1e-9; e += minor) {
      const isMajor = Math.abs(e / major - Math.round(e / major)) < 1e-6;
      const y = snap(Y(e)); ctx.moveTo(lay.L - (isMajor ? 5 : 3), y); ctx.lineTo(lay.L, y);
    }
    ctx.stroke();
    ctx.font = font(10.5); ctx.fillStyle = C.text2; ctx.textAlign = 'right'; ctx.textBaseline = 'middle';
    for (let e = Math.ceil(e0 / major) * major; e <= e1 + 1e-9; e += major) {
      const y = Y(e); if (y < lay.T + 5 || y > lay.T + lay.ph - 4) continue;
      const v = Math.abs(e) < major * 1e-6 ? 0 : e;
      ctx.fillText(v.toFixed(digits).replace('-', '−'), lay.L - 7, y);
    }
    ctx.save(); ctx.translate(11, lay.T + lay.ph / 2); ctx.rotate(-Math.PI / 2); ctx.textAlign = 'center'; ctx.fillStyle = C.text3;
    ctx.fillText('Energy (eV)', 0, 0); ctx.restore();

    // ---- columns ----
    const nCol = this.columns.length;
    const colW = lay.pw / nCol;
    ctx.save(); ctx.beginPath(); ctx.rect(lay.L + 1, lay.T - 2, lay.pw + 4, lay.ph + 4); ctx.clip();
    const labelsLater = [];
    this.columns.forEach((col, ci) => {
      const cx0 = lay.L + ci * colW;
      const inner = colW - 16;
      const labelW = inner > 150 ? 62 : inner > 100 ? 52 : 0;
      const gapW = inner > 90 ? 22 : 0;
      // Lines stay a readable length in a wide panel: the group (lines, gap arrow, labels) is centred instead.
      const maxDeg = Math.max(1, ...col.levels.map((l) => l.orbitalIndices.length));
      const avail = colW - 16 - labelW - gapW;
      const lineW = Math.min(avail, Math.max(170, maxDeg * 90));
      const x0 = cx0 + 10 + Math.max(0, (avail - lineW) / 2), x1 = x0 + lineW;
      const levels = col.levels.filter((l) => l.energyEV >= e0 - (e1 - e0) * 0.02 && l.energyEV <= e1 + (e1 - e0) * 0.02);
      const ys = levels.map((l) => Y(l.energyEV));
      if (nCol > 1) {
        ctx.font = font(11, '600'); ctx.fillStyle = C.text2; ctx.textAlign = 'center'; ctx.textBaseline = 'middle';
        ctx.fillText(col.spin === 'alpha' ? 'α spin' : col.spin === 'beta' ? 'β spin' : col.spin, (x0 + x1) / 2, lay.T - 13);
      }
      const homo = col.levels.find((l) => l.isHOMO), lumo = col.levels.find((l) => l.isLUMO);
      levels.forEach((lv, k) => {
        const yRaw = ys[k];
        const py = snap(yRaw);
        const room = Math.min(k > 0 ? Math.abs(ys[k - 1] - yRaw) : 99, k + 1 < ys.length ? Math.abs(ys[k + 1] - yRaw) : 99);
        const n = lv.orbitalIndices.length;
        const sp = n > 1 ? Math.min(8, Math.max(3, (x1 - x0) * 0.06)) : 0;
        const segW = Math.max(4, (x1 - x0 - (n - 1) * sp) / n);
        const occ = lv.isOccupied ?? lv.occupation > 0.01; // natural orbitals: at least half full
        const color = occ ? C.occ : C.virt;
        const hov = this.hover && this.hover.level === lv;
        const anySel = this.isSelected(col, lv);
        if (anySel) { // band behind the selected level
          ctx.fillStyle = C.soft; ctx.fillRect(x0 - 7, yRaw - 7, Math.min(cx0 + colW - 3, x1 + gapW + labelW + 14) - (x0 - 7), 14);
        }
        lv.orbitalIndices.forEach((oi, s) => {
          const a = x0 + s * (segW + sp);
          const sel = this.isSelected(col, lv, oi);
          ctx.strokeStyle = color; ctx.lineCap = 'round';
          ctx.lineWidth = sel ? 3.2 : hov ? 2.6 : 2;
          ctx.globalAlpha = occ || sel || hov ? 1 : 0.85;
          ctx.beginPath(); ctx.moveTo(a, py); ctx.lineTo(a + segW, py); ctx.stroke();
          ctx.globalAlpha = 1;
          if (sel) { // outline marks the exact orbital of a degenerate set
            ctx.strokeStyle = C.text; ctx.lineWidth = 1;
            ctx.strokeRect(snap(a - 3), snap(yRaw - 5), Math.round(segW + 6), 10);
          }
          // electrons: α up, β down (both in a restricted column)
          const ah = Math.min(15, room * 0.9);
          // No electron arrows on natural orbitals with a fractional occupation (1.63 is not a pair).
          if (occ && !lv.isFractional && ah >= 7 && segW >= 10) {
            const mid = a + segW / 2;
            const ups = col.spin === 'beta' ? 0 : 1;
            const downs = col.spin === 'beta' ? 1 : col.spin === 'alpha' ? 0 : lv.occupation > 1.5 ? 1 : 0;
            const both = ups && downs;
            ctx.strokeStyle = C.text; ctx.fillStyle = C.text; ctx.lineWidth = 1.3; ctx.lineCap = 'butt';
            if (ups) arrow(ctx, both ? mid - 4 : mid, yRaw, ah, true);
            if (downs) arrow(ctx, both ? mid + 4 : mid, yRaw, ah, false);
          }
          this.hits.push({ x0: a, x1: a + segW, y: yRaw, level: lv, column: col, orbital: oi });
        });
        labelsLater.push({ lv, y: yRaw, x: x1 + gapW + 8, maxX: Math.min(cx0 + colW - 4, x1 + gapW + labelW + 22), show: labelW > 0, room, color, sel: anySel });
      });
      // HOMO–LUMO gap: double arrow beside the levels with its value
      if (homo && lumo && gapW) {
        const yh = Y(homo.energyEV), yl = Y(lumo.energyEV);
        const gx = snap(x1 + 12);
        if (yh - yl > 16) {
          ctx.strokeStyle = C.text3; ctx.fillStyle = C.text3; ctx.lineWidth = 1; ctx.setLineDash([3, 3]);
          ctx.beginPath(); ctx.moveTo(gx, yl + 4); ctx.lineTo(gx, yh - 4); ctx.stroke(); ctx.setLineDash([]);
          head(ctx, gx, yl + 2, -1); head(ctx, gx, yh - 2, 1);
          const g = lumo.energyEV - homo.energyEV;
          const mid = (yh + yl) / 2;
          const txt = `${g.toFixed(2)} eV`;
          ctx.font = font(10.5, '600'); ctx.textBaseline = 'middle';
          const tw = ctx.measureText(txt).width;
          const tx = Math.min(gx + 6, Math.min(cx0 + colW - 6, x1 + gapW + labelW + 22) - tw);
          ctx.fillStyle = C.panel; ctx.globalAlpha = 0.85; ctx.fillRect(tx - 2, mid - 8, tw + 4, 16); ctx.globalAlpha = 1;
          ctx.fillStyle = C.text2; ctx.textAlign = 'left'; ctx.fillText(txt, tx, mid);
          if (labelW === 0 && yh - yl > 34) { ctx.font = font(9.5); ctx.fillStyle = C.text3; ctx.fillText('gap', tx, mid + 12); }
        }
      }
    });
    // level labels: HOMO/LUMO always, the others where there is room
    ctx.textBaseline = 'middle'; ctx.textAlign = 'left';
    const placed = [];
    const put = (L, bold) => {
      if (L.y < lay.T + 5 || L.y > lay.T + lay.ph - 4) return; // would be cut at the edge
      if (placed.some((p) => p.x === L.x && Math.abs(p.y - L.y) < 12)) return;
      ctx.font = font(bold ? 11 : 10.5, bold ? '700' : '');
      ctx.fillStyle = bold ? L.color : L.sel ? C.text : C.text3;
      const txt = L.lv.label || '';
      const tw = ctx.measureText(txt).width;
      ctx.fillText(txt, Math.min(L.x, L.maxX - tw), L.y);
      placed.push(L);
    };
    for (const L of labelsLater) if (L.lv.isHOMO || L.lv.isLUMO) {
      if (L.show) put(L, true);
      else { // narrow column: tag over the line's right end
        ctx.font = font(10, '700'); ctx.fillStyle = L.color; ctx.textAlign = 'right'; ctx.textBaseline = 'bottom';
        ctx.fillText(L.lv.isHOMO ? 'HOMO' : 'LUMO', L.maxX, L.y - 3); ctx.textAlign = 'left'; ctx.textBaseline = 'middle';
      }
    }
    for (const L of labelsLater) if (L.show && !(L.lv.isHOMO || L.lv.isLUMO) && (L.room >= 12 || L.sel)) put(L, false);
    ctx.restore();

    // ---- overview strip: every level, the visible window as a box ----
    const [ma, mb] = this.miniRange();
    const my = (e) => lay.T + (1 - (e - ma) / (mb - ma)) * lay.ph;
    ctx.fillStyle = C.border; ctx.globalAlpha = 0.35; ctx.fillRect(lay.miniX, lay.T, lay.miniW, lay.ph); ctx.globalAlpha = 1;
    ctx.lineWidth = 1;
    for (const col of this.columns) for (const lv of col.levels) {
      ctx.strokeStyle = (lv.isOccupied ?? lv.occupation > 0.01) ? C.occ : C.virt; ctx.globalAlpha = 0.8;
      const y = snap(my(lv.energyEV)); ctx.beginPath(); ctx.moveTo(lay.miniX + 1, y); ctx.lineTo(lay.miniX + lay.miniW - 1, y); ctx.stroke();
    }
    ctx.globalAlpha = 1;
    const wy0 = my(e1), wy1 = my(e0);
    ctx.fillStyle = C.soft; ctx.fillRect(lay.miniX - 2, wy0, lay.miniW + 4, Math.max(3, wy1 - wy0));
    ctx.strokeStyle = C.text2; ctx.strokeRect(snap(lay.miniX - 2), snap(wy0), Math.round(lay.miniW + 3), Math.max(3, Math.round(wy1 - wy0)));
    // off-screen selection hint: a small triangle at the top/bottom edge
    const selHit = this.selected ? this.columns.flatMap((c) => c.levels.filter((l) => this.isSelected(c, l)).map((l) => l)) : [];
    for (const l of selHit) {
      if (l.energyEV > e1) { ctx.fillStyle = C.text2; tri(ctx, lay.L + lay.pw / 2, lay.T + 2, -1); }
      else if (l.energyEV < e0) { ctx.fillStyle = C.text2; tri(ctx, lay.L + lay.pw / 2, lay.T + lay.ph - 2, 1); }
    }

    // ---- hover tooltip ----
    const hv = this.hover;
    if (hv && this.mouse) {
      const lv = hv.level;
      const spin = hv.column.spin === 'alpha' ? ' α' : hv.column.spin === 'beta' ? ' β' : '';
      const lines = [
        [`${lv.label || 'Orbital'} · #${hv.orbital + 1}${spin}`, true],
        [`${fmtE(lv.energyEV)} eV  (${fmtE(lv.energy, 5)} Eh)`, false],
        [`${lv.isFractional ? `natural orbital, ${+lv.occupation.toFixed(3)} e⁻` : (lv.isOccupied ?? lv.occupation > 0.01) ? `occupied, ${+lv.occupation.toFixed(3)} e⁻` : 'virtual'}${lv.orbitalIndices.length > 1 ? ` · ${lv.orbitalIndices.length}-fold degenerate` : ''}`, false],
      ];
      ctx.font = font(11);
      const tw = Math.max(...lines.map(([t, b]) => { ctx.font = font(11, b ? '600' : ''); return ctx.measureText(t).width; })) + 16;
      const th = lines.length * 15 + 8;
      let bx = this.mouse.x + 14, by = this.mouse.y + 12;
      if (bx + tw > w - 2) bx = Math.max(2, this.mouse.x - tw - 10);
      if (by + th > h - 2) by = Math.max(2, this.mouse.y - th - 8);
      ctx.save();
      ctx.shadowColor = 'rgba(0,0,0,0.25)'; ctx.shadowBlur = 8; ctx.shadowOffsetY = 2;
      ctx.fillStyle = C.raised; roundRect(ctx, bx, by, tw, th, 5); ctx.fill();
      ctx.restore();
      ctx.strokeStyle = C.border; ctx.lineWidth = 1; roundRect(ctx, snap(bx), snap(by), Math.round(tw), Math.round(th), 5); ctx.stroke();
      ctx.textAlign = 'left'; ctx.textBaseline = 'top';
      lines.forEach(([t, b], i) => { ctx.font = font(11, b ? '600' : ''); ctx.fillStyle = b ? C.text : C.text2; ctx.fillText(t, bx + 8, by + 5 + i * 15); });
    }
  }
}

function fmtE(v, d = 3) { return v.toFixed(d).replace('-', '−'); }
function arrow(ctx, x, y, len, up) {
  const top = y - len / 2, bot = y + len / 2;
  ctx.beginPath(); ctx.moveTo(x, up ? bot : top); ctx.lineTo(x, up ? top + 2 : bot - 2); ctx.stroke();
  const tip = up ? top : bot, s = up ? 1 : -1;
  ctx.beginPath(); ctx.moveTo(x, tip); ctx.lineTo(x - 2.6, tip + s * 4.2); ctx.lineTo(x + 2.6, tip + s * 4.2); ctx.closePath(); ctx.fill();
}
function head(ctx, x, y, dir) { // dir -1: pointing up
  ctx.beginPath(); ctx.moveTo(x, y); ctx.lineTo(x - 3, y - dir * 5); ctx.lineTo(x + 3, y - dir * 5); ctx.closePath(); ctx.fill();
}
function tri(ctx, x, y, dir) { ctx.beginPath(); ctx.moveTo(x, y); ctx.lineTo(x - 5, y - dir * 6); ctx.lineTo(x + 5, y - dir * 6); ctx.closePath(); ctx.fill(); }
function roundRect(ctx, x, y, w, h, r) {
  ctx.beginPath(); ctx.moveTo(x + r, y); ctx.arcTo(x + w, y, x + w, y + h, r); ctx.arcTo(x + w, y + h, x, y + h, r);
  ctx.arcTo(x, y + h, x, y, r); ctx.arcTo(x, y, x + w, y, r); ctx.closePath();
}
