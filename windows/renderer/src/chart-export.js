// Saves an XYChart as a picture: PNG (4 × the size on screen, white background unless the app is dark) or SVG. The chart draws
// itself (chart.js paint); for SVG it draws on a small context that writes elements instead of pixels.
import { h, toast } from './dom.js';
import { api } from './api.js';
import { saveFileDialog } from './save-dialog.js';
import { cssColour } from './colour-palette.js';

const esc = (s) => String(s).replace(/[&<>"]/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' }[c]));
const n = (v) => String(Math.round(v * 100) / 100);
const measure = document.createElement('canvas').getContext('2d');

/** The part of CanvasRenderingContext2D that XYChart uses, written as SVG. */
export class SVGContext {
  constructor(w, hgt, background) {
    this.w = w; this.h = hgt; this.out = []; this.clips = 0; this.stack = [];
    this.s = { strokeStyle: '#000', fillStyle: '#000', lineWidth: 1, globalAlpha: 1, font: '10px sans-serif', textAlign: 'start', textBaseline: 'alphabetic', lineJoin: 'miter', dash: [], tf: '', clip: null };
    for (const k of Object.keys(this.s)) if (!['dash', 'tf', 'clip'].includes(k)) Object.defineProperty(this, k, { get: () => this.s[k], set: (v) => { this.s[k] = v; } });
    this.path = '';
    if (background) this.out.push(`<rect width="${n(w)}" height="${n(hgt)}" fill="${background}"/>`);
  }
  save() { this.stack.push({ ...this.s }); }
  restore() { const s = this.stack.pop(); if (s) Object.assign(this.s, s); }
  translate(x, y) { this.s.tf += `translate(${n(x)} ${n(y)})`; }
  rotate(a) { this.s.tf += `rotate(${n((a * 180) / Math.PI)})`; }
  setLineDash(d) { this.s.dash = d; }
  beginPath() { this.path = ''; }
  moveTo(x, y) { this.path += `M${n(x)} ${n(y)}`; }
  lineTo(x, y) { this.path += `${this.path ? 'L' : 'M'}${n(x)} ${n(y)}`; }
  closePath() { this.path += 'Z'; }
  rect(x, y, w, hgt) { this.path += `M${n(x)} ${n(y)}h${n(w)}v${n(hgt)}h${n(-w)}Z`; }
  arc(x, y, r) { this.path += `M${n(x - r)} ${n(y)}a${n(r)} ${n(r)} 0 1 0 ${n(2 * r)} 0a${n(r)} ${n(r)} 0 1 0 ${n(-2 * r)} 0Z`; }   // full circles only
  clip() { this.out.push(`<clipPath id="c${++this.clips}"><path d="${this.path}"/></clipPath>`); this.s.clip = `c${this.clips}`; }
  attrs() { const { tf, clip, globalAlpha: a } = this.s; return (tf ? ` transform="${tf}"` : '') + (clip ? ` clip-path="url(#${clip})"` : '') + (a < 1 ? ` opacity="${n(a)}"` : ''); }
  stroke() {
    if (!this.path) return;
    const s = this.s;
    this.out.push(`<path d="${this.path}" fill="none" stroke="${esc(s.strokeStyle)}" stroke-width="${n(s.lineWidth)}"${s.lineJoin === 'round' ? ' stroke-linejoin="round"' : ''}${s.dash.length ? ` stroke-dasharray="${s.dash.join(' ')}"` : ''}${this.attrs()}/>`);
  }
  fill() { if (this.path) this.out.push(`<path d="${this.path}" fill="${esc(this.s.fillStyle)}"${this.attrs()}/>`); }
  fillRect(x, y, w, hgt) { this.beginPath(); this.rect(x, y, w, hgt); this.fill(); }
  strokeRect(x, y, w, hgt) { this.beginPath(); this.rect(x, y, w, hgt); this.stroke(); }
  measureText(t) { measure.font = this.s.font; return measure.measureText(t); }
  fillText(t, x, y) {
    const s = this.s, size = Number(/([\d.]+)px/.exec(s.font)?.[1] || 11);
    // Baselines as offsets: not every program that opens SVG files knows dominant-baseline.
    const dy = { top: 0.88, middle: 0.35, bottom: -0.2 }[s.textBaseline] || 0;
    const anchor = { center: 'middle', right: 'end' }[s.textAlign] || 'start';
    this.out.push(`<text x="${n(x)}" y="${n(y + dy * size)}" font-family="Segoe UI, Arial, sans-serif" font-size="${n(size)}" text-anchor="${anchor}" fill="${esc(s.fillStyle)}"${this.attrs()}>${esc(t)}</text>`);
  }
  toString() {
    return `<svg xmlns="http://www.w3.org/2000/svg" width="${n(this.w)}" height="${n(this.h)}" viewBox="0 0 ${n(this.w)} ${n(this.h)}">\n${this.out.join('\n')}\n</svg>\n`;
  }
}

const background = () => (document.documentElement.dataset.uiTheme === 'dark' ? cssColour('--panel') : '') || '#ffffff';
const size = (chart) => ({ w: Math.max(480, chart.canvas.clientWidth), h: Math.max(260, chart.canvas.clientHeight) });

export function chartSVG(chart) {
  const { w, h: hgt } = size(chart);
  const ctx = new SVGContext(w, hgt, background());
  chart.paintOn(ctx, w, hgt);
  return ctx.toString();
}

/** PNG as base64, `scale` pixels per point of the plot on screen. */
export function chartPNG(chart, scale = 4) {
  const { w, h: hgt } = size(chart);
  const canvas = document.createElement('canvas');
  canvas.width = Math.round(w * scale); canvas.height = Math.round(hgt * scale);
  const ctx = canvas.getContext('2d');
  ctx.scale(scale, scale);
  ctx.fillStyle = background(); ctx.fillRect(0, 0, w, hgt);
  chart.paintOn(ctx, w, hgt);
  return canvas.toDataURL('image/png').split(',')[1];
}

/**
 * "Export…" for a chart: the file type picked in the dialog decides (PNG, SVG or CSV).
 * name(): file name without extension; csv(): the numbers, or null to leave CSV out.
 */
export function chartExportButton(chart, { name, csv = null, title = 'Save the plot as a picture (PNG, SVG) or its numbers (CSV)' }) {
  const button = h('button.btn.small.chart-export', { title, onclick: async () => {
    if (!chart.data) return;
    const p = await saveFileDialog({ title: 'Export spectrum', defaultPath: `${name()}.png`,
      filters: [{ name: 'PNG picture', extensions: ['png'] }, { name: 'SVG drawing', extensions: ['svg'] }, ...(csv ? [{ name: 'CSV table', extensions: ['csv'] }] : [])] });
    if (!p) return;
    try {
      if (/\.svg$/i.test(p)) await api.writeTextFile(p, chartSVG(chart));
      else if (csv && /\.csv$/i.test(p)) await api.writeTextFile(p, csv());
      else await api.writeFileBase64(p, chartPNG(chart));
      toast(`Saved ${p.split(/[\\/]/).pop()}`, { kind: 'ok' });
    } catch (e) { toast(`Couldn't save: ${e.message}`, { kind: 'warn' }); }
  } }, 'Export…');
  button.export = { name, png: () => chartPNG(chart), svg: () => chartSVG(chart), csv };   // smoke runs (export.js)
  return button;
}
