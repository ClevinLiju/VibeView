// Fragment icons: a 2-D skeletal drawing of a library or user fragment, as on macOS (VibeViewApp/Palette/
// FragmentThumbnails.swift `FragmentSketch.draw`, 33ceb70): the attachment stub points right in the accent colour,
// bonds stop at the label glyphs, ring double bonds sit inside the ring, and hydrogens on a labelled atom go on the
// side away from its bonds ("HN" when the ring lies to the right). The geometry (projection, Kekulé orders, the stub
// turned to point right, normalised to the unit square) comes from the engine: `sketch` on every `build.fragments`
// and `fragments.*` entry (MolBuild FragmentSketch.swift).

const LABEL_COLORS = { 7: '#3d7bf5', 8: '#e5484d', 9: '#30a46c', 17: '#30a46c', 16: '#d39b00', 35: '#a0662f', 53: '#8e4ec6', 15: '#f0782a' };

/** Ink and accent from the UI theme (CSS variables), so icons follow light and dark. */
export function sketchColors() {
  const cs = getComputedStyle(document.documentElement);
  return { ink: cs.getPropertyValue('--text').trim() || '#1c1d21', accent: cs.getPropertyValue('--accent').trim() || '#2563d9' };
}

/**
 * Draw `sketch` ({nodes: [{x, y, label, z}], edges: [{a, b, order}], stub: {anchor, x, y} | null}) into `canvas`,
 * in a centred square. Clears the canvas first.
 */
