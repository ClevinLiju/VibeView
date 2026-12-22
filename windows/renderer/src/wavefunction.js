// Summary ▸ Wavefunction (macOS 8e4b2b9 Results/WavefunctionSection.swift): electron counts, frontier orbitals,
// atomic charges (Mulliken, Löwdin, Becke; spin populations for open shells), Mayer / Wiberg bond orders and the
// dipole computed from the density matrix by the engine (`analysis.wavefunction`, Methods+WfnAnalysis.swift).
// Runs once per wavefunction in the background (status-bar progress with Cancel; the engine caches the result) and is
// kept on the document (d.cache.wfn). "Colour atoms by" adds the charges to the result's charge schemes
// ("Mulliken (wavefunction)", "Löwdin (wavefunction)", "Becke") and colours the atoms (charges.js).
// Console: `wfn [charges mulliken|lowdin|becke]` arrives as the view change `wfn`; `name` as `identify` (naming.js).
import { h, clear, toast } from './dom.js';
import { requestWithProgress, copyText, api } from './api.js';
import { whenClosed } from './densities.js';
import { showCharges } from './charges.js';
import { identifyActive } from './naming.js';

const HARTREE_EV = 27.211386;
const fmtQ = (q, k) => (q && k < q.length && Number.isFinite(q[k]) ? (q[k] >= 0 ? '+' : '−') + Math.abs(q[k]).toFixed(4) : '–');

/** Starts (or joins) the analysis of the document's wavefunction; resolves to the result or null. */
export function analyseWavefunction(app, d) {
  if (!d?.summary?.hasWavefunction) return Promise.resolve(null);
  const st = (d.cache.wfn ||= {});
  if (st.result) return Promise.resolve(st.result);
  if (st.running) return st.running;
  st.error = null;
  st.running = requestWithProgress('analysis.wavefunction', { docId: d.docId }, { label: 'Analysing the wavefunction…', app, onToken: (t) => { st.token = t; } })
    .then((r) => { st.result = r; return r; })
    .catch((e) => { if (e.code !== 'cancelled') st.error = e.message; return null; })
    .finally(() => { st.running = null; app.emit('wfn-analysis', d); });
  app.emit('wfn-analysis', d);
  return st.running;
}

/** Adds the wavefunction charges to the result and colours the atoms by `key` (mulliken | lowdin | becke). */
export async function useWavefunctionCharges(app, d, key) {
  const a = await analyseWavefunction(app, d);
  if (!a) return false;
  const scheme = (a.schemes || []).find((s) => s.key === key);
  if (!scheme) { toast(`No ${key} charges in the analysis.`, { kind: 'warn' }); return false; }
  if (!a.matchesStructure) { toast("The wavefunction's atoms don't match the structure.", { kind: 'warn' }); return false; }
  try {
    await requestWithProgress('analysis.wavefunction', { docId: d.docId, addCharges: true }, { label: 'Adding the wavefunction charges…', app });
  } catch (e) { if (e.code !== 'cancelled') toast(e.message, { kind: 'warn' }); return false; }
  delete d.cache.result; // doc.result now lists the new schemes
  if (app.active !== d) return false;
  const ok = await showCharges(app, scheme.chargeScheme);
  if (ok) app.status(`Atoms coloured by ${scheme.chargeScheme} charges`);
  return ok;
}

