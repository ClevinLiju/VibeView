// Naming: structure -> name (engine lookup.identify, PubChem) and a quick name -> structure field.
// The "Name" section of the inspector lives here; inspector.js only places it.
import { h, clear, toast } from './dom.js';
import { request, copyText } from './api.js';
import { localIdentity } from './identity.js';

const COPY_SVG = '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"><rect x="8" y="8" width="12" height="12" rx="2"/><path d="M16 8V5a1 1 0 0 0-1-1H5a1 1 0 0 0-1 1v10a1 1 0 0 0 1 1h3"/></svg>';

/** Signature of the structure: identification results stay valid while it does not change. */
function structureKey(m) {
  if (!m) return '';
  let s = `${m.charge}|${m.atoms.length}|`;
  for (const a of m.atoms) s += a.z + (a.isotope ? `i${a.isotope}` : '') + ',';
  for (const b of m.bonds) s += `${b.a}-${b.b}-${b.order};`;
  return s;
}

/** Runs lookup.identify for the active document; the result is cached on the document. */
export async function identifyActive(app, { quiet = false, announce = false, force = false } = {}) {
  const d = app.active;
  if (!d || !d.molecule.atoms.length) { if (!quiet) toast('Nothing to identify: the document is empty.', { kind: 'warn' }); return null; }
  const key = structureKey(d.molecule);
  const cached = d.cache.identity;
  if (!force && cached?.key === key && cached.result?.status === 'found' && !cached.result.fromLookup) { app.emit('identity', d); return d.cache.identity.result; }
  if (d.cache.identityPending) return null;
  d.cache.identityPending = true; app.emit('identity', d);
  try {
    const r = await request('lookup.identify', { docId: d.docId });
    d.cache.identity = { key, result: r };
    const name = r.status === 'found' ? (r.pubchem.title || r.pubchem.iupacName || `CID ${r.pubchem.cid}`) : null;
    if (!quiet) app.status(name ? `Identified: ${name}` : (r.message || 'Not identified'));
    if (announce) {
      if (name) toast(`${name}${r.pubchem.iupacName && r.pubchem.iupacName !== name ? ' · ' + r.pubchem.iupacName : ''} (${r.pubchem.formula || r.formula}, CID ${r.pubchem.cid})`, { action: { label: 'Copy name', run: () => copyText(name) } });
      else toast(`${r.message || 'Not identified.'} Formula ${r.formulaWithCharge || r.formula}${r.smiles ? ', SMILES ' + r.smiles : ''}.`, { kind: 'warn' });
    }
    return r;
  } catch (e) {
    if (e.code !== 'cancelled') d.cache.identity = { key, result: { status: 'error', message: e.message } };
    if (announce && e.code !== 'cancelled') toast(`Identification failed: ${e.message}`, { kind: 'warn' });
    return null;
  } finally {
    d.cache.identityPending = false;
    app.emit('identity', d);
  }
}

/** Quick name -> structure: the best PubChem match (3D) opens as a new document. */
export async function openByName(app, query) {
  const q = String(query || '').trim();
  if (!q) return false;
  app.setBusy(`Looking up “${q}” on PubChem…`);
  try {
    const r = await request('lookup.suggest', { query: q, limit: 1, source: 'pubchem' });
    const c = r.candidates?.[0];
    if (!c) {
      const msg = r.errorCode === 'offline' ? 'You appear to be offline.' : r.error || `PubChem knows no compound named “${q}”.`;
      toast(msg, { kind: 'warn', action: { label: 'More sources…', run: () => app.command('lookup.open', q) } });
      return false;
    }
    const mol = await request('lookup.structure', { id: c.id, title: c.title });
    await app.newDocument();
    await app.edit({ type: 'replaceMolecule', molecule: mol });
    app.active.name = c.title || q; app.emit('docs', app.docs, app.active);
    app.viewport.fit();
    // The record we just opened is the identity of the new document.
    app.active.cache.identity = {
      key: structureKey(app.active.molecule),
      result: {
        status: 'found', formula: c.formula, smiles: null,
        pubchem: { cid: c.cid, title: c.title, iupacName: c.iupacName, formula: c.formula, molecularWeight: c.molecularWeight,
          smiles: c.canonicalSMILES, casNumber: c.casNumber, synonyms: c.synonyms || [], webURL: `https://pubchem.ncbi.nlm.nih.gov/compound/${c.cid}` },
        fromLookup: true,
      },
    };
    app.emit('identity', app.active);
    app.status(`Opened ${c.title || q} (PubChem CID ${c.cid}${mol.atoms?.length ? `, ${mol.atoms.length} atoms` : ''})`);
    return true;
  } catch (e) {
    toast(e.code === 'offline' ? 'You appear to be offline.' : `Lookup failed: ${e.message}`, { kind: 'warn' });
    return false;
  } finally { app.setBusy(null); }
}

function copyButton(app, text, what) {
  return h('button.icon-btn.naming-copy', {
    title: `Copy ${what}`, innerHTML: COPY_SVG,
    onclick: () => { copyText(text).then((ok) => app.status(ok ? `${what} copied` : `Could not copy the ${what}`)); },
  });
}

