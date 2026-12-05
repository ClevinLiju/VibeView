// Atomic charge schemes (macOS 412ed36 ChargeActions.swift / InspectorView ChargesSection): pick Mulliken, Löwdin,
// Hirshfeld, CM5, NBO, APT, ChelpG, MK, ESP or xtb charges from the loaded output (engine doc.result `charges` +
// `chargeSchemes`, Methods+Charges.swift), colour the atoms by charge with a legend and a symmetric range
// (viewport option chargeRange, 0 = auto), show charges as labels, and compare one atom (or all) across schemes.
// The chosen scheme is per document (d.chargeScheme); its values are written into the atoms' `charge` fields, which
// the viewport colours and labels read. View ▸ Charges and the console `charges` command drive the same state.
import { h, clear, select, modal, toast } from './dom.js';
import { request, copyText } from './api.js';
import { hasResultData } from './shell.js';

export const CHARGE_SCHEMES = ['Mulliken', 'Löwdin', 'Hirshfeld', 'Becke', 'CM5', 'NBO', 'APT', 'ChelpG', 'MK', 'ESP', 'xtb'];
const RANGES = [0.1, 0.25, 0.5, 1.0];
// viewport.js schemeColors: THREE.Color(0.84, 0.10, 0.11) and (0.13, 0.30, 0.86) are linear; the legend shows them in sRGB.
const srgb = (c) => Math.round(255 * (c <= 0.0031308 ? 12.92 * c : 1.055 * c ** (1 / 2.4) - 0.055));
const css = (r, g, b) => `rgb(${srgb(r)}, ${srgb(g)}, ${srgb(b)})`;
const NEG = css(0.84, 0.1, 0.11), POS = css(0.13, 0.3, 0.86);
const signed = (x, n = 4) => (x >= 0 ? '+' : '−') + Math.abs(x).toFixed(n);

/** doc.result of `d` (cached on d.cache.result), or null when the document has no calculation output. */
export async function loadResult(d) {
  if (!d || !hasResultData(d)) return null;
  if (d.cache.result) return d.cache.result;
  d.cache.resultLoading ??= request('doc.result', { docId: d.docId })
    .then((r) => { d.cache.result = r; return r; })
    .finally(() => { delete d.cache.resultLoading; });
  try { return await d.cache.resultLoading; } catch { return null; }
}

/** Schemes with one value per atom of the shown structure, in display order: [{name, help}]. */
export function chargeSchemes(d) {
  const r = d?.cache?.result; if (!r) return [];
  const n = d.molecule.atoms.length;
  const list = r.chargeSchemes || Object.keys(r.charges || {}).map((name) => ({ name, help: name }));
  return list.filter((s) => (r.charges?.[s.name] || []).length === n && n > 0);
}

/** The scheme in use: the chosen one if the output has it, else the first. */
export function activeScheme(d) {
  const s = chargeSchemes(d);
  return s.find((x) => x.name === d.chargeScheme)?.name ?? s[0]?.name ?? null;
}
export function activeCharges(d) {
  const s = activeScheme(d);
  return s ? d.cache.result.charges[s] : [];
}

/** Writes the active scheme's charges into the atoms (once per molecule object and scheme). */
function applyCharges(app, d, { force = false } = {}) {
  const s = activeScheme(d);
  if (!s) return false;
  const key = s + '|' + d.molecule.atoms.length;
  if (!force && d.molecule.__chargeKey === key) return false;
  const q = d.cache.result.charges[s];
  d.molecule.atoms.forEach((a, i) => { a.charge = q[i] ?? 0; });
  Object.defineProperty(d.molecule, '__chargeKey', { value: key, writable: true, configurable: true, enumerable: false });
  if (d === app.active) {
    const o = app.viewport.options;
    if (o.colorScheme === 'charge') app.viewport.rebuild();
    app.viewport.dirty = true;
  }
  return true;
}

async function refresh(app, d) {
  if (!d) return;
  await loadResult(d);
  if (!app.docs.includes(d)) return;
  applyCharges(app, d);
  if (d === app.active) app.emit('charges', d);
}

