// Inspector ▸ Biomolecule: which biological assembly of a PDB or mmCIF file is shown, and the ways into the sequence and
// the ligand diagram. The cartoon draws assembly 1 by hiding chains and drawing copies (cartoon.js); picking an assembly
// here builds its atoms (engine protein.setAssembly, one undo step). Console: `assembly [list|asu|<id>]`.
import { h, clear, modal } from './dom.js';
import { request } from './api.js';
import { toggleSequence } from './sequence-viewer.js';
import { openLigandDiagram } from './ligand-diagram.js';
import { openRamachandran } from './ramachandran.js';

const atomsText = (n) => `${n.toLocaleString('en-US')} atom${n === 1 ? '' : 's'}`;
const chainsText = (n) => `${n.toLocaleString('en-US')} chain${n === 1 ? '' : 's'}`;

/** Asks before building something large. */
function sure(choice) {
  return new Promise((resolve) => {
    let yes = false;
    const m = modal('Build a large assembly?', h('p', {}, `Assembly ${choice.id} has ${chainsText(choice.chains)} and ${atomsText(choice.atoms)}. Building it takes some memory, and the 3D view may turn slowly.`), {
      width: 420, onClose: () => resolve(yes),
      footer: [h('button.btn', { onclick: () => m.close() }, 'Cancel'), h('button.btn.primary', { onclick: () => { yes = true; m.close(); } }, 'Build')],
    });
  });
}

/** Shows an assembly as atoms (id), or the atoms of the file (null). */
export async function setAssembly(app, id, { wholeFile = id == null } = {}) {
  const d = app.active; if (!d) return false;
  try {
    d.wholeFile = wholeFile;
    if ((d.molecule.assembly ?? null) !== id) {
      const r = await request('protein.setAssembly', { docId: d.docId, id });
      if (r.molecule) {
        d.refitCartoon = true;
        app.applyMolecule(d, r.molecule, r.summary, { fit: true });
        d.dirty = true; app.updateTitle();
        app.status(r.message[0].toUpperCase() + r.message.slice(1));
        return true;
      }
    }
    app.viewport.cartoon.setWholeFile(wholeFile);
    if (d === app.active) app.viewport.fit();
    app.emit('assembly', d);
    return true;
  } catch (e) { app.error('Biological assembly failed', e); app.emit('assembly', d); return false; }
}

