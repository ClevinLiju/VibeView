// Dialogs: name lookup, calculation setup, xtb settings, image export, job log, about, shortcuts.
import { h, clear, modal, field, select, segmented, toast } from './dom.js';
import { request, api } from './api.js';
import { saveFileDialog } from './save-dialog.js';
import { escapeHTML } from './app.js';
import { identifyActive, openByName } from './naming.js';
import { openCalcSetup as openCalcSetupForXtb } from './calc-setup.js';
import { clusterJobRow, jobBadge } from './clusters.js';
import { xtbOutputSection, xtbRunParams } from './xtb-output.js';
import logoURL from '../../build/logo.png';   // 192 px app logo (build/make-icon.js)

// ---------- Structure lookup (PubChem, RCSB PDB, ChEMBL, DrugBank via PubChem, NCI CACTUS; engine lookup.*) ----------
const LOOKUP_SOURCES = [
  { id: 'auto', name: 'Auto', placeholder: 'Name, CAS, SMILES, CID, PDB ID, CHEMBL or DrugBank ID (e.g. caffeine, 50-78-2, 1CRN, CHEMBL25, DB00945)' },
  { id: 'pubchem', name: 'PubChem', placeholder: 'Name, CAS number, SMILES or CID (e.g. caffeine, 50-78-2, c1ccccc1, 2244)' },
  { id: 'pdb', name: 'RCSB PDB', placeholder: 'PDB ID or text (e.g. 1CRN, 4HHB, hemoglobin, lysozyme)' },
  { id: 'alphafold', name: 'AlphaFold', placeholder: 'UniProt accession, entry name or protein name (e.g. P69905, HBA_HUMAN, insulin)' },
  { id: 'cod', name: 'COD', placeholder: 'Crystal structures: COD number, formula, name or cell (e.g. 1000041, NaCl, quartz, 5.64 5.64 5.64 90 90 90), then Enter' },
  { id: 'chembl', name: 'ChEMBL', placeholder: 'ChEMBL ID or name (e.g. CHEMBL25, imatinib)' },
  { id: 'drugbank', name: 'DrugBank', placeholder: 'DrugBank ID or drug name (e.g. DB00945, ibuprofen), resolved through PubChem' },
  { id: 'cactus', name: 'NCI CACTUS', placeholder: 'Name, CAS number or SMILES (NCI Chemical Identifier Resolver)' },
  { id: 'scifinder', name: 'SciFinder', placeholder: 'SciFinder needs an institutional CAS subscription' },
];
const SOURCE_FOOTER = {
  auto: 'Auto picks the database from the query: PDB IDs go to RCSB, CHEMBL… to ChEMBL, DB… to DrugBank (via PubChem); names search PubChem and the PDB.',
  pubchem: 'Structures come from PubChem (3D conformers).',
  pdb: 'Entries come from the RCSB Protein Data Bank and open as PDB / mmCIF documents.',
  alphafold: 'Predicted models from the AlphaFold Protein Structure Database (Google DeepMind and EMBL-EBI, CC BY 4.0). The cartoon shows the confidence (pLDDT).',
  cod: 'Crystal structures from the Crystallography Open Database (public domain, CC0). Please cite the original authors. The search is slow and starts with Enter.',
  chembl: 'Records come from ChEMBL (EMBL-EBI); 3D coordinates from PubChem by InChIKey, or embedded from the ChEMBL molfile.',
  drugbank: 'DrugBank has no free API: DrugBank IDs are resolved through PubChem cross-references, and the structure comes from PubChem.',
  cactus: 'NCI CACTUS resolves names, CAS numbers and SMILES; it is slower than PubChem and sometimes unavailable.',
  scifinder: 'SciFinder (CAS) has no public API.',
};

