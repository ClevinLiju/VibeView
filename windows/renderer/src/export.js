// File > Export: structure formats (engine doc.exportAs), images (PNG/JPEG), animations (GIF, WebM/MP4) of
// trajectories, vibrational modes and turntable spins, and result tables as CSV.
// Files are written only to paths picked in a Save dialog (main.js keeps that allowlist).
import { h, clear, modal, select, segmented, toast, decodeF32 } from './dom.js';
import { api, request, copyImage as copyPNG } from './api.js';
import { saveFileDialog } from './save-dialog.js';
import { GifEncoder, buildPalette, frameDelays } from './gif.js';
import { RT_QUALITY, rayTraceView } from './raytrace.js';

const KCAL = 627.509474;
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const baseName = (d) => (d?.name || 'molecule').replace(/\.[^.]+$/, '');
const shortPath = (p) => p.split(/[\\/]/).pop();

function bytesToB64(bytes) {
  let s = '';
  for (let i = 0; i < bytes.length; i += 0x8000) s += String.fromCharCode.apply(null, bytes.subarray(i, i + 0x8000));
  return btoa(s);
}
function savedToast(p, extra = '') {
  toast(`Saved ${shortPath(p)}${extra}`, { kind: 'ok', action: { label: 'Show in Explorer', run: () => api.revealInExplorer(p) } });
}

// ---------------------------------------------------------------------------------------------------------
// Structure export
// ---------------------------------------------------------------------------------------------------------

/** Formats for the active document (engine list, or engine.info's write list on an older engine). */
async function structureFormats(app, d) {
  try { return (await request('doc.exportFormats', { docId: d.docId })).formats; } catch {
    const w = app.engineInfo?.formats?.write || [{ id: 'xyz', name: 'XYZ', extensions: ['xyz'] }];
    return w.map((f) => ({ ...f, multiFrame: false, available: true, legacy: true }));
  }
}

/** Text of a structure export. opts: {format, frames: 'current'|'all'|[k], atoms: [i]|null, energies, volume}. */
export async function exportStructureText(d, opts, legacy = false) {
  if (legacy) return request('doc.export', { docId: d.docId, format: opts.format });
  return request('doc.exportAs', { docId: d.docId, ...opts });
}

function buildStructurePane(app, d, ctx) {
  const pane = h('div.export-pane');
  const sel = [...(d.selection || [])].sort((a, b) => a - b);
  const nFrames = d.summary.frameCount || 1;
  const st = app.settings.exportStructure || (app.settings.exportStructure = { format: 'xyz', frames: 'current', energies: true });
  let formats = [];
  const fmtSel = h('select', { style: { minWidth: '260px' } });
  const framesSeg = segmented([{ value: 'current', label: 'Current structure' }, { value: 'all', label: `All ${nFrames} frames` }], st.frames, (v) => { st.frames = v; refresh(); });
  const selOnly = h('input', { type: 'checkbox', checked: false, onchange: () => refresh() });
  const energies = h('input', { type: 'checkbox', checked: st.energies !== false, onchange: () => { st.energies = energies.checked; refresh(); } });
  const volSel = h('select');
  const note = h('div.hint', { style: { fontSize: '12px', color: 'var(--text-2)', minHeight: '16px' } });
  const preview = h('textarea', { readOnly: true, 'aria-label': 'Preview', spellcheck: false, style: { width: '100%', height: '210px', fontFamily: 'Consolas, "Cascadia Mono", monospace', fontSize: '11.5px', whiteSpace: 'pre', resize: 'vertical' } });
  const rowFrames = h('div.row', {}, h('label', { style: { width: '90px' } }, 'Frames'), framesSeg);
  const rowEnergies = h('label.check', {}, energies, 'Write frame energies (title line / SD data)');
  const rowSel = h('label.check', {}, selOnly, `Selected atoms only (${sel.length})`);
  const rowVol = h('div.row', {}, h('label', { style: { width: '90px' } }, 'Volume'), volSel);
  pane.append(
    h('div.row', {}, h('label', { style: { width: '90px' } }, 'Format'), fmtSel),
    rowFrames, rowSel, rowEnergies, rowVol, note,
    h('div', { style: { fontSize: '12px', color: 'var(--text-2)', margin: '6px 0 2px' } }, 'Preview'), preview);
  let timer = null;
  const current = () => formats.find((f) => f.id === fmtSel.value) || formats[0];
  const params = () => {
    const f = current();
    const p = { format: f.id, energies: energies.checked };
    p.frames = f.multiFrame && nFrames > 1 ? st.frames : 'current';
    if (selOnly.checked && sel.length) p.atoms = sel;
    if (f.id === 'cube' && volSel.value) p.volume = volSel.value;
    return p;
  };
  function refresh() {
    const f = current(); if (!f) return;
    st.format = f.id; app.saveSettingsSoon();
    rowFrames.hidden = !(f.multiFrame && nFrames > 1);
    rowSel.hidden = !sel.length || f.legacy;
    rowEnergies.hidden = !(['xyz', 'sdf'].includes(f.id) && (nFrames > 1 || d.summary.hasResult));
    rowVol.hidden = f.id !== 'cube' || !(f.volumes?.length > 1);
    const notes = [];
    if (f.note) notes.push(f.note);
    if (/Input$/.test(f.id)) notes.push('Default job (B3LYP single point). For a real job use Calculate > Calculation Setup.');
    if (!f.multiFrame && nFrames > 1) notes.push('This format holds one structure: the current one is written.');
    note.textContent = notes.join(' · ');
    clearTimeout(timer);
    timer = setTimeout(async () => {
      if (f.available === false) { preview.value = f.note || 'Not available for this document'; return; }
      try {
        const r = await exportStructureText(d, params(), f.legacy);
        const lines = r.text.split('\n');
        preview.value = lines.slice(0, 80).join('\n') + (lines.length > 80 ? `\n… (${lines.length} lines)` : '');
      } catch (e) { preview.value = e.message; }
    }, 120);
  }
  fmtSel.addEventListener('change', refresh);
  (async () => {
    formats = await structureFormats(app, d);
    clear(fmtSel).append(...formats.map((f) => h('option', { value: f.id, disabled: f.available === false, selected: f.id === st.format }, `${f.name} (*.${f.extensions[0]})${f.available === false ? ' – n/a' : ''}`)));
    if (!current() || current().available === false) fmtSel.value = 'xyz';
    const cube = formats.find((f) => f.id === 'cube');
    clear(volSel).append(...(cube?.volumes || []).map((v) => h('option', { value: v }, v)));
    refresh();
  })();
  ctx.run = async () => {
    const f = current(); if (!f || f.available === false) return;
    const exts = f.extensions || ['txt'];
    const p = await saveFileDialog({ title: `Export ${f.name}`, defaultPath: `${baseName(d)}.${exts[0]}`, filters: [{ name: f.name, extensions: exts }, { name: 'All files', extensions: ['*'] }] });
    if (!p) return;
    try {
      const r = await exportStructureText(d, params(), f.legacy);
      await api.writeTextFile(p, r.text);
      savedToast(p, r.frameCount > 1 ? ` (${r.frameCount} frames)` : '');
      ctx.close();
    } catch (e) { app.error('Export failed', e); }
  };
  ctx.runLabel = 'Export…';
  return pane;
}

// ---------------------------------------------------------------------------------------------------------
// Image export (PNG / JPEG)
// ---------------------------------------------------------------------------------------------------------

async function dataURLToCanvas(url, W, H, canvas) {
  const img = new Image();
  img.src = url;
  await img.decode();
  const c = canvas || document.createElement('canvas');
  if (c.width !== W || c.height !== H) { c.width = W; c.height = H; }
  const g = c.getContext('2d', { willReadFrequently: true });
  g.clearRect(0, 0, W, H);
  g.imageSmoothingQuality = 'high';
  g.drawImage(img, 0, 0, W, H);
  return c;
}

/** The viewport at W×H on a canvas: rendered up to `supersample`× larger and filtered down, for smooth edges. */
function renderSupersampled(vp, W, H, { transparent = false, supersample = 2 } = {}) {
  // Within the GPU's texture limit, and about 40 Mpx: the 4× MSAA half-float target alone takes 32 bytes a pixel.
  const maxTex = vp.renderer?.capabilities?.maxTextureSize || 8192;
  const k = Math.max(1, Math.min(supersample, Math.floor(maxTex / Math.max(W, H)), Math.floor(Math.sqrt(40e6 / (W * H)))));
  return dataURLToCanvas(vp.exportPNG(W * k, H * k, { transparent }), W, H);
}