/** Picks a scheme and, unless asked not to, colours the atoms by it. */
export async function showCharges(app, scheme, { colour = true, quiet = false } = {}) {
  const d = app.active; if (!d) return false;
  await loadResult(d);
  const names = chargeSchemes(d).map((s) => s.name);
  if (!names.length) { if (!quiet) toast('This structure has no atomic charges (open a calculation output).', { kind: 'warn' }); return false; }
  if (scheme && !names.includes(scheme)) { if (!quiet) toast(`No ${scheme} charges here; this output has ${names.join(', ')}.`, { kind: 'warn' }); return false; }
  if (scheme) d.chargeScheme = scheme;
  applyCharges(app, d, { force: true });
  if (colour && app.viewport.options.colorScheme !== 'charge') app.viewport.setOptions({ colorScheme: 'charge' });
  else app.viewport.rebuild();
  app.status(`Charges: ${activeScheme(d)}`);
  app.emit('charges', d);
  return true;
}

const setColour = (app, on) => app.viewport.setOptions({ colorScheme: on ? 'charge' : 'element' });
const setLabels = (app, on) => app.viewport.setOptions({ labelMode: on ? 'charge' : 'none' });

/** View ▸ Charges and palette commands: colour, labels, compare, next, scheme.<Name>. */
export async function runChargeCommand(app, what) {
  const d = app.active; if (!d) return;
  await loadResult(d);
  const o = app.viewport.options;
  const has = chargeSchemes(d).length > 0;
  if (what === 'colour') { if (o.colorScheme === 'charge') return setColour(app, false); if (has) return showCharges(app, null); return setColour(app, true); }
  if (what === 'labels') return setLabels(app, o.labelMode !== 'charge');
  if (what === 'compare') return openChargeComparison(app);
  if (what === 'next') {
    const names = chargeSchemes(d).map((s) => s.name);
    if (!names.length) return showCharges(app, null);
    return showCharges(app, names[(names.indexOf(activeScheme(d)) + 1) % names.length]);
  }
  const m = what.match(/^scheme\.(.+)$/);
  if (m) return showCharges(app, m[1]);
}

function legendBar() {
  const bar = h('div.charge-legend-bar');
  // The 3D colours are mixed with white in linear light; srgb-linear interpolation matches them (plain sRGB if unsupported).
  bar.style.background = `linear-gradient(to right, ${NEG}, #ffffff, ${POS})`;
  bar.style.background = `linear-gradient(to right in srgb-linear, ${NEG}, #ffffff, ${POS})`;
  return bar;
}

/** Red (negative) – white – blue (positive) bar with −r, 0, +r, matching the 3D colours. */
function legend(range) {
  return h('div.charge-legend', {},
    legendBar(),
    h('div.charge-legend-ticks', {}, h('span', {}, '−' + range.toFixed(2)), h('span', {}, '0'), h('span', {}, '+' + range.toFixed(2))));
}

/** The |q| shown fully red or blue: the chosen range, or the largest |q| of the structure. */
export function effectiveRange(app, d) {
  const r = app.viewport.options.chargeRange;
  if (r > 0) return r;
  const q = d ? activeCharges(d) : [];
  return Math.max(1e-6, ...(q.length ? q : (d?.molecule.atoms || []).map((a) => a.charge || 0)).map(Math.abs));
}

