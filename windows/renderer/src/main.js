// Renderer entry point.
import { App } from './app.js';
import { api } from './api.js';
import { $ } from './dom.js';
import { buildToolbar, buildDocTabs, buildStatusBar, installSplitters, installDragDrop } from './shell.js';
import { buildSidebar, smokeBuild } from './sidebar.js';
import { buildInspector } from './inspector.js';
import { buildResults, smokeCheckpoint } from './results.js';
import { buildConsole } from './console.js';
import { installCommands } from './commands.js';
import { runSmokeExports } from './export.js';
import { installCartoon } from './cartoon.js';
import { installColourPalette } from './colour-palette.js';
import { installResidueFocus, smokeFocus } from './residue-focus.js';
import { installViewRefit } from './view-refit.js';
import { smokeCalcDialog } from './calc-setup.js';
import { smokeLookup } from './dialogs.js';
import { openCalcSetup } from './calc-setup.js';
import { smokeComConvert } from './com-convert.js';
import { buildMeasurePanel, smokeMeasure } from './measurepanel.js';
import { smokeGauge } from './gauge-slider.js';
import { buildModify, smokeModify } from './modify.js';
import { smokeZMatrix, installCoordinatesCommand } from './zmatrix.js';
import { smokeColors } from './atom-colors.js';
import { smokeDrawing } from './drawing2d.js';
import { buildLayers, smokeLayer } from './layers.js';
import { buildFilesBrowser, smokeFiles } from './files-browser.js';
import { applySidebarTint } from './sidebar-tint.js';
import { buildClipboard, smokeClipboard } from './clipboard.js';
import { installAutoOptimise } from './auto-optimise.js';
import { installLiveView } from './live-view.js';
import { installClusters, smokeClusters } from './clusters.js';
import { installAgent, smokeAgent } from './agent.js';
import { installSMILESView, smokeSMILES } from './smiles-build.js';
import { smokeSketch } from './sketch-editor.js';
import { smokeCollection } from './collections.js';
import { smokeEnergy } from './energy-diagram.js';
import { restoreAtStart, smokeRestore } from './window-restore.js';
import { installShortcutKeys, smokeShortcuts } from './shortcuts.js';
import { openPaths, smokeDrop } from './drop-router.js';
import { installCharges, smokeCharges } from './charges.js';
import { installIdentity } from './identity.js';
import { installWavefunction } from './wavefunction.js';
import { smokeCell } from './unit-cell.js';
import { installSequenceViewer, smokeSequence } from './sequence-viewer.js';
import { smokeAssembly } from './assembly.js';
import { installLigandDiagram, smokeLigand } from './ligand-diagram.js';
import { installRamachandran } from './ramachandran.js';
import { installUpdateProgress, smokeProgress } from './activity.js';
import { smokeSettings } from './settings-dialog.js';
import { installSaveDialog, smokeSaveDialog } from './save-dialog.js';
import { installSurfaces, smokeSurface } from './surfaces.js';
import { installMD, smokeMD } from './md.js';
import { installKeyboardNav, smokeKeys } from './keyboard-nav.js';
import { buildToolCards } from './tool-cards.js';
import { buildViewportPills } from './viewport-pills.js';
import { installDisplayPopover } from './look-panel.js';

// Numbers always use a decimal point: a ',' typed or pasted into a number field becomes '.'.
const isNumberInput = (t) => t instanceof HTMLInputElement && (t.type === 'number' || t.dataset.decimal === '1');
document.addEventListener('keydown', (e) => {
  if (e.key === ',' && !e.ctrlKey && !e.altKey && !e.metaKey && isNumberInput(e.target)) { e.preventDefault(); document.execCommand('insertText', false, '.'); }
}, true);
document.addEventListener('paste', (e) => {
  const text = e.clipboardData?.getData('text') || '';
  if (isNumberInput(e.target) && text.includes(',')) { e.preventDefault(); document.execCommand('insertText', false, text.trim().replace(/,/g, '.')); }
}, true);
const scriptStart = performance.timeOrigin + performance.now();   // start-up timing (smoke runs log it)

/** Resolves once the current DOM has been painted (rAF, then a task); a hidden window may not run rAF, so at most 150 ms. */
function afterPaint() {
  return new Promise((resolve) => { requestAnimationFrame(() => setTimeout(resolve, 0)); setTimeout(resolve, 150); });
}