export function openLookup(app, initialQuery = '') {
  let source = LOOKUP_SOURCES.some((s) => s.id === app.settings.lookupSource) ? app.settings.lookupSource : 'auto';
  if (source === 'scifinder') source = 'auto';
  const input = h('input', { type: 'search', autofocus: true, style: { width: '100%' } });
  const results = h('div.lookup-results');
  const status = h('div.lookup-status');
  const note = h('div.lookup-note');
  const footerText = h('span.grow.lookup-foot');
  let candidates = []; let chosen = 0; let token = null; let seq = 0; let timer; let closed = false;
  let shownFor = null;   // the source and query whose matches are listed
  const queryKey = () => source + '\n' + input.value.trim();
  const btnOpen = h('button.btn.primary', { disabled: true, onclick: () => use('open') }, 'Open as new document');
  const btnInsert = h('button.btn', { disabled: true, onclick: () => use('insert') }, 'Insert into current');
  const btnSketch = h('button.btn', { disabled: true, onclick: () => use('replace') }, 'Replace current');
  const sourceSel = segmented(LOOKUP_SOURCES.map((s) => ({ value: s.id, label: s.name, title: s.id === 'scifinder' ? 'No public API (needs a CAS subscription)' : s.placeholder })), source, (v) => setSource(v), 'lookup-sources');
  const m = modal('Look Up Structure', h('div', {}, sourceSel, input, note, status, results), {
    width: 720,
    footer: [footerText, btnSketch, btnInsert, btnOpen],
    onClose: () => { closed = true; clearTimeout(timer); if (token != null) api.cancel(token); },
  });

  function setSource(v) {
    source = v;
    if (v !== 'scifinder') { app.settings.lookupSource = v; app.saveSettingsSoon(); }
    const s = LOOKUP_SOURCES.find((x) => x.id === v);
    input.placeholder = s.placeholder;
    footerText.textContent = SOURCE_FOOTER[v] || '';
    clear(note);
    if (v === 'scifinder') {
      note.append(h('b', {}, 'SciFinder is not available here. '),
        'CAS SciFinder has no public API: it needs an institutional CAS subscription and is used through the SciFinder website. ',
        'CAS registry numbers (e.g. 50-78-2) still work: Auto and PubChem resolve them through PubChem. ',
        h('a', { href: 'https://scifinder-n.cas.org/', target: '_blank' }, 'Open SciFinder-n'));
      note.style.display = '';
      if (token != null) api.cancel(token);
      seq++;
      candidates = []; render(); status.textContent = '';
      input.disabled = true;
      return;
    }
    input.disabled = false;
    note.style.display = 'none';
    input.focus();
    if (input.value.trim()) search();
  }

  const sourceBadge = (c) => h('span.src-badge.src-' + c.source, { title: c.sourceNote || c.sourceName }, c.source === 'drugbank' ? 'DrugBank · via PubChem' : c.sourceName);
  const render = () => {
    clear(results);
    candidates.forEach((c, i) => {
      const mime = c.thumbnailMIME || 'image/png';
      const thumb = c.thumbnailB64 ? h('img', { src: `data:${mime};base64,${c.thumbnailB64}`, alt: '' }) : h('div.thumb', {}, c.isMacromolecule || c.source === 'cod' ? 'no image' : '');
      const ids = c.source === 'pubchem' || c.source === 'drugbank'
        ? [c.formula, c.molecularWeight ? `${Number(c.molecularWeight).toFixed(2)} g/mol` : null, c.cid ? `CID ${c.cid}` : null, c.casNumber ? `CAS ${c.casNumber}` : null, c.drugBankID && c.source !== 'drugbank' ? c.drugBankID : null]
        : c.source === 'pdb' ? [`PDB ${c.identifier}`]
          : c.source === 'alphafold' ? [`UniProt ${c.identifier}`]
          : c.source === 'cod' ? [c.formula, `COD ${c.identifier}`]
          : [c.formula, c.molecularWeight ? `${Number(c.molecularWeight).toFixed(2)} g/mol` : null];
      const link = c.webURL ? h('a.weblink', { href: c.webURL, target: '_blank', title: c.webURL, onclick: (e) => e.stopPropagation() }, 'web page ↗') : null;
      results.append(h('div.cand' + (i === chosen ? '.on' : ''), { onclick: () => { chosen = i; render(); }, ondblclick: () => { chosen = i; use('open'); } }, thumb,
        h('div.meta', {},
          h('div.cand-head', {}, h('b', { title: c.title }, c.title || c.iupacName || c.identifier), sourceBadge(c), link),
          h('div', {}, ids.filter(Boolean).join(' · ')),
          ...(c.details || []).map((d) => h('div.syn', { title: d }, d)),
          c.iupacName && !c.isMacromolecule ? h('div.syn', { title: c.iupacName }, c.iupacName) : null,
          c.canonicalSMILES ? h('div.syn', { title: c.canonicalSMILES, style: { fontFamily: 'var(--mono)' } }, c.canonicalSMILES) : null,
          (c.synonyms || []).length ? h('div.syn', { title: c.synonyms.join(', ') }, c.synonyms.slice(0, 6).join(', ')) : null)));
    });
    const c = candidates[chosen];
    for (const b of [btnOpen, btnInsert, btnSketch]) b.disabled = !c;
    btnInsert.title = c && c.isMacromolecule ? 'Adds every atom of the entry to the current document (without residue information)' : '';
  };
  const search = async () => {
    const q = input.value.trim();
    if (token != null) api.cancel(token);
    const my = ++seq;   // also for a cleared field: a search still under way must not fill it again
    if (!q || source === 'scifinder') { candidates = []; shownFor = null; render(); status.textContent = ''; return; }
    const key = queryKey();
    status.innerHTML = '<span class="spinner" style="display:inline-block;vertical-align:middle;margin-right:6px"></span>Searching ' + escapeHTML(LOOKUP_SOURCES.find((s) => s.id === source).name) + '…';
    try {
      const r = await request('lookup.suggest', { query: q, limit: source === 'cod' ? 25 : 8, source }, { cancellable: true, onToken: (t) => { token = t; } });
      if (my !== seq) return;
      candidates = r.candidates || []; chosen = 0; shownFor = key;
      const n = candidates.length;
      const kinds = [...new Set(candidates.map((c) => c.sourceName))];
      let s = r.error ? (r.errorCode === 'offline' ? 'You appear to be offline.' : r.errorCode === 'timeout' ? 'The database did not answer in time. Try again, or pick another source.' : r.error)
        : n ? `${n} match${n > 1 ? 'es' : ''}${source === 'auto' && kinds.length ? ' · ' + kinds.join(', ') : ''}` : 'No matches';
      // macOS: a mistyped name lists the nearest ones and says which.
      if (candidates[0]?.matchKind === 'spellingSuggestion') s = `Showing results for “${candidates[0].matchedQuery}”. ${s}`;
      if (r.notice) s += ' · ' + r.notice;
      status.textContent = s;
      render();
    } catch (e) {
      if (my !== seq || e.code === 'cancelled') return;
      candidates = []; shownFor = null; render();
      status.textContent = e.code === 'offline' ? 'You appear to be offline.' : e.message;
    }
  };
  input.addEventListener('input', () => {
    clearTimeout(timer);
    // COD is a small public server: one search per Enter, none while typing.
    if (source === 'cod' && input.value.trim()) status.textContent = 'Press Enter to search'; else timer = setTimeout(search, 450);
  });
  input.addEventListener('keydown', (e) => {
    // Enter opens only what was found for the text now in the field; otherwise it searches.
    if (e.key === 'Enter') { clearTimeout(timer); if (candidates.length && shownFor === queryKey()) use('open'); else search(); }
    if (e.key === 'ArrowDown' && candidates.length) { e.preventDefault(); chosen = Math.min(candidates.length - 1, chosen + 1); render(); }
    if (e.key === 'ArrowUp' && candidates.length) { e.preventDefault(); chosen = Math.max(0, chosen - 1); render(); }
  });
  if (initialQuery) input.value = initialQuery;
  setSource(source);
  // For the smoke test: drive the dialog without synthesising key events.
  m.lookup = { setSource: (v) => { sourceSel.setValue(v); setSource(v); }, search: (q) => { input.value = q; return search(); }, use: (how, i = 0) => { chosen = i; return use(how); } };
  app.lookupDialog = m;

  async function use(how) {
    const c = candidates[chosen]; if (!c) return;
    for (const b of [btnOpen, btnInsert, btnSketch]) b.disabled = true;
    try {
      const from = { pdb: 'the RCSB PDB', alphafold: 'AlphaFold DB', cod: 'the Crystallography Open Database' }[c.source];
      if ((c.isMacromolecule || c.source === 'cod') && from && how === 'open') {
        // Download the entry (.pdb, or .cif for large structures) and open it as a file: cartoon, chains, assemblies.
        status.textContent = `Downloading ${c.identifier} from ${from}…`;
        const f = await request('lookup.download', { id: c.id });
        if (closed) return;   // Esc or ✕ while downloading: cancelled
        m.close();
        await app.openPath(f.path);
        return;
      }
      status.textContent = c.isMacromolecule ? `Downloading ${c.identifier}…` : 'Downloading the 3D structure…';
      const mol = await request('lookup.structure', { id: c.id, title: c.title });
      if (!mol.title) mol.title = c.title || '';
      if (closed) return;
      m.close();
      if (how === 'open') {
        await app.newDocument();
        await app.edit({ type: 'replaceMolecule', molecule: mol });
        app.active.name = c.title || c.identifier; app.emit('docs', app.docs, app.active);
        app.viewport.fit();
      } else if (how === 'replace') {
        await app.edit({ type: 'replaceMolecule', molecule: mol }); app.viewport.fit();
      } else {
        const cur = app.active.molecule;
        const off = cur.atoms.length;
        // place next to the current structure
        let maxX = -Infinity; for (const a of cur.atoms) maxX = Math.max(maxX, a.pos[0]);
        let minX = Infinity; for (const a of mol.atoms) minX = Math.min(minX, a.pos[0]);
        const dx = cur.atoms.length ? maxX - minX + 3 : 0;
        const merged = { ...cur, atoms: [...cur.atoms, ...mol.atoms.map((a) => ({ ...a, pos: [a.pos[0] + dx, a.pos[1], a.pos[2]] }))], bonds: [...cur.bonds, ...mol.bonds.map((b) => ({ ...b, a: b.a + off, b: b.b + off }))] };
        await app.edit({ type: 'replaceMolecule', molecule: merged }); app.viewport.fit();
      }
    } catch (e) {
      status.textContent = e.code === 'offline' ? 'You appear to be offline.' : e.message;
      render();
    }
  }
}