/** Cuts the empty margins off a transparent picture, all but 2 %, and puts `background` (null: nothing) behind it. */
function cropToDrawing(c, background) {
  const W = c.width, H = c.height;
  const px = c.getContext('2d', { willReadFrequently: true }).getImageData(0, 0, W, H).data;
  let x0 = W, y0 = H, x1 = -1, y1 = -1;
  for (let y = 0, k = 3; y < H; y++) for (let x = 0; x < W; x++, k += 4) if (px[k]) { if (x < x0) x0 = x; if (x > x1) x1 = x; if (y < y0) y0 = y; y1 = y; }
  if (x1 < 0) { x0 = y0 = 0; x1 = W - 1; y1 = H - 1; }   // nothing in view
  const w = x1 - x0 + 1, hgt = y1 - y0 + 1, m = Math.round(0.02 * Math.max(w, hgt));
  const out = document.createElement('canvas'); out.width = w + 2 * m; out.height = hgt + 2 * m;
  const g = out.getContext('2d', { willReadFrequently: true });
  if (background) { g.fillStyle = background; g.fillRect(0, 0, out.width, out.height); }
  g.drawImage(c, m - x0, m - y0);
  return out;
}
const sceneColour = (vp) => '#' + vp.backgroundColor().getHexString();

/** The view as a canvas; with `crop` it is smaller than width × height. */
async function renderPicture(vp, { width, height, transparent = false, crop = false }) {
  const c = await renderSupersampled(vp, width, height, { transparent: transparent || crop });
  return crop ? cropToDrawing(c, transparent ? null : sceneColour(vp)) : c;
}

const pictureDefaults = (vp) => ({ width: Math.round(vp.width * 2), height: Math.round(vp.height * 2), format: 'png', transparent: false, quality: 92 });

/** Edit ▸ Copy Image: the view on the clipboard, as the Export dialog was last set (size, transparency, crop). Never ray-traced. */
export async function copyView(app, s = null) {
  const vp = app.viewport;
  if (!app.active?.molecule?.atoms?.length) { toast('Nothing to copy: the document is empty', { kind: 'warn' }); return; }
  if (!s) { s = app.settings.exportImage2 || pictureDefaults(vp); s = { ...s, height: Math.max(64, Math.round((s.width * vp.height) / vp.width)) }; }   // the window's shape now
  try {
    const c = await renderPicture(vp, { ...s, transparent: s.transparent && s.format === 'png' });
    await copyPNG(c.toDataURL('image/png').split(',')[1]);
    app.status(`Image copied (${c.width}×${c.height})`);
  } catch (e) { app.error('Could not copy the image', e); }
}

/** Encodes a canvas as PNG / JPEG / TIFF bytes (dpi written into the file when given). */
export async function encodeCanvas(canvas, format, { quality = 0.92, dpi = 0, transparent = false } = {}) {
  const W = canvas.width, H = canvas.height;
  if (format === 'tiff') return encodeTIFF(canvas.getContext('2d', { willReadFrequently: true }).getImageData(0, 0, W, H).data, W, H, { alpha: transparent, dpi: dpi || 300 });
  let src = canvas;
  if (format === 'jpeg') {
    // JPEG has no alpha: flatten over white (a transparent ray trace only happens for PNG/TIFF anyway).
    src = document.createElement('canvas'); src.width = W; src.height = H;
    const g = src.getContext('2d'); g.fillStyle = '#fff'; g.fillRect(0, 0, W, H); g.drawImage(canvas, 0, 0);
  }
  const mime = format === 'jpeg' ? 'image/jpeg' : 'image/png';
  const blob = await new Promise((res, rej) => src.toBlob((b) => (b ? res(b) : rej(new Error('image encoding failed'))), mime, quality));
  const bytes = new Uint8Array(await blob.arrayBuffer());
  return format === 'jpeg' ? jpegWithDPI(bytes, dpi) : pngWithDPI(bytes, dpi);
}

function rayTraceStatus(p, W, H, r) {
  let msg = `Ray-traced ${shortPath(p)} (${W}×${H}, ${r.samples} samples) in ${r.seconds.toFixed(1)} s`;
  if (r.omitted?.length) msg += ' · not drawn: ' + r.omitted.join(', ');
  return msg;
}

function buildImagePane(app, d, ctx) {
  const vp = app.viewport;
  const s = app.settings.exportImage2 || pictureDefaults(vp);
  const w = h('input', { type: 'number', min: 64, max: 8192, value: s.width, 'aria-label': 'Width', style: { width: '86px' } });
  const hh = h('input', { type: 'number', min: 64, max: 8192, value: s.height, 'aria-label': 'Height', style: { width: '86px' } });
  const keep = h('input', { type: 'checkbox', checked: true });
  const transparent = h('input', { type: 'checkbox', checked: !!s.transparent });
  const crop = h('input', { type: 'checkbox', checked: !!s.crop });
  const quality = h('input', { type: 'number', min: 40, max: 100, value: s.quality || 92, 'aria-label': 'JPEG quality', style: { width: '60px' } });
  // Ray-traced (macOS 6c6b59a): exact spheres and cylinders, soft shadows, ambient occlusion; runs in the background.
  const raytrace = h('input', { type: 'checkbox', checked: !!s.raytrace });
  let rtSamples = s.rtSamples || 16;
  const rtQuality = segmented(RT_QUALITY, rtSamples, (v) => { rtSamples = v; });
  const rowRT = h('div.row', { title: 'Exact spheres and cylinders with soft shadows and ambient occlusion. Takes seconds to minutes; progress shows in the status bar (with Cancel). Labels and measurements are drawn over the picture.' },
    h('label.check', {}, raytrace, 'Ray-traced'), rtQuality);
  const aspect = vp.width / vp.height;
  w.addEventListener('input', () => { if (keep.checked) hh.value = Math.round(Number(w.value) / aspect); });
  hh.addEventListener('input', () => { if (keep.checked) w.value = Math.round(Number(hh.value) * aspect); });
  let format = s.format || 'png';
  const rowT = h('label.check', {}, transparent, 'Transparent background (PNG only)');
  const rowQ = h('div.row', {}, h('label', {}, 'JPEG quality'), quality, h('span', {}, '%'));
  const upd = () => { transparent.disabled = format !== 'png'; rowQ.hidden = format !== 'jpeg'; };
  const fmt = segmented([{ value: 'png', label: 'PNG' }, { value: 'jpeg', label: 'JPEG' }], format, (v) => { format = v; upd(); });
  const presets = h('div.btn-row', {}, [1, 2, 3, 4].map((k) => h('button.btn.small', { onclick: () => { w.value = Math.round(vp.width * k); hh.value = Math.round(vp.height * k); } }, `${k}×`)),
    h('button.btn.small', { onclick: () => { w.value = 1920; hh.value = keep.checked ? Math.round(1920 / aspect) : 1080; } }, '1920 wide'),
    h('button.btn.small', { onclick: () => { w.value = 3000; hh.value = keep.checked ? Math.round(3000 / aspect) : 2000; } }, '3000 wide (print)'));
  upd();
  /** The dialog's settings, kept for the next time. */
  const chosen = () => {
    const W = Math.max(64, Math.min(8192, Number(w.value) || 1600)), H = Math.max(64, Math.min(8192, Number(hh.value) || 1200));
    app.settings.exportImage2 = { width: W, height: H, format, transparent: transparent.checked, crop: crop.checked, quality: Number(quality.value) || 92, raytrace: raytrace.checked, rtSamples }; app.saveSettingsSoon();
    return app.settings.exportImage2;
  };
  const copyBtn = h('button.btn', { title: 'Copy the picture, to paste into PowerPoint, Word… (not ray-traced)', onclick: () => copyView(app, chosen()) }, 'Copy image');
  ctx.run = async () => {
    const { width: W, height: H } = chosen(), tr = transparent.checked && format === 'png', cut = crop.checked, q = (Number(quality.value) || 92) / 100;
    const ext = format === 'png' ? 'png' : 'jpg';
    const p = await saveFileDialog({ title: 'Export Image', defaultPath: `${baseName(d)}.${ext}`, filters: [format === 'png' ? { name: 'PNG image', extensions: ['png'] } : { name: 'JPEG image', extensions: ['jpg', 'jpeg'] }] });
    if (!p) return;
    if (raytrace.checked) {
      // In the background, like macOS: the dialog closes, the status bar shows progress and Cancel.
      ctx.close();
      const background = tr ? null : sceneColour(vp);   // (the view may change while it is traced)
      try {
        const r = await rayTraceView(app, { width: W, height: H, samples: rtSamples, transparent: tr || cut, label: shortPath(p) });
        const c = cut ? cropToDrawing(r.canvas, background) : r.canvas;
        await api.writeFileBase64(p, bytesToB64(await encodeCanvas(c, format, { quality: q, transparent: tr })));
        savedToast(p, ` (ray-traced, ${c.width}×${c.height}, ${r.samples} samples, ${r.seconds.toFixed(1)} s)`);
        app.status?.(rayTraceStatus(p, c.width, c.height, r));
      } catch (e) { if (e.code === 'cancelled') app.status?.('Ray tracing cancelled'); else app.error('Ray-traced export failed', e); }
      return;
    }
    try {
      const c = await renderPicture(vp, { width: W, height: H, transparent: tr, crop: cut });
      await api.writeFileBase64(p, bytesToB64(await encodeCanvas(c, format, { quality: q, transparent: tr })));
      savedToast(p, ` (${c.width}×${c.height})`);
      ctx.close();
    } catch (e) { app.error('Image export failed', e); }
  };
  ctx.runLabel = 'Export…';
  return h('div.export-pane', {},
    h('div.row', {}, h('label', { style: { width: '90px' } }, 'Format'), fmt),
    h('div.row', {}, h('label', { style: { width: '90px' } }, 'Size'), w, h('span', {}, '×'), hh, h('span', {}, 'px')),
    h('label.check', {}, keep, 'Keep the window\'s aspect ratio'), rowT,
    h('label.check', { title: 'Cut off the empty margins. The picture gets smaller than the size above.' }, crop, 'Crop to the molecule'), rowQ, rowRT,
    h('div', { style: { margin: '8px 0 4px', fontSize: '12px', color: 'var(--text-2)' } }, 'Presets'), presets,
    h('div.btn-row', { style: { marginTop: '12px' } }, copyBtn));
}