/** The Summary tab's Wavefunction section (placed in its right-hand pane): {el, dispose}. */
export function buildWavefunctionPane(app, d) {
  const el = h('div.wfn-pane');
  const ui = { wiberg: false, allBonds: false };
  function render() {
    clear(el);
    const st = d.cache.wfn || {};
    const head = h('div.wfn-head', {}, h('h3.wfn-title', {}, 'Wavefunction'));
    if (st.running || st.queued) head.append(h('span.dim', {}, 'computing…'));
    el.append(head);
    const a = st.result;
    if (!a) {
      if (st.running || st.queued) el.append(h('div.dim', {}, 'Computing populations, bond orders and the dipole…'));
      else {
        if (st.error) el.append(h('div.errors', {}, st.error));
        el.append(h('button.btn.small', { title: 'Atomic charges, spin populations, bond orders and the dipole from the orbitals', onclick: () => analyseWavefunction(app, d) }, 'Analyse Wavefunction'));
      }
      return;
    }
    const kv = h('div.kv.selectable.wfn-kv');
    const rows = [
      ['Basis', `${a.basisFunctionCount} functions · ${a.shellCount} shells · ${a.primitiveCount} primitives · ${a.pureFunctions ? 'spherical' : 'Cartesian'}`],
      ['Electrons', `${a.electronCount} (${a.alphaElectrons} α, ${a.betaElectrons} β)${a.isUnrestricted ? ' · unrestricted' : ''}`],
      ['Tr(PS)', a.electronsFromDensity.toFixed(4)],
    ];
    if (a.integratedElectrons != null) rows.push(['∫ρ', `${a.integratedElectrons.toFixed(4)} (numerical)`]);
    if (a.spinContamination != null) rows.push(['⟨S²⟩', a.spinContamination.toFixed(4)]);
    for (const f of a.frontier || []) {
      if (f.homo != null && f.lumo != null) {
        rows.push([`HOMO–LUMO${f.label ? ' ' + f.label : ''}`, `${(f.homo * HARTREE_EV).toFixed(3)} / ${(f.lumo * HARTREE_EV).toFixed(3)} eV · gap ${((f.lumo - f.homo) * HARTREE_EV).toFixed(3)} eV`]);
      }
    }
    const dp = a.dipoleDebye || [0, 0, 0];
    rows.push(['Dipole', `${a.dipoleTotalDebye.toFixed(3)} D  (${dp.map((x) => x.toFixed(3)).join(', ')})`]);
    if (a.maxNormalizationError > 1e-3) rows.push(['Note', `basis normalisation off by up to ${a.maxNormalizationError.toExponential(1)}`]);
    for (const [k, v] of rows) kv.append(h('span.k', {}, k), h('span.v', { title: v }, v));
    el.append(kv);
    el.append(chargeTable(a), bondTable(a));
  }

  const atomName = (a, k) => a.atoms?.[k]?.name || `${k + 1}`;
  const selectAtoms = (a, ks) => {
    const idx = ks.map((k) => a.atoms?.[k]?.atom).filter((i) => i != null);
    if (idx.length && app.active === d) app.setSelection(idx);
  };

  function chargeTable(a) {
    const schemes = a.schemes || [];
    const open = Object.keys(a.spinPopulations || {}).length > 0;
    const colour = h('select', {
      title: 'Colour (and label) the atoms by these charges; they are added to Inspector ▸ Charges',
      onchange: () => { const v = colour.value; colour.value = ''; if (v) useWavefunctionCharges(app, d, v); },
    }, h('option', { value: '' }, 'Colour atoms by…'), ...schemes.map((s) => h('option', { value: s.key }, s.title)));
    const box = h('div.wfn-section');
    box.append(h('div.wfn-subhead', {}, h('b', {}, 'Atomic charges'), h('span.grow'), colour,
      h('button.btn.small', { title: 'Copy the table (tab-separated)', onclick: () => copyCharges(a) }, 'Copy')));
    const t = h('table.list.wfn-table.selectable');
    const hr = h('tr', {}, h('th', {}, 'Atom'), ...schemes.map((s) => h('th.num', {}, s.title)));
    if (open) for (const s of schemes) hr.append(h('th.num', {}, `spin ${s.title}`));
    t.append(hr);
    (a.atoms || []).forEach((at, k) => {
      const tr = h('tr', { title: 'Click to select the atom', onclick: () => selectAtoms(a, [k]) }, h('td', {}, atomName(a, k)),
        ...schemes.map((s) => h('td.num', {}, fmtQ(a.charges?.[s.key], k))));
      if (open) for (const s of schemes) tr.append(h('td.num.dim', {}, fmtQ(a.spinPopulations?.[s.key], k)));
      t.append(tr);
    });
    box.append(t);
    return box;
  }

  function bondTable(a) {
    const key = ui.wiberg ? 'wiberg' : 'mayer';
    const all = (a.bonds || []).filter((b) => b[key] != null).slice().sort((x, y) => y[key] - x[key]);
    const shown = ui.allBonds ? all : all.slice(0, 40);
    const seg = h('div.segmented.wfn-seg', { title: 'Mayer bond order (Mulliken-like partition) or Wiberg bond index in the Löwdin basis' },
      h('button', { class: ui.wiberg ? '' : 'on', onclick: () => { ui.wiberg = false; render(); } }, 'Mayer'),
      h('button', { class: ui.wiberg ? 'on' : '', onclick: () => { ui.wiberg = true; render(); } }, 'Wiberg'));
    const box = h('div.wfn-section');
    box.append(h('div.wfn-subhead', {}, h('b', {}, 'Bond orders'), seg, h('span.grow'),
      h('button.btn.small', { title: 'Copy Mayer and Wiberg bond orders (tab-separated)', onclick: () => copyBonds(a) }, 'Copy')));
    if (!all.length) { box.append(h('div.dim', {}, 'No bond order above 0.1.')); return box; }
    const t = h('table.list.wfn-table.selectable');
    for (const b of shown) {
      t.append(h('tr', { title: 'Click to select the two atoms', onclick: () => selectAtoms(a, [b.a, b.b]) },
        h('td', {}, `${atomName(a, b.a)}–${atomName(a, b.b)}`), h('td.num', {}, b[key].toFixed(3))));
    }
    box.append(t);
    if (all.length > 40) {
      box.append(h('button.btn.small', { onclick: () => { ui.allBonds = !ui.allBonds; render(); } }, ui.allBonds ? 'Show fewer' : `Show all ${all.length}`));
    }
    return box;
  }

  function copyCharges(a) {
    const schemes = a.schemes || [];
    const open = Object.keys(a.spinPopulations || {}).length > 0;
    let head = ['Atom', ...schemes.map((s) => s.title)];
    if (open) head = head.concat(schemes.map((s) => `Spin ${s.title}`));
    const lines = [head.join('\t')];
    (a.atoms || []).forEach((_, k) => {
      let cols = [atomName(a, k), ...schemes.map((s) => fmtQ(a.charges?.[s.key], k).replace('−', '-'))];
      if (open) cols = cols.concat(schemes.map((s) => fmtQ(a.spinPopulations?.[s.key], k).replace('−', '-')));
      lines.push(cols.join('\t'));
    });
    copyText(lines.join('\n') + '\n'); app.status('Copied');
  }

  function copyBonds(a) {
    const lines = ['Bond\tMayer\tWiberg'];
    for (const b of a.bonds || []) lines.push(`${atomName(a, b.a)}-${atomName(a, b.b)}\t${b.mayer.toFixed(4)}\t${b.wiberg != null ? b.wiberg.toFixed(4) : ''}`);
    copyText(lines.join('\n') + '\n'); app.status('Copied');
  }

  // As on macOS the section starts the analysis when it appears, but once the window is idle: a big wavefunction
  // never holds up the first frames of a file just opened (or a quick pass through the tabs).
  const st0 = (d.cache.wfn ||= {});
  let idle = 0;
  const start = () => { idle = 0; st0.queued = false; analyseWavefunction(app, d); };
  if (d.summary?.hasWavefunction && !st0.result && !st0.running && !st0.error) {
    st0.queued = true;
    idle = typeof requestIdleCallback === 'function' ? requestIdleCallback(start, { timeout: 1500 }) : setTimeout(start, 300);
  }
  render();
  const off = app.on('wfn-analysis', (x) => { if (x === d) render(); });
  return {
    el,
    dispose: () => {
      if (idle) { if (typeof cancelIdleCallback === 'function') cancelIdleCallback(idle); else clearTimeout(idle); st0.queued = false; }
      off();
    },
  };
}