/** Smoke test (VIBEVIEW_SMOKE_LOOKUP="source|query|how", how = show|open|insert|replace; several joined by ";;").
 *  Naming: "name|aspirin" opens a name from the inspector field, "identify" identifies the active structure. */
export async function smokeLookup(app, spec, log) {
  let ok = true;
  for (const one of spec.split(';;')) {
    const [source, query, how = 'show'] = one.split('|');
    if (source === 'name') { const opened = await openByName(app, query); log(`name "${query}": ${opened ? 'opened ' + app.active?.name + ', ' + app.active?.molecule.atoms.length + ' atoms' : 'FAILED'}`); ok = ok && opened; continue; }
    if (source === 'identify') {
      const r = await identifyActive(app, { announce: true });
      log(`identify "${app.active?.name}": ${r ? r.status + ' ' + (r.pubchem ? [r.pubchem.title, r.pubchem.iupacName, 'CID ' + r.pubchem.cid, r.pubchem.inchiKey].join(' | ') : r.message || '') + ' | local ' + r.formula + ' ' + (r.smiles || '') : 'no result'}`);
      ok = ok && !!r; continue;
    }
    openLookup(app);
    const dlg = app.lookupDialog;
    dlg.lookup.setSource(source);
    await dlg.lookup.search(query);
    const items = [...document.querySelectorAll('.lookup-results .cand')];
    const status = document.querySelector('.lookup-status')?.textContent || '';
    log(`lookup ${source} "${query}": ${items.length} candidates; ${status}; first: ${items[0]?.querySelector('b')?.textContent || '-'}; thumbs ${document.querySelectorAll('.lookup-results img').length}`);
    if (source === 'scifinder') { ok = ok && !!document.querySelector('.lookup-note')?.textContent.includes('CAS'); if (how !== 'show') dlg.close(); continue; }
    if (!items.length) { ok = false; dlg.close(); continue; }
    if (how === 'show') continue;   // leave the dialog open for the screenshot
    const before = app.docs.length;
    await dlg.lookup.use(how, 0);
    const d = app.active;
    log(`  ${how}: docs ${before} -> ${app.docs.length}, active "${d?.name}" ${d?.molecule.atoms.length} atoms, format ${d?.summary.format}`);
    ok = ok && !!d && d.molecule.atoms.length > 0;
  }
  return { ok };
}

// ---------- Calculation setup ----------
// The dialog and its method/basis catalog live in calc-setup.js and calc-catalog.js.
export { openCalcSetup } from './calc-setup.js';

// ---------- xtb ----------
const XTB_SOLVENTS = {
  alpb: ['acetone', 'acetonitrile', 'aniline', 'benzaldehyde', 'benzene', 'ch2cl2', 'chcl3', 'cs2', 'dioxane', 'dmf', 'dmso', 'ether', 'ethylacetate', 'furane', 'hexadecane', 'hexane', 'methanol', 'nitromethane', 'octanol', 'woctanol', 'phenol', 'toluene', 'thf', 'water'],
  gbsa: ['acetone', 'acetonitrile', 'benzene', 'ch2cl2', 'chcl3', 'cs2', 'dmf', 'dmso', 'ether', 'water', 'methanol', 'n-hexane', 'thf', 'toluene'],
};

/** The structure a charge was typed for: another one opened in its tab starts without it. */
const chargeOwner = (d) => `${d.summary?.formula}|${d.molecule.charge}|${d.molecule.multiplicity}`;

export function defaultXTBSettings(app) {
  const d = app.active, typed = d?.xtbCharge?.owner === (d && chargeOwner(d)) ? d?.xtbCharge : null;
  return { method: 'gfn2', task: 'optimize', optLevel: 'normal', maxCycles: null, solvationModel: 'none', solvent: null, electronicTemperature: null, accuracy: null, threads: 4, extraArguments: [], timeout: null, ...(app.settings.xtb || {}), charge: typed?.charge ?? null, uhf: typed?.uhf ?? null };
}

// ---------- Questions (native message box; the smoke test answers them itself) ----------
export const prompt = { ask: (opts) => api.messageBox(opts) };

// ---------- Pre-run geometry check (engine calc.preflight) ----------
/**
 * Asks before a job runs on a structure with an isolated atom, an over-stretched bond or several fragments.
 * Resolves true when the job should run (the geometry looks fine, the user chose Run Anyway, or the engine has no
 * calc.preflight).
 */
