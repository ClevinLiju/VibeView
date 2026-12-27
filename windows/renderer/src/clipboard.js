// Copy / cut / paste of structure fragments, and "Paste Replacing Atom" (Windows only; engine Methods+Clipboard.swift).
//
// Ctrl+C copies the selected atoms (their terminal hydrogens come along) and records the bonds cut between the
// selection and the rest as attachment points. The system clipboard gets plain text (an MDL molfile with the SMILES
// in its comment line, cut bonds capped with H, for other programs) and an HTML flavour whose
// data-vibeview-fragment attribute carries the fragment JSON (attachment points included) for VibeView.
// Ctrl+X = copy + delete (one undo step). Ctrl+V: with one atom selected, that atom (a terminal one: H, halogen…)
// is replaced by the fragment, attached along the old bond; otherwise the fragment is added beside the structure
// (to the right on screen) and selected. Plain text from other programs (SMILES, XYZ, MOL/SDF, PDB) pastes too.
// In text fields the shortcuts keep their usual meaning.
import { api, request, copyText } from './api.js';
import { toast } from './dom.js';

const isEditable = (el) => el && (el.tagName === 'INPUT' || el.tagName === 'TEXTAREA' || el.tagName === 'SELECT' || el.isContentEditable);
const ATTR = 'data-vibeview-fragment';