async function start() {
  const app = new App();
  installSaveDialog(app); // in-app Save dialog (save-dialog.js)
  window.__vibeview = app; // for DevTools debugging
  await app.init();
  app.applyUITheme();
  installColourPalette(app); // colour-blind-safe palettes, high contrast (colour-palette.js)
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
  buildToolCards(app); // the active tool's card at the top of the inspector, console tool/shift (tool-cards.js; after the measure panel and Files switch)
  buildViewportPills(app); // tool pill (top right) and display pill (top left) over the 3D view (viewport-pills.js)
  installDisplayPopover(app); // the display pill's ⋯ popover: look, effects, guides (look-panel.js)
  buildStatusBar(app);
  installUpdateProgress(app); // the download of an update in the status bar (activity.js, main/update-install.js)
  installSplitters(app);
  installDragDrop(app);
  installCommands(app);
  installCartoon(app);
  installViewRefit(app); // refit after a side panel opens or closes (view-refit.js)
  installResidueFocus(app); // residue names, click-to-focus, `focus` console command (after buildLayers: chains consoleIntercept)
  installSequenceViewer(app); // View ▸ Sequence, console `sequence` (sequence-viewer.js; after the residue focus)
  installLigandDiagram(app); // console `ligand` (ligand-diagram.js)
  installRamachandran(app); // console `ramachandran` (ramachandran.js)
  installAutoOptimise(app); // Build ▸ Auto-Optimise While Editing, console `autoopt` (auto-optimise.js)
  installAgent(app); // AI agents over MCP (agent.js, main/agent-server.js)
  installSMILESView(app); // console `smiles X layer` / `draw` view changes (smiles-build.js)
  installIdentity(app); // InChI, R/S and E/Z labels, console `stereo` (identity.js)
  installCharges(app); // atomic charge schemes, View ▸ Charges, console `charges` (charges.js)
  installClusters(app); // calculations on a cluster over SSH (clusters.js)
  installLiveView(app); // steps of a running optimisation over the 3D view, taskbar progress (live-view.js)
  installWavefunction(app); // Summary ▸ Wavefunction, console `wfn` and `name` (wavefunction.js)
  installSurfaces(app); // molecular surfaces, console `surface`, Fast sphere drawing setting (surfaces.js, impostors.js)
  installMD(app); // MD trajectories: opening/dropping them, the MD tab, console `traj` (md.js)
  installCoordinatesCommand(app); // console `coords [xyz|zmatrix|table]`: the Coordinates tab (zmatrix.js)
  installKeyboardNav(app); // the 3D view from the keyboard, spoken atoms and selection (keyboard-nav.js)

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

  api.onOpenFile((p) => openPaths(app, [{ path: p }]));   // drop-router.js: folders join the Files sidebar
  installShortcutKeys();   // F1: Keyboard Shortcuts (shortcuts.js)
  api.onSmokeTest((opts) => smokeTest(app, opts));
  // Start-up order: the whole window chrome above is built without waiting for the engine; the main process shows the
  // window once a frame of it is painted (no half-built or empty window). The engine (fragments, info), the documents
  // and the Files listings fill in afterwards, into placeholders of their final size.
  await afterPaint();
  api.shellReady?.();
  const info = await api.appInfo();
  const t0 = info.createdAt || performance.timeOrigin;
  const at = () => Math.round(performance.timeOrigin + performance.now() - t0);
  const shellAt = at();
  const scriptAt = Math.round(scriptStart - t0);
  await app.connectEngine();
  const engineAt = at();
  // window-restore.js: the last run's documents reopen (or are offered back after a crash); otherwise a blank one.
  if (!info.smoke && !(await restoreAtStart(app))) await app.newDocument();
  if (info.smoke) api.smokeLog(`startup: page script ${scriptAt} ms, chrome on screen ${shellAt} ms after the window was created, engine ready ${engineAt} ms, first document ${at()} ms`);
  api.ready();
  // After the restore question (as on macOS): offer to report the last run's crash on GitHub (main/crash-report.js).
  api.crashCheck?.().then((r) => { if (r?.disableOffer) { app.settings.offerCrashReports = false; app.saveSettingsSoon?.(); } }, () => {});
}