/** Inspector section "Atomic charges" (shown when the output has charges for this structure). */
export function buildChargesSection(app) {
  const vp = app.viewport;
  const root = h('div.section.charges-section', { hidden: true });
  const scheme = select([], '', (v) => showCharges(app, v, { colour: false }));
  const colourBox = h('input', { type: 'checkbox', onchange: () => (colourBox.checked ? showCharges(app, null) : setColour(app, false)) });
  const labelBox = h('input', { type: 'checkbox', onchange: () => setLabels(app, labelBox.checked) });
  const rangeIn = h('input', { type: 'number', min: 0.01, step: 0.05, style: { width: '64px' }, title: 'Charges of this size or more are drawn fully red (negative) or blue (positive)' });
  rangeIn.addEventListener('change', () => { const v = Number(rangeIn.value); vp.setOptions({ chargeRange: Number.isFinite(v) && v > 0 ? v : 0 }); });
  const presets = select([{ value: '0', label: 'Auto', title: 'The largest |q| of the structure' }, ...RANGES.map((r) => ({ value: String(r), label: '±' + r.toFixed(2) }))], '0', (v) => vp.setOptions({ chargeRange: Number(v) }));
  presets.title = 'Colour range';
  const rangeRow = h('div.row', {}, h('label', { style: { width: '74px' } }, 'Range ±'), rangeIn, h('div.grow', {}, presets));
  const legendBox = h('div');
  const stats = h('div.kv');
  const perAtom = h('div');
  root.append(h('h3', {}, 'Atomic charges'),
    h('div.row', {}, h('label', { style: { width: '74px' } }, 'Scheme'), h('div.grow', {}, scheme)),
    h('label.check', {}, colourBox, 'Colour atoms by charge'),
    h('label.check', {}, labelBox, 'Show charges as labels'),
    rangeRow, legendBox, stats, perAtom,
    h('div.row', { style: { marginTop: '6px' } }, h('span.grow'),
      h('button.btn.small', { onclick: () => openChargeComparison(app), title: 'Every atom in every charge scheme of the output' }, 'Compare schemes…')));

  const render = () => {
    const d = app.active;
    const schemes = d ? chargeSchemes(d) : [];
    root.hidden = !schemes.length;
    if (!schemes.length) return;
    const act = activeScheme(d);
    clear(scheme).append(...schemes.map((s) => h('option', { value: s.name, title: s.help }, s.name)));
    scheme.value = act; scheme.title = schemes.find((s) => s.name === act)?.help || '';
    const o = vp.options;
    const colouring = o.colorScheme === 'charge';
    colourBox.checked = colouring; labelBox.checked = o.labelMode === 'charge';
    rangeRow.hidden = !colouring; legendBox.hidden = !colouring;
    const range = effectiveRange(app, d);
    if (document.activeElement !== rangeIn) rangeIn.value = range.toFixed(2);
    presets.value = RANGES.includes(o.chargeRange) ? String(o.chargeRange) : '0';
    if (o.chargeRange > 0 && !RANGES.includes(o.chargeRange)) { presets.value = ''; }
    clear(legendBox).append(legend(range));
    const q = activeCharges(d);
    clear(stats);
    if (q.length) {
      const sum = q.reduce((a, b) => a + b, 0);
      stats.append(h('span.k', {}, 'Range'), h('span.v', {}, `${signed(Math.min(...q), 3)} … ${signed(Math.max(...q), 3)}`),
        h('span.k', {}, 'Sum'), h('span.v', {}, `${signed(sum, 3)} e`));
    }
    // One atom selected: its charge in every scheme, side by side.
    clear(perAtom);
    if (d.selection.size === 1 && schemes.length > 1) {
      const i = [...d.selection][0];
      const a = d.molecule.atoms[i];
      const t = h('table.list.charges-atom');
      for (const s of schemes) {
        const v = d.cache.result.charges[s.name]?.[i];
        if (v == null) continue;
        t.append(h('tr', { class: s.name === act ? 'on' : '', title: s.help, onclick: () => showCharges(app, s.name, { colour: false }) },
          h('td', {}, s.name), h('td.num', {}, signed(v))));
      }
      perAtom.append(h('div.charges-sub', {}, `${a?.symbol ?? ''}${i + 1} in each scheme`), t);
    }
  };
  app.on('charges', render);
  app.on('doc', render);
  app.on('selection', render);
  app.on('options', render);
  return root;
}

/** One row per atom, one column per scheme; click a row to select the atom. */
export async function openChargeComparison(app) {
  const d = app.active; if (!d) return;
  await loadResult(d);
  const schemes = chargeSchemes(d);
  if (!schemes.length) { toast('This structure has no atomic charges (open a calculation output).', { kind: 'warn' }); return; }
  const act = activeScheme(d);
  const r = d.cache.result;
  const head = h('tr', {}, h('th', {}, 'Atom'), ...schemes.map((s) => h('th.num', { title: s.help, class: s.name === act ? 'on' : '' },
    h('button.link', { onclick: () => { showCharges(app, s.name); fill(); } }, s.name))));
  const table = h('table.list.charges-compare');
  const sums = h('tr.sum');
  const fill = () => {
    const cur = activeScheme(d);
    for (const th of head.querySelectorAll('th.num')) th.classList.toggle('on', th.textContent === cur);
    clear(table).append(head);
    d.molecule.atoms.forEach((a, i) => {
      const row = h('tr', { class: d.selection.has(i) ? 'sel' : '', onclick: () => { app.setSelection([i]); fill(); } },
        h('td', {}, `${a.symbol}${i + 1}`),
        ...schemes.map((s) => { const v = r.charges[s.name][i]; return h('td.num', { class: (v < 0 ? 'neg' : v > 0 ? 'pos' : '') + (s.name === cur ? ' on' : '') }, signed(v)); }));
      table.append(row);
    });
    clear(sums).append(h('td', {}, 'Sum'), ...schemes.map((s) => h('td.num', {}, signed(r.charges[s.name].reduce((x, y) => x + y, 0), 3))));
    table.append(sums);
  };
  fill();
  const note = h('div.charges-note', {}, 'Click a scheme to colour the atoms by it; click a row to select the atom.');
  const csv = () => {
    const lines = [['atom', ...schemes.map((s) => s.name)].join(',')];
    d.molecule.atoms.forEach((a, i) => lines.push([`${a.symbol}${i + 1}`, ...schemes.map((s) => r.charges[s.name][i].toFixed(6))].join(',')));
    copyText(lines.join('\n') + '\n').then(() => app.status('Charges copied as CSV'));
  };
  const dlg = modal(`Atomic charges · ${d.name}`, h('div', {}, note, h('div.charges-compare-wrap', {}, table)), {
    width: Math.min(900, 160 + 96 * schemes.length), cls: 'charges-dialog',
    footer: [h('button.btn', { onclick: csv, title: 'Copy the table as comma-separated values' }, 'Copy CSV'), h('button.btn.primary', { onclick: () => dlg.close() }, 'Close')],
  });
  app.chargeComparison = dlg;
  return dlg;
}

