// Builds the VibeView app icon to match the macOS app: two water molecules side by side, each bent like a "V",
// together reading as a "W", on a rounded blue tile. Every size is downscaled from build/icon-master.png, the
// 512 px icon the macOS app renders with its own molecule renderer (IconRenderer.swift on main, docs/icon.png).
// Writes build/icon.ico (16–256 px PNG entries) and build/icon.png (512 px). No dependencies beyond zlib.
const fs = require('fs');
const path = require('path');
const zlib = require('zlib');

// ---- PNG decode (8-bit RGBA, non-interlaced: the format of icon-master.png) ----
function decodePNG(buf) {
  let p = 8, W = 0, H = 0; const idat = [];
  while (p < buf.length) {
    const len = buf.readUInt32BE(p), type = buf.toString('latin1', p + 4, p + 8), data = buf.subarray(p + 8, p + 8 + len);
    if (type === 'IHDR') {
      W = data.readUInt32BE(0); H = data.readUInt32BE(4);
      if (data[8] !== 8 || data[9] !== 6 || data[12] !== 0) throw new Error('icon-master.png must be 8-bit RGBA, non-interlaced');
    } else if (type === 'IDAT') idat.push(data);
    else if (type === 'IEND') break;
    p += 12 + len;
  }
  const raw = zlib.inflateSync(Buffer.concat(idat)), stride = W * 4, out = Buffer.alloc(H * stride);
  for (let y = 0; y < H; y++) {
    const f = raw[y * (stride + 1)], src = y * (stride + 1) + 1, row = y * stride, prev = row - stride;
    for (let x = 0; x < stride; x++) {
      const a = x >= 4 ? out[row + x - 4] : 0, b = y ? out[prev + x] : 0, c = y && x >= 4 ? out[prev + x - 4] : 0;
      let v = raw[src + x];
      if (f === 1) v += a;
      else if (f === 2) v += b;
      else if (f === 3) v += (a + b) >> 1;
      else if (f === 4) { const pp = a + b - c, pa = Math.abs(pp - a), pb = Math.abs(pp - b), pc = Math.abs(pp - c); v += pa <= pb && pa <= pc ? a : pb <= pc ? b : c; }
      out[row + x] = v & 255;
    }
  }
  return { W, H, rgba: out };
}

// Area-average downscale to any smaller size (each output pixel averages the source area it covers, weighted by
// partial coverage), in premultiplied alpha.
function downscale({ W, rgba }, S) {
  const k = W / S, out = Buffer.alloc(S * S * 4);
  const spans = (i) => { // source pixels and weights covered by output pixel i
    const a = i * k, b = a + k, list = [];
    for (let j = Math.floor(a); j < Math.min(W, Math.ceil(b)); j++) list.push([j, Math.min(b, j + 1) - Math.max(a, j)]);
    return list;
  };
  const cover = Array.from({ length: S }, (_, i) => spans(i));
  for (let y = 0; y < S; y++) for (let x = 0; x < S; x++) {
    let r = 0, g = 0, b = 0, a = 0, wsum = 0;
    for (const [sy, wy] of cover[y]) for (const [sx, wx] of cover[x]) {
      const o = (sy * W + sx) * 4, w = wx * wy, al = (rgba[o + 3] / 255) * w;
      r += rgba[o] * al; g += rgba[o + 1] * al; b += rgba[o + 2] * al; a += al; wsum += w;
    }
    const o = (y * S + x) * 4;
    out[o] = a ? Math.round(r / a) : 0; out[o + 1] = a ? Math.round(g / a) : 0; out[o + 2] = a ? Math.round(b / a) : 0;
    out[o + 3] = Math.round((a / wsum) * 255);
  }
  return out;
}

