// File ▸ Convert Gaussian .com to .gjf…: a drop zone for Gaussian inputs called .com, which Windows treats as programs
// (main/com-convert.js writes the .gjf copy beside each one; the original stays).
import { api } from './api.js';
import { h, modal } from './dom.js';

const name = (p) => p.split(/[\\/]/).pop();

export function openComConvert(app) {
  const list = h('div.com-results', { 'aria-live': 'polite' });
  async function convert(paths) {
    if (!paths.length) return [];
    let results;
    try { results = await api.convertCom(paths); } catch (e) { results = paths.map((source) => ({ ok: false, source, error: e.message })); }
    for (const r of results) {
      list.append(h('div.com-row' + (r.ok ? '' : '.bad'), { title: r.output || r.source },
        h('span.com-name', {}, r.ok ? `${name(r.source)} → ${name(r.output)}${r.existed ? ' (already converted)' : ''}` : `${name(r.source)}: ${r.error}`),
        r.ok ? h('button.btn.small', { onclick: () => { dlg.close(); app.openPath(r.output); } }, 'Open') : null,
        r.ok ? h('button.btn.small', { onclick: () => api.revealInExplorer(r.output) }, 'Show in Folder') : null));
    }
    list.lastElementChild?.scrollIntoView({ block: 'nearest' });
    return results;
  }
  const zone = h('div.com-drop', {}, h('b', {}, 'Drop .com files here'),
    h('button.btn', { onclick: async () => convert(await api.openFileDialog({ title: 'Convert to .gjf', filters: [{ name: 'Gaussian input (.com)', extensions: ['com'] }] }) || []) }, 'Choose Files…'));
  const dlg = modal('Convert Gaussian .com to .gjf', h('div', {},
    h('p', { style: { margin: '0 0 10px' } }, 'Windows treats .com files as programs. This makes a .gjf copy with the same contents beside each file; the original is kept.'),
    zone, list), { width: 520, footer: [h('span.grow'), h('button.btn.primary', { onclick: () => dlg.close() }, 'Done')] });
  // The whole dialog takes the drop, so a near miss does not open the file behind it.
  const back = dlg.root.parentElement;
  const over = (on) => zone.classList.toggle('over', on);
  back.addEventListener('dragenter', (e) => { e.stopPropagation(); over(true); });
  back.addEventListener('dragleave', (e) => { e.stopPropagation(); if (!back.contains(e.relatedTarget)) over(false); });
  back.addEventListener('drop', (e) => {
    e.preventDefault(); over(false);
    e.vibeviewFilesDrop = true;   // shell.js: handled here
    convert([...(e.dataTransfer?.files || [])].map((f) => api.pathForFile(f)).filter(Boolean));
  });
  return { dialog: dlg, convert };
}

/** Smoke test (VIBEVIEW_SMOKE_DIALOG=com:<path>[;<path>…]). */
export async function smokeComConvert(app, spec, log) {
  const results = await openComConvert(app).convert(spec.split(';').filter(Boolean));
  for (const r of results) log(`com-convert: ${name(r.source)} → ${r.ok ? name(r.output) + (r.existed ? ' (existed)' : '') : r.error}`);
  return { ok: results.length > 0 };
}