/** The inspector's "Name" section (macOS NamingSection, at the bottom): Identify and what PubChem knows.
 *  Name → structure is Build ▸ Name → Structure… (Ctrl+L, lookup dialog). */
export function buildNamingSection(app) {
  const identifyBtn = h('button.btn.small', { title: 'Find the name of the structure in the viewer on PubChem (Ctrl+Shift+L)', onclick: () => identifyActive(app, { force: true }) }, 'Identify');
  const local = h('div.naming-body');   // InChI, worked out here (identity.js)
  const body = h('div.naming-body');
  const status = h('div.naming-status');
  const root = h('div.section.naming', {}, h('h3', {}, h('span', {}, 'Name'), h('span.grow'), identifyBtn), local, body, status);

  const row = (label, value, { copy = true, mono = false, link = null, wrap = false } = {}) => {
    if (value == null || value === '') return null;
    const v = link ? h('a', { href: link, target: '_blank', title: link }, String(value))
      : h('span.v.selectable' + (mono ? '.mono' : '') + (wrap ? '.wrap' : ''), { title: String(value) }, String(value));
    return h('div.naming-row', {}, h('span.k', {}, label), v, copy ? copyButton(app, String(value), label) : h('span'));
  };

  const render = () => {
    const d = app.active; clear(body); clear(status); clear(local);
    root.hidden = !d || !d.molecule.atoms.length || !!d.molecule.cell;
    identifyBtn.disabled = !d || !d.molecule.atoms.length || !!d?.cache.identityPending;
    identifyBtn.textContent = d?.cache.identity ? 'Re-identify' : 'Identify';
    if (!d) return;
    const l = localIdentity(app, d);
    if (l?.inchi) {
      const hint = [l.inchiNote, l.hydrogensAdded ? 'The missing hydrogens were added for it.' : null].filter(Boolean).join(' ');
      local.append(row('InChI', l.inchi, { mono: true }), row('InChIKey', l.inchiKey, { mono: true }), ...(hint ? [h('div.naming-status', {}, hint)] : []));
    } else if (l?.inchiError) local.append(h('div.naming-status', {}, l.inchiError));
    if (d.cache.identityPending) { status.append(h('span.spinner'), ' Asking PubChem…'); return; }
    const id = d.cache.identity;
    if (!id) {
      status.textContent = d.molecule.atoms.length ? 'Find out what this structure is called.' : '';
      return;
    }
    const r = id.result || {};
    const stale = id.key !== structureKey(d.molecule);
    const p = r.pubchem;
    if (p) {
      body.append(...[
        p.title ? h('div.naming-title', { title: p.title }, p.title, copyButton(app, p.title, 'Name')) : null,
        row('IUPAC', p.iupacName, { wrap: true }),
        row('Formula', p.formula || r.formula),
        row('SMILES', p.smiles || r.smiles, { mono: true }),
        row('CAS', p.casNumber),
        row('CID', p.cid, { link: p.webURL }),
        (p.synonyms || []).length > 1 ? h('div.naming-syn', { title: p.synonyms.join('\n') }, 'Also: ' + p.synonyms.filter((s) => s !== p.title).slice(0, 5).join(', ')) : null,
        p.title && d.name !== p.title ? h('button.link.naming-use', { onclick: () => { d.name = p.title; app.emit('docs', app.docs, d); app.updateTitle?.(); render(); } }, `Use “${p.title}” as the document name`) : null,
      ].filter(Boolean));
    } else {
      body.append(...[row('Formula', r.formulaWithCharge || r.formula), row('SMILES', r.smiles, { mono: true })].filter(Boolean));
    }
    const notes = [];
    if (p?.inchiKey && l?.inchiKey && p.inchiKey !== l.inchiKey) notes.push(`PubChem’s record has another InChIKey (${p.inchiKey}): ${p.inchiKey.slice(0, 14) === l.inchiKey.slice(0, 14) ? 'its configuration, isotopes or charge differ' : 'it is another structure'}.`);
    if (r.status === 'found' && p?.matchedBy === 'smiles') notes.push('Matched by connectivity only (stereochemistry not checked).');
    if (r.status === 'found' && p?.matchedBy === 'sdf' && /[@/\\]/.test(p.smiles || '')) notes.push('Stereochemistry read from the 3D geometry.');
    if (r.hydrogensAdded) notes.push(`The structure has no hydrogens: ${r.hydrogensAdded} were added for identification (${r.completedFormula}).`);
    if (r.message) notes.push(r.message);
    if (r.status !== 'found' && r.smiles) notes.push('The SMILES is computed locally (no stereo).');
    if (stale) notes.push('The structure changed since: press Re-identify.');
    status.textContent = notes.join(' ');
    status.classList.toggle('warn', r.status !== 'found' || stale);
  };

  app.on('identity', (d) => { if (d === app.active) render(); });
  app.on('local-identity', (d) => { if (d === app.active) render(); });
  app.on('doc', render);
  app.on('molecule', render);
  render();

  return root;
}