// ---------------------------------------------------------------------------------------------------------
// Animation: frame sources, offscreen rendering, GIF / video encoding
// ---------------------------------------------------------------------------------------------------------

function measure(P, m) {
  const a = m.atoms.map((i) => P[i]);
  if (a.some((p) => !p)) return null;
  const sub = (p, q) => [p.x - q.x, p.y - q.y, p.z - q.z];
  const dot = (u, v) => u[0] * v[0] + u[1] * v[1] + u[2] * v[2];
  const cross = (u, v) => [u[1] * v[2] - u[2] * v[1], u[2] * v[0] - u[0] * v[2], u[0] * v[1] - u[1] * v[0]];
  const len = (u) => Math.sqrt(dot(u, u));
  if (a.length === 2) return len(sub(a[0], a[1]));
  if (a.length === 3) { const u = sub(a[0], a[1]), v = sub(a[2], a[1]); return (Math.acos(Math.max(-1, Math.min(1, dot(u, v) / (len(u) * len(v) || 1)))) * 180) / Math.PI; }
  const b1 = sub(a[1], a[0]), b2 = sub(a[2], a[1]), b3 = sub(a[3], a[2]);
  const n1 = cross(b1, b2), n2 = cross(b2, b3);
  const m1 = cross(n1, b2.map((x) => x / (len(b2) || 1)));
  return (-Math.atan2(dot(m1, n2), dot(n1, n2)) * 180) / Math.PI; // IUPAC sign, as the engine
}

/** What can be animated for this document. */
export async function animationSources(app, d) {
  const out = [];
  if ((d.summary.frameCount || 1) > 1) out.push({ id: 'trajectory', label: `Trajectory (${d.summary.frameCount} frames)` });
  if ((d.summary.modeCount || 0) > 0) out.push({ id: 'vibration', label: 'Vibrational mode' });
  if (d.molecule?.atoms?.length) out.push({ id: 'spin', label: 'Turntable (360° rotation)' });
  return out;
}

async function loadModes(d) {
  return d.cache.modesResult || (d.cache.modesResult = await request('analysis.modes', { docId: d.docId }));
}

/**
 * Builds the frame list: [{positions: [[x,y,z]] | null, molecule: Molecule | null, rotate: radians, caption, index}].
 * opts: {source, mode, cycleFrames, cycles, amplitude, step, pingpong, spinFrames, spinAxis, bonds}
 */
async function buildFrames(app, d, opts, onProgress) {
  const frames = [];
  const info = { captionLines: [], energies: null };
  if (opts.source === 'trajectory') {
    const n = d.summary.frameCount;
    const f = await request('doc.frames', { docId: d.docId }).catch(() => ({ energies: [] }));
    // One energy per frame where the engine knows them (also those in the comment lines of an XYZ file), null for the others.
    let e = f.frameEnergies?.some((x) => x != null) ? f.frameEnergies : f.energies || [];
    if (e.length > n) e = e.slice(e.length - n);
    const off = n - e.length; // energies cover the last frames
    const step = Math.max(1, opts.step | 0);
    const ks = []; for (let k = 0; k < n; k += step) ks.push(k);
    if (ks[ks.length - 1] !== n - 1) ks.push(n - 1);
    const mols = new Map();
    for (let j = 0; j < ks.length; j++) {
      if (opts.cancelled?.()) throw new Error('cancelled');
      mols.set(ks[j], await request('doc.molecule', { docId: d.docId, frame: ks[j] }));
      onProgress?.(`Reading frames ${j + 1}/${ks.length}`, (j + 1) / ks.length * 0.1);
    }
    const energyOf = (k) => (k - off >= 0 && k - off < e.length ? e[k - off] : null);
    const valid = e.filter((x) => x != null);
    info.energies = valid.length > 1 ? ks.map((k) => energyOf(k)) : null;
    const e0 = energyOf(0) ?? valid[0];
    let order = ks.map((k, j) => ({ k, j }));
    if (opts.pingpong && order.length > 2) order = order.concat(order.slice(1, -1).reverse());
    for (const { k, j } of order) {
      const m = mols.get(k);
      const E = energyOf(k);
      const cap = [`Frame ${k + 1} / ${n}`];
      if (E != null) cap.push(`E = ${E.toFixed(6)} Eh   ΔE = ${((E - e0) * KCAL).toFixed(2)} kcal/mol`);
      frames.push({ molecule: m, positions: m.atoms.map((a) => a.pos), caption: cap, plotIndex: j });
    }
  } else if (opts.source === 'vibration') {
    const r = await loadModes(d);
    const mode = r.modes.find((m) => m.index === opts.mode) || r.modes[0];
    if (!mode) throw new Error('No vibrational modes');
    const geo = r.geometry && r.geometry.atoms.length === mode.displacements.length ? r.geometry : d.molecule;
    if (geo.atoms.length !== mode.displacements.length) {
      throw new Error(`The vibrational modes have ${mode.displacements.length} atoms but the structure now has ${geo.atoms.length}: undo the edits (or reopen the file) to animate them.`);
    }
    let maxLen = 0; for (const v of mode.displacements) maxLen = Math.max(maxLen, Math.hypot(...v));
    const k = maxLen > 1e-9 ? (opts.amplitude ?? 0.5) / maxLen : 0;
    const N = Math.max(4, opts.cycleFrames | 0 || 24);
    const freq = mode.frequency < 0 ? `${Math.abs(mode.frequency).toFixed(1)}i` : mode.frequency.toFixed(1);
    const cap = [`Mode ${mode.index + 1}: ${freq} cm⁻¹${mode.symmetry ? ` (${mode.symmetry})` : ''}`];
    if (mode.label && !/cm/.test(mode.label)) cap.push(mode.label);
    for (let c = 0; c < Math.max(1, opts.cycles | 0 || 1); c++) {
      for (let i = 0; i < N; i++) {
        const s = Math.sin((2 * Math.PI * i) / N) * k;
        frames.push({ molecule: geo, positions: geo.atoms.map((a, j) => [a.pos[0] + mode.displacements[j][0] * s, a.pos[1] + mode.displacements[j][1] * s, a.pos[2] + mode.displacements[j][2] * s]), caption: cap });
      }
    }
    info.mode = mode; info.geometry = geo;
  } else {
    const N = Math.max(8, opts.spinFrames | 0 || 36);
    for (let i = 0; i < N; i++) frames.push({ molecule: null, positions: null, rotate: (2 * Math.PI) / N, caption: [] });
  }
  return { frames, info };
}

/** Draws caption lines and an optional energy-profile inset onto a 2D context. */
function drawCaption(g, W, H, frame, info, opts, fg) {
  const fs = Math.max(11, Math.round(Math.min(W, H) / 30));
  g.save();
  g.font = `600 ${fs}px "Segoe UI", system-ui, sans-serif`;
  g.textBaseline = 'bottom'; g.textAlign = 'left';
  g.lineJoin = 'round'; g.lineWidth = Math.max(2, fs / 5);
  const halo = fg === '#f2f2f2' || fg === '#ffffff' ? 'rgba(0,0,0,0.65)' : 'rgba(255,255,255,0.8)';
  const lines = [...(opts.title ? [opts.title] : []), ...(opts.caption ? frame.caption : [])];
  let y = H - Math.round(fs * 0.6);
  for (const t of [...lines].reverse()) {
    g.strokeStyle = halo; g.strokeText(t, Math.round(fs * 0.7), y);
    g.fillStyle = fg; g.fillText(t, Math.round(fs * 0.7), y);
    y -= Math.round(fs * 1.3);
  }
  // Energy profile inset (trajectories with energies).
  const E = info.energies;
  if (opts.profile && E && frame.plotIndex != null) {
    const vals = E.filter((x) => x != null);
    const lo = Math.min(...vals), hi = Math.max(...vals);
    const pw = Math.round(W * 0.28), ph = Math.round(H * 0.18), px = W - pw - Math.round(fs * 0.7), py = H - ph - Math.round(fs * 0.7);
    g.fillStyle = halo.replace(/[\d.]+\)$/, '0.35)'); g.fillRect(px, py, pw, ph);
    g.strokeStyle = fg; g.globalAlpha = 0.5; g.lineWidth = 1; g.strokeRect(px + 0.5, py + 0.5, pw - 1, ph - 1); g.globalAlpha = 1;
    const X = (i) => px + 6 + ((pw - 12) * i) / Math.max(1, E.length - 1);
    const Y = (e) => py + ph - 6 - ((ph - 12) * (e - lo)) / (hi - lo || 1);
    g.beginPath(); let first = true;
    E.forEach((e, i) => { if (e == null) return; if (first) { g.moveTo(X(i), Y(e)); first = false; } else g.lineTo(X(i), Y(e)); });
    g.strokeStyle = '#2f7cf6'; g.lineWidth = Math.max(1.5, fs / 8); g.stroke();
    const e = E[frame.plotIndex];
    if (e != null) { g.beginPath(); g.arc(X(frame.plotIndex), Y(e), Math.max(3, fs / 4), 0, 2 * Math.PI); g.fillStyle = '#e5484d'; g.fill(); }
  }
  g.restore();
}