export function buildAssemblySection(app) {
  const select = h('select.grow', { 'aria-label': 'Biological assembly', title: 'Biological assemblies the file describes. Choosing one builds its atoms (one undo step), ready to measure, select and save.' });
  const row = h('div.row', {}, h('label', { style: { width: '74px' } }, 'Assembly'), select);
  const note = h('div.hint.assembly-note', { style: { fontSize: '11px', color: 'var(--text-3)', margin: '2px 0 6px' } });
  const buttons = h('div.row', { style: { flexWrap: 'wrap', justifyContent: 'flex-end' } },
    h('button.btn.small', { title: 'The chains as sequences, above the 3D view (Ctrl+Alt+S)', onclick: () => toggleSequence(app) }, 'Sequence'),
    h('button.btn.small', { title: 'φ and ψ of every residue', onclick: () => openRamachandran(app) }, 'Ramachandran…'),
    h('button.btn.small', { title: 'A ligand in 2D with the residues it touches: hydrogen bonds, salt bridges, stacking, metals, hydrophobic contacts', onclick: () => openLigandDiagram(app) }, 'Ligand Diagram…'));
  const section = h('div.section.assembly-section', { hidden: true }, h('h3', {}, 'Biomolecule'), row, note, buttons);
  let info = null, ticket = 0;

  const state = (d) => d.molecule.assembly ?? (d.wholeFile || app.viewport.options.cartoonAssembly === 'asymmetric' || !info.drawn ? 'asu' : 'drawn');
  const render = (d) => {
    clear(select);
    row.hidden = !info.assemblies.length;
    if (row.hidden) { note.textContent = info.fileAtoms ? 'The file describes no biological assembly.' : ''; note.hidden = !note.textContent; return; }
    const option = (value, text, o = {}) => select.append(h('option', { value, ...o }, text));
    if (info.drawn && app.viewport.options.cartoonAssembly !== 'asymmetric') option('drawn', `Assembly ${info.assemblies[0].id}, drawn only`);
    option('asu', 'File (asymmetric unit)');
    for (const a of info.assemblies) option(a.id, `Assembly ${a.id}${a.details ? ': ' + a.details : ''}`, { disabled: a.atoms > info.limit, title: `${chainsText(a.chains)}, ${atomsText(a.atoms)}` });
    const now = state(d); select.value = now;
    const a = info.assemblies.find((x) => x.id === now), tooBig = info.assemblies.filter((x) => x.atoms > info.limit);
    note.textContent = (now === 'drawn' ? `The cartoon shows ${chainsText(info.assemblies[0].chains)}; the document holds the ${atomsText(info.fileAtoms)} of the file.`
      : now === 'asu' ? `The file: ${atomsText(info.fileAtoms)}.` : `${chainsText(a?.chains ?? 0)}, ${atomsText(d.molecule.atoms.length)}.`)
      + (tooBig.length ? ` Too large to build (over ${info.limit.toLocaleString('en-US')} atoms): ${tooBig.map((x) => `assembly ${x.id}, ${atomsText(x.atoms)}`).join('; ')}.` : '');
    note.hidden = false;
  };
  select.addEventListener('change', async () => {
    const d = app.active, v = select.value; if (!d || !info) return;
    const a = info.assemblies.find((x) => x.id === v);
    if (a && a.atoms > info.large && !(await sure(a))) { render(d); return; }
    if (d !== app.active) return;
    await setAssembly(app, a ? a.id : null, { wholeFile: v === 'asu' });
  });

  const refresh = async () => {
    const d = app.active, my = ++ticket, groups = app.viewport.cartoon?.data;
    if (!d || !groups) { section.hidden = true; return; }
    try { info = (d.cache.assemblies ||= await request('protein.assemblies', { docId: d.docId })); } catch { info = { assemblies: [], fileAtoms: 0 }; }
    if (my !== ticket || d !== app.active) return;
    const a = d.cache.secondaryStructure?.assembly, first = info.assemblies[0];
    // Assembly 1 is something else than the file: chains left out, or copies.
    if (!d.molecule.assembly) d.assemblyDrawn = !!a && !!first && (first.atoms !== info.fileAtoms || first.copies > 1);
    info.drawn = !!d.assemblyDrawn;
    section.hidden = false;
    render(d);
  };
  let t = 0;
  const soon = () => { clearTimeout(t); t = setTimeout(refresh, 40); };
  app.on('doc', soon); app.on('molecule', soon); app.on('assembly', soon); app.on('cartoon-data', soon);
  let last = app.viewport.options.cartoonAssembly;
  app.on('options', (o) => { if (o.cartoonAssembly !== last) { last = o.cartoonAssembly; soon(); } });
  // Console `assembly asu|<id>` (view change; the molecule itself comes with the command's result).
  app.on('assembly-command', (a) => {
    const d = app.active; if (!d) return;
    d.wholeFile = a.id == null; d.refitCartoon = true;
    app.viewport.cartoon.setWholeFile(d.wholeFile);
    soon();
  });
  return section;
}

/** Smoke check (VIBEVIEW_SMOKE_ASSEMBLY): "asu", "<id>", "undo", separated by ";". */
export async function smokeAssembly(app, spec, log) {
  const wait = (ms) => new Promise((r) => setTimeout(r, ms));
  for (let k = 0; k < 80 && !app.viewport.cartoon.data; k++) await wait(100);
  await wait(300);
  const section = document.querySelector('.assembly-section'), select = section.querySelector('select');
  const say = (what) => log(`assembly: ${what}: "${select.selectedOptions[0]?.textContent}" | ${section.querySelector('.assembly-note').textContent} | ${app.active.molecule.atoms.length} atoms, chains ${(app.viewport.cartoon.data?.chains || []).join(' ')}, copies drawn ${app.viewport.cartoon.operators().length}`);
  say('opened'); log(`assembly: choices ${[...select.options].map((o) => o.textContent + (o.disabled ? ' (disabled)' : '')).join(' / ')}`);
  let ok = !section.hidden;
  for (const step of spec.split(';').map((s) => s.trim()).filter(Boolean)) {
    if (step === 'undo') await app.undo(); else { select.value = step; ok = select.value === step && ok; select.dispatchEvent(new Event('change')); }
    for (let k = 0; k < 100; k++) { await wait(100); if (k > 6 && app.viewport.cartoon.data && app.viewport.cartoon.data === app.active.cache.secondaryStructure) break; }
    await wait(200);
    ok = app.viewport.cartoon.data?.atomCount === app.active.molecule.atoms.length && ok;
    say(step);
  }
  section.scrollIntoView({ block: 'nearest' });
  return { ok };
}
