// Ligand diagram (View ▸ Ligand Diagram…, Inspector ▸ Biomolecule, console `ligand diagram [name]`): the ligand drawn in 2D
// with the residues it touches around it: hydrogen bonds, salt bridges, π stacking, cation–π, halogen bonds, metal
// coordination and hydrophobic contacts, and the same as a table. A window beside the 3D view, not over it: a click on a
// residue shows it in 3D, dragging moves its label. Engine protein.ligandDiagram (Methods+ProteinLigand.swift; the criteria are PLIP's,
// MolCore LigandInteractions.swift).
import { h, $, clear, toast } from './dom.js';
import { api, request, copyText, copyImage as copyPNG } from './api.js';
import { saveFileDialog } from './save-dialog.js';
import { svgToPngBase64 } from './drawing2d.js';

const NS = 'http://www.w3.org/2000/svg';
// Colours of the Okabe–Ito palette (or darker ones of the same hue); every kind also has its own dash pattern.
const KINDS = {
  hydrogenBond: { name: 'Hydrogen bond', colour: '#0072B2', dash: '6 4', width: 1.8 },
  saltBridge: { name: 'Salt bridge', colour: '#D55E00', dash: '2 3.5', width: 2.6 },
  stacking: { name: 'π stacking', colour: '#007A5A', dash: '10 4', width: 1.8 },
  cationPi: { name: 'Cation–π', colour: '#B3478A', dash: '10 3 2 3', width: 1.8 },
  halogenBond: { name: 'Halogen bond', colour: '#0E8C99', dash: '4 2', width: 2.2 },
  metal: { name: 'Metal coordination', colour: '#6B4FA3', dash: '', width: 1.8 },
  covalent: { name: 'Covalent bond', colour: '#222222', dash: '', width: 2.6 },
  hydrophobic: { name: 'Hydrophobic contact', colour: '#8A8F98', dash: '1.5 4', width: 1.5 },
};
const ORDER = Object.keys(KINDS);
// Label colours by the residue's character: fill, border.
const CLASSES = { acid: ['#FBE3DC', '#C4562B'], base: ['#DCE8F8', '#3A6EA8'], polar: ['#E6F2F1', '#4C8C88'], apolar: ['#F4F1DF', '#A59A4E'], metal: ['#E9E3F4', '#6B4FA3'], water: ['#E4F1FB', '#5B9BD5'], other: ['#EFEFF1', '#8A8F98'] };
const RESIDUE_CLASS = { ASP: 'acid', GLU: 'acid', ARG: 'base', LYS: 'base', HIS: 'base', SER: 'polar', THR: 'polar', ASN: 'polar', GLN: 'polar', TYR: 'polar', CYS: 'polar',
  GLY: 'apolar', ALA: 'apolar', VAL: 'apolar', LEU: 'apolar', ILE: 'apolar', MET: 'apolar', PHE: 'apolar', TRP: 'apolar', PRO: 'apolar' };
const FONT = 'Arial, Helvetica, sans-serif';

const classOf = (n) => (n.kind === 'metal' ? 'metal' : n.kind === 'water' ? 'water' : RESIDUE_CLASS[n.name] || 'other');
const polar = (c) => c.kind !== 'hydrophobic';
const atomsText = (names, detail) => (names.length > 3 ? (detail === 'ring' || names.length >= 5 ? `ring (${names[0]}…)` : names.join(', ')) : names.join(', '));

/** Rows of the table and the CSV. */
export function contactRows(r) {
  return r.contacts.map((c) => {
    const n = r.nodes[c.node];
    const role = { donor: 'ligand donates', acceptor: 'ligand accepts', cation: 'ligand positive', anion: 'ligand negative', ring: 'ligand ring', metal: 'ligand metal' }[c.detail] ?? c.detail;
    return { kind: KINDS[c.kind].name, residue: n.label, partner: atomsText(c.partnerNames, c.kind === 'cationPi' && c.detail === 'cation' ? 'ring' : ''), ligand: atomsText(c.ligandNames, c.detail),
      distance: c.distance.toFixed(2), angle: c.angle == null ? '' : c.angle.toFixed(0), detail: c.kind === 'metal' && c.detail === 'donor' ? 'ligand on the metal' : role, node: c.node, contact: c };
  });
}