/**
 * Renders the animation offscreen and encodes it.
 * opts: {source, width, height, fps, loop, format: 'gif'|'webm'|'mp4', dither, caption, profile, title, holdLast(s), …buildFrames opts}
 * hooks: {onProgress(text, fraction), cancelled()} → {bytes: Uint8Array, frames, width, height, mime}
 */
export async function renderAnimation(app, d, opts, hooks = {}) {
  const vp = app.viewport;
  const W = Math.max(32, Math.min(2048, opts.width | 0)), H = Math.max(32, Math.min(2048, opts.height | 0));
  const fps = Math.max(1, Math.min(50, Number(opts.fps) || 12));
  const cancelled = hooks.cancelled || (() => false);
  const progress = hooks.onProgress || (() => {});
  const { frames, info } = await buildFrames(app, d, { ...opts, cancelled }, progress);
  if (!frames.length) throw new Error('Nothing to animate');

  // Save the view state that frame rendering changes.
  const saved = {
    molecule: vp.molecule, positions: vp.positions.map((p) => [p.x, p.y, p.z]), vibration: vp.vibration, camera: vp.getCameraState(),
    selection: vp.selection, arrows: vp.arrows, hover: vp.hover, values: vp.measurements.map((m) => [m, m.value]),
  };
  // The frames are drawn with the document's own view: another tab, or an edit, ends the export.
  let expected = vp.molecule;
  const intact = () => app.active === d && vp.molecule === expected;
  const fg = vp.foreground();
  if (d.cache.traj?.playing) d.cache.traj.playing = false; // the Trajectory tab's player would move atoms meanwhile
  d.md?.pause?.();
  vp.vibration = null;
  vp.hover = null;
  vp.selection = new Set();
  if (vp.arrows) vp.arrows = null;
  let changedMolecule = false;
  if (opts.source === 'vibration' && opts.arrows && info.mode) {
    vp.showArrows(info.mode.displacements, 1.6, info.geometry.atoms.map((a) => a.pos));
  }
  vp.updateHighlights();

  const work = document.createElement('canvas');
  const showFrame = (fr) => {
    if (fr.molecule && opts.bonds && opts.source === 'trajectory' && fr.molecule !== vp.molecule) {
      vp.setMolecule(fr.molecule, { keepSelection: true }); expected = fr.molecule; changedMolecule = true;
      vp.selection = new Set();
    }
    if (fr.positions && !vp.setDisplayedPositions(fr.positions)) { vp.setMolecule(fr.molecule, { keepSelection: true }); expected = fr.molecule; vp.selection = new Set(); changedMolecule = true; }
    if (fr.rotate) {
      const ax = opts.spinAxis === 'x' ? [1, 0, 0] : [0, 1, 0];
      // Rotate about the screen axis: right-multiplying turns the camera around the molecule.
      const q = new vp.orientation.constructor().setFromAxisAngle({ x: ax[0], y: ax[1], z: ax[2] }, -fr.rotate);
      vp.orientation.multiply(q).normalize();
      vp.updateCamera();
    }
    if (vp.measurements.length) { const P = vp.positions; for (const m of vp.measurements) { const v = measure(P, m); if (v != null) m.value = v; } vp.updateHighlights(); }
  };
  const capture = async (fr) => {
    if (!intact()) throw new Error('the structure or the tab changed during the export');
    showFrame(fr);
    // hold: the export-sized render targets stay allocated from frame to frame (endExportHold in finally).
    const url = vp.exportPNG(W, H, { transparent: false, hold: true });
    await dataURLToCanvas(url, W, H, work);
    const g = work.getContext('2d', { willReadFrequently: true });
    drawCaption(g, W, H, fr, info, opts, fg);
    return g;
  };

  try {
    const fmt = opts.format || 'gif';
    let bytes, mime;
    const cam0 = vp.getCameraState();
    if (fmt === 'gif') {
      // Pass 1: palette from evenly spaced sample frames (rotation frames are rendered relative to the start view).
      const nS = Math.min(frames.length, 6);
      const samples = [];
      for (let s = 0; s < nS; s++) {
        if (cancelled()) throw new Error('cancelled');
        const k = Math.round((s * (frames.length - 1)) / Math.max(1, nS - 1));
        vp.setCameraState(cam0);
        const fr = frames[k];
        const g = await capture(fr.rotate ? { ...fr, rotate: fr.rotate * k } : fr);
        samples.push(g.getImageData(0, 0, W, H).data);
        progress(`Building palette ${s + 1}/${nS}`, 0.1 + (0.1 * (s + 1)) / nS);
      }
      vp.setCameraState(cam0);
      const palette = buildPalette(samples, 255);
      const enc = new GifEncoder(W, H, { palette, loop: opts.loop !== false });
      const delays = frameDelays(frames.length, fps);
      if (opts.holdLast > 0 && opts.source === 'trajectory' && !opts.pingpong) delays[delays.length - 1] += Math.round(opts.holdLast * 100);
      for (let i = 0; i < frames.length; i++) {
        if (cancelled()) throw new Error('cancelled');
        const g = await capture(frames[i]);
        enc.addFrame(g.getImageData(0, 0, W, H).data, delays[i], { dither: !!opts.dither });
        progress(`Encoding frame ${i + 1}/${frames.length}`, 0.2 + (0.8 * (i + 1)) / frames.length);
        if (i % 4 === 3) await sleep(0); // keep the UI responsive
      }
      bytes = enc.finish(); mime = 'image/gif';
    } else {
      mime = videoMime(fmt);
      if (!mime) throw new Error(`${fmt.toUpperCase()} recording is not supported here`);
      const out = document.createElement('canvas'); out.width = W; out.height = H;
      const og = out.getContext('2d');
      const stream = out.captureStream(0);
      const track = stream.getVideoTracks()[0];
      const rec = new MediaRecorder(stream, { mimeType: mime, videoBitsPerSecond: Math.round(W * H * fps * 0.25) });
      const chunks = [];
      rec.ondataavailable = (e) => { if (e.data.size) chunks.push(e.data); };
      const stopped = new Promise((r) => { rec.onstop = r; });
      const repeats = opts.source === 'trajectory' ? 1 : Math.max(1, opts.videoRepeats | 0 || 3);
      // The recorder starts once the stream delivers a frame: prime it with the first frame.
      og.drawImage((await capture(frames[0])).canvas, 0, 0);
      const started = new Promise((r) => { rec.onstart = r; });
      rec.start(250);
      track.requestFrame();
      await Promise.race([started, sleep(2000)]);
      vp.setCameraState(cam0);
      let n = 0; const total = frames.length * repeats;
      for (let rep = 0; rep < repeats; rep++) {
        if (rep) vp.setCameraState(cam0);
        for (let i = 0; i < frames.length; i++) {
          if (cancelled()) { rec.stop(); await stopped; throw new Error('cancelled'); }
          rec.pause();
          const g = await capture(frames[i]);
          og.drawImage(g.canvas, 0, 0);
          rec.resume();
          track.requestFrame();
          const hold = i === frames.length - 1 && opts.source === 'trajectory' ? (opts.holdLast || 0) * 1000 : 0;
          await sleep(1000 / fps + hold);
          progress(`Recording frame ${++n}/${total}`, 0.1 + (0.9 * n) / total);
        }
      }
      await sleep(200);
      rec.stop(); await stopped;
      bytes = new Uint8Array(await new Blob(chunks, { type: mime }).arrayBuffer());
      if (!bytes.length) throw new Error('the video recorder produced no data');
    }
    return { bytes, frames: frames.length, width: W, height: H, mime };
  } finally {
    vp.endExportHold?.();
    for (const [m, v] of saved.values) m.value = v;
    if (intact()) restoreView();
    else if (app.active === d) vp.setCameraState(saved.camera);   // edited meanwhile: the new structure stays
    else d.camera = saved.camera;   // another document is shown: it is left alone
  }
  function restoreView() {
    if (changedMolecule) vp.setMolecule(saved.molecule, { keepSelection: true });
    vp.setDisplayedPositions(saved.positions);
    vp.setCameraState(saved.camera);
    vp.selection = saved.selection;
    vp.hover = saved.hover;
    if (vp.arrows && vp.arrows !== saved.arrows) vp.showArrows(null);
    vp.arrows = saved.arrows;
    if (saved.vibration) { saved.vibration.t0 = performance.now(); vp.vibration = saved.vibration; }
    vp.updateHighlights();
    vp.dirty = true;
  }
}

