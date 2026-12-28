// Reads measured spectra: JCAMP-DX (.dx, .jdx) and two-column text (.csv, .txt, .tsv). No DOM here, so the readers are
// unit-tested in Node (.scratch or any script: import and call readSpectrum).
//
// Result: { x, y: Float64Array (ascending x), xUnit: 'cm-1'|'nm'|'um'|'eV'|null, yKind: one of Y_KINDS|null, peaks: bool,
//           title, notes: [str] }. null units are unknown: guessUnits fills them in for the kind of spectrum shown.

export const X_UNITS = [['cm-1', 'cm⁻¹'], ['nm', 'nm'], ['um', 'µm'], ['eV', 'eV']];
export const Y_KINDS = [['percentT', '%T'], ['fractionT', 'T (0–1)'], ['absorbance', 'Absorbance'], ['epsilon', 'ε'], ['logEpsilon', 'log ε'], ['intensity', 'Intensity']];
/** What the y values of a circular dichroism spectrum can be. [θ] in deg cm² dmol⁻¹ is 3298.2·Δε. */
export const CD_KINDS = [['deltaEpsilon', 'Δε'], ['molarEllipticity', '[θ]'], ['mdeg', 'mdeg'], ['deltaA', 'ΔA'], ['intensity', 'Other']];
const isCD = (kind) => kind === 'ecd' || kind === 'vcd';

const EV_CM = 8065.543937;

/** Converts a position between units (null when it has no meaning there, e.g. 0 cm⁻¹ in nm). */
export function convertX(v, from, to) {
  if (from === to) return v;
  const cm = from === 'cm-1' ? v : from === 'eV' ? v * EV_CM : v > 0 ? (from === 'nm' ? 1e7 : 1e4) / v : NaN;
  if (to === 'cm-1') return Number.isFinite(cm) ? cm : null;
  if (to === 'eV') return Number.isFinite(cm) ? cm / EV_CM : null;
  return cm > 0 ? (to === 'nm' ? 1e7 : 1e4) / cm : null;
}

// ---------- entry point ----------

/** Reads `text`; throws an Error with a message for the user. */
export function readSpectrum(text, name = '') {
  text = text.replace(/^\uFEFF/, '');
  const s = /^\s*##/m.test(text) && /##\s*(TITLE|JCAMP)/i.test(text) ? readJCAMP(text) : readColumns(text);
  if (!s.title) s.title = name.replace(/\.[^.]+$/, '');
  // Ascending x, without missing points.
  const order = [];
  for (let i = 0; i < s.x.length; i++) if (Number.isFinite(s.x[i]) && Number.isFinite(s.y[i])) order.push(i);
  if (order.length < (s.peaks ? 1 : 2)) throw new Error('No spectrum found in this file');
  order.sort((a, b) => s.x[a] - s.x[b]);
  return { ...s, x: Float64Array.from(order, (i) => s.x[i]), y: Float64Array.from(order, (i) => s.y[i]) };
}

/** Text of a file's bytes: UTF-16 with a byte order mark, UTF-8, or Windows-1252 when it isn't valid UTF-8. */
export function decodeText(buffer) {
  const b = new Uint8Array(buffer);
  if (b[0] === 0xff && b[1] === 0xfe) return new TextDecoder('utf-16le').decode(b);
  if (b[0] === 0xfe && b[1] === 0xff) return new TextDecoder('utf-16be').decode(b);
  try { return new TextDecoder('utf-8', { fatal: true }).decode(b); } catch { return new TextDecoder('windows-1252').decode(b); }
}

function extent(a) { let lo = Infinity, hi = -Infinity; for (const v of a) { if (v < lo) lo = v; if (v > hi) hi = v; } return [lo, hi]; }