/** Console `wfn …` (view change `wfn`) and `name` (view change `identify`). Call once. */
export function installWavefunction(app) {
  whenClosed(app, (d) => { const st = d.cache?.wfn; if (st?.running && st.token != null) api.cancel(st.token); });
  app.on('wfn-command', async (v) => {
    const d = app.active;
    if (!d || !v) return;
    if (v.charges) { await useWavefunctionCharges(app, d, v.charges); return; }
    if (v.analyse) {
      app.emit('results-tab', 'summary');
      const r = await analyseWavefunction(app, d);
      if (r && !v.quiet) app.consolePrint?.(`wavefunction analysed: ${r.electronCount} electrons, dipole ${r.dipoleTotalDebye.toFixed(3)} D; \`wfn\` prints the charges and bond orders`);
    }
  });
  app.on('identify-command', async () => {
    const r = await identifyActive(app, { announce: true, force: true });
    if (!r) return;
    const p = r.pubchem;
    const text = p ? [p.title, p.iupacName && `IUPAC: ${p.iupacName}`, p.casNumber && `CAS: ${p.casNumber}`, p.inchiKey && `InChIKey: ${p.inchiKey}`, `PubChem CID ${p.cid}`].filter(Boolean).join('\n')
      : (r.message || 'not identified');
    app.consolePrint?.(text, p ? '' : 'warning');
  });
}