export async function confirmGeometry(app, docId, program) {
  let r;
  try { r = await request('calc.preflight', { docId }); } catch { return true; }
  if (!r?.text) return true;
  const choice = await prompt.ask({
    type: 'warning', title: 'Check the structure', message: `Check the structure before running ${program}`,
    detail: `${r.text}\n\nSuch geometries often make the SCF fail to converge.`,
    buttons: ['Run Anyway', 'Cancel'], defaultId: 1, cancelId: 1,
  });
  return choice === 0;
}

export async function runXTB(app, settings) {
  const d = app.active;
  // No molecule: the Calculation Setup (xtb) takes a pasted, typed or imported geometry instead.
  if (!d || !d.molecule.atoms.length) {   // the xtb settings chosen in the xtb dialog are the setup's explicit preset
    openCalcSetupForXtb(app, 'xtb', { methodId: { gfn2: 'GFN2-xTB', gfn1: 'GFN1-xTB', gfnff: 'GFN-FF' }[settings?.method],
      task: { singlePoint: 'energy', optimize: 'optimize', hessian: 'optimizeAndFrequencies' }[settings?.task] });
    return;
  }
  const label = settings.task === 'optimize' ? 'xtb optimisation' : settings.task === 'hessian' ? 'xtb optimisation + Hessian' : 'xtb single point';
  if (!(await confirmGeometry(app, d.docId, 'xtb'))) { app.status('xtb run cancelled'); return; }
  app.setBusy('Starting xtb…');
  try {
    const r = await request('xtb.run', { docId: d.docId, settings, ...xtbRunParams(app, d) }); // output folder, delete logs (xtb-output.js)
    app.jobStarted(r.jobId, { title: `${label} · ${d.name}`, directory: r.directory, docId: d.docId }, `${label}…`);
  } catch (e) {
    app.setBusy(null);
    if (e.code === 'not_installed') toast('xtb was not found on this computer.', { kind: 'error', timeout: 0, action: { label: 'Install xtb…', run: () => openInstallXtb(app) } });
    else app.error('xtb failed to start', e);
  }
}

export function openXTBSettings(app) {
  const s = defaultXTBSettings(app);
  const method = segmented([{ value: 'gfn2', label: 'GFN2-xTB' }, { value: 'gfn1', label: 'GFN1-xTB' }, { value: 'gfn0', label: 'GFN0-xTB' }, { value: 'gfnff', label: 'GFN-FF' }], s.method, (v) => { s.method = v; upd(); });
  const task = segmented([{ value: 'singlePoint', label: 'Single point' }, { value: 'optimize', label: 'Optimise' }, { value: 'hessian', label: 'Optimise + Hessian' }], s.task, (v) => { s.task = v; upd(); });
  const opt = select(['crude', 'sloppy', 'loose', 'normal', 'tight', 'vtight', 'extreme'].map((v) => ({ value: v, label: v === 'vtight' ? 'Very tight' : v[0].toUpperCase() + v.slice(1) })), s.optLevel, (v) => { s.optLevel = v; upd(); });
  const cycles = h('input', { type: 'number', min: 1, placeholder: 'default', value: s.maxCycles ?? '', oninput: () => { s.maxCycles = cycles.value ? Number(cycles.value) : null; upd(); } });
  const solvent = h('select', { onchange: () => { s.solvent = solvent.value || null; upd(); } });
  const fillSolvents = () => { clear(solvent); for (const x of XTB_SOLVENTS[s.solvationModel] || []) solvent.append(h('option', { value: x, selected: x === s.solvent }, x)); solvent.disabled = s.solvationModel === 'none'; if (s.solvationModel !== 'none' && !s.solvent) s.solvent = solvent.value; };
  const model = select([{ value: 'none', label: 'None (gas phase)' }, { value: 'alpb', label: 'ALPB' }, { value: 'gbsa', label: 'GBSA' }], s.solvationModel, (v) => { s.solvationModel = v; s.solvent = null; fillSolvents(); upd(); });
  const m = app.active?.molecule;
  const charge = h('input', { type: 'number', step: 1, placeholder: String(m?.charge ?? 0), value: s.charge ?? '', oninput: () => { s.charge = charge.value === '' ? null : Number(charge.value); upd(); } });
  const uhf = h('input', { type: 'number', min: 0, step: 1, placeholder: String((m?.multiplicity ?? 1) - 1), value: s.uhf ?? '', oninput: () => { s.uhf = uhf.value === '' ? null : Number(uhf.value); upd(); } });
  const etemp = h('input', { type: 'number', min: 1, placeholder: '300', value: s.electronicTemperature ?? '', oninput: () => { s.electronicTemperature = etemp.value ? Number(etemp.value) : null; upd(); } });
  const acc = h('input', { type: 'number', min: 0.0001, step: 0.1, placeholder: '1.0', value: s.accuracy ?? '', oninput: () => { s.accuracy = acc.value ? Number(acc.value) : null; upd(); } });
  const threads = h('input', { type: 'number', min: 1, max: 256, value: s.threads, oninput: () => { s.threads = Number(threads.value) || 1; upd(); } });
  const extra = h('input', { type: 'text', value: s.extraArguments.join(' '), placeholder: 'e.g. --vparam file', oninput: () => { s.extraArguments = extra.value.split(/\s+/).filter(Boolean); upd(); } });
  const previewEl = h('pre.preview');
  const errs = h('div.errors');
  fillSolvents();
  function upd() {
    const a = ['xtb', 'input.xyz'];
    if (s.method === 'gfnff') a.push('--gfnff'); else a.push('--gfn', s.method.slice(3));
    if (s.task === 'optimize') a.push('--opt', s.optLevel); if (s.task === 'hessian') a.push('--ohess', s.optLevel);
    if (s.maxCycles && s.task !== 'singlePoint') a.push('--cycles', String(s.maxCycles));
    if (s.solvationModel !== 'none' && s.solvent) a.push('--' + s.solvationModel, s.solvent);
    a.push('--chrg', String(s.charge ?? m?.charge ?? 0), '--uhf', String(s.uhf ?? ((m?.multiplicity ?? 1) - 1)));
    if (s.electronicTemperature) a.push('--etemp', String(s.electronicTemperature));
    if (s.accuracy) a.push('--acc', String(s.accuracy));
    a.push('-P', String(s.threads), ...s.extraArguments);
    previewEl.textContent = a.join(' ');
    const e = [];
    if (s.threads < 1 || s.threads > 256) e.push('Threads must be between 1 and 256.');
    if (s.uhf != null && s.uhf < 0) e.push('Unpaired electrons cannot be negative.');
    errs.textContent = e.join(' '); runBtn.disabled = e.length > 0;
  }
  const runBtn = h('button.btn.primary', { onclick: () => {
    // A charge or unpaired electrons typed here belong to this structure, not to the next one.
    app.settings.xtb = { ...s, charge: null, uhf: null };
    if (app.active) app.active.xtbCharge = { owner: chargeOwner(app.active), charge: s.charge, uhf: s.uhf };
    app.saveSettingsSoon(); dlg.close(); runXTB(app, s);
  } }, 'Run xtb');
  const found = app.engineInfo?.programs?.xtb;
  if (!found) runBtn.title = 'xtb not installed';
  const dlg = modal('xtb Settings', h('div', {},
    field('Method', method), field('Task', task),
    h('div.grid2', {}, field('Optimisation level', opt), field('Max cycles', cycles), field('Solvation', model), field('Solvent', solvent),
      field('Charge', charge, 'Empty: from the molecule'), field('Unpaired electrons (uhf)', uhf, 'Empty: multiplicity − 1'),
      field('Electronic temperature (K)', etemp), field('Accuracy', acc), field('Threads', threads), field('Extra arguments', extra)),
    h('div', { style: { fontWeight: 600, fontSize: '12px', marginTop: '6px' } }, 'Command'), previewEl, errs,
    xtbOutputSection(app),
    h('div.row', { style: { fontSize: '12px', color: found ? 'var(--text-2)' : 'var(--err)', marginTop: '6px', gap: '8px', alignItems: 'center' } },
      h('span', {}, found ? `xtb: ${found}` : 'xtb was not found on this computer.'),
      found ? null : h('button.btn.small.primary', { onclick: () => { dlg.close(); openInstallXtb(app); } }, 'Install xtb…')),
  ), { width: 600, footer: [h('button.btn', { onclick: () => dlg.close() }, 'Cancel'), runBtn] });
  upd();
}