// ---- PNG / ICO encode ----
const CRC = (() => { const t = new Uint32Array(256); for (let n = 0; n < 256; n++) { let c = n; for (let k = 0; k < 8; k++) c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1; t[n] = c >>> 0; } return t; })();
function crc32(buf) { let c = 0xffffffff; for (const b of buf) c = CRC[(c ^ b) & 255] ^ (c >>> 8); return (c ^ 0xffffffff) >>> 0; }
function chunk(type, data) {
  const len = Buffer.alloc(4); len.writeUInt32BE(data.length);
  const td = Buffer.concat([Buffer.from(type), data]);
  const crc = Buffer.alloc(4); crc.writeUInt32BE(crc32(td));
  return Buffer.concat([len, td, crc]);
}
function png(S, rgba) {
  const raw = Buffer.alloc(S * (S * 4 + 1));
  for (let y = 0; y < S; y++) { raw[y * (S * 4 + 1)] = 0; rgba.copy(raw, y * (S * 4 + 1) + 1, y * S * 4, (y + 1) * S * 4); }
  const ihdr = Buffer.alloc(13); ihdr.writeUInt32BE(S, 0); ihdr.writeUInt32BE(S, 4); ihdr[8] = 8; ihdr[9] = 6; ihdr[10] = 0; ihdr[11] = 0; ihdr[12] = 0;
  return Buffer.concat([Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]), chunk('IHDR', ihdr), chunk('IDAT', zlib.deflateSync(raw, { level: 9 })), chunk('IEND', Buffer.alloc(0))]);
}
function ico(images) {
  const head = Buffer.alloc(6); head.writeUInt16LE(0, 0); head.writeUInt16LE(1, 2); head.writeUInt16LE(images.length, 4);
  const dir = []; let offset = 6 + 16 * images.length;
  for (const { size, data } of images) {
    const e = Buffer.alloc(16);
    e[0] = size >= 256 ? 0 : size; e[1] = size >= 256 ? 0 : size; e[2] = 0; e[3] = 0;
    e.writeUInt16LE(1, 4); e.writeUInt16LE(32, 6); e.writeUInt32LE(data.length, 8); e.writeUInt32LE(offset, 12);
    offset += data.length; dir.push(e);
  }
  return Buffer.concat([head, ...dir, ...images.map((i) => i.data)]);
}

// ---- Small sizes (≤ 64 px): a port of IconRenderer.tile(small: true) + drawVectorW on main ----
// macOS does not shrink the shaded 512 px icon for small sizes (the spheres turn into dark blobs); it draws the
// same W as flat shapes on a tile with a smaller margin. Rendered here with 8×8 supersampling, AppKit-style
// (sRGB blending). Coordinates are y-up like AppKit and flipped when written.
function renderSmall(S) {
  const s = S, inset = s * 0.04, rw = s - 2 * inset, radius = rw * 0.225;
  const rect = { x: inset, y: inset, w: rw, h: rw, midX: s / 2, midY: s / 2 };
  // Gradient angle 90°: first colour at the bottom, last at the top of the tile.
  const stops = [[0.07, 0.12, 0.30], [0.10, 0.33, 0.62], [0.18, 0.62, 0.78]];
  const grad = (y) => {
    let t = Math.min(1, Math.max(0, (y - rect.y) / rect.h)) * 2;
    const i = Math.min(1, Math.floor(t)); t -= i;
    return stops[i].map((c, k) => c + (stops[i + 1][k] - c) * t);
  };
  const glowC = { x: rect.midX, y: rect.midY + rect.h * 0.04 }, glowR = rect.w * 0.55;
  // molecule(): two waters, 0.96 Å / 104.5°, each turned 58° about its vertical axis.
  const half = 104.5 / 2 * Math.PI / 180, turn = 58 * Math.PI / 180;
  const dx = 0.96 * Math.sin(half), dy = 0.96 * Math.cos(half), px = dx * Math.cos(turn), gap = 0.06;
  const pts = [];
  for (const side of [-1, 1]) { const cx = side * (px + gap); pts.push([cx, 0], [cx + side * px, dy], [cx - side * px, dy]); }
  const xs = pts.map((p) => p[0]), ys = pts.map((p) => p[1]);
  const minX = Math.min(...xs), maxX = Math.max(...xs), minY = Math.min(...ys), maxY = Math.max(...ys);
  const scale = rect.w * 0.62 / (maxX - minX), cx = rect.midX, cy = rect.midY - rect.h * 0.02;
  const P = (p) => [cx + (p[0] - (minX + maxX) / 2) * scale, cy + (p[1] - (minY + maxY) / 2) * scale * 1.35];
  const poly = [1, 0, 2, 5, 3, 4].map((i) => P(pts[i])), lw = rect.w * 0.11;
  const dots = [0, 3].map((i) => P(pts[i])), dotR = lw * 1.05;
  const rimW = Math.max(1, s * 0.004);
  const segDist = (x, y, a, b) => {
    const vx = b[0] - a[0], vy = b[1] - a[1], t = Math.max(0, Math.min(1, ((x - a[0]) * vx + (y - a[1]) * vy) / (vx * vx + vy * vy)));
    return Math.hypot(x - a[0] - t * vx, y - a[1] - t * vy);
  };
  const sdTile = (x, y) => { // signed distance to the rounded rect (negative inside)
    const qx = Math.abs(x - rect.midX) - (rect.w / 2 - radius), qy = Math.abs(y - rect.midY) - (rect.h / 2 - radius);
    return Math.hypot(Math.max(qx, 0), Math.max(qy, 0)) + Math.min(Math.max(qx, qy), 0) - radius;
  };
  const over = (dst, c, a) => { // source-over, premultiplied dst [r,g,b,a]
    for (let k = 0; k < 3; k++) dst[k] = c[k] * a + dst[k] * (1 - a);
    dst[3] = a + dst[3] * (1 - a);
  };
  const N = 8, out = Buffer.alloc(S * S * 4);
  for (let py = 0; py < S; py++) for (let pxl = 0; pxl < S; pxl++) {
    const acc = [0, 0, 0, 0];
    for (let sy = 0; sy < N; sy++) for (let sx = 0; sx < N; sx++) {
      const x = pxl + (sx + 0.5) / N, y = S - (py + (sy + 0.5) / N); // y-up
      const d = sdTile(x, y), c = [0, 0, 0, 0];
      if (d <= 0) {
        over(c, grad(y), 1);
        const g = Math.hypot(x - glowC.x, y - glowC.y) / glowR;
        if (g < 1) over(c, [1, 1, 1], 0.22 * (1 - g));
        let w = Infinity; for (let k = 0; k + 1 < poly.length; k++) w = Math.min(w, segDist(x, y, poly[k], poly[k + 1]));
        if (w <= lw / 2) over(c, [0.96, 0.96, 0.96], 1);
        for (const o of dots) if (Math.hypot(x - o[0], y - o[1]) <= dotR) over(c, [0.93, 0.16, 0.16], 1);
      }
      if (Math.abs(d) <= rimW / 2) over(c, [1, 1, 1], 0.18);
      for (let k = 0; k < 4; k++) acc[k] += c[k];
    }
    const o = (py * S + pxl) * 4, a = acc[3] / (N * N);
    for (let k = 0; k < 3; k++) out[o + k] = a ? Math.round(Math.min(1, acc[k] / acc[3]) * 255) : 0;
    out[o + 3] = Math.round(a * 255);
  }
  return out;
}