export function contactsCSV(r) {
  const cell = (s) => (/[",\n]/.test(s) ? `"${String(s).replace(/"/g, '""')}"` : String(s));
  const lines = [['Interaction', 'Residue', 'Chain', 'Number', 'Residue atoms', 'Ligand atoms', 'Distance (Å)', 'Angle (°)', 'Detail']];
  contactRows(r).forEach((row) => {
    const n = r.nodes[row.node];
    lines.push([row.kind, n.name, n.chain, `${n.seq}${n.iCode}`, row.contact.partnerNames.join(' '), row.contact.ligandNames.join(' '), row.contact.distance.toFixed(3), row.contact.angle == null ? '' : row.contact.angle.toFixed(1), row.detail]);
  });
  return lines.map((l) => l.map(cell).join(',')).join('\r\n') + '\r\n';
}

const el = (tag, attrs = {}, ...children) => {
  const e = document.createElementNS(NS, tag);
  for (const [k, v] of Object.entries(attrs)) if (v != null) e.setAttribute(k, typeof v === 'number' ? String(Math.round(v * 100) / 100) : v);
  e.append(...children);
  return e;
};

/** Where the line from (x, y) towards a label meets its edge. */
function edge(n, x, y) {
  const dx = x - n.x, dy = y - n.y, k = Math.min(1, Math.min(Math.abs(dx) > 1e-6 ? n.w / 2 / Math.abs(dx) : Infinity, Math.abs(dy) > 1e-6 ? n.h / 2 / Math.abs(dy) : Infinity));
  return [n.x + dx * k, n.y + dy * k];
}

/** The lines drawn: every polar contact, and for a residue with none, its closest hydrophobic one. */
export function drawnContacts(r) {
  const out = r.contacts.filter(polar), seen = new Set(out.map((c) => c.node));
  for (const c of r.contacts) if (!polar(c) && !seen.has(c.node)) { seen.add(c.node); out.push(c); }   // sorted by distance
  return out;
}

/** The whole diagram as one SVG element (white paper; also what is exported). */
export function diagramSVG(r) {
  const lines = drawnContacts(r), used = ORDER.filter((k) => lines.some((c) => c.kind === k));
  let x0 = r.view.x, y0 = r.view.y, x1 = r.view.x + r.view.width, y1 = r.view.y + r.view.height;
  for (const n of r.nodes) { x0 = Math.min(x0, n.x - n.w / 2 - 14); x1 = Math.max(x1, n.x + n.w / 2 + 14); y0 = Math.min(y0, n.y - n.h / 2 - 14); y1 = Math.max(y1, n.y + n.h / 2 + 14); }
  // Legend: as many columns as fit.
  const col = 158; if (x1 - x0 < col * Math.min(2, used.length) + 24) { const more = col * Math.min(2, used.length) + 24 - (x1 - x0); x0 -= more / 2; x1 += more / 2; }
  const cols = Math.max(1, Math.min(used.length, Math.floor((x1 - x0 - 24) / col))), rows = Math.ceil(used.length / cols);
  const top = 26, H = y1 - y0 + top + (rows ? rows * 18 + 14 : 0), W = x1 - x0;
  const svg = el('svg', { xmlns: NS, width: W, height: H, viewBox: `${x0.toFixed(1)} ${(y0 - top).toFixed(1)} ${W.toFixed(1)} ${H.toFixed(1)}`, 'font-family': FONT });
  svg.append(el('rect', { x: x0, y: y0 - top, width: W, height: H, fill: '#FFFFFF' }));
  svg.append(el('text', { x: x0 + 12, y: y0 - top + 20, 'font-size': 13, 'font-weight': 700, fill: '#1C1D21' }, r.ligand.label));
  if (r.ligand.compound) {
    const room = Math.floor((W - 30 - r.ligand.label.length * 8.5) / 5.6), t = r.ligand.compound.length > room ? r.ligand.compound.slice(0, Math.max(0, room - 1)) + '…' : r.ligand.compound;
    if (room > 6) svg.append(el('text', { x: x0 + 22 + r.ligand.label.length * 8.5, y: y0 - top + 20, 'font-size': 11, fill: '#666A73' }, t));
  }
  const g = el('g', { class: 'lg-lines', fill: 'none', 'stroke-linecap': 'butt' }), marks = el('g'), texts = el('g', { 'font-size': 10.5, 'text-anchor': 'middle' });
  const placed = [];
  for (const c of lines) {
    const n = r.nodes[c.node], k = KINDS[c.kind], [ex, ey] = edge(n, c.x, c.y), L = Math.hypot(ex - c.x, ey - c.y) || 1;
    const single = c.ligandAtoms.length === 1, back = single ? Math.min(10, L / 4) : 0;
    const sx = c.x + (ex - c.x) * back / L, sy = c.y + (ey - c.y) * back / L;
    g.append(el('line', { x1: sx, y1: sy, x2: ex, y2: ey, stroke: k.colour, 'stroke-width': k.width, 'stroke-dasharray': k.dash || null, 'data-node': c.node }));
    if (!single) marks.append(el('circle', { cx: c.x, cy: c.y, r: 3, fill: k.colour }));
    if (!polar(c)) continue;
    // Distance beside the line's middle, moved along it when another is there.
    const t = c.distance.toFixed(1) + ' Å', w = t.length * 5.6 + 4;
    let at = null;
    for (const f of [0.55, 0.42, 0.68, 0.3, 0.8]) { const p = [sx + (ex - sx) * f, sy + (ey - sy) * f]; if (!placed.some((q) => Math.abs(q[0] - p[0]) < w && Math.abs(q[1] - p[1]) < 14)) { at = p; break; } }
    at ||= [sx + (ex - sx) * 0.55, sy + (ey - sy) * 0.55]; placed.push(at);
    texts.append(el('rect', { x: at[0] - w / 2, y: at[1] - 7, width: w, height: 14, fill: '#FFFFFF', 'fill-opacity': 0.88 }), el('text', { x: at[0], y: at[1] + 3.7, fill: k.colour }, t));
  }
  svg.append(g);
  const inner = document.importNode(new DOMParser().parseFromString(r.drawing.svg, 'image/svg+xml').documentElement, true);
  svg.append(el('g', { class: 'lg-ligand' }, ...inner.childNodes), marks, texts);
  r.nodes.forEach((n, i) => {
    const [fill, border] = CLASSES[classOf(n)];
    svg.append(el('g', { class: 'lg-node', 'data-node': i }, el('rect', { x: n.x - n.w / 2, y: n.y - n.h / 2, width: n.w, height: n.h, rx: 7, fill, stroke: border, 'stroke-width': 1.2 }),
      el('text', { x: n.x, y: n.y + 4.4, 'text-anchor': 'middle', 'font-size': 12.5, fill: '#1C1D21' }, n.label)));
  });
  used.forEach((k, i) => {
    const x = x0 + 14 + (i % cols) * col, y = y1 + 14 + Math.floor(i / cols) * 18, s = KINDS[k];
    svg.append(el('line', { x1: x, y1: y, x2: x + 26, y2: y, stroke: s.colour, 'stroke-width': s.width, 'stroke-dasharray': s.dash || null }), el('text', { x: x + 32, y: y + 3.8, 'font-size': 11, fill: '#444852' }, s.name));
  });
  return svg;
}

export function diagramSVGText(r) {
  const s = diagramSVG(r);
  for (const e of s.querySelectorAll('[data-node]')) e.removeAttribute('data-node');
  return new XMLSerializer().serializeToString(s);
}

let win = null;   // the open window: {root, load, close, result}

/** Opens the window (or the one that is open) on a ligand: {name}, {group}, or the selected or largest one. */
export async function openLigandDiagram(app, what = {}) {
  if (win) { await win.load(what); return win; }
  const vp = app.viewport;
  let r = null, doc = null, ticket = 0;
  const pick = h('select', { 'aria-label': 'Ligand', title: 'Ligands of the structure, the largest first', onchange: () => load({ group: Number(pick.value) }) });
  const water = h('input', { type: 'checkbox', onchange: () => load({ group: r?.ligand?.group }) });
  const paper = h('div.lg-paper'), note = h('div.lg-note'), table = h('div.lg-table');
  const base = () => `${String(doc?.name || 'structure').replace(/\.[^.]+$/, '')}-${r.ligand.label.replace(/\s+/g, '-')}`.replace(/[\\/:*?"<>|]+/g, '_');
  const save = async (ext, name, write) => {
    if (r?.status !== 'ok') return;
    try {
      const p = await saveFileDialog({ title: `Save the ligand diagram as ${name}`, defaultPath: `${base()}.${ext}`, filters: [{ name, extensions: [ext] }, { name: 'All files', extensions: ['*'] }] });
      if (!p) return;
      await write(p); app.status(`Saved ${p.split(/[\\/]/).pop()}`);
    } catch (e) { toast(`Could not save the diagram: ${e.message}`, { kind: 'error' }); }
  };
  const btn = (text, title, onclick) => h('button.btn.small', { title, onclick }, text);
  const root = h('div.lg-window', { role: 'dialog', 'aria-label': 'Ligand diagram', tabindex: '-1' },
    h('div.lg-head', {}, h('b', {}, 'Ligand Diagram'), pick, h('label.check', { title: 'Also show the waters hydrogen-bonded to the ligand' }, water, 'Water'), h('span.grow'),
      h('button.icon-btn', { title: 'Close (Esc)', 'aria-label': 'Close', innerHTML: '&#x2715;', onclick: () => close() })),
    paper, note, table,
    h('div.lg-foot', {},
      btn('Copy Image', 'Copy the diagram as a PNG picture', async () => { if (r?.status !== 'ok') return; try { await copyPNG(await svgToPngBase64(diagramSVGText(r), 3)); app.status('Ligand diagram copied as an image'); } catch (e) { toast(`Could not copy the image: ${e.message}`, { kind: 'warn' }); } }),
      btn('Copy Table', 'Copy the interactions as comma-separated values', () => { if (r?.status === 'ok') { copyText(contactsCSV(r)); app.status('Interactions copied as CSV'); } }),
      h('span.grow'),
      btn('SVG…', 'Save the diagram as SVG', () => save('svg', 'SVG image', (p) => api.writeTextFile(p, diagramSVGText(r)))),
      btn('PNG…', 'Save the diagram as PNG (3× the size on screen)', () => save('png', 'PNG image', async (p) => api.writeFileBase64(p, await svgToPngBase64(diagramSVGText(r), 3)))),
      btn('CSV…', 'Save the interactions as a table', () => save('csv', 'Comma-separated values', (p) => api.writeTextFile(p, contactsCSV(r))))));
  const focus = (i) => { if (doc === app.active && r.nodes[i]) app.focusResidue?.(r.nodes[i].atom); };
  const hover = (i) => {
    for (const e of root.querySelectorAll('.on')) e.classList.remove('on');
    if (i == null || doc !== app.active) { vp.setHover(null); return; }
    for (const e of root.querySelectorAll(`[data-node="${i}"]`)) e.classList.add('on');
    vp.setHover({ kind: 'atom', index: r.nodes[i].atom, atoms: vp.residueFocus.residueAtoms(r.nodes[i].atom) });
  };
  const paint = () => {
    const svg = diagramSVG(r), w = Number(svg.getAttribute('width')), hh = Number(svg.getAttribute('height'));
    svg.removeAttribute('width'); svg.removeAttribute('height');
    svg.style.maxWidth = w * 1.5 + 'px'; svg.style.maxHeight = hh * 1.5 + 'px';
    svg.setAttribute('role', 'img'); svg.setAttribute('aria-label', `${r.ligand.label} and the ${r.nodes.length} residues around it`);
    clear(paper).append(svg);
    svg.querySelectorAll('.lg-node').forEach((g) => {
      const i = Number(g.dataset.node), n = r.nodes[i];
      g.addEventListener('pointerenter', () => hover(i)); g.addEventListener('pointerleave', () => hover(null));
      g.addEventListener('pointerdown', (e) => {
        if (e.button !== 0) return;
        e.preventDefault();
        const s = svg.getScreenCTM().a, start = { x: e.clientX, y: e.clientY, nx: n.x, ny: n.y }; let moved = false;
        const move = (ev) => {
          const dx = ev.clientX - start.x, dy = ev.clientY - start.y;
          if (!moved && Math.hypot(dx, dy) < 4) return;
          moved = true; n.x = start.nx + dx / s; n.y = start.ny + dy / s;
          g.setAttribute('transform', `translate(${dx / s} ${dy / s})`);
        };
        const up = () => { window.removeEventListener('pointermove', move); window.removeEventListener('pointerup', up); if (moved) paint(); else focus(i); };
        window.addEventListener('pointermove', move); window.addEventListener('pointerup', up);
      });
    });
  };
  const fill = () => {
    clear(pick); for (const c of r.choices || []) pick.append(h('option', { value: String(c.group), title: c.compound || '' }, `${c.label}${c.compound ? ' (' + c.compound.toLowerCase() + ')' : ''}`));
    pick.disabled = (r.choices || []).length < 2;
    clear(table); clear(note);
    if (r.status !== 'ok') { clear(paper).append(h('div.lg-empty', {}, r.message)); return; }
    if (!r.choices.some((c) => c.group === r.ligand.group)) pick.prepend(h('option', { value: String(r.ligand.group) }, r.ligand.label));
    pick.value = String(r.ligand.group);
    paint();
    const c = r.criteria;
    note.append(r.message ? r.message + ' ' : '', h('span', { title: `PLIP's defaults: hydrogen bond, donor to acceptor up to ${c.hydrogenBond} Å and D–H…A over ${c.donorAngle}°; salt bridge up to ${c.saltBridge} Å between charges; hydrophobic C–C up to ${c.hydrophobic} Å; stacking up to ${c.stacking} Å and cation–π up to ${c.cationPi} Å between centres; halogen bond up to ${c.halogenBond} Å; metal up to ${c.metal} Å.\nHydrogens missing from the file are placed where the heavy atoms fix them; O–H and N–H₃⁺ are taken at their best angle.` }, 'Contacts by geometry, with the distances PLIP uses. Click a residue to see it in 3D, drag to move its label.'));
    if (!r.contacts.length) return;
    const rows = contactRows(r);
    table.append(h('table', {}, h('thead', {}, h('tr', {}, ...['Interaction', 'Residue', 'Its atoms', 'Ligand atoms', 'Å', '°', ''].map((t) => h('th', {}, t)))),
      h('tbody', {}, rows.map((x) => h('tr', { dataset: { node: x.node }, tabindex: '0', title: 'Show in 3D', onclick: () => focus(x.node), onkeydown: (e) => { if (e.key === 'Enter' || e.key === ' ') { e.preventDefault(); focus(x.node); } }, onpointerenter: () => hover(x.node), onpointerleave: () => hover(null) },
        h('td', {}, h('i.lg-dot', { style: { background: KINDS[x.contact.kind].colour } }), x.kind), h('td', {}, x.residue), h('td', { title: x.contact.partnerNames.join(' ') }, x.partner), h('td', { title: x.contact.ligandNames.join(' ') }, x.ligand), h('td.num', {}, x.distance), h('td.num', {}, x.angle), h('td.dim', {}, x.detail))))));
  };
  async function load(q = {}) {
    const d = app.active, my = ++ticket;
    if (!d) { close(); return null; }
    const prefer = [...(vp.residueFocus.state?.center || d.selection || [])].slice(0, 200);
    try {
      const got = await request('protein.ligandDiagram', { docId: d.docId, waters: water.checked, ...(q.group != null ? { group: q.group } : q.name ? { name: q.name } : { prefer }) });
      if (my !== ticket || d !== app.active) return null;
      r = got; doc = d;
    } catch (e) { if (my !== ticket) return null; r = { status: 'error', message: e.message, choices: r?.choices || [] }; }
    if (win) win.result = r;
    fill();
    return r;
  }
  // The structure changes: the same ligand again, or the other document's.
  let t = 0;
  const changed = () => { clearTimeout(t); t = setTimeout(() => { if (win) load(doc === app.active && r?.ligand ? { name: r.ligand.label } : {}); }, 120); };
  const offs = ['molecule', 'doc'].map((n) => app.on(n, changed));
  const key = (e) => { if (e.key === 'Escape') { e.preventDefault(); e.stopPropagation(); close(); } };
  root.addEventListener('keydown', key);
  function close() {
    if (!win) return;
    win = null; clearTimeout(t); ticket++;
    for (const off of offs) off();
    vp.setHover(null); root.remove(); $('#viewport canvas')?.focus();
  }
  // Dragged by its header.
  root.querySelector('.lg-head').addEventListener('pointerdown', (e) => {
    if (e.button !== 0 || e.target.closest('select, input, button, label')) return;
    const b = root.getBoundingClientRect(), dx = e.clientX - b.left, dy = e.clientY - b.top;
    const move = (ev) => { root.style.right = 'auto'; root.style.left = Math.max(0, Math.min(window.innerWidth - 80, ev.clientX - dx)) + 'px'; root.style.top = Math.max(0, Math.min(window.innerHeight - 40, ev.clientY - dy)) + 'px'; };
    const up = () => { window.removeEventListener('pointermove', move); window.removeEventListener('pointerup', up); };
    window.addEventListener('pointermove', move); window.addEventListener('pointerup', up);
  });
  win = { root, load, close, result: null, focus };
  document.body.append(root);
  const v = $('#viewport-wrap').getBoundingClientRect(), wide = Math.min(620, Math.max(420, v.width * 0.55));
  Object.assign(root.style, { width: wide + 'px', left: Math.max(8, v.right - wide - 12) + 'px', top: v.top + 12 + 'px', height: Math.max(360, Math.min(v.height - 24, 760)) + 'px' });
  await load(what);
  root.focus({ preventScroll: true });
  return win;
}

/** Console `ligand [list | diagram [name]]`. */
export function installLigandDiagram(app) {
  const prev = app.consoleIntercept;
  app.consoleIntercept = async (line, print) => {
    const words = line.trim().split(/\s+/);
    if (words[0]?.toLowerCase() !== 'ligand' || line.includes(';')) return prev ? prev(line, print) : false;
    const what = (words[1] || 'list').toLowerCase(), name = words.slice(2).join(' ');
    if (!['list', 'diagram', 'close', 'off'].includes(what)) { print('usage: ligand list | ligand diagram [name, e.g. JZ4 or HEM 142 A] | ligand close', 'error'); return true; }
    if (what === 'close' || what === 'off') { win?.close(); print('ligand diagram closed', 'success'); return true; }
    const d = app.active;
    if (!d) { print('No structure.', 'error'); return true; }
    try {
      const w = what === 'diagram' ? await openLigandDiagram(app, name ? { name } : {}) : null;
      const r = w ? w.result : await request('protein.ligandDiagram', { docId: d.docId });
      if (what === 'list') {
        if (!r.choices?.length) print('the structure has no ligand', 'error');
        else print(r.choices.map((c) => `${c.label}  ${c.heavyAtoms} heavy atoms${c.compound ? '  ' + c.compound : ''}`).join('\n'), 'success');
        return true;
      }
      if (r.status !== 'ok') { w.close(); print(r.message, 'error'); return true; }
      print([`${r.ligand.label}: ${r.contacts.length} contacts with ${r.nodes.length} residues`, ...contactRows(r).map((x) => `${x.kind}: ${x.residue} ${x.partner} – ${x.ligand}  ${x.distance} Å${x.angle ? `, ${x.angle}°` : ''}${x.detail ? `  (${x.detail})` : ''}`)].join('\n'), 'success');
    } catch (e) { print(e.message, 'error'); }
    return true;
  };
}

/** Smoke check (VIBEVIEW_SMOKE_LIGAND): "<ligand name>[;water][;focus:<n>][;size:<w>x<h>][;export]". */
export async function smokeLigand(app, spec, log) {
  const wait = (ms) => new Promise((r) => setTimeout(r, ms));
  for (let k = 0; k < 80 && !app.viewport.residueFocus.groups(); k++) await wait(100);
  const [name, ...steps] = spec.split(';');
  const t0 = performance.now(), w = await openLigandDiagram(app, name && name !== '-' ? { name } : {});
  let r = w.result, ok = r?.status === 'ok';
  if (!ok) { log(`ligand: ${r?.message}`); return { ok }; }
  if (steps.includes('water')) { w.root.querySelector('input[type=checkbox]').click(); await wait(900); r = w.result; }
  log(`ligand: ${r.ligand.label} ${r.ligand.compound} ${r.ligand.formula}, ${r.nodes.length} residues, ${(performance.now() - t0).toFixed(0)} ms; choices ${r.choices.map((c) => c.label).join(', ')}`);
  for (const x of contactRows(r)) log(`ligand:   ${x.kind} | ${x.residue} ${x.partner} | ${x.ligand} | ${x.distance} Å ${x.angle ? x.angle + '°' : ''} | ${x.detail}`);
  const over = r.nodes.flatMap((a, i) => r.nodes.slice(i + 1).filter((b) => Math.abs(a.x - b.x) < (a.w + b.w) / 2 && Math.abs(a.y - b.y) < (a.h + b.h) / 2).map((b) => `${a.label}/${b.label}`));
  log(`ligand: overlapping labels ${over.length ? over.join(', ') : 'none'}`); ok = ok && !over.length;
  for (const s of steps) {
    if (s.startsWith('focus:')) { w.focus(Number(s.slice(6))); await wait(800); log(`ligand: focus ${app.viewport.residueFocus.state?.tag.label}`); ok = app.viewport.residueFocus.active() && ok; }
    if (s.startsWith('size:')) { const [width, height] = s.slice(5).split('x'); Object.assign(w.root.style, { left: '60px', top: '60px', width: width + 'px', height: height + 'px' }); await wait(300); }
    if (s === 'export') { const text = diagramSVGText(r), png = await svgToPngBase64(text, 2); ok = ok && text.startsWith('<') && png.length > 10000; log(`ligand: PNG ${(png.length * 0.75 / 1024).toFixed(0)} KB, CSV ${contactsCSV(r).split('\r\n').length - 2} rows`); }
  }
  return { ok };
}