// ---------- Install xtb (main/xtb-install.js) ----------
/** Re-reads the program locations from the engine (it searches the folder Install xtb… writes to). */
export async function refreshPrograms(app) {
  try {
    const programs = await request('calc.programs');
    if (programs && app.engineInfo) { app.engineInfo.programs = { ...(app.engineInfo.programs || {}), ...programs }; app.emit('engine-info', app.engineInfo); }
    return programs;
  } catch { return null; }
}

export function openInstallXtb(app) {
  if (!api.installXtb) { toast('This build cannot install xtb.', { kind: 'warn' }); return null; }
  const info = h('div', { style: { fontSize: '13px', lineHeight: 1.5 } });
  const bar = h('progress', { max: 1, style: { width: '100%', display: 'none' } });
  const msg = h('div', { style: { fontSize: '12px', color: 'var(--text-2)', minHeight: '1.4em', marginTop: '4px', whiteSpace: 'pre-wrap' } });
  const installBtn = h('button.btn.primary', { onclick: () => go() }, 'Download and install');
  const cancelBtn = h('button.btn', { hidden: true, onclick: () => { cancelBtn.disabled = true; api.cancelXtbInstall?.(); } }, 'Cancel installation');
  let st = null; let busy = false;
  const removeBtn = h('button.btn', { hidden: true, onclick: async () => {
    const c = await api.messageBox({ type: 'question', message: 'Remove the xtb that VibeView installed?', detail: st?.folder || '', buttons: ['Remove', 'Cancel'], defaultId: 1, cancelId: 1 });
    if (c !== 0) return;
    try { await api.uninstallXtb(); await refreshPrograms(app); await show(); msg.textContent = 'Removed.'; } catch (e) { msg.textContent = e.message; }
  } }, 'Remove');
  async function show() {
    st = await api.xtbStatus().catch(() => null);
    const used = app.engineInfo?.programs?.xtb || null;
    clear(info).append(
      h('p', { style: { margin: '0 0 8px' } }, 'xtb (GFN-xTB from the Grimme group, LGPL-3.0) runs the quick geometry optimisations and the xtb jobs. VibeView can download the official Windows build from github.com/grimme-lab/xtb (about 38 MB), check its SHA-256 checksum, test it, and keep it in its own folder. Nothing else on the computer is changed.'),
      h('div', {}, h('b', {}, 'Used now: '), used || 'not found'),
      h('div', {}, h('b', {}, 'Installed by VibeView: '), st?.installed ? `${st.version ? 'xtb ' + st.version : 'present, but it does not run'} in ${st.folder}` : 'no'));
    installBtn.textContent = st?.installed ? 'Reinstall' : 'Download and install';
    removeBtn.hidden = !st?.installed;
  }
  const off = api.onXtbInstallProgress((p) => {
    if (p.message) msg.textContent = p.message;
    if (p.phase === 'download' && p.total) {
      bar.style.display = ''; bar.max = p.total; bar.value = p.received || 0;
      msg.textContent = `Downloading… ${((p.received || 0) / 1048576).toFixed(1)} of ${(p.total / 1048576).toFixed(1)} MB`;
    } else if (p.phase !== 'note' && p.phase !== 'download') bar.removeAttribute('value');
  });
  async function go() {
    if (busy) return;
    busy = true; cancelBtn.hidden = !api.cancelXtbInstall; cancelBtn.disabled = false; installBtn.disabled = true; removeBtn.disabled = true; bar.style.display = ''; msg.style.color = '';
    try {
      const r = await api.installXtb();
      bar.style.display = 'none';
      if (r?.cancelled) { msg.textContent = 'Installation cancelled.'; return; }
      if (!r?.ok) { msg.textContent = `Not installed: ${r?.error || 'unknown error'}`; msg.style.color = 'var(--err)'; return; }
      msg.textContent = `Installed xtb ${r.version} in ${r.folder}.`;
      const programs = await refreshPrograms(app);
      await show();
      toast(`xtb ${r.version} installed`, { kind: 'ok' });
      if (programs?.xtb && programs.xtb.toLowerCase() !== String(r.path).toLowerCase()) {
        msg.textContent += `\nThe engine still uses ${programs.xtb} (a path set in Program Locations or found first on PATH); clear that to use this copy.`;
      }
    } catch (e) {
      msg.textContent = `Not installed: ${e.message}`; msg.style.color = 'var(--err)';
    } finally { busy = false; cancelBtn.hidden = true; installBtn.disabled = false; removeBtn.disabled = false; }
  }
  const dlg = modal('Install xtb', h('div', {}, info, bar, msg), { width: 580, onClose: () => off(),
    footer: [removeBtn, h('span.grow'), cancelBtn, h('button.btn', { onclick: () => dlg.close() }, 'Close'), installBtn] });
  show();
  return { dialog: dlg, install: go };
}