async function smokeTest(app, { files, tab, orbital, ui, view, console: consoleLine, exportSpec, dialog, zmatrix, build, measure, lookup, layer, drawing, agent, focus, clipboard, filesSpec, sketch, smiles, collection, energy, charges, cell, restore, shortcuts, keys, drop, md, surface, progress, settings, saveDialog, sequence, assembly, ligand }) {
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
    if (tab) {
      const t0 = performance.now();
      app.emit('results-tab', tab);
      if (tab.startsWith('orbitals')) { // how long the Orbitals tab takes to show its list (virtualised rows, results.js)
        const rowSel = '.orb-list tbody tr:not(.vpad)';
        for (let i = 0; i < 1000 && !document.querySelector(rowSel); i++) await wait(5);
        await new Promise((r) => requestAnimationFrame(() => r()));
        log(`orbitals tab: list shown in ${Math.round(performance.now() - t0)} ms (${document.querySelectorAll(rowSel).length} rows in the DOM, ${app.active?.summary.orbitalCount} orbitals)`);
      }
    }
    if (view) {
      // "displayPopover": true also opens the ⋯ Display popover for the screenshot (look-panel.js).
      const { displayPopover, ...v } = JSON.parse(view);
      app.viewport.setOptions(v);
      if (displayPopover) setTimeout(() => app.openDisplayPopover?.(document.querySelector('.display-pill .pill-btn[title="Every display setting"]')), 300);
    }
    if (consoleLine) {
      app.settings.panels.console = true; app.emit('panels');
      for (const line of consoleLine.split(';;')) await app.consoleRun(line);
    }
    await wait(orbital ? 4000 : 1500);
    if (dialog) { const r = dialog.startsWith('com:') ? await smokeComConvert(app, dialog.slice(4), log) : dialog.startsWith('checkpoint:') ? await smokeCheckpoint(app, dialog, log) : dialog.startsWith('cluster:') ? await smokeClusters(app, dialog, log, openCalcSetup) : await smokeCalcDialog(app, dialog, log); ok = ok && r.ok; message += `dialog ${dialog.split(':')[0]} ${r.ok ? 'ok' : 'FAILED'}; `; }
    if (zmatrix) { const r = await smokeZMatrix(app, zmatrix, log); ok = ok && r.ok; message += `zmatrix ${r.ok ? 'ok' : 'FAILED'}; `; await wait(400); }
    if (build) { const r = await smokeBuild(app, build, log); ok = ok && r.ok; message += `build ${r.ok ? 'ok' : 'FAILED'}; `; await wait(600); }
    if (measure?.startsWith('gauge')) { const r = await smokeGauge(app, measure, log, smokeMeasure); ok = ok && r.ok; message += `gauge ${r.ok ? 'ok' : 'FAILED'}; `; await wait(500); measure = null; } // gauge-slider.js
    if (measure?.startsWith('colour')) { const r = await smokeColors(app, measure, log); ok = ok && r.ok; message += `colour ${r.ok ? 'ok' : 'FAILED'}; `; await wait(500); measure = null; } // atom-colors.js
    if (measure?.startsWith('modify')) { const r = await smokeModify(app, measure, log); ok = ok && r.ok; message += `modify ${r.ok ? 'ok' : 'FAILED'}; `; await wait(500); }
    else if (measure) { const r = smokeMeasure(app, measure, log); ok = ok && r.ok; message += `measure ${r.ok ? 'ok' : 'FAILED'}; `; await wait(500); }
    if (assembly) { const r = await smokeAssembly(app, assembly, log); ok = ok && r.ok; message += `assembly ${r.ok ? 'ok' : 'FAILED'}; `; } // assembly.js
    if (sequence) { const r = await smokeSequence(app, sequence, log); ok = ok && r.ok; message += `sequence ${r.ok ? 'ok' : 'FAILED'}; `; await wait(400); } // sequence-viewer.js
    if (ligand) { const r = await smokeLigand(app, ligand, log); ok = ok && r.ok; message += `ligand ${r.ok ? 'ok' : 'FAILED'}; `; await wait(400); } // ligand-diagram.js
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
    if (charges) { const r = await smokeCharges(app, charges, log); ok = ok && r.ok; message += `charges ${r.ok ? 'ok' : 'FAILED'}; `; await wait(600); } // charges.js
    if (cell) { const r = await smokeCell(app, cell, log); ok = ok && r.ok; message += `cell ${r.ok ? 'ok' : 'FAILED'}; `; await wait(800); } // unit-cell.js
    if (md) { const r = await smokeMD(app, md, log); ok = ok && r.ok; message += `md ${r.ok ? 'ok' : 'FAILED'}; `; await wait(600); } // md.js
    if (surface) { const r = await smokeSurface(app, surface, log); ok = ok && r.ok; message += `surface ${r.ok ? 'ok' : 'FAILED'}; `; await wait(800); } // surfaces.js
    if (restore) { const r = await smokeRestore(app, restore, log); ok = ok && r.ok; message += `restore ${r.ok ? 'ok' : 'FAILED'}; `; await wait(800); } // window-restore.js
    if (drop) { const r = await smokeDrop(app, drop, log); ok = ok && r.ok; message += `drop ${r.ok ? 'ok' : 'FAILED'}; `; await wait(800); } // drop-router.js
    if (shortcuts) { const r = smokeShortcuts(app, shortcuts, log); ok = ok && r.ok; message += `shortcuts ${r.ok ? 'ok' : 'FAILED'}; `; await wait(300); } // shortcuts.js
    if (keys) { const r = await smokeKeys(app, keys, log, api.smokeKey); ok = ok && r.ok; message += `keys ${r.ok ? 'ok' : 'FAILED'}; `; await wait(300); } // keyboard-nav.js
    if (sketch) { const r = await smokeSketch(app, sketch, log); ok = ok && r.ok; message += `sketch ${r.ok ? 'ok' : 'FAILED'}; `; await wait(500); } // sketch-editor.js
    if (progress) { const r = await smokeProgress(app, progress, log); ok = ok && r.ok; message += `progress ${r.outcome} ${r.ok ? 'ok' : 'FAILED'}; `; } // activity.js (status-bar progress + Cancel)
    if (settings) { const r = await smokeSettings(app, settings, log); ok = ok && r.ok; message += `settings ${r.ok ? 'ok' : 'FAILED'}; `; await wait(400); } // settings-dialog.js
    if (saveDialog) { const r = await smokeSaveDialog(app, saveDialog, log); ok = ok && r.ok; message += `save dialog ${r.ok ? 'ok' : 'FAILED'}; `; await wait(500); } // save-dialog.js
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