// Large sizes: area-average in linear light (averaging sRGB values darkens the glossy highlights), then a light
// unsharp mask so 128/256 px stay as crisp as the natively rendered macOS sizes.
const toLin = Array.from({ length: 256 }, (_, i) => { const c = i / 255; return c <= 0.04045 ? c / 12.92 : ((c + 0.055) / 1.055) ** 2.4; });
const toSRGB = (l) => { l = Math.min(1, Math.max(0, l)); return Math.round((l <= 0.0031308 ? l * 12.92 : 1.055 * l ** (1 / 2.4) - 0.055) * 255); };
function downscaleLinear({ W, rgba }, S) {
  const lin = new Float32Array(W * W * 4);
  for (let i = 0; i < W * W; i++) { const a = rgba[i * 4 + 3] / 255; for (let k = 0; k < 3; k++) lin[i * 4 + k] = toLin[rgba[i * 4 + k]] * a; lin[i * 4 + 3] = a; }
  const k = W / S, res = new Float32Array(S * S * 4);
  const spans = (i) => { const a = i * k, b = a + k, l = []; for (let j = Math.floor(a); j < Math.min(W, Math.ceil(b)); j++) l.push([j, Math.min(b, j + 1) - Math.max(a, j)]); return l; };
  const cover = Array.from({ length: S }, (_, i) => spans(i));
  for (let y = 0; y < S; y++) for (let x = 0; x < S; x++) {
    let wsum = 0; const o = (y * S + x) * 4;
    for (const [sy, wy] of cover[y]) for (const [sx, wx] of cover[x]) { const w = wx * wy, q = (sy * W + sx) * 4; for (let c = 0; c < 4; c++) res[o + c] += lin[q + c] * w; wsum += w; }
    for (let c = 0; c < 4; c++) res[o + c] /= wsum;
  }
  // Unsharp mask (3×3 blur, amount 0.35) on premultiplied linear values.
  const sharp = new Float32Array(res.length), amt = 0.35;
  for (let y = 0; y < S; y++) for (let x = 0; x < S; x++) for (let c = 0; c < 4; c++) {
    let sum = 0, n = 0;
    for (let j = -1; j <= 1; j++) for (let i = -1; i <= 1; i++) { const yy = y + j, xx = x + i; if (yy >= 0 && yy < S && xx >= 0 && xx < S) { sum += res[(yy * S + xx) * 4 + c]; n++; } }
    const v = res[(y * S + x) * 4 + c];
    sharp[(y * S + x) * 4 + c] = v + amt * (v - sum / n);
  }
  const out = Buffer.alloc(S * S * 4);
  for (let i = 0; i < S * S; i++) {
    const a = Math.min(1, Math.max(0, sharp[i * 4 + 3]));
    for (let c = 0; c < 3; c++) out[i * 4 + c] = a > 0 ? toSRGB(sharp[i * 4 + c] / a) : 0;
    out[i * 4 + 3] = Math.round(a * 255);
  }
  return out;
}