/** Results ▸ Summary row: scheme picker, colour by charge, compare. */
export function buildChargesSummary(app, d) {
  const schemes = chargeSchemes(d);
  if (!schemes.length) return null;
  const sel = select(schemes.map((s) => ({ value: s.name, label: s.name })), activeScheme(d), (v) => showCharges(app, v));
  sel.title = 'Atomic charge scheme from the output';
  // Follows the scheme picked elsewhere (Inspector, View ▸ Charges, console) until the Summary is rebuilt.
  // Schemes added later (Summary ▸ Wavefunction, wavefunction.js) join the list.
  const off = app.on('charges', (x) => {
    if (!sel.isConnected) { off(); return; }
    if (x !== d) return;
    const names = chargeSchemes(d).map((s) => s.name);
    if (names.join('|') !== [...sel.options].map((o) => o.value).join('|')) sel.replaceChildren(...names.map((n) => h('option', { value: n }, n)));
    sel.value = activeScheme(d);
  });
  return h('div.row.charges-summary', {}, h('label', {}, 'Atomic charges'), sel,
    h('button.btn.small', { onclick: () => showCharges(app, sel.value) }, 'Colour by charge'),
    h('button.btn.small', { onclick: () => openChargeComparison(app) }, 'Compare…'));
}

export function installCharges(app) {
  app.on('doc', (d) => refresh(app, d));
  app.on('molecule', () => refresh(app, app.active));
  // console `charges <scheme>|off` (MolCommand/ChargesCommand.swift via app.applyViewChange)
  app.on('charges-command', (c) => {
    if (c?.off) setColour(app, false);
    else if (c?.scheme) showCharges(app, c.scheme);
  });
}

/** VIBEVIEW_SMOKE_CHARGES: JSON {scheme, colour, labels, range, select: [atom], compare}. */
export async function smokeCharges(app, spec, log) {
  const o = typeof spec === 'string' ? JSON.parse(spec) : spec;
  const d = app.active;
  await refresh(app, d);
  const names = chargeSchemes(d).map((s) => s.name);
  log(`charges: schemes ${names.join(', ')}`);
  let ok = names.length > 0;
  if (o.scheme) ok = (await showCharges(app, o.scheme, { colour: o.colour !== false })) && ok;
  if (o.labels) setLabels(app, true);
  if (o.range != null) app.viewport.setOptions({ chargeRange: Number(o.range) });
  if (Array.isArray(o.select)) app.setSelection(o.select);
  if (o.hideResults) { app.settings.panels.results = false; app.emit('panels'); }
  if (o.compare) await openChargeComparison(app);
  else document.querySelector('.charges-section')?.scrollIntoView({ block: 'center' });
  const q = activeCharges(d);
  const atomsOk = q.length === d.molecule.atoms.length && d.molecule.atoms.every((a, i) => Math.abs((a.charge || 0) - q[i]) < 1e-9);
  const summarySel = document.querySelector('.charges-summary select');
  log(`charges: active ${activeScheme(d)}, applied ${atomsOk}, colour ${app.viewport.options.colorScheme}, summary ${summarySel?.value ?? '-'}`);
  return { ok: ok && atomsOk };
}