// ---------- Export image ----------
export function openExportImage(app) {
  const vp = app.viewport;
  const s = app.settings.export || { scale: 2, width: Math.round(vp.width * 2), height: Math.round(vp.height * 2), transparent: false };
  const w = h('input', { type: 'number', min: 64, max: 8192, value: s.width, style: { width: '90px' } });
  const hh = h('input', { type: 'number', min: 64, max: 8192, value: s.height, style: { width: '90px' } });
  const keep = h('input', { type: 'checkbox', checked: true });
  const transparent = h('input', { type: 'checkbox', checked: !!s.transparent });
  const aspect = vp.width / vp.height;
  w.addEventListener('input', () => { if (keep.checked) hh.value = Math.round(Number(w.value) / aspect); });
  hh.addEventListener('input', () => { if (keep.checked) w.value = Math.round(Number(hh.value) * aspect); });
  const presets = h('div.btn-row', {}, [1, 2, 3, 4].map((k) => h('button.btn.small', { onclick: () => { w.value = Math.round(vp.width * k); hh.value = Math.round(vp.height * k); } }, `${k}×`)),
    h('button.btn.small', { onclick: () => { w.value = 1920; hh.value = keep.checked ? Math.round(1920 / aspect) : 1080; } }, '1920 wide'),
    h('button.btn.small', { onclick: () => { w.value = 3000; hh.value = keep.checked ? Math.round(3000 / aspect) : 2000; } }, '3000 wide (print)'));
  const go = async () => {
    const W = Math.max(64, Math.min(8192, Number(w.value) || 1600)), H = Math.max(64, Math.min(8192, Number(hh.value) || 1200));
    app.settings.export = { width: W, height: H, transparent: transparent.checked }; app.saveSettingsSoon();
    const name = (app.active?.name || 'molecule').replace(/\.[^.]+$/, '');
    const p = await saveFileDialog({ title: 'Export Image', defaultPath: `${name}.png`, filters: [{ name: 'PNG image', extensions: ['png'] }] });
    if (!p) return;
    try {
      const url = vp.exportPNG(W, H, { transparent: transparent.checked });
      await api.writeFileBase64(p, url.split(',')[1]);
    } catch (e) { app.error('Could not save the picture', e); return; }
    dlg.close();
    toast(`Saved ${p.split(/[\\/]/).pop()} (${W}×${H})`, { kind: 'ok', action: { label: 'Show in Explorer', run: () => api.revealInExplorer(p) } });
  };
  const dlg = modal('Export Image', h('div', {},
    h('div.row', {}, h('label', {}, 'Width'), w, h('label', {}, 'Height'), hh, h('span', {}, 'px')),
    h('label.check', {}, keep, 'Keep the window\'s aspect ratio'), h('label.check', {}, transparent, 'Transparent background'),
    h('div', { style: { margin: '8px 0 4px', fontSize: '12px', color: 'var(--text-2)' } }, 'Presets'), presets,
  ), { width: 470, footer: [h('button.btn', { onclick: () => dlg.close() }, 'Cancel'), h('button.btn.primary', { onclick: go }, 'Export…')] });
}

// ---------- Job log ----------
const ROLE_LABEL = { input: 'Input', output: 'Output', error: 'Error output' };
const fmtSize = (n) => (n >= 1048576 ? `${(n / 1048576).toFixed(1)} MB` : n >= 1024 ? `${(n / 1024).toFixed(0)} kB` : `${n} B`);

/**
 * Job log with viewers for the job's files (engine job.files / job.readFile): the live log, or the input as written, the
 * main output (followed while the job runs), the error output, or another text file of the job folder.
 * `opts.view`: 'log' | 'input' | 'output' | 'error' | a file name.
 */