const outDir = __dirname;
const master = decodePNG(fs.readFileSync(path.join(outDir, 'icon-master.png')));

// Windows icons fill their square (the shell adds no margin of its own): macOS's 9.8 % transparent margin and drop
// shadow made the taskbar/desktop icon look small and muddy. Crop the master to its tile (IconRenderer.tile:
// inset 0.098, corner radius 0.225 of the tile) and cut away the shadow with an exact rounded-rect mask.
function tileOnly(m) {
  const inset = m.W * 0.098, x0 = Math.floor(inset), x1 = Math.ceil(m.W - inset), C = x1 - x0;
  const rw = m.W - 2 * inset, radius = rw * 0.225, mid = m.W / 2, rgba = Buffer.alloc(C * C * 4), N = 4;
  const inside = (x, y) => { const qx = Math.abs(x - mid) - (rw / 2 - radius), qy = Math.abs(y - mid) - (rw / 2 - radius);
    return Math.hypot(Math.max(qx, 0), Math.max(qy, 0)) + Math.min(Math.max(qx, qy), 0) - radius <= 0; };
  for (let y = 0; y < C; y++) for (let x = 0; x < C; x++) {
    let cov = 0; for (let j = 0; j < N; j++) for (let i = 0; i < N; i++) cov += inside(x0 + x + (i + 0.5) / N, x0 + y + (j + 0.5) / N);
    const so = ((x0 + y) * m.W + x0 + x) * 4, o = (y * C + x) * 4;
    m.rgba.copy(rgba, o, so, so + 3); rgba[o + 3] = Math.round(m.rgba[so + 3] * cov / (N * N));
  }
  return { W: C, H: C, rgba };
}
const tile = tileOnly(master);
// Size S: the tile at (S − 2·pad) px, centred; area-averaged in linear light and sharpened (linear downscale below).
function windowsIcon(S) {
  if (S <= 16) return renderSmall(S);                 // the shaded spheres turn to blobs at 16 px: flat W (as macOS)
  const pad = S >= 48 ? Math.round(S * 0.03) : 0, inner = S - 2 * pad, img = downscaleLinear(tile, inner);
  if (!pad) return img;
  const out = Buffer.alloc(S * S * 4);
  for (let y = 0; y < inner; y++) img.copy(out, ((y + pad) * S + pad) * 4, y * inner * 4, (y + 1) * inner * 4);
  return out;
}
// Every size Windows asks for at 100–300 % scaling (taskbar 24/32/40/48, title bar 16/20/24, Explorer up to 256),
// so the shell never has to resample a neighbouring size (its resampler is what blurs icons).
const sizes = [16, 20, 24, 30, 32, 36, 40, 48, 60, 64, 72, 80, 96, 128, 256];
const images = sizes.map((s) => ({ size: s, data: png(s, windowsIcon(s)) }));
fs.writeFileSync(path.join(outDir, 'icon.ico'), ico(images));
fs.writeFileSync(path.join(outDir, 'icon.png'), png(512, master.rgba));
// In-app logo (About dialog): 192 px, drawn at 64 or 96 CSS px, so it is sharp at 100–300 % scaling.
fs.writeFileSync(path.join(outDir, 'logo.png'), png(192, windowsIcon(192)));
if (process.argv.includes('--preview')) for (const s of sizes) fs.writeFileSync(path.join(process.argv[process.argv.indexOf('--preview') + 1], `icon-${s}.png`), png(s, windowsIcon(s)));
console.log('wrote build/icon.ico, build/icon.png and build/logo.png');