function b64encode(s) { return btoa(unescape(encodeURIComponent(s))); }
function b64decode(s) { return decodeURIComponent(escape(atob(s))); }
function escapeHTML(s) { return String(s).replace(/[&<>"]/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' }[c])); }

/** The fragment JSON inside a clipboard HTML flavour written by `copy`, or null. */
export function fragmentFromHTML(html) {
  const m = /data-vibeview-fragment="([A-Za-z0-9+/=]+)"/.exec(html || '');
  if (!m) return null;
  try { const f = JSON.parse(b64decode(m[1])); return f && f.molecule ? f : null; } catch { return null; }
}

class ClipboardController {
  constructor(app) { this.app = app; }

  /** Text field focused (or text selected outside the 3D view): the native edit command. */
  nativeTarget(role) {
    if (isEditable(document.activeElement)) return true;
    if (role === 'copy') {
      const sel = window.getSelection?.();
      const d = this.app.active;
      if (sel && !sel.isCollapsed && String(sel).trim() && !(d && d.selection.size)) return true;
    }
    return false;
  }

  async copy({ cut = false } = {}) {
    if (this.nativeTarget(cut ? 'cut' : 'copy')) return api.editRole(cut ? 'cut' : 'copy');
    const d = this.app.active;
    // Nothing selected: the whole structure (macOS 412ed36 copyStructure); Cut still needs a selection.
    const whole = !!d && !d.selection.size && !cut && d.molecule.atoms.length > 0;
    if (!d || (!d.selection.size && !whole)) { toast('Select atoms to copy first (click, drag, or right-click an atom ▸ Select fragment).', { kind: 'warn' }); return null; }
    const atoms = whole ? d.molecule.atoms.map((_, i) => i) : [...d.selection].sort((a, b) => a - b);
    let r;
    try {
      r = await request('edit.copyFragment', { docId: d.docId, atoms, frame: d.frame ?? null });
    } catch (e) { this.app.error('Copy failed', e); return null; }
    const json = JSON.stringify(r.fragment);
    const html = `<pre ${ATTR}="${b64encode(json)}">${escapeHTML(r.text)}</pre>`;
    await api.clipboardWrite({ text: r.text, html });
    this.last = r;
    const what = `${r.formula} (${r.atomCount} atom${r.atomCount === 1 ? '' : 's'}${r.attachments ? `, ${r.attachments} attachment point${r.attachments > 1 ? 's' : ''}` : ''})`;
    if (cut) {
      if (this.app.active !== d) return r;   // another tab meanwhile: copied, nothing removed there
      await this.app.edit({ type: 'deleteAtoms', atoms: r.atoms }, { message: `Cut ${what}` });
    } else {
      this.app.status(whole ? `Copied the structure, ${what}, as a molfile (Edit ▸ Copy As for XYZ or SMILES).`
        : `Copied ${what}. Select a hydrogen and press Ctrl+V to put it there, or Ctrl+V with nothing selected to add a copy.`);
    }
    return r;
  }

  /** Edit ▸ Copy As: the selection (or the whole structure) as plain 'xyz', 'mol' or 'smiles' text for other programs. */
  async copyAs(format) {
    const d = this.app.active;
    if (!d || !d.molecule.atoms.length) { toast('Nothing to copy: the structure is empty.', { kind: 'warn' }); return null; }
    const atoms = d.selection.size ? [...d.selection].sort((a, b) => a - b) : d.molecule.atoms.map((_, i) => i);
    let r;
    try { r = await request('edit.copyFragment', { docId: d.docId, atoms, frame: d.frame ?? null }); } catch (e) { this.app.error('Copy failed', e); return null; }
    const text = format === 'xyz' ? r.xyz : format === 'smiles' ? r.smiles : r.text;
    await copyText(text);
    const name = { xyz: 'XYZ', smiles: 'SMILES', mol: 'MDL molfile' }[format] || format;
    this.app.status(format === 'smiles' ? `Copied SMILES ${text}` : `Copied ${r.atomCount} atom${r.atomCount === 1 ? '' : 's'} as ${name}`);
    return { ...r, copied: text };
  }

  /** Paste text that did not come from the clipboard (dragged onto the window): coordinates, a file's text or a SMILES. */
  pasteText(text, { source = 'drop' } = {}) { return this.paste({ separate: true, text, source }); }

  /** Paste. `replace`: atom index to replace (context menu), true = the one selected atom (Ctrl+Shift+V);
   *  `separate`: add beside the structure even when one atom is selected. */
  async paste({ replace = null, separate = false, text: given = null, source: origin = 'clipboard' } = {}) {
    if (given == null && replace == null && this.nativeTarget('paste')) return api.editRole('paste');
    const app = this.app;
    let clip;
    if (given != null) clip = { text: given, html: '' };
    else { try { clip = await api.clipboardRead(); } catch { clip = { text: '', html: '' }; } }
    const fragment = fragmentFromHTML(clip.html);
    const text = (clip.text || '').trim();
    if (!fragment && !text) { toast('Nothing to paste: copy atoms first (Ctrl+C), or copy a SMILES string, XYZ or MOL text.', { kind: 'warn' }); return null; }
    if (!app.active) await app.newDocument();
    const d = app.active; if (!d) return null;
    let atom = null;
    if (typeof replace === 'number') atom = replace;
    else if (replace === true || (!separate && d.selection.size === 1)) {
      if (d.selection.size !== 1) { toast('Select the one atom to replace (a terminal atom such as a hydrogen or halogen).', { kind: 'warn' }); return null; }
      atom = [...d.selection][0];
    }
    const params = { docId: d.docId, replaceAtom: atom };
    if (fragment) params.fragment = fragment; else params.text = text;
    if (atom == null) {
      const cam = app.viewport?.camera;
      if (cam) { cam.updateMatrixWorld?.(); const e = cam.matrixWorld.elements; params.direction = [e[0], e[1], e[2]]; }
    }
    let r;
    try { r = await request('edit.pasteFragment', params); } catch (e) {
      if (d === app.active) app.viewport.setMolecule(d.molecule, { keepSelection: true });
      if (e.code === 'bad_request' || e.code === 'parse_error') toast(e.message, { kind: 'warn' });
      else app.error('Paste failed', e);
      return null;
    }
    app.applyMolecule(d, r.molecule, r.summary, { fit: atom == null });   // a piece added beside may be off screen
    d.dirty = true; app.updateTitle();
    if (d === app.active) app.setSelection(r.newAtoms); else d.selection = new Set(r.newAtoms);
    const names = { smiles: 'SMILES', coordinates: 'coordinates', gaussianOutput: 'a Gaussian output', orcaOutput: 'an ORCA output', qchemOutput: 'a Q-Chem output',
      gaussianInput: 'a Gaussian input', orcaInput: 'an ORCA input', qchemInput: 'a Q-Chem input', crystalCIF: 'a crystal CIF', poscar: 'a VASP POSCAR' };
    const src = r.source && r.source !== 'fragment' ? ` (from ${names[r.source] || `${r.source.toUpperCase()} text`})` : '';
    const msg = origin === 'drop' ? r.message.replace(/^Pasted/, 'Dropped') : r.message;
    app.status(`${msg}${src}${atom == null ? ' (selected)' : ''}`);
    return r;
  }

  /** Right-click menu rows. */
  menuItems(pick) {
    const d = this.app.active; if (!d) return [];
    const items = [{ sep: true }];
    if (d.selection.size) {
      items.push({ label: `Copy${d.selection.size > 1 ? ` ${d.selection.size} atoms` : ''} Ctrl+C`, run: () => this.copy() });
      items.push({ label: 'Cut Ctrl+X', run: () => this.copy({ cut: true }) });
    }
    if (pick?.kind === 'atom') {
      const i = pick.index;
      const bonds = d.molecule.bonds.filter((b) => b.a === i || b.b === i).length;
      if (bonds === 1) items.push({ label: 'Replace with Copied Fragment Ctrl+Shift+V', run: () => this.paste({ replace: i }) });
    } else {
      items.push({ label: 'Paste Ctrl+V', run: () => this.paste({ separate: true }) });
    }
    return items.length > 1 ? items : [];
  }
}

export function buildClipboard(app) {
  app.clipboard = new ClipboardController(app);
  return app.clipboard;
}

/**
 * Smoke-test hook (VIBEVIEW_SMOKE_CLIPBOARD). Steps separated by ';':
 *   copy=<doc>:group          copy the Si/heavy-atom group of document <doc> (0-based): the atom with the most
 *                             heavy neighbours that is not in a ring, plus its methyl-type neighbours
 *   copy=<doc>:<i,j,…>        copy these atoms (1-based) of document <doc>
 *   activate=<doc>            show document <doc>
 *   select=<i>                select atom i (1-based)
 *   replace=<i>               paste replacing atom i (1-based)
 *   paste                     paste with nothing selected
 *   text=<s>                  put text on the clipboard (e.g. a SMILES)
 *   click=<label>             click the button with this label (e.g. Copy image)
 *   fit / none                fit the view / clear the selection
 *   expect=<formula>          the active document's formula must be this
 */
export async function smokeClipboard(app, spec, log) {
  const wait = (ms) => new Promise((r) => setTimeout(r, ms));
  let ok = true;
  for (const step of spec.split(';').map((s) => s.trim()).filter(Boolean)) {
    const [k, v = ''] = step.split(/=(.*)/s);
    if (k === 'copy') {
      const [di, what] = v.split(':');
      const d = app.docs[Number(di)]; if (!d) { log(`clipboard: no doc ${di}`); ok = false; continue; }
      app.activate(d); await wait(200);
      let atoms;
      if (what === 'group') {
        const m = d.molecule; const nb = m.atoms.map(() => []);
        for (const b of m.bonds) { nb[b.a].push(b.b); nb[b.b].push(b.a); }
        const si = m.atoms.findIndex((a) => a.z === 14);
        atoms = [si, ...nb[si].filter((j) => nb[j].filter((x) => m.atoms[x].z === 1).length === 3)];
      } else atoms = what.split(',').map((x) => Number(x) - 1);
      app.setSelection(atoms);
      const r = await app.clipboard.copy();
      log(`clipboard: copied ${r?.formula} ${r?.atomCount} atoms, attachments ${r?.attachments}`);
      ok = ok && !!r;
    } else if (k === 'activate') { app.activate(app.docs[Number(v)], { fit: true }); await wait(300); }
    else if (k === 'select') app.setSelection([Number(v) - 1]);
    else if (k === 'click') {
      const b = [...document.querySelectorAll('button')].find((x) => x.textContent.trim() === v && x.offsetParent);
      log(`clipboard: click ${v}${b ? '' : ': no such button'}`); ok = ok && !!b;
      b?.click(); await wait(1500);
    } else if (k === 'fit') app.viewport.fit();
    else if (k === 'none') app.selectNone();
    else if (k === 'replace') {
      const r = await app.clipboard.paste({ replace: Number(v) - 1 });
      log(`clipboard: replace → ${r?.message} new ${r?.newAtoms?.length}`); ok = ok && !!r;
    } else if (k === 'paste') {
      const r = await app.clipboard.paste({});
      log(`clipboard: paste → ${r?.message} (${r?.source})`); ok = ok && !!r;
    } else if (k === 'text') await api.clipboardWrite({ text: v });
    else if (k === 'expect') {
      const f = app.active?.summary?.formula;
      log(`clipboard: formula ${f} (want ${v})`); ok = ok && f === v;
    }
    await wait(250);
  }
  return { ok };
}