export function openJobLog(app, focusJob, opts = {}) {
  const list = h('div.joblist');
  const pre = h('pre');
  let view = opts.view || 'log';
  let files = null;          // job.files of the current job
  let fileText = null;       // job.readFile result shown
  let pollT = null;
  const viewSel = h('select', { title: 'Show the live log or one of the job\'s files', onchange: () => { view = viewSel.value; renderLog(true); } });
  const fileFor = (role) => {
    if (!files) return null;
    const name = role === 'input' ? files.inputFile : role === 'output' ? files.outputFile : role === 'error' ? files.errorFile : role;
    return files.files.find((f) => f.name === name) || null;
  };
  const currentFile = () => (view === 'log' ? null : fileFor(view));
  const openOut = h('button.btn.small', { title: 'Open the output in VibeView (geometry, orbitals, spectra)', onclick: () => { const f = fileFor('output'); if (f) app.openPath(f.path); } }, 'Open output in VibeView');
  const openExt = h('button.btn.small', { title: 'Open this file in its default program', onclick: () => { const f = currentFile(); if (f) api.openTextFile(f.path); } }, 'Open in editor');
  async function loadFiles() {
    const j = app.jobs.get(current);
    files = null;
    if (j) {
      try { files = await request('job.files', { jobId: j.jobId, directory: j.directory || null }); } catch { files = null; }
      if (files && j.remote) Object.assign(files, { inputFile: j.remote.inputFile, outputFile: j.remote.outputFile, errorFile: j.remote.inputFile.replace(/\.[^.]+$/, '') + '.stderr.txt' });
    }
    fillViews();
  }
  function fillViews() {
    const opt = (v, l, dis = false) => h('option', { value: v, disabled: dis }, l);
    clear(viewSel).append(opt('log', 'Live log'));
    if (files) {
      const named = [['input', files.inputFile], ['output', files.outputFile], ['error', files.errorFile]];
      for (const [role, name] of named) {
        const f = name && files.files.find((x) => x.name === name);
        viewSel.append(opt(role, `${ROLE_LABEL[role]}: ${name || 'none'}${f ? ` (${fmtSize(f.size)})` : name ? ' (not written yet)' : ''}`, !f));
      }
      const shown = new Set(named.map(([, n]) => n).filter(Boolean));
      const rest = files.files.filter((f) => !shown.has(f.name) && f.role !== 'binary');
      if (rest.length) {
        const g = h('optgroup', { label: 'Other files in the job folder' });
        for (const f of rest) g.append(opt(f.name, `${f.name} (${fmtSize(f.size)})`));
        viewSel.append(g);
      }
    }
    if (![...viewSel.options].some((o) => o.value === view && !o.disabled)) view = 'log';
    viewSel.value = view;
    openOut.disabled = !fileFor('output');
  }
  async function loadFile() {
    const f = currentFile();
    if (!f) { fileText = null; return; }
    const job = current, want = view;
    let read;
    try { read = await request('job.readFile', { jobId: job, directory: files?.directory, name: f.name }); } catch (e) { read = { name: f.name, text: `(${e.message})`, truncated: false, size: 0 }; }
    if (current === job && view === want) fileText = read;
  }
  const searchIn = h('input', { type: 'search', placeholder: 'Find in log', style: { width: '180px' } });
  const follow = h('input', { type: 'checkbox', checked: true });
  const streamSel = select([{ value: 'all', label: 'All output' }, { value: 'stdout', label: 'stdout' }, { value: 'stderr', label: 'stderr' }, { value: 'file', label: 'Output file' }], 'all', () => renderLog());
  const info = h('span', { style: { fontSize: '12px', color: 'var(--text-2)' } });
  let current = focusJob || [...app.jobs.keys()].pop() || null;
  const reveal = h('button.btn.small', { onclick: () => { const j = app.jobs.get(current); if (j?.directory) api.openPath(j.directory); } }, 'Open folder');
  const cancel = h('button.btn.small', { onclick: async () => { const j = app.jobs.get(current); if (j?.remote) { app.clusters.cancel(j); return; } try { await request('calc.cancel', { jobId: current }); } catch (e) { app.error('Cancel failed', e); } } }, 'Stop job');
  const remote = clusterJobRow(app, () => app.jobs.get(current));   // clusters.js
  const renderList = () => {
    remote.update();
    clear(list);
    if (!app.jobs.size) list.append(h('div.empty', {}, 'No jobs yet'));
    for (const j of [...app.jobs.values()].reverse()) {
      list.append(h('button' + (j.jobId === current ? '.on' : ''), { onclick: async () => { current = j.jobId; renderList(); await loadFiles(); renderLog(true); } },
        h('div', { style: { fontWeight: 600, fontSize: '12px', overflow: 'hidden', textOverflow: 'ellipsis', whiteSpace: 'nowrap' } }, j.title),
        h('span.badge' + (j.done ? (j.ok ? '.ok' : '.err') : ''), {}, j.remote ? jobBadge(j) : j.done ? (j.ok ? 'done' : 'failed') : 'running')));
    }
  };
  const renderLog = async (reload = false) => {
    const j = app.jobs.get(current);
    clearTimeout(pollT);
    remote.update();
    if (!j) { pre.textContent = ''; info.textContent = ''; return; }
    const q = searchIn.value.trim().toLowerCase();
    // Split the raw line, then escape each piece: replacing in escaped text would also match inside "&lt;".
    const found = q ? new RegExp(`(${q.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')})`, 'gi') : null;
    const mark = (line) => line.split(found).map((p, i) => (i % 2 ? `<mark>${escapeHTML(p)}</mark>` : escapeHTML(p))).join('');
    let html = '';
    let hits = 0;
    streamSel.hidden = view !== 'log';
    openExt.hidden = view === 'log';
    searchIn.placeholder = view === 'log' ? 'Find in log' : 'Find in file';
    if (view === 'log') {
      const want = streamSel.value;
      const lines = j.lines.filter((l) => want === 'all' || l.stream === want);
      for (const l of lines.slice(-8000)) {
        let t = escapeHTML(l.line);
        if (q && l.line.toLowerCase().includes(q)) { hits++; t = mark(l.line); }
        html += l.stream === 'stderr' ? `<span class="stderr">${t}</span>\n` : `${t}\n`;
      }
    } else {
      if (reload || !fileText || fileText.name !== currentFile()?.name) await loadFile();
      if (app.jobs.get(current) !== j) return;
      const text = (fileText?.text ?? '').replace(/\r\n/g, '\n');
      const lines = text.split('\n');
      if (lines.length && lines[lines.length - 1] === '') lines.pop();
      const w = String(lines.length).length;
      lines.forEach((line, i) => {
        let t = escapeHTML(line);
        if (q && line.toLowerCase().includes(q)) { hits++; t = mark(line); }
        html += `<span class="ln" style="color:var(--text-3);user-select:none">${String(i + 1).padStart(w)}</span>  ${t}\n`;
      });
      if (fileText?.truncated) html = `<span class="stderr">… only the last ${fmtSize(text.length)} of ${fmtSize(fileText.size)} are shown</span>\n` + html;
      // Follow a growing file while the job runs.
      if (!j.done && follow.checked) pollT = setTimeout(() => { if (app.jobs.get(current) === j && pre.isConnected) renderLog(true); }, 2000);
    }
    pre.innerHTML = html;
    const where = view === 'log' ? (j.directory || '') : (currentFile()?.path || '');
    info.textContent = `${where}${q ? ` · ${hits} matching lines` : ''}${j.done && !j.remote ? ` · exit ${j.exitCode}` : ''}${files?.inputEdited ? ' · input edited by hand' : ''}`;
    cancel.disabled = j.done || (!!j.remote && (!j.remote.remoteId || j.remote.cancelAsked));
    if (follow.checked && !q) pre.scrollTop = pre.scrollHeight;
    else if (q) pre.querySelector('mark')?.scrollIntoView({ block: 'center' });
  };
  searchIn.addEventListener('input', () => renderLog());
  const offLog = app.on('job-log', (j) => { if (j.jobId === current) { clearTimeout(offLog.t); offLog.t = setTimeout(renderLog, 60); } });
  const offJob = app.on('job', async (j) => { renderList(); if (j?.jobId === current) await loadFiles(); renderLog(true); });
  const offJobs = app.on('jobs', () => { renderList(); });
  const dlg = modal('Job Log', h('div.joblog', {}, list, h('div.jobview', {}, h('div.tools', {}, viewSel, searchIn, streamSel, h('label.check', {}, follow, 'Follow'), h('span', { style: { flex: 1 } }), openExt, openOut, reveal, cancel), remote.row, pre, h('div', { style: { padding: '4px 10px', borderTop: '1px solid var(--border)' } }, info))),
    { width: 1060, onClose: () => { clearTimeout(pollT); offLog(); offJob(); offJobs(); } });
  renderList(); fillViews(); renderLog();
  loadFiles().then(() => renderLog(true));
  // handle for the smoke test
  return { dialog: dlg, setView: async (v) => { await loadFiles(); view = v; fillViews(); await renderLog(true); return view; }, text: () => pre.textContent, files: () => files };
}

