// The number beside a slider, editable (macOS Window/SliderValueField.swift): type a value and press Enter (or click
// away) to set it exactly, Esc to take the typing back. Shows value × scale (scale 100 for percentages), clamps what
// is typed to [min, max] in value units, and accepts a trailing unit or %, and a decimal comma.
//
//   const out = sliderValueField({ value, min, max, digits, scale, suffix, label, commit: (v) => … });
//   out.show(v)   // follow the slider (ignored while the user is typing in the field)
//
// `commit(v)` runs only for a value that was typed; merely focusing and leaving the field changes nothing (the shown
// text is rounded). The pure parts (parseSliderValue, formatSliderValue) have no DOM and are checked under Node.

/** The number at the start of `text` (sign, digits, one decimal point or comma, exponent) divided by `scale`; null if none. */
export function parseSliderValue(text, scale = 1) {
  const t = String(text).trim().replace(/,/g, '.').replace(/^\u2212/, '-');
  const m = /^[-+]?(\d+\.?\d*|\.\d+)([eE][-+]?\d+)?/.exec(t);
  const v = m ? Number(m[0]) : NaN;
  return Number.isFinite(v) ? v / scale : null;
}

/** `value` as shown: value × scale with `digits` decimals (a number or value → number) and the unit. */
export function formatSliderValue(value, { digits = 2, scale = 1, suffix = '' } = {}) {
  if (!Number.isFinite(value)) return '';
  const s = (value * scale).toFixed(typeof digits === 'function' ? digits(value) : digits);
  return !suffix ? s : suffix === '%' ? `${s}%` : `${s} ${suffix}`;
}

export function clampSliderValue(v, min = -Infinity, max = Infinity) { return Math.min(Math.max(v, min), max); }

export function sliderValueField({ value, min, max, digits = 2, scale = 1, suffix = '', label = '', width, commit } = {}) {
  const el = document.createElement('input');
  el.type = 'text';
  el.className = 'sv-field';
  el.spellcheck = false;
  el.setAttribute('inputmode', 'decimal');
  el.dataset.decimal = '1';   // main.js: a typed ',' becomes '.'
  el.title = 'Type a value and press Enter';
  if (label) el.setAttribute('aria-label', `${label} value`);
  if (width) el.style.width = `${width}px`;
  let current = value, typed = false;
  const fmt = () => formatSliderValue(current, { digits, scale, suffix });
  const revert = () => { typed = false; el.value = fmt(); };
  const apply = () => {
    if (!typed) return;
    const v = parseSliderValue(el.value, scale);
    if (v != null) { current = clampSliderValue(v, min, max); typed = false; el.value = fmt(); commit?.(current); } else revert();
  };
  // Esc with something typed only takes the typing back (the dialog or popover around it stays); window capture runs
  // before their document listeners.
  const onEscape = (e) => { if (e.key === 'Escape' && e.target === el && typed) { e.preventDefault(); e.stopPropagation(); revert(); el.select(); } };
  el.addEventListener('focus', () => { window.addEventListener('keydown', onEscape, true); el.select(); });
  el.addEventListener('blur', () => { window.removeEventListener('keydown', onEscape, true); apply(); });
  el.addEventListener('input', () => { typed = true; });
  el.addEventListener('change', (e) => e.stopPropagation());   // not a setting of its own: commit() reports it
  el.addEventListener('keydown', (e) => {
    if (e.key === 'Escape') return;
    e.stopPropagation();   // digits and letters are not the app's shortcuts
    if (e.key === 'Enter') { e.preventDefault(); apply(); el.select(); }
  });
  el.show = (v) => { current = v; if (!typed || document.activeElement !== el) revert(); };
  revert();
  return el;
}
