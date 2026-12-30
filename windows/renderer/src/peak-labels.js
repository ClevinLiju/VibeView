// "Peaks": the positions of the bands written on the plot (IR, Raman, VCD, UV-Vis, ECD, NMR), for every band taller than a
// share of the tallest one. The chart places them without overlaps (chart.js drawPeaks), on the screen and in exported pictures.
import { h } from './dom.js';

const KEY = 'vibeview.spectrum.peaks';
export const peakSettings = { on: false, percent: 5 };
try {
  const s = JSON.parse(localStorage.getItem(KEY) || '{}');
  if (typeof s?.on === 'boolean') peakSettings.on = s.on;
  if (s?.percent >= 0 && s.percent <= 100) peakSettings.percent = s.percent;
} catch { /* storage off */ }

/**
 * Peaks of the curve x, y (or of the sticks, without a curve) at least `percent` % as tall as the tallest, tallest first:
 * [{x, y, text}]. `baseline`: where the bands start (100 for transmittance, where they point down); a curve on a baseline of 0
 * may have bands on both sides (circular dichroism). A top is placed with the parabola through its three points.
 */
export function findPeaks({ x, y, sticks = [], baseline = 0 }, percent, format) {
  const out = [];
  if (x?.length) {
    const v = (i) => y[i] - baseline;
    for (let i = 1; i < x.length - 1; i++) {
      const a = v(i - 1), b = v(i), c = v(i + 1), s = Math.sign(b);
      if (!s || !(s * b > s * a && s * b >= s * c)) continue;
      const bend = a - 2 * b + c, t = bend ? Math.max(-0.5, Math.min(0.5, (0.5 * (a - c)) / bend)) : 0;
      out.push({ x: x[i] + t * (t < 0 ? x[i] - x[i - 1] : x[i + 1] - x[i]), y: y[i], size: Math.abs(b) });
    }
  } else for (const k of sticks) out.push({ x: k.x, y: k.height, size: Math.abs(k.height - baseline) });
  const top = out.reduce((m, p) => Math.max(m, p.size), 0);
  return out.filter((p) => top > 0 && p.size >= (top * percent) / 100).sort((p, q) => q.size - p.size).map((p) => ({ x: p.x, y: p.y, text: format(p.x) }));
}

/** The switch and the threshold; `onChange` draws the plot again. */
export function peakControls(onChange) {
  const save = () => { try { localStorage.setItem(KEY, JSON.stringify(peakSettings)); } catch { /* storage off */ } pct.hidden = !peakSettings.on; onChange(); };
  const box = h('input', { type: 'checkbox', checked: peakSettings.on, onchange: () => { peakSettings.on = box.checked; save(); } });
  const num = h('input', { type: 'number', min: 0, max: 100, step: 1, value: peakSettings.percent, 'aria-label': 'Smallest peak labelled (% of the tallest)', style: { width: '52px' },
    onchange: () => { const v = Number(num.value); if (num.value !== '' && v >= 0 && v <= 100) { peakSettings.percent = v; save(); } else num.value = peakSettings.percent; } });
  const pct = h('label.check', { hidden: !peakSettings.on, title: 'Label the bands at least this tall, in % of the tallest one' }, '≥', num, '%');
  return h('span.peak-tools', {}, h('label.check', { title: 'Write the positions of the bands on the plot (and in exported pictures)' }, box, 'Peaks'), pct);
}
