// Renderer entry point.
import { App } from './app.js';
import { api } from './api.js';
import { $ } from './dom.js';
import { buildToolbar, buildDocTabs, buildStatusBar, installSplitters, installDragDrop } from './shell.js';
import { buildSidebar, smokeBuild } from './sidebar.js';
import { buildInspector } from './inspector.js';
import { buildResults } from './results.js';
import { buildConsole } from './console.js';
import { installCommands } from './commands.js';
import { runSmokeExports } from './export.js';
import { installCartoon } from './cartoon.js';
import { installResidueFocus, smokeFocus } from './residue-focus.js';
import { installViewRefit } from './view-refit.js';
import { smokeCalcDialog } from './calc-setup.js';
import { smokeLookup } from './dialogs.js';
import { buildMeasurePanel, smokeMeasure } from './measurepanel.js';
import { smokeGauge } from './gauge-slider.js';
import { buildModify, smokeModify } from './modify.js';
import { smokeZMatrix } from './zmatrix.js';
import { smokeColors } from './atom-colors.js';
import { smokeDrawing } from './drawing2d.js';
import { buildLayers, smokeLayer } from './layers.js';
import { buildFilesBrowser, smokeFiles } from './files-browser.js';
import { applySidebarTint } from './sidebar-tint.js';
import { buildClipboard, smokeClipboard } from './clipboard.js';
import { installAgent, smokeAgent } from './agent.js';
import { installSMILESView, smokeSMILES } from './smiles-build.js';
import { smokeSketch } from './sketch-editor.js';
import { smokeCollection } from './collections.js';
import { smokeEnergy } from './energy-diagram.js';

// Numbers always use a decimal point: a ',' typed or pasted into a number field becomes '.'.
const isNumberInput = (t) => t instanceof HTMLInputElement && (t.type === 'number' || t.dataset.decimal === '1');
document.addEventListener('keydown', (e) => {
  if (e.key === ',' && !e.ctrlKey && !e.altKey && !e.metaKey && isNumberInput(e.target)) { e.preventDefault(); document.execCommand('insertText', false, '.'); }
}, true);
document.addEventListener('paste', (e) => {
  const text = e.clipboardData?.getData('text') || '';
  if (isNumberInput(e.target) && text.includes(',')) { e.preventDefault(); document.execCommand('insertText', false, text.trim().replace(/,/g, '.')); }
}, true);
async function start() {
  const app = new App();
  window.__vibeview = app; // for DevTools debugging
  await app.init();
  app.applyUITheme();
  applySidebarTint(app); // sidebar colour wash (sidebar-tint.js)
  window.matchMedia('(prefers-color-scheme: dark)').addEventListener('change', () => app.applyUITheme());
  buildToolbar(app);
  buildDocTabs(app);
  buildSidebar(app);
  buildInspector(app);
  buildFilesBrowser(app); // right sidebar Inspector | Files switch (files-browser.js)
  buildResults(app);
  buildConsole(app);
  buildMeasurePanel(app);
  buildModify(app); // right-click Modify Bond/Angle/Dihedral
  buildLayers(app); // overlay layers + alignment / RMSD (layers.js)
  buildClipboard(app); // copy / paste fragments, replace atom with fragment (clipboard.js)
  buildStatusBar(app);
  installSplitters(app);
  installDragDrop(app);
  installCommands(app);
  installCartoon(app);
  installViewRefit(app); // refit after a side panel opens or closes (view-refit.js)
  installResidueFocus(app); // residue names, click-to-focus, `focus` console command (after buildLayers: chains consoleIntercept)
  installAgent(app); // AI agents over MCP (agent.js, main/agent-server.js)
  installSMILESView(app); // console `smiles X layer` / `draw` view changes (smiles-build.js)

  // empty-state hint + busy pill
  const hint = $('#empty-hint');
  const updHint = () => {
    const d = app.active;
    hint.hidden = !!(d && d.molecule.atoms.length);
    hint.innerHTML = '<b>Start building</b>Pick an element or fragment on the left and click here,<br>open a file (Ctrl+O), drop one onto the window,<br>or look a structure up by name (Ctrl+L).';
  };
  app.on('doc', updHint); app.on('molecule', updHint);
  app.on('busy', (msg, onCancel) => {
    $('#busy').hidden = !msg; $('#busy-text').textContent = msg || '';
    const c = $('#busy-cancel'); c.hidden = !onCancel; c.onclick = () => onCancel && onCancel();
  });
  app.setTool('select');
  app.emit('payload', app.payload);
  app.emit('panels');

  api.onOpenFile((p) => app.openPath(p));
  api.onSmokeTest((opts) => smokeTest(app, opts));
  const info = await api.appInfo();
  if (!info.smoke) await app.newDocument();
  api.ready();
}