export function drawFragmentSketch(canvas, sketch, { ink, accent } = {}) {
  const ctx = canvas.getContext('2d');
  const W = canvas.width, H = canvas.height;
  ctx.clearRect(0, 0, W, H);
  const nodes = sketch?.nodes || [];
  if (!nodes.length) return;
  if (!ink || !accent) { const c = sketchColors(); ink ||= c.ink; accent ||= c.accent; }
  const side = Math.min(W, H);
  const rect = { x: (W - side) / 2, y: (H - side) / 2, w: side, h: side };
  const pad = side * 0.12;
  const box = { x: rect.x + pad, y: rect.y + pad, w: side - 2 * pad, h: side - 2 * pad };
  const P = (p) => ({ x: box.x + p.x * box.w, y: box.y + p.y * box.h });
  const lw = Math.max(1, side / 26);
  const fontSize = Math.max(7, side * 0.2);
  ctx.font = `600 ${fontSize}px "Segoe UI", system-ui, sans-serif`;
  const capH = ctx.measureText('H').actualBoundingBoxAscent || fontSize * 0.7;
  const margin = lw * 1.3;
  const pts = nodes.map(P);
  const cen = pts.reduce((s, p) => ({ x: s.x + p.x / pts.length, y: s.y + p.y / pts.length }), { x: 0, y: 0 });
  const stub = sketch.stub && nodes[sketch.stub.anchor] ? { anchor: sketch.stub.anchor, to: P(sketch.stub) } : null;
  const edges = sketch.edges || [];
  const neighbours = nodes.map(() => []);
  for (const e of edges) { neighbours[e.a].push(e.b); neighbours[e.b].push(e.a); }

  // Label layout: the element symbol centred on its atom; hydrogens on the side away from the bonds. `box` (cap
  // height, not the line height) is what bonds are trimmed against.
  const layouts = nodes.map(() => null);
  const texts = [];   // [text, x, baselineY, colour]
  nodes.forEach((n, i) => {
    if (!n.label) return;
    const p = pts[i];
    const sym = n.label.match(/^[A-Z][a-z]?/)?.[0] || n.label;
    const hPart = n.label.slice(sym.length);
    const dirs = neighbours[i].map((j) => ({ x: pts[j].x - p.x, y: pts[j].y - p.y }));
    if (stub?.anchor === i) dirs.push({ x: stub.to.x - p.x, y: stub.to.y - p.y });
    const eps = 0.5;
    const left = dirs.some((d) => d.x < -eps), right = dirs.some((d) => d.x > eps);
    const colour = LABEL_COLORS[n.z] || ink;
    const symW = ctx.measureText(sym).width;
    const base = p.y + capH / 2;
    if (hPart && left && right) {
      // Bonds on both sides: stack the H above or below the symbol, on the side with fewer bonds.
      const below = dirs.reduce((s, d) => s + d.y, 0) < 0;
      const hW = ctx.measureText(hPart).width;
      texts.push([sym, p.x - symW / 2, base, colour]);
      texts.push([hPart, p.x - hW / 2, base + (below ? 1 : -1) * capH * 1.6, colour]);
      layouts[i] = inset({ x: p.x - symW / 2, y: p.y - capH / 2, w: symW, h: capH }, margin);
      return;
    }
    const hLeft = !!hPart && right && !left;
    const text = hLeft ? hPart + sym : n.label;
    const tw = ctx.measureText(text).width;
    let x = hLeft ? p.x + symW / 2 - tw : p.x - symW / 2;
    x = Math.min(Math.max(x, rect.x + 1), rect.x + rect.w - tw - 1);
    texts.push([text, x, base, colour]);
    layouts[i] = inset({ x, y: p.y - capH / 2, w: tw, h: capH }, margin);
  });
  // Distance from p (inside r) along the unit direction (ux, uy) to the edge of r.
  const exit = (p, ux, uy, r) => {
    let t = Infinity;
    if (ux > 1e-6) t = Math.min(t, (r.x + r.w - p.x) / ux); else if (ux < -1e-6) t = Math.min(t, (r.x - p.x) / ux);
    if (uy > 1e-6) t = Math.min(t, (r.y + r.h - p.y) / uy); else if (uy < -1e-6) t = Math.min(t, (r.y - p.y) / uy);
    return Number.isFinite(t) ? Math.max(t, 0) : 0;
  };
  const trimmed = (a, pa, pb, b) => {
    const dx = pb.x - pa.x, dy = pb.y - pa.y, len = Math.max(Math.hypot(dx, dy), 1e-6), ux = dx / len, uy = dy / len;
    let s = pa, e = pb;
    if (layouts[a]) { const t = exit(pa, ux, uy, layouts[a]); s = { x: pa.x + ux * t, y: pa.y + uy * t }; }
    if (b != null && layouts[b]) { const t = exit(pb, -ux, -uy, layouts[b]); e = { x: pb.x - ux * t, y: pb.y - uy * t }; }
    return [s, e];
  };
  // Centre of the smallest ring through edge a–b (shortest other path from a to b), null when not in a ring.
  const ringCentre = (a, b) => {
    const prev = nodes.map(() => -1); prev[a] = a;
    const queue = [a];
    for (let k = 0; k < queue.length; k++) {
      const x = queue[k];
      for (const y of neighbours[x]) if (prev[y] === -1 && !(x === a && y === b)) { prev[y] = x; queue.push(y); }
    }
    if (prev[b] === -1) return null;
    const path = [b]; let x = b;
    while (x !== a) { x = prev[x]; path.push(x); }
    return path.reduce((s, i) => ({ x: s.x + pts[i].x / path.length, y: s.y + pts[i].y / path.length }), { x: 0, y: 0 });
  };
  const line = (s, e, colour) => {
    ctx.strokeStyle = colour; ctx.lineWidth = lw; ctx.lineCap = 'round';
    ctx.beginPath(); ctx.moveTo(s.x, s.y); ctx.lineTo(e.x, e.y); ctx.stroke();
  };

  if (stub) {
    const [s, e] = trimmed(stub.anchor, pts[stub.anchor], stub.to, null);
    line(s, e, accent);
    ctx.fillStyle = accent; ctx.beginPath(); ctx.arc(e.x, e.y, lw * 1.4, 0, Math.PI * 2); ctx.fill();
  }
  for (const ed of edges) {
    const [s, e] = trimmed(ed.a, pts[ed.a], pts[ed.b], ed.b);
    const dx = e.x - s.x, dy = e.y - s.y, len = Math.max(Math.hypot(dx, dy), 1e-6);
    let nx = -dy / len, ny = dx / len;
    const off = lw * 2;
    const sh = (p, k) => ({ x: p.x + nx * k, y: p.y + ny * k });
    if (ed.order === 2) {
      const mid = { x: (s.x + e.x) / 2, y: (s.y + e.y) / 2 };
      const rc = ringCentre(ed.a, ed.b);
      if (rc) {
        // In a ring: full line on the ring bond, shorter second line inside the ring (toward its centre).
        if ((rc.x - mid.x) * nx + (rc.y - mid.y) * ny < 0) { nx = -nx; ny = -ny; }
        line(s, e, ink);
        const shA = layouts[ed.a] ? 0.06 : 0.16, shB = layouts[ed.b] ? 0.06 : 0.16;
        line({ x: s.x + dx * shA + nx * off, y: s.y + dy * shA + ny * off }, { x: e.x - dx * shB + nx * off, y: e.y - dy * shB + ny * off }, ink);
      } else {
        // Chain or terminal (C=O, C=C): two lines centred on the bond.
        if ((cen.x - mid.x) * nx + (cen.y - mid.y) * ny < 0) { nx = -nx; ny = -ny; }
        line(sh(s, off / 2), sh(e, off / 2), ink);
        line(sh(s, -off / 2), sh(e, -off / 2), ink);
      }
    } else if (ed.order === 3) {
      line(s, e, ink); line(sh(s, off), sh(e, off), ink); line(sh(s, -off), sh(e, -off), ink);
    } else {
      line(s, e, ink);
    }
  }
  ctx.textBaseline = 'alphabetic';
  for (const [t, x, y, c] of texts) { ctx.fillStyle = c; ctx.fillText(t, x, y); }
}

function inset(r, m) { return { x: r.x - m, y: r.y - m, w: r.w + 2 * m, h: r.h + 2 * m }; }