/** Fills in unknown units from the numbers. `kind`: 'ir' | 'raman' | 'vcd' | 'uvvis' | 'ecd'. Returns {xUnit, yKind, guessed: bool}. */
export function guessUnits(s, kind) {
  let { xUnit, yKind } = s;
  // The same column titles mean other things in a CD file ("A" is ΔA) and the CD kinds mean nothing elsewhere.
  if (yKind && CD_KINDS.some(([v]) => v === yKind) !== isCD(kind) && yKind !== 'intensity') yKind = isCD(kind) ? { epsilon: 'deltaEpsilon', absorbance: 'deltaA' }[yKind] || null : null;
  const guessed = !xUnit || !yKind;
  const [x0, x1] = extent(s.x);
  if (!xUnit) {
    if (kind === 'uvvis' || kind === 'ecd') xUnit = x1 < 20 ? 'eV' : x1 > 3500 ? 'cm-1' : 'nm';
    else xUnit = kind === 'ir' && x1 <= 60 && x0 > 0 ? 'um' : 'cm-1';
  }
  if (!yKind) {
    if (kind === 'raman') yKind = 'intensity';
    else if (isCD(kind)) yKind = kind === 'vcd' ? 'deltaA' : 'mdeg';
    else if (kind === 'uvvis') yKind = extent(s.y)[1] > 50 ? 'epsilon' : 'absorbance';
    else {
      // The baseline is where most points are: near the top for transmittance, near the bottom for absorbance.
      const [lo, hi] = extent(s.y);
      const mid = Float64Array.from(s.y).sort()[s.y.length >> 1];
      yKind = !s.peaks && hi > lo && (mid - lo) / (hi - lo) > 0.5 ? (hi > 2 ? 'percentT' : 'fractionT') : 'absorbance';
    }
  }
  return { xUnit, yKind, guessed };
}