async function smokeTest(app, { files, tab, orbital, ui, view, console: consoleLine, exportSpec, dialog, zmatrix, build, measure, lookup, layer, drawing, agent, focus, clipboard, filesSpec, sketch, smiles, collection, energy }) {
  const log = (s) => api.smokeLog(s);
  const wait = (ms) => new Promise((r) => setTimeout(r, ms));
  let ok = true; let message = '';
  try {
    if (ui) { app.settings.uiTheme = ui; app.applyUITheme(); }
    log(`engine: ${JSON.stringify(app.engineStatus)} info: ${app.engineInfo ? app.engineInfo.version : 'none'}`);
    if (!files.length) await app.newDocument();
    for (const f of files) {
      const d = await app.openPath(f);
      if (!d) { ok = false; message += `could not open ${f}; `; continue; }
      log(`opened ${f}: ${d.summary.formula}, ${d.molecule.atoms.length} atoms, ${d.molecule.bonds.length} bonds, modes ${d.summary.modeCount}, orbitals ${d.summary.orbitalCount}, frames ${d.summary.frameCount}`);
      message += `${d.summary.formula} ${d.molecule.atoms.length} atoms; `;
    }
    if (orbital) app.smokeOrbital = orbital;
    if (tab) app.emit('results-tab', tab);
    if (view) app.viewport.setOptions(JSON.parse(view));
    if (consoleLine) {
      app.settings.panels.console = true; app.emit('panels');
      for (const line of consoleLine.split(';;')) await app.consoleRun(line);
    }
    await wait(orbital ? 4000 : 1500);
    if (dialog) { const r = await smokeCalcDialog(app, dialog, log); ok = ok && r.ok; message += `dialog ${dialog.split(':')[0]} ${r.ok ? 'ok' : 'FAILED'}; `; }
    if (zmatrix) { const r = await smokeZMatrix(app, zmatrix, log); ok = ok && r.ok; message += `zmatrix ${r.ok ? 'ok' : 'FAILED'}; `; await wait(400); }
    if (build) { const r = await smokeBuild(app, build, log); ok = ok && r.ok; message += `build ${r.ok ? 'ok' : 'FAILED'}; `; await wait(600); }
    if (measure?.startsWith('gauge')) { const r = await smokeGauge(app, measure, log, smokeMeasure); ok = ok && r.ok; message += `gauge ${r.ok ? 'ok' : 'FAILED'}; `; await wait(500); measure = null; } // gauge-slider.js
    if (measure?.startsWith('colour')) { const r = await smokeColors(app, measure, log); ok = ok && r.ok; message += `colour ${r.ok ? 'ok' : 'FAILED'}; `; await wait(500); measure = null; } // atom-colors.js
    if (measure?.startsWith('modify')) { const r = await smokeModify(app, measure, log); ok = ok && r.ok; message += `modify ${r.ok ? 'ok' : 'FAILED'}; `; await wait(500); }
    else if (measure) { const r = smokeMeasure(app, measure, log); ok = ok && r.ok; message += `measure ${r.ok ? 'ok' : 'FAILED'}; `; await wait(500); }
    if (focus) { const r = await smokeFocus(app, focus, log); ok = ok && r.ok; message += `focus ${r.ok ? 'ok' : 'FAILED'}; `; await wait(500); } // residue-focus.js
    if (layer) { const r = await smokeLayer(app, layer, log); ok = ok && r.ok; message += `layers ${r.count ?? 0} ${r.ok ? 'ok' : 'FAILED'}; `; await wait(800); }
    if (lookup) { const r = await smokeLookup(app, lookup, log); ok = ok && r.ok; message += `lookup ${r.ok ? 'ok' : 'FAILED'}; `; await wait(1500); }
    if (collection) { const r = await smokeCollection(app, collection, log); ok = ok && r.ok; message += `collection ${r.count ?? 0} ${r.ok ? 'ok' : 'FAILED'}; `; await wait(800); } // collections.js
    if (energy) { const r = await smokeEnergy(app, energy, log); ok = ok && r.ok; message += `energy diagram ${r.ok ? 'ok' : 'FAILED'}; `; await wait(800); } // energy-diagram.js
    if (filesSpec) { const r = await smokeFiles(app, filesSpec, log); ok = ok && r.ok; message += `files ${r.count} ${r.ok ? 'ok' : 'FAILED'}; `; await wait(600); } // files-browser.js
    if (smiles) { const r = await smokeSMILES(app, smiles, log); ok = ok && r.ok; message += `smiles ${r.ok ? 'ok' : 'FAILED'}; `; await wait(800); } // smiles-build.js
    if (drawing) { const r = await smokeDrawing(app, drawing, log); ok = ok && r.ok; message += `drawing2d ${r.ok ? 'ok' : 'FAILED'}; `; await wait(400); } // drawing2d.js
    if (agent) { const r = await smokeAgent(app, agent, log); ok = ok && r.ok; message += `agent ${r.ok ? 'ok' : 'FAILED'}; `; await wait(600); } // agent.js
    if (clipboard) { const r = await smokeClipboard(app, clipboard, log); ok = ok && r.ok; message += `clipboard ${r.ok ? 'ok' : 'FAILED'}; `; await wait(600); } // clipboard.js
    if (sketch) { const r = await smokeSketch(app, sketch, log); ok = ok && r.ok; message += `sketch ${r.ok ? 'ok' : 'FAILED'}; `; await wait(500); } // sketch-editor.js
    if (exportSpec) { const r = await runSmokeExports(app, exportSpec, log); ok = ok && r.ok; message += `exports ${r.count} ${r.ok ? 'ok' : 'FAILED'}; `; }
    app.viewport.dirty = true;
    await wait(300);
    const url = app.viewport.exportPNG(1200, 900);
    await api.smokeDone({ ok, message, viewportPngB64: url.split(',')[1] });
  } catch (e) {
    log(`smoke failed: ${e.stack || e}`);
    await api.smokeDone({ ok: false, message: String(e.message || e) });
  }
}

window.addEventListener('error', (e) => { try { api.smokeLog(`error: ${e.message} at ${e.filename}:${e.lineno}`); } catch { /* not in smoke mode */ } });
window.addEventListener('unhandledrejection', (e) => { try { api.smokeLog(`unhandled: ${e.reason?.stack || e.reason}`); } catch { /* ignore */ } });
start().catch((e) => { console.error(e); try { api.smokeLog(`startup failed: ${e.stack || e}`); } catch { /* ignore */ } });