export function videoMime(fmt) {
  if (typeof MediaRecorder === 'undefined') return null;
  const c = fmt === 'mp4' ? ['video/mp4;codecs=avc1', 'video/mp4'] : ['video/webm;codecs=vp9', 'video/webm;codecs=vp8', 'video/webm'];
  return c.find((m) => MediaRecorder.isTypeSupported(m)) || null;
}

function buildAnimationPane(app, d, ctx, initial = {}) {
  const vp = app.viewport;
  const st = app.settings.exportAnim || (app.settings.exportAnim = { width: 800, height: 600, fps: 12, loop: true, caption: true, profile: true, dither: false, cycleFrames: 24, cycles: 1, amplitude: 0.5, spinFrames: 48, spinAxis: 'y', step: 1, pingpong: false, holdLast: 1, format: 'gif', bonds: false, arrows: false });
  const pane = h('div.export-pane');
  const srcSel = h('select', { style: { minWidth: '240px' } });
  const modeSel = h('select', { style: { minWidth: '240px' } });
  const num = (key, attrs) => h('input', { type: 'number', value: st[key], style: { width: '70px' }, ...attrs, onchange: (e) => { st[key] = Number(e.target.value); } });
  const chk = (key, label, title) => { const c = h('input', { type: 'checkbox', checked: !!st[key], onchange: () => { st[key] = c.checked; } }); return h('label.check', { title }, c, label); };
  const wIn = num('width', { 'aria-label': 'Width', min: 64, max: 2048 }), hIn = num('height', { 'aria-label': 'Height', min: 64, max: 2048 });
  const sizePresets = h('span.btn-row', { style: { display: 'inline-flex', gap: '4px' } },
    [[480, 360], [640, 480], [800, 600], [1280, 720]].map(([a, b]) => h('button.btn.small', { onclick: () => { wIn.value = st.width = a; hIn.value = st.height = b; } }, `${a}×${b}`)),
    h('button.btn.small', { title: 'Same aspect ratio as the viewport', onclick: () => { st.height = Math.round(st.width * vp.height / vp.width); hIn.value = st.height; } }, 'Viewport aspect'));
  const supported = ['gif', ...(videoMime('webm') ? ['webm'] : []), ...(videoMime('mp4') ? ['mp4'] : [])];
  if (!supported.includes(st.format)) st.format = 'gif';
  const fmtSeg = segmented(supported.map((f) => ({ value: f, label: f.toUpperCase() })), st.format, (v) => { st.format = v; upd(); });
  const traj = h('div', {},
    h('div.row', {}, h('label', { style: { width: '110px' } }, 'Every Nth frame'), num('step', { min: 1, max: 100 }), chk('pingpong', 'Play forward and back'), chk('bonds', 'Re-detect bonds per frame', 'Bonds follow each frame (bond breaking/forming in scans and IRCs)')),
    h('div.row', {}, h('label', { style: { width: '110px' } }, 'Hold last frame'), num('holdLast', { min: 0, max: 10, step: 0.5 }), h('span', {}, 's'), chk('profile', 'Energy profile inset')));
  const vib = h('div', {},
    h('div.row', {}, h('label', { style: { width: '110px' } }, 'Mode'), modeSel),
    h('div.row', {}, h('label', { style: { width: '110px' } }, 'Frames per cycle'), num('cycleFrames', { min: 8, max: 120 }), h('label', {}, 'Amplitude (Å)'), num('amplitude', { min: 0.05, max: 2, step: 0.05 }), chk('arrows', 'Arrows')));
  const spin = h('div', {},
    h('div.row', {}, h('label', { style: { width: '110px' } }, 'Frames per turn'), num('spinFrames', { min: 8, max: 360 }),
      h('label', {}, 'Axis'), select([{ value: 'y', label: 'Vertical (screen Y)' }, { value: 'x', label: 'Horizontal (screen X)' }], st.spinAxis, (v) => { st.spinAxis = v; })));
  const ditherRow = chk('dither', 'Dither (smoother shading, larger file)');
  const progress = h('progress', { max: 1, value: 0, style: { width: '100%' } });
  const progText = h('div', { style: { fontSize: '12px', color: 'var(--text-2)', minHeight: '16px' } });
  const progRow = h('div', { hidden: true }, progress, progText);
  pane.append(
    h('div.row', {}, h('label', { style: { width: '110px' } }, 'Animate'), srcSel),
    traj, vib, spin,
    h('div.row', {}, h('label', { style: { width: '110px' } }, 'Size'), wIn, h('span', {}, '×'), hIn, h('span', {}, 'px')),
    h('div.row', {}, h('span', { style: { width: '110px' } }), sizePresets),
    h('div.row', {}, h('label', { style: { width: '110px' } }, 'Format'), fmtSeg, h('label', {}, 'Frames/s'), num('fps', { min: 1, max: 50 }), chk('loop', 'Loop forever')),
    h('div.row', {}, h('span', { style: { width: '110px' } }), chk('caption', 'Energy / frequency caption'), ditherRow),
    progRow);
  let sources = [];
  function upd() {
    const s = srcSel.value;
    traj.hidden = s !== 'trajectory'; vib.hidden = s !== 'vibration'; spin.hidden = s !== 'spin';
    ditherRow.hidden = st.format !== 'gif';
  }
  srcSel.addEventListener('change', upd);
  (async () => {
    sources = await animationSources(app, d);
    clear(srcSel).append(...sources.map((s) => h('option', { value: s.id }, s.label)));
    const want = initial.source || (sources.find((s) => s.id === 'trajectory') ? 'trajectory' : sources.find((s) => s.id === 'vibration') ? 'vibration' : 'spin');
    if (sources.some((s) => s.id === want)) srcSel.value = want;
    upd();
    if (sources.some((s) => s.id === 'vibration')) {
      try {
        const r = await loadModes(d);
        const cur = initial.mode ?? d.cache.vib?.mode ?? r.modes.find((m) => m.frequency < 0)?.index ?? r.modes[r.modes.length - 1]?.index;
        clear(modeSel).append(...r.modes.map((m) => h('option', { value: m.index, selected: m.index === cur },
          `${m.index + 1}: ${m.frequency < 0 ? Math.abs(m.frequency).toFixed(1) + 'i' : m.frequency.toFixed(1)} cm⁻¹${m.symmetry ? ' ' + m.symmetry : ''}${m.label && !/cm/.test(m.label) ? ' – ' + m.label : ''}`)));
      } catch (e) { clear(modeSel).append(h('option', {}, e.message)); }
    }
  })();
  let running = null;
  ctx.onClose = () => { if (running) running.cancel = true; };
  ctx.run = async () => {
    if (running) { running.cancel = true; return; }
    st.width = Number(wIn.value) || 800; st.height = Number(hIn.value) || 600; app.saveSettingsSoon();
    const ext = st.format === 'gif' ? 'gif' : st.format;
    const src = srcSel.value;
    const suffix = src === 'vibration' ? `-mode${Number(modeSel.value) + 1}` : src === 'spin' ? '-spin' : '-trajectory';
    const p = await saveFileDialog({ title: 'Export Animation', defaultPath: `${baseName(d)}${suffix}.${ext}`, filters: [{ name: `${ext.toUpperCase()} animation`, extensions: [ext] }] });
    if (!p) return;
    running = { cancel: false };
    progRow.hidden = false; ctx.setRunLabel('Cancel');
    for (const el of pane.querySelectorAll('input, select, button')) el.disabled = true;
    const t0 = performance.now();
    try {
      const r = await renderAnimation(app, d, { ...st, source: src, mode: Number(modeSel.value) }, {
        onProgress: (t, f) => { progText.textContent = t; progress.value = f; },
        cancelled: () => running.cancel,
      });
      await api.writeFileBase64(p, bytesToB64(r.bytes));
      savedToast(p, ` (${r.frames} frames, ${r.width}×${r.height}, ${(r.bytes.length / 1024).toFixed(0)} KB, ${((performance.now() - t0) / 1000).toFixed(1)} s)`);
      ctx.close();
    } catch (e) {
      if (e.message === 'cancelled') { progText.textContent = 'Cancelled'; } else { progText.textContent = e.message; app.error('Animation export failed', e); }
    } finally {
      running = null; ctx.setRunLabel('Export…');
      for (const el of pane.querySelectorAll('input, select, button')) el.disabled = false;
    }
  };
  ctx.runLabel = 'Export…';
  return pane;
}

// ---------------------------------------------------------------------------------------------------------
// Data (CSV)
// ---------------------------------------------------------------------------------------------------------