function xUnitOf(label) {
  const t = String(label || '').replace(/⁻¹/g, '-1').replace(/[µμ]/g, 'u');
  if (/cm\s*\^?\s*\(?\s*-\s*1|1\s*\/\s*cm|wave\s*num|raman\s*shift|kayser/i.test(t)) return 'cm-1';
  if (/micro\s*met|micron|\bum\b/i.test(t)) return 'um';
  if (/nano\s*met|\bnm\b|wave\s*length/i.test(t)) return 'nm';
  if (/\bev\b|electron\s*-?\s*volt/i.test(t)) return 'eV';
  return null;
}
function yKindOf(label, values) {
  const t = String(label || '');
  const top = values.length ? extent([...values].filter(Number.isFinite))[1] : 0;
  if (/mdeg|milli\s*deg/i.test(t)) return 'mdeg';
  if (/\[\s*(θ|theta)\s*\]|molar\s*ellip|deg\W*cm/i.test(t)) return 'molarEllipticity';
  if (/(Δ|∆|delta|\bd)\s*[-_]?\s*(ε|eps)/i.test(t)) return 'deltaEpsilon';
  if (/(Δ|∆|delta)\s*[-_]?\s*(a\b|abs)/i.test(t)) return 'deltaA';
  if (/ellip|\bcd\b/i.test(t)) return 'mdeg';
  if (/trans|%\s*t\b|^\s*t\s*$|\bt\s*[[(]?\s*%/i.test(t)) return top > 2 ? 'percentT' : 'fractionT';
  if (/log\w*[\s.(]*(ε|e\b|eps|molar|abs|ext)/i.test(t)) return 'logEpsilon';
  if (/ε|epsilon|extinction|molar\s*abs|m-1\s*cm-1|l\s*\/?\s*\(?mol/i.test(t)) return 'epsilon';
  if (/absorb|\babs\b|optical\s*dens|^\s*(a|od)\s*$|a\.\s*u\.|micromol/i.test(t)) return 'absorbance';
  if (/raman|intens|counts|arbitrary|scatter|\bcps\b/i.test(t)) return 'intensity';
  return null;
}

// ---------- two columns ----------

const NUM = /^[+-]?(\d+\.?\d*|\.\d+)([eEdD][+-]?\d+)?$/;
const NUM_COMMA = /^[+-]?(\d+,\d*|,\d+)([eE][+-]?\d+)?$/;
const number = (f, comma) => {
  const t = f.trim();
  if (NUM.test(t)) return Number(t.replace(/[dD]/, 'e'));
  return comma && NUM_COMMA.test(t) ? Number(t.replace(',', '.')) : NaN;
};

/** One line's fields and whether a comma in them is a decimal comma. */
function fields(line) {
  if (line.includes('"')) {   // quoted fields: "4000,5","0,98"
    const out = []; let cur = '', q = false;
    const sep = /"\s*;|;\s*"/.test(line) ? ';' : line.includes('\t') ? '\t' : ',';
    for (const ch of line) { if (ch === '"') q = !q; else if (ch === sep && !q) { out.push(cur); cur = ''; } else cur += ch; }
    return [[...out, cur], true];
  }
  if (line.includes(';')) return [line.split(';'), true];
  if (line.includes('\t')) return [line.split('\t'), true];
  const words = line.trim().split(/\s+/);
  // "4000,5 0,98" is two numbers with decimal commas; "4000, 0.98" and "4000,0.98" are separated by the comma.
  if (words.length > 1 && !words.some((w) => w.endsWith(',') || w.startsWith(','))) return [words, true];
  if (line.includes(',')) return [line.split(','), false];
  return [words, false];
}

export function readColumns(text) {
  const x = [], y = [], notes = [], header = [];
  let columns = 0, skipped = 0;
  for (const raw of text.split(/\r\n|\r|\n/)) {
    const line = raw.trim();
    if (!line) continue;
    const [f, comma] = fields(line);
    const v = f.map((t) => number(t, comma));
    if (f.length >= 2 && Number.isFinite(v[0]) && Number.isFinite(v[1])) {
      x.push(v[0]); y.push(v[1]);
      columns = Math.max(columns, v.filter(Number.isFinite).length);
    } else if (!x.length) header.push(f);
    else skipped++;
  }
  if (x.length < 2) throw new Error('No two columns of numbers found. The file needs x and y values on each line.');
  if (columns > 2) notes.push(`${columns} columns in the file: the first two are used.`);
  if (skipped) notes.push(`${skipped} line${skipped === 1 ? '' : 's'} without numbers skipped.`);
  // Units: a header with one title per column ("Wavenumber (cm-1);%T"), last one before the data first.
  let xUnit = null, yKind = null;
  for (const f of header.reverse()) {
    if (f.length < 2) continue;
    xUnit ||= xUnitOf(f[0]); yKind ||= yKindOf(f[1], y);
  }
  return { x, y, xUnit, yKind, peaks: false, title: '', notes };
}

// ---------- JCAMP-DX (4.24 / 5.0x) ----------

const SQZ = '@ABCDEFGHI', SQZ_NEG = 'abcdefghi', DIF = '%JKLMNOPQR', DIF_NEG = 'jklmnopqr', DUP = 'STUVWXYZs';

/**
 * The numbers of one data line: [{type: 'abs'|'dif'|'dup', value}]. `packed`: the data uses the ASDF forms, where E and e
 * are digits (5 and −5) unless a signed exponent follows.
 */
export function asdfTokens(line, packed) {
  const out = [];
  let i = 0;
  const digits = () => { const s = i; while (i < line.length && /[\d.]/.test(line[i])) i++; return line.slice(s, i); };
  while (i < line.length) {
    const ch = line[i];
    if (/[\d.+-]/.test(ch)) {
      i++;
      let t = ch + digits();
      const e = (packed ? /^[eE][+-]\d{1,3}(?!\d)/ : /^[eE][+-]?\d{1,3}(?!\d)/).exec(line.slice(i));
      if (e) { t += e[0]; i += e[0].length; }
      const v = Number(t);
      if (Number.isFinite(v)) out.push({ type: 'abs', value: v });
      continue;
    }
    i++;
    if (ch === '?') { out.push({ type: 'abs', value: NaN }); continue; }
    let k;
    if ((k = SQZ.indexOf(ch)) >= 0) out.push({ type: 'abs', value: Number(k + digits()) });
    else if ((k = SQZ_NEG.indexOf(ch)) >= 0) out.push({ type: 'abs', value: -Number(k + 1 + digits()) });
    else if ((k = DIF.indexOf(ch)) >= 0) out.push({ type: 'dif', value: Number(k + digits()) });
    else if ((k = DIF_NEG.indexOf(ch)) >= 0) out.push({ type: 'dif', value: -Number(k + 1 + digits()) });
    else if ((k = DUP.indexOf(ch)) >= 0) out.push({ type: 'dup', value: Number(k + 1 + digits()) });
    // anything else separates numbers (blanks, commas, semicolons)
  }
  return out;
}

/** (X++(Y..Y)) data: {y, lines: [{x, index}], badChecks}. `index` is the point the line's x belongs to. */
export function decodeXppYY(dataLines) {
  const packed = dataLines.some((l) => /[%@A-DF-Za-df-z]/.test(l));
  const y = [], lines = [];
  let wasDif = false, badChecks = 0;
  for (const line of dataLines) {
    const tokens = asdfTokens(line, packed);
    if (!tokens.length) continue;
    let k = 1;
    lines.push({ x: tokens[0].value, index: y.length });
    let last = y.length ? y[y.length - 1] : 0, step = null;
    // After a line ending in differences, the next line repeats its last value as a check.
    if (wasDif && tokens[1]?.type === 'abs' && y.length) {
      if (Math.abs(tokens[1].value - last) > 1e-6 * Math.max(1, Math.abs(last))) badChecks++;
      last = y[y.length - 1] = tokens[1].value;
      lines[lines.length - 1].index = y.length - 1;
      k = 2;
    }
    for (; k < tokens.length; k++) {
      const t = tokens[k];
      if (t.type === 'abs') { last = t.value; step = null; y.push(last); }
      else if (t.type === 'dif') { step = t.value; last += step; y.push(last); }
      else {
        if (!(t.value <= 10_000_000)) throw new Error('Damaged JCAMP-DX data');
        for (let n = 1; n < t.value; n++) { if (step != null) last += step; y.push(last); }
      }
    }
    wasDif = step != null;
  }
  return { y, lines, badChecks };
}

export function readJCAMP(text) {
  // Labelled data records, in blocks (TITLE … END); compound files hold several.
  const blocks = [];
  let block = null, rec = null;
  for (const raw of text.split(/\r\n|\r|\n/)) {
    const line = raw.replace(/\$\$.*$/, '');
    const m = /^\s*##([^=]*)=(.*)$/.exec(line);
    if (m) {
      const label = m[1].toUpperCase().replace(/[\s\-/_]/g, '');
      if (label === 'END') { rec = null; continue; }
      if (label === 'TITLE' || !block) { block = { records: new Map() }; blocks.push(block); }
      rec = { value: m[2].trim(), lines: [] };
      if (!block.records.has(label)) block.records.set(label, rec);
    } else if (rec && line.trim()) rec.lines.push(line);
  }
  const DATA = ['XYDATA', 'XYPOINTS', 'PEAKTABLE', 'PEAKASSIGNMENTS'];
  const withData = blocks.filter((b) => DATA.some((l) => b.records.has(l)));
  const b = withData[0];
  if (!b) {
    if (blocks.some((q) => q.records.has('NTUPLES') || q.records.has('DATATABLE'))) throw new Error('This JCAMP-DX file holds NTUPLES data (NMR or multi-page), which can’t be overlaid here');
    throw new Error('This JCAMP-DX file holds no spectrum');
  }
  const notes = [];
  if (withData.length > 1) notes.push(`${withData.length} spectra in the file: the first is used.`);
  const str = (l) => b.records.get(l)?.value ?? '';
  const num = (l) => { const t = str(l).trim(); return t ? Number.parseFloat(t.includes('.') ? t : t.replace(',', '.')) : NaN; };
  const label = DATA.find((l) => b.records.has(l));
  const rec0 = b.records.get(label);
  const xf = Number.isFinite(num('XFACTOR')) && num('XFACTOR') !== 0 ? num('XFACTOR') : 1;
  const yf = Number.isFinite(num('YFACTOR')) && num('YFACTOR') !== 0 ? num('YFACTOR') : 1;
  let x = [], y = [];
  const form = rec0.value.replace(/\s/g, '').toUpperCase();
  if (/\+\+/.test(form)) {
    const d = decodeXppYY(rec0.lines);
    y = d.y.map((v) => v * yf);
    if (d.badChecks) notes.push(`${d.badChecks} line check${d.badChecks === 1 ? '' : 's'} failed: the file may be damaged.`);
    const n = y.length, first = num('FIRSTX'), last = num('LASTX'), np = num('NPOINTS');
    if (Number.isFinite(first) && Number.isFinite(last) && n > 1 && (np === n || !Number.isFinite(np))) {
      for (let i = 0; i < n; i++) x.push(first + ((last - first) * i) / (n - 1));
    } else {
      // The header doesn't fit the data: positions from the x at the start of each line.
      if (Number.isFinite(np) && np !== n) notes.push(`The header says ${np} points, the file has ${n}.`);
      const L = d.lines;
      const span = L.length > 1 ? ((L[L.length - 1].x - L[0].x) * xf) / Math.max(1, L[L.length - 1].index - L[0].index) : NaN;
      const dx = Number.isFinite(span) && span !== 0 ? span : num('DELTAX');
      if (!Number.isFinite(dx)) throw new Error('This JCAMP-DX file gives no positions for its points');
      let k = 0;
      for (let i = 0; i < n; i++) {
        while (k + 1 < L.length && L[k + 1].index <= i) k++;
        const a = L[k], c = L[k + 1];
        x.push(c && c.index > a.index ? xf * (a.x + ((c.x - a.x) * (i - a.index)) / (c.index - a.index)) : xf * a.x + dx * (i - a.index));
      }
    }
  } else {
    // (XY..XY), (XYW..XYW) or assignments (XYA): numbers in groups, one group per line or separated by semicolons.
    const width = /XYW/.test(form) ? 3 : 2;
    for (const line of [rec0.value.replace(/^\([^)]*\)/, ''), ...rec0.lines]) {
      const clean = line.replace(/<[^>]*>/g, ' ').replace(/[()]/g, ' ');
      const v = asdfTokens(clean, false).map((t) => t.value);
      if (/XYA|XYWA|XYMA/.test(form) || label === 'PEAKASSIGNMENTS') { if (v.length >= 2) { x.push(v[0] * xf); y.push(v[1] * yf); } continue; }
      for (let i = 0; i + 1 < v.length; i += width) { x.push(v[i] * xf); y.push(v[i + 1] * yf); }
    }
  }
  const xu = str('XUNITS');
  const xUnit = xUnitOf(xu);
  if (xu && !xUnit && /hz|hertz|ppm|second|minute|m\/z|kelvin|celsius/i.test(xu)) throw new Error(`This is not an infrared, Raman or UV spectrum (x axis in ${xu.toLowerCase()})`);
  return { x, y, xUnit, yKind: yKindOf(str('YUNITS'), y), peaks: label.startsWith('PEAK'), title: str('TITLE'), notes };
}

// ---------- fitting onto a computed spectrum ----------

const logOf = (t) => -Math.log10(Math.max(t, 1e-4));
/** A value as absorbance or intensity (what adds up and scales linearly). */
export function linearY(v, yKind) {
  return yKind === 'percentT' ? logOf(v / 100) : yKind === 'fractionT' ? logOf(v) : yKind === 'logEpsilon' ? 10 ** v : yKind === 'molarEllipticity' ? v / 3298.2 : v;
}

/** Whether "as measured" means something on this axis: %T from T or absorbance, ε from ε or log ε, Δε from Δε or [θ]. */
export const measuredFits = (yKind, view) => (view.percentT ? ['percentT', 'fractionT', 'absorbance'] : view.epsilon ? ['epsilon', 'logEpsilon'] : view.deltaEpsilon ? ['deltaEpsilon', 'molarEllipticity'] : []).includes(yKind);

/**
 * The spectrum in the axes of a chart. view: {xUnit, range: [lo, hi], percentT: bool, epsilon: bool, top: strongest computed
 * band (absorbance −log10 T for %T), deltaEpsilon: 0 or the plotted units per L mol⁻¹ cm⁻¹ (circular dichroism: the strongest
 * band up or down counts, and signs stay)}; match: scale the strongest band in the range to it; height: extra factor.
 * Returns {x, y} (only finite points) or null when nothing lies in the range.
 */
export function fitSpectrum(s, { xUnit, yKind, match = true, height = 1 }, view) {
  const x = [], a = [], unit = view.deltaEpsilon || 1;
  let top = 0, inside = 0;
  for (let i = 0; i < s.x.length; i++) {
    const v = convertX(s.x[i], xUnit, view.xUnit);
    const q = linearY(s.y[i], yKind);
    if (v == null || !Number.isFinite(q)) continue;
    x.push(v); a.push(q);
    if (v >= view.range[0] && v <= view.range[1]) { inside++; const size = view.deltaEpsilon ? Math.abs(q) : q; if (size > top) top = size; }
  }
  if (!inside) return null;
  const k = (match || !measuredFits(yKind, view)) && top > 0 ? (view.top > 0 ? view.top : 1) / top : unit;
  const y = a.map((q) => (view.percentT ? 100 * 10 ** (-q * k * height) : q * k * height));
  return { x, y };
}