// ---------- Program locations (calc.setProgramPath) ----------
/**
 * Sends the saved formchk location (calc.setProgramPath {program: "formchk"}); App.sendProgramPaths covers the four
 * QC programs only. Called after the Program Locations dialog and whenever engine info arrives (startup, restart).
 */
let formchkSent = null;
export async function sendFormchkPath(app, { force = false } = {}) {
  const saved = app.settings.programPaths?.formchk?.trim() || null;
  if (!force && (saved === formchkSent || (!saved && formchkSent === null))) return;
  formchkSent = saved;
  try {
    const programs = await request('calc.setProgramPath', { program: 'formchk', path: saved });
    if (programs && app.engineInfo) app.engineInfo.programs = { ...(app.engineInfo.programs || {}), ...programs };
  } catch (e) { if (saved) toast(`formchk path not used: ${e.message}`, { kind: 'warn' }); }
}
export function openProgramPaths(app) {
  const progs = [['xtb', 'xtb'], ['orca', 'ORCA'], ['gaussian', 'Gaussian (g16.exe)'], ['formchk', 'formchk (Gaussian .chk → .fchk)'], ['qchem', 'Q-Chem']];
  const saved = { ...(app.settings.programPaths || {}) };
  const found = h('pre.preview');
  const showFound = () => { const p = app.engineInfo?.programs || {}; found.textContent = progs.map(([k, n]) => `${n}: ${p[k] || 'not found'}`).join('\n'); };
  const inputs = {};
  const rows = progs.map(([k, n]) => {
    const inp = h('input', { type: 'text', value: saved[k] || '', placeholder: 'Automatic (PATH, conda, usual install folders)', style: { flex: 1 } });
    inputs[k] = inp;
    const browse = h('button.btn.small', { onclick: async () => {
      const r = await api.openFileDialog({ title: `Locate ${n}`, filters: [{ name: 'Programs', extensions: ['exe', 'bat', 'cmd'] }, { name: 'All files', extensions: ['*'] }] });
      if (r && r[0]) inp.value = r[0];
    } }, 'Browse…');
    return field(n, h('div.row', {}, inp, browse));
  });
  const ok = async () => {
    const next = {};
    for (const [k] of progs) { const v = inputs[k].value.trim(); if (v) next[k] = v; }
    app.settings.programPaths = next; app.saveSettingsSoon();
    await app.sendProgramPaths();
    await sendFormchkPath(app, { force: true });
    showFound();
    toast('Program locations updated', { kind: 'ok' });
    dlg.close();
  };
  const dlg = modal('Program Locations', h('div', {}, ...rows,
    h('div', { style: { fontWeight: 600, fontSize: '12px', margin: '8px 0 4px' } }, 'Currently used by the engine'), found),
  { width: 620, footer: [h('button.btn', { onclick: () => dlg.close() }, 'Cancel'), h('button.btn.primary', { onclick: ok }, 'Save')] });
  showFound();
}

// ---------- Charge / multiplicity ----------
export function openChargeDialog(app) {
  const m = app.active?.molecule; if (!m) return;
  const c = h('input', { type: 'number', step: 1, value: m.charge, autofocus: true });
  const mu = h('input', { type: 'number', step: 1, min: 1, value: m.multiplicity });
  const ok = () => { dlg.close(); app.edit({ type: 'setCharge', charge: Number(c.value) || 0, multiplicity: Math.max(1, Number(mu.value) || 1) }, { keepSelection: true }); };
  const dlg = modal('Charge and Multiplicity', h('div.grid2', {}, field('Charge', c), field('Multiplicity', mu)), { width: 360, footer: [h('button.btn', { onclick: () => dlg.close() }, 'Cancel'), h('button.btn.primary', { onclick: ok }, 'OK')] });
}

// ---------- About / shortcuts ----------
export async function openAbout(app) {
  const info = await api.appInfo();
  const e = app.engineInfo;
  const c = h('img.about-logo', { src: logoURL, alt: 'VibeView', width: 64, height: 64 });
  const progs = e?.programs ? Object.entries(e.programs).map(([k, v]) => `${k}: ${v || 'not found'}`).join('\n') : '';
  modal('About VibeView', h('div', { style: { display: 'flex', gap: '14px' } }, c,
    h('div.selectable', { style: { minWidth: 0, flex: 1 } }, h('div', { style: { fontSize: '16px', fontWeight: 600 } }, 'VibeView'),
      h('div', {}, `Version ${info.version} for Windows`),
      h('div', {}, e ? `Engine ${e.version} · protocol ${e.protocol} · ${e.platform}` : 'Engine not connected'),
      h('pre.preview', {}, progs || '–'),
      h('div', { style: { fontSize: '12px', color: 'var(--text-2)', marginTop: '6px' } }, 'An independent molecular builder and viewer for computational chemistry. MIT License; the licences of the parts it includes are in resources\\THIRD-PARTY-NOTICES.txt in its program folder. For research and teaching, not for medical use.'))), { width: 520 });
}

// Help ▸ Keyboard Shortcuts: the full, grouped and searchable list lives in shortcuts.js.
export { openShortcuts } from './shortcuts.js';