const csvCell = (v) => { if (v == null) return ''; const s = String(v); return /[",\n]/.test(s) ? `"${s.replace(/"/g, '""')}"` : s; };
const csvRows = (rows) => rows.map((r) => r.map(csvCell).join(',')).join('\n') + '\n';

function spectrumCSV(s) {
  const x = decodeF32(s.xB64), y = decodeF32(s.yB64);
  const occ = s.occupiedYB64 ? decodeF32(s.occupiedYB64) : null;
  const rows = [[s.xLabel, s.yLabel, ...(occ ? ['occupied'] : [])]];
  for (let i = 0; i < x.length; i++) rows.push([x[i], y[i], ...(occ ? [occ[i]] : [])]);
  let out = csvRows(rows);
  if (s.sticks?.length) out += '\n' + csvRows([['stick x', 'height', 'label', 'source index'], ...s.sticks.map((k) => [k.x, k.height, k.label || '', k.sourceIndex])]);
  return out;
}

/** CSV tables available for a document: [{id, label, make: async () => csv}]. */
export function dataTables(app, d) {
  const s = d.summary; const out = [];
  const result = async () => d.cache.result || (d.cache.result = await request('doc.result', { docId: d.docId }));
  if ((s.frameCount || 1) > 1 || s.hasResult) {
    out.push({ id: 'energies', label: 'Energies per frame / step', make: async () => {
      const f = await request('doc.frames', { docId: d.docId });
      const e = f.energies?.length ? f.energies : f.frameEnergies || [], e0 = e.find((x) => x != null);
      if (e0 == null) throw new Error('No energies in this document');
      return csvRows([['step', 'energy (Eh)', 'relative (kcal/mol)'], ...e.map((x, i) => (x == null ? [i + 1, null, null] : [i + 1, x.toFixed(10), ((x - e0) * KCAL).toFixed(4)]))]);
    } });
  }
  if (s.modeCount > 0) {
    out.push({ id: 'modes', label: 'Vibrational modes', make: async () => {
      const r = await loadModes(d);
      return csvRows([['mode', 'frequency (cm-1)', 'IR intensity (km/mol)', 'Raman activity', 'symmetry', 'reduced mass', 'force constant', 'description', ...(s.hasVCD ? ['rotational strength (1e-44 esu2 cm2)'] : [])],
        ...r.modes.map((m) => [m.index + 1, m.frequency, m.irIntensity, m.ramanActivity, m.symmetry, m.reducedMass, m.forceConstant, m.label, ...(s.hasVCD ? [m.rotationalStrength] : [])])]);
    } });
    out.push({ id: 'ir', label: 'IR spectrum (broadened, 10 cm⁻¹ FWHM)', make: async () => spectrumCSV(await request('analysis.spectrum', { docId: d.docId, kind: 'ir', fwhm: 10 })) });
    out.push({ id: 'raman', label: 'Raman spectrum', make: async () => spectrumCSV(await request('analysis.spectrum', { docId: d.docId, kind: 'raman', fwhm: 10 })) });
    if (s.hasVCD) out.push({ id: 'vcd', label: 'VCD spectrum', make: async () => spectrumCSV(await request('analysis.spectrum', { docId: d.docId, kind: 'vcd', fwhm: 10 })) });
    out.push({ id: 'thermo', label: 'Thermochemistry (298.15 K, 1 atm)', make: async () => {
      const t = await request('analysis.thermo', { docId: d.docId });
      return csvRows([['quantity', 'Hartree', 'kcal/mol'], ...t.rows.map((r) => [r.label, r.hartree, r.kcal])]);
    } });
  }
  if (s.excitedStateCount > 0) {
    out.push({ id: 'uvvis', label: 'UV-Vis spectrum', make: async () => spectrumCSV(await request('analysis.spectrum', { docId: d.docId, kind: 'uvvis' })) });
    if (s.hasECD) out.push({ id: 'ecd', label: 'ECD spectrum', make: async () => spectrumCSV(await request('analysis.spectrum', { docId: d.docId, kind: 'ecd' })) });
    out.push({ id: 'states', label: 'Excited states', make: async () => {
      const r = await result();
      return csvRows([['state', 'energy (eV)', 'wavelength (nm)', 'oscillator strength', 'multiplicity', 'symmetry', ...(s.hasECD ? ['R length (1e-40 cgs)', 'R velocity (1e-40 cgs)'] : [])],
        ...(r.excitedStates || []).map((x) => [x.index, x.energyEV, x.wavelengthNM, x.oscillatorStrength, x.multiplicity, x.symmetry, ...(s.hasECD ? [x.rotatoryLength, x.rotatoryVelocity] : [])])]);
    } });
  }
  if (s.orbitalCount > 0) {
    out.push({ id: 'orbitals', label: 'Orbital energies', make: async () => {
      const r = await request('analysis.orbitals', { docId: d.docId });
      const rows = [['spin', 'orbital', 'energy (Eh)', 'energy (eV)', 'occupation', 'label']];
      for (const c of r.columns) for (const l of c.levels) for (const i of l.orbitalIndices) rows.push([c.spin, i + 1, l.energy, l.energyEV, l.occupation, l.label || (l.isHOMO ? 'HOMO' : l.isLUMO ? 'LUMO' : '')]);
      return csvRows(rows);
    } });
    if (s.hasWavefunction || s.orbitalCount > 0) out.push({ id: 'dos', label: 'Density of states', make: async () => spectrumCSV(await request('analysis.spectrum', { docId: d.docId, kind: 'dos' })) });
  }
  if (s.hasResult) {
    out.push({ id: 'charges', label: 'Atomic charges', make: async () => {
      const r = await result();
      const schemes = Object.keys(r.charges || {}); if (!schemes.length) throw new Error('No atomic charges in this document');
      const spins = Object.keys(r.spinDensities || {});
      return csvRows([['atom', 'element', ...schemes, ...spins.map((k) => `${k} spin`)],
        ...d.molecule.atoms.map((a, i) => [i + 1, a.symbol, ...schemes.map((k) => r.charges[k][i]), ...spins.map((k) => r.spinDensities[k][i])])]);
    } });
    out.push({ id: 'summary', label: 'Result summary', make: async () => {
      const r = await result();
      return csvRows([['property', 'value'], ...(r.info?.rows || []).map((x) => [x.label, x.value])]);
    } });
  }
  out.push({ id: 'coordinates', label: 'Cartesian coordinates', make: async () =>
    csvRows([['atom', 'element', 'x (Å)', 'y (Å)', 'z (Å)'], ...d.molecule.atoms.map((a, i) => [i + 1, a.symbol, ...a.pos.map((v) => v.toFixed(6))])]) });
  return out;
}

function buildDataPane(app, d, ctx) {
  const tables = dataTables(app, d);
  let chosen = tables[0]?.id;
  const preview = h('textarea', { readOnly: true, 'aria-label': 'Preview', spellcheck: false, style: { width: '100%', height: '210px', fontFamily: 'Consolas, monospace', fontSize: '11.5px', whiteSpace: 'pre' } });
  const list = h('div', { style: { display: 'flex', flexDirection: 'column', gap: '4px' } }, tables.map((t) => {
    const r = h('input', { type: 'radio', name: 'export-data', checked: t.id === chosen, onchange: () => { chosen = t.id; show(); } });
    return h('label.check', {}, r, t.label);
  }));
  async function show() {
    const t = tables.find((x) => x.id === chosen); if (!t) return;
    try { const csv = await t.make(); const l = csv.split('\n'); preview.value = l.slice(0, 40).join('\n') + (l.length > 40 ? `\n… (${l.length} lines)` : ''); } catch (e) { preview.value = e.message; }
  }
  show();
  ctx.run = async () => {
    const t = tables.find((x) => x.id === chosen); if (!t) return;
    try {
      const csv = await t.make();
      const p = await saveFileDialog({ title: `Export ${t.label}`, defaultPath: `${baseName(d)}-${t.id}.csv`, filters: [{ name: 'CSV', extensions: ['csv'] }] });
      if (!p) return;
      await api.writeTextFile(p, csv);
      savedToast(p); ctx.close();
    } catch (e) { app.error('Export failed', e); }
  };
  ctx.runLabel = 'Export…';
  return h('div.export-pane', {}, list, h('div', { style: { fontSize: '12px', color: 'var(--text-2)', margin: '8px 0 2px' } }, 'Preview'), preview);
}

// ---------------------------------------------------------------------------------------------------------
// Console `export image|gif|mp4|csv` (engine Methods+ConsoleExport.swift): the engine validated the line and
// granted a one-time token for the typed path; the bytes go back through command.writeExport.
// ---------------------------------------------------------------------------------------------------------

const b64ToBytes = (b64) => Uint8Array.from(atob(b64), (c) => c.charCodeAt(0));

function crc32(bytes) {
  let c, crc = 0xffffffff;
  for (let n = 0; n < bytes.length; n++) {
    c = (crc ^ bytes[n]) & 0xff;
    for (let k = 0; k < 8; k++) c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1;
    crc = (crc >>> 8) ^ c;
  }
  return (crc ^ 0xffffffff) >>> 0;
}

/** PNG with a pHYs chunk (pixels per metre) right after IHDR, so viewers and print layouts see the dpi. */
export function pngWithDPI(bytes, dpi) {
  if (!(dpi > 0) || bytes.length < 33) return bytes;
  const ppm = Math.round(dpi / 0.0254);
  const chunk = new Uint8Array(21);
  const dv = new DataView(chunk.buffer);
  dv.setUint32(0, 9); chunk.set([0x70, 0x48, 0x59, 0x73], 4); // "pHYs"
  dv.setUint32(8, ppm); dv.setUint32(12, ppm); chunk[16] = 1;    // unit: metre
  dv.setUint32(17, crc32(chunk.subarray(4, 17)));
  const at = 8 + 25; // signature + IHDR (length, type, 13 data bytes, crc)
  const out = new Uint8Array(bytes.length + 21);
  out.set(bytes.subarray(0, at)); out.set(chunk, at); out.set(bytes.subarray(at), at + 21);
  return out;
}

/** JPEG with the JFIF APP0 density set to `dpi` (Chromium writes a 1:1 aspect without units). */
export function jpegWithDPI(bytes, dpi) {
  if (!(dpi > 0)) return bytes;
  // FF D8, FF E0, length (2), "JFIF\0", version (2), units, Xdensity (2), Ydensity (2)
  if (bytes[2] === 0xff && bytes[3] === 0xe0 && bytes[6] === 0x4a && bytes[7] === 0x46 && bytes[8] === 0x49 && bytes[9] === 0x46) {
    const out = bytes.slice();
    const d = Math.max(1, Math.min(65535, Math.round(dpi)));
    out[13] = 1; out[14] = d >> 8; out[15] = d & 0xff; out[16] = d >> 8; out[17] = d & 0xff;
    return out;
  }
  return bytes;
}

/** Uncompressed baseline TIFF (RGB, or RGBA with unassociated alpha) with the resolution in dpi. */
export function encodeTIFF(rgba, W, H, { alpha = false, dpi = 300 } = {}) {
  const spp = alpha ? 4 : 3;
  const dataLen = W * H * spp;
  const tags = [];
  const tag = (id, type, count, value) => tags.push({ id, type, count, value });
  const nTags = alpha ? 15 : 14;
  const ifdOff = 8, ifdLen = 2 + nTags * 12 + 4;
  const bpsOff = ifdOff + ifdLen, resOff = bpsOff + spp * 2, dataOff = resOff + 16;
  tag(256, 4, 1, W); tag(257, 4, 1, H);
  tag(258, 3, spp, bpsOff);                   // BitsPerSample (offset to spp x 8)
  tag(259, 3, 1, 1);                          // no compression
  tag(262, 3, 1, 2);                          // RGB
  tag(273, 4, 1, dataOff);                    // StripOffsets
  tag(274, 3, 1, 1);                          // orientation: top-left
  tag(277, 3, 1, spp);                        // SamplesPerPixel
  tag(278, 4, 1, H);                          // RowsPerStrip
  tag(279, 4, 1, dataLen);                    // StripByteCounts
  tag(282, 5, 1, resOff); tag(283, 5, 1, resOff + 8); // X/Y resolution (rational)
  tag(284, 3, 1, 1);                          // chunky
  tag(296, 3, 1, 2);                          // inch
  if (alpha) tag(338, 3, 1, 2);               // ExtraSamples: unassociated alpha
  const buf = new Uint8Array(dataOff + dataLen);
  const dv = new DataView(buf.buffer);
  buf.set([0x49, 0x49]); dv.setUint16(2, 42, true); dv.setUint32(4, ifdOff, true);
  dv.setUint16(ifdOff, tags.length, true);
  tags.forEach((t, k) => {
    const o = ifdOff + 2 + k * 12;
    dv.setUint16(o, t.id, true); dv.setUint16(o + 2, t.type, true); dv.setUint32(o + 4, t.count, true);
    if (t.type === 3 && t.count === 1) dv.setUint16(o + 8, t.value, true); else dv.setUint32(o + 8, t.value, true);
  });
  dv.setUint32(ifdOff + 2 + tags.length * 12, 0, true);
  for (let i = 0; i < spp; i++) dv.setUint16(bpsOff + 2 * i, 8, true);
  const r = Math.max(1, Math.round(dpi));
  dv.setUint32(resOff, r, true); dv.setUint32(resOff + 4, 1, true); dv.setUint32(resOff + 8, r, true); dv.setUint32(resOff + 12, 1, true);
  let o = dataOff;
  for (let i = 0; i < W * H; i++) {
    buf[o++] = rgba[4 * i]; buf[o++] = rgba[4 * i + 1]; buf[o++] = rgba[4 * i + 2];
    if (alpha) buf[o++] = rgba[4 * i + 3];
  }
  return buf;
}

/** Render looks named like the macOS ones, on the Windows viewport's themes and materials. */
const LOOKS = {
  studio: { theme: 'light', background: null },
  whitepaper: { theme: 'white', background: null },
  darkstage: { theme: 'black', background: null },
  illustration: { theme: 'white', background: null, material: 'flat' },
};

async function withLook(vp, look, body) {
  const patch = look && LOOKS[look];
  if (!patch) return body();
  const saved = {}; for (const k of Object.keys(patch)) saved[k] = vp.options[k];
  vp.setOptions(patch);
  try { return await body(); } finally { vp.setOptions(saved); }
}

/** Image bytes for a console image request ({format, width, height, scale, dpi, transparent, quality, supersample}). */
function consoleImageSize(vp, r) {
  const aspect = vp.width / vp.height;
  let W = r.width, H = r.height;
  if (!W && !H) { W = Math.round(vp.width * (r.scale || 2)); H = Math.round(vp.height * (r.scale || 2)); }
  else if (!H) H = Math.round(W / aspect);
  else if (!W) W = Math.round(H * aspect);
  return [Math.max(1, Math.min(16384, W)), Math.max(1, Math.min(16384, H))];
}

export async function renderConsoleImage(vp, r) {
  const [W, H] = consoleImageSize(vp, r);
  const transparent = !!r.transparent && r.format !== 'jpeg';
  const c = await renderSupersampled(vp, W, H, { transparent, supersample: Math.max(1, Math.min(4, r.supersample | 0 || 1)) });
  const g = c.getContext('2d', { willReadFrequently: true });
  const dpi = r.dpi || 300;
  if (r.format === 'tiff') return { bytes: encodeTIFF(g.getImageData(0, 0, W, H).data, W, H, { alpha: transparent, dpi }), W, H };
  if (r.format === 'jpeg') return { bytes: jpegWithDPI(b64ToBytes(c.toDataURL('image/jpeg', Math.max(0.1, Math.min(1, r.quality || 0.95))).split(',')[1]), dpi), W, H };
  return { bytes: pngWithDPI(b64ToBytes(c.toDataURL('image/png').split(',')[1]), dpi), W, H };
}

const CONSOLE_TABLES = { frequencies: 'modes', orbitals: 'orbitals', states: 'states', energies: 'energies', charges: 'charges' };

/** Runs a console export request from command.execute's ViewChange. Returns a status line. */
export async function runConsoleExport(app, r) {
  const d = app.active, vp = app.viewport;
  const send = (payload) => request('command.writeExport', { token: r.token, ...payload });
  if (r.kind === 'table') {
    const t = d && dataTables(app, d).find((x) => x.id === CONSOLE_TABLES[r.table]);
    if (!t) throw new Error(`no ${r.table} table for this document`);
    const w = await send({ text: await t.make() });
    return `Saved ${shortPath(w.path)}`;
  }
  if (r.kind === 'animation') {
    if (!d) throw new Error('no document');
    if (r.transparent) throw new Error('transparent GIFs are not available on Windows');
    if (r.format !== 'gif' && !videoMime(r.format)) throw new Error(`${String(r.format).toUpperCase()} recording is not available here; use .gif`);
    const W = r.width || (r.height ? Math.round((r.height * vp.width) / vp.height) : 800);
    const H = r.height || Math.round((W * vp.height) / vp.width);
    const src = r.source || {};
    const opts = {
      source: src.type, mode: src.mode, width: W, height: H, fps: r.fps || 24, format: r.format, loop: r.loopForever !== false,
      cycleFrames: r.framesPerLoop, cycles: r.loops || 1, amplitude: r.amplitude ?? 0.5, step: r.step || 1,
      spinFrames: r.framesPerLoop, spinAxis: src.axis || 'y', videoRepeats: r.loops || 1, dither: (r.quality ?? 0.8) >= 0.9,
      caption: false, profile: false, bonds: false,
    };
    app.setBusy?.(`Exporting ${shortPath(r.path)}…`);
    try {
      const out = await withLook(vp, r.look, () => renderAnimation(app, d, opts, { onProgress: (t) => app.status?.(t) }));
      const w = await send({ base64: bytesToB64(out.bytes) });
      return `Saved ${shortPath(w.path)} (${out.frames} frames, ${out.width}×${out.height}, ${(out.bytes.length / 1024).toFixed(0)} KB)`;
    } finally { app.setBusy?.(null); }
  }
  // image
  if (r.fit) vp.fit();
  if (r.raytrace) {
    // `export image … raytrace [samples N]` (macOS 6c6b59a): traced by the engine; the console already answered
    // "ray tracing … in the background", this resolves when the file is written.
    let [W, H] = consoleImageSize(vp, r);
    const k = Math.min(1, Math.sqrt(8192 * 8192 / (W * H)));
    W = Math.max(1, Math.floor(W * k)); H = Math.max(1, Math.floor(H * k));
    const transparent = !!r.transparent && r.format !== 'jpeg';
    try {
      const out = await withLook(vp, r.look, () => rayTraceView(app, { width: W, height: H, samples: r.samples || 16, transparent, label: shortPath(r.path) }));
      const bytes = await encodeCanvas(out.canvas, r.format, { quality: Math.max(0.1, Math.min(1, r.quality || 0.95)), dpi: r.dpi || 300, transparent });
      const w = await send({ base64: bytesToB64(bytes) });
      return rayTraceStatus(w.path, W, H, out);
    } catch (e) {
      if (e.code === 'cancelled') return 'Ray tracing cancelled';
      throw e;
    }
  }
  const img = await withLook(vp, r.look, () => renderConsoleImage(vp, r));
  const w = await send({ base64: bytesToB64(img.bytes) });
  return `Saved ${shortPath(w.path)} (${img.W}×${img.H})`;
}

// ---------------------------------------------------------------------------------------------------------
// Dialog
// ---------------------------------------------------------------------------------------------------------

/** File > Export…  tab: 'structure' | 'image' | 'animation' | 'data'; arg: {source, mode} for animations. */
export function openExport(app, tab = 'structure', arg = {}) {
  const d = app.active;
  if (!d || !d.molecule?.atoms?.length) { toast('Nothing to export: the document is empty', { kind: 'warn' }); return; }
  const body = h('div', { style: { minHeight: '330px' } });
  const runBtn = h('button.btn.primary', { onclick: () => ctx.run && ctx.run() }, 'Export…');
  const ctx = {
    run: null, runLabel: 'Export…', onClose: null,
    close: () => dlg.close(),
    setRunLabel: (t) => { runBtn.textContent = t; },
  };
  const panes = { structure: buildStructurePane, image: buildImagePane, animation: buildAnimationPane, data: buildDataPane };
  const show = (t) => {
    if (ctx.onClose) ctx.onClose();
    ctx.run = null; ctx.onClose = null;
    clear(body).append(panes[t](app, d, ctx, arg));
    runBtn.textContent = ctx.runLabel;
  };
  const tabs = segmented([{ value: 'structure', label: 'Structure file' }, { value: 'image', label: 'Image' }, { value: 'animation', label: 'Animation (GIF)' }, { value: 'data', label: 'Data (CSV)' }], tab, show);
  const dlg = modal(`Export – ${d.name}`, h('div', {}, h('div', { style: { marginBottom: '10px' } }, tabs), body), {
    width: 640,
    onClose: () => ctx.onClose && ctx.onClose(),
    footer: [h('button.btn', { onclick: () => dlg.close() }, 'Close'), runBtn],
  });
  show(tab);
  return dlg;
}

// ---------------------------------------------------------------------------------------------------------
// Headless check (npm run smoke with VIBEVIEW_SMOKE_EXPORT=1): exports every applicable format of every open
// document into the screenshot folder, re-opens the structure files in the engine and logs the results.
// ---------------------------------------------------------------------------------------------------------
export async function runSmokeExports(app, spec, log) {
  const want = new Set(String(spec || 'all').split(/[,; ]+/).filter(Boolean));
  const all = want.has('all') || want.has('1');
  const write = (name, b64) => api.smokeWriteFile(name, b64);
  const enc = (t) => btoa(unescape(encodeURIComponent(t)));
  const results = [];
  for (const d of [...app.docs]) {
    if (!d.molecule?.atoms?.length) continue;
    app.activate(d, { fit: true });
    await sleep(400);
    const base = baseName(d).replace(/[^\w.-]+/g, '_');
    if (all || want.has('struct')) {
      const formats = await structureFormats(app, d);
      for (const f of formats.filter((x) => x.available !== false)) {
        const frames = f.multiFrame && d.summary.frameCount > 1 ? 'all' : 'current';
        try {
          const r = await exportStructureText(d, { format: f.id, frames, energies: true });
          const p = await write(`export-${base}-${f.id}.${f.extensions[0]}`, enc(r.text));
          let back = '';
          try {
            const s = await request('doc.open', { path: p, companions: false });
            back = `re-opened ${s.format}: ${s.atomCount} atoms, ${s.frameCount} frames`;
            await request('doc.close', { docId: s.docId });
          } catch (e) { back = `re-open failed: ${e.message}`; }
          log(`export ${f.id}: ${r.frameCount} frames, ${r.text.length} chars -> ${shortPath(p)}; ${back}`);
          results.push(!/failed/.test(back) && (frames === 'current' || /, (\d+) frames/.exec(back)?.[1] == r.frameCount));
        } catch (e) { log(`export ${f.id}: FAILED ${e.message}`); results.push(false); }
      }
    }
    if (all || want.has('image')) {
      for (const format of ['png', 'jpeg']) {
        const b64 = bytesToB64(await encodeCanvas(await renderPicture(app.viewport, { width: 640, height: 480, transparent: format === 'png' }), format));
        const p = await write(`export-${base}.${format === 'png' ? 'png' : 'jpg'}`, b64);
        log(`image ${format}: ${Math.round(b64.length * 0.75 / 1024)} KB -> ${shortPath(p)}`);
      }
    }
    // "chart" (not part of "all"): the plot of the open results tab, as its Export… button writes it.
    if (want.has('chart')) {
      await sleep(1200);
      const x = document.querySelector('.chart-export')?.export;
      if (!x) { log('chart: no plot with an export button on show'); results.push(false); continue; }
      const files = [['png', x.png()], ['svg', enc(x.svg())], ...(x.csv ? [['csv', enc(x.csv())]] : [])];
      for (const [ext, b64] of files) log(`chart ${ext}: ${Math.round(b64.length * 0.75 / 1024)} KB -> ${shortPath(await write(`chart-${x.name()}.${ext}`.replace(/[^\w.-]+/g, '_'), b64))}`);
      results.push(files.every(([, b]) => b.length > 200));
    }
    // "raytrace" or "raytrace=<samples>[x<width>]" (not part of "all"): a ray-traced PNG of the view, plus the GPU
    // export at the same size for comparison (export-<doc>-gpu.png).
    const rtSpec = [...want].find((w) => w === 'raytrace' || w.startsWith('raytrace='));
    if (rtSpec) {
      const [spp, wid] = (rtSpec.split('=')[1] || '8x1200').split('x').map(Number);
      const W = wid || 1200, H = Math.round((W * app.viewport.height) / app.viewport.width);
      try {
        const r = await rayTraceView(app, { width: W, height: H, samples: spp || 8, label: base });
        const bytes = await encodeCanvas(r.canvas, 'png', { dpi: 144 });
        const p = await write(`export-${base}-raytraced.png`, bytesToB64(bytes));
        const gpu = await write(`export-${base}-gpu.png`, app.viewport.exportPNG(W, H).split(',')[1]);
        log(`raytrace: ${W}x${H}, ${r.samples} samples, ${r.primitives} primitives, engine ${r.engineSeconds} s, total ${r.seconds.toFixed(2)} s, ${(bytes.length / 1024).toFixed(0)} KB -> ${p}; gpu -> ${shortPath(gpu)}${r.omitted.length ? '; not drawn: ' + r.omitted.join(', ') : ''}`);
        results.push(true);
      } catch (e) { log(`raytrace: FAILED ${e.stack || e.message}`); results.push(false); }
    }
    if (all || want.has('csv')) {
      for (const t of dataTables(app, d)) {
        try { const csv = await t.make(); const p = await write(`export-${base}-${t.id}.csv`, enc(csv)); log(`csv ${t.id}: ${csv.split('\n').length} lines -> ${shortPath(p)}`); } catch (e) { log(`csv ${t.id}: ${e.message}`); }
      }
    }
    const anims = [];
    if (all || want.has('gif')) {
      for (const s of await animationSources(app, d)) {
        if (s.id === 'spin' && (d.summary.frameCount > 1 || d.summary.modeCount > 0)) continue;
        anims.push({ source: s.id, format: 'gif' });
      }
    }
    if (want.has('webm') && videoMime('webm')) anims.push({ source: d.summary.frameCount > 1 ? 'trajectory' : 'spin', format: 'webm' });
    for (const a of anims) {
      const t0 = performance.now();
      try {
        const opts = { width: 800, height: 600, fps: 12, loop: true, caption: true, profile: true, dither: false, cycleFrames: 20, cycles: 1, amplitude: 0.5, spinFrames: 36, spinAxis: 'y', step: 1, holdLast: 1, ...a };
        if (a.source === 'vibration') { const r = await loadModes(d); opts.mode = r.modes[r.modes.length - 1].index; opts.arrows = true; }
        const r = await renderAnimation(app, d, opts, {});
        const p = await write(`export-${base}-${a.source}.${a.format}`, bytesToB64(r.bytes));
        log(`${a.format} ${a.source}: ${r.frames} frames ${r.width}x${r.height}, ${(r.bytes.length / 1024).toFixed(0)} KB in ${((performance.now() - t0) / 1000).toFixed(1)} s -> ${p}`);
        results.push(true);
      } catch (e) { log(`${a.format} ${a.source}: FAILED ${e.stack || e.message}`); results.push(false); }
    }
  }
  // "dialog=<tab>" leaves File > Export open on that tab for the window screenshot.
  const dlgTab = [...want].find((w) => w.startsWith('dialog='))?.slice(7);
  if (dlgTab) { openExport(app, dlgTab); await sleep(1200); }
  return { ok: results.every(Boolean), count: results.length };
}
