// Settings dialog (Edit ▸ Settings…, Ctrl+,; macOS Shell/PreferencesView.swift): a sidebar of sections with grouped
// rows, searchable. Viewer (scene defaults, Large structures ▸ Fast sphere drawing) and Results (orbital, density,
// molecular surface and MD defaults: result-defaults.js); the other sections open their own dialogs.
import { clusterSettingsPage } from './clusters.js';
import { h, clear, modal, select, liveInput } from './dom.js';
import { api } from './api.js';
import {
  resultDefaults, setResultDefault, resetResultDefaults, RESULT_FACTORY,
  MD_SPEEDS, MD_BUDGETS, SURFACE_KINDS, SURFACE_COLOURINGS, SURFACE_MODES, GRID_QUALITIES, ORBITAL_MODES,
} from './result-defaults.js';
import { openProgramPaths, openXTBSettings } from './dialogs.js';
import { openAgentSettings } from './agent.js';
import { isDefaultLook } from './look-settings.js';
import { resetLook } from './look-panel.js';
import { sidebarTint, setSidebarTint, SIDEBAR_TINT_DEFAULT } from './sidebar-tint.js';
import { autoOptSettingsPage } from './auto-optimise.js';
import { sliderValueField } from './slider-value.js';
import { setLookMode, GLASS_OPACITY, ENCLOSED, GLASS_ENCLOSED } from './orbital-look.js';

const SECTIONS = [
  { id: 'appearance', title: 'Appearance', keywords: ['interface', 'theme', 'dark', 'light', 'system', 'sidebar', 'colour', 'color', 'tint', 'window', 'blind', 'deficiency', 'palette', 'contrast', 'accessibility'] },
  { id: 'viewer', title: 'Viewer', keywords: ['style', 'ball', 'stick', 'material', 'ambient', 'occlusion', 'axes', 'default', 'sphere', 'impostor', 'fast', 'large', 'gpu', 'shadow', 'outline', 'fog', 'depth', 'cueing', 'look', 'reset'] },
  { id: 'results', title: 'Results', keywords: ['orbital', 'isovalue', 'density', 'spin', 'esp', 'electrostatic', 'excited', 'nto', 'surface', 'probe', 'hydrophobicity', 'trajectory', 'md', 'playback', 'quality', 'grid', 'memory', 'frames', 'default'] },
  { id: 'general', title: 'General', keywords: ['start', 'startup', 'launch', 'reopen', 'restore', 'documents', 'empty', 'session', 'save', 'dialog', 'file', 'windows', 'export', 'crash', 'report', 'github', 'problem', 'bug', 'issue'] },
  { id: 'calculations', title: 'Calculations', keywords: ['folder', 'calcs', 'jobs', 'run', 'directory', 'orca', 'gaussian'] },
  { id: 'autoopt', title: 'Auto-Optimise', keywords: ['auto', 'optimise', 'optimize', 'relax', 'surff', 'uff', 'orca', 'force field', 'cycles', 'convergence'] },
  { id: 'clusters', title: 'Clusters', keywords: ['cluster', 'ssh', 'slurm', 'pbs', 'torque', 'queue', 'hpc', 'remote', 'server', 'host', 'partition', 'job', 'script'] },
  { id: 'xtb', title: 'xtb', keywords: ['xtb', 'gfn', 'solvent', 'optimize'], open: (app) => openXTBSettings(app) },
  { id: 'programs', title: 'Programs', keywords: ['path', 'executable', 'gaussian', 'orca', 'qchem', 'formchk', 'xtb'], open: (app) => openProgramPaths(app) },
  { id: 'agents', title: 'AI Agents', keywords: ['ai', 'agent', 'mcp', 'claude', 'gemini', 'codex', 'cursor'], open: (app) => openAgentSettings(app) },
];

/** Fast sphere drawing (macOS ViewKeys.atomImpostors, on by default). */
export const fastSpheres = (app) => app.settings.fastSpheres !== false;

export function openSettings(app, section = 'viewer') {
  let current = SECTIONS.some((s) => s.id === section) ? section : 'viewer';
  const nav = h('div.settings-nav');
  const search = h('input.settings-search', { type: 'search', placeholder: 'Search', oninput: () => renderNav() });
  const pane = h('div.settings-pane');
  const renderNav = () => {
    const q = search.value.trim().toLowerCase();
    clear(nav);
    for (const s of SECTIONS) {
      if (q && !s.title.toLowerCase().includes(q) && !s.keywords.some((k) => k.includes(q) || q.includes(k))) continue;
      nav.append(h('button.settings-nav-item' + (s.id === current ? '.on' : ''), {
        // macOS: anything that needs xtb says so on hover while it is missing (the page still opens: it offers to install it).
        title: s.id === 'xtb' && !app.engineInfo?.programs?.xtb ? 'xtb not installed' : null,
        onclick: () => {
          if (s.open) { dlg.close(); s.open(app); return; }
          current = s.id; renderNav(); renderPane();
        },
      }, s.title, s.open ? h('span.settings-ext', {}, '…') : null));
    }
  };
  const renderPane = () => {
    clear(pane);
    pane.append(...(current === 'results' ? resultsPage(app, renderPane) : current === 'general' ? generalPage(app) : current === 'appearance' ? appearancePage(app)
      : current === 'clusters' ? clusterSettingsPage(app, { group, caption }, () => { if (current === 'clusters') renderPane(); })
      : current === 'calculations' || current === 'autoopt' ? autoOptSettingsPage(app, current, { group, row, caption, check, select, h }) : viewerPage(app)));
    pane.scrollTop = 0;
  };
  const body = h('div.settings-dlg', {}, h('div.settings-side', {}, search, nav), pane);
  const dlg = modal('Settings', body, { width: 760, cls: 'settings-modal', footer: [h('button.btn.primary', { onclick: () => dlg.close() }, 'Done')] });
  renderNav(); renderPane();
  return { ...dlg, show: (id) => { current = id; renderNav(); renderPane(); } };
}

// ---------- building blocks ----------
const group = (title, ...rows) => h('section.settings-group', {}, title ? h('h3', {}, title) : null, h('div.settings-rows', {}, ...rows.filter(Boolean)));
const row = (label, ...control) => h('div.settings-row', {}, h('label', {}, label), h('div.settings-ctl', {}, ...control));
const caption = (text) => h('div.settings-caption', {}, text);
const check = (label, value, onChange) => {
  const box = h('input', { type: 'checkbox', checked: !!value, onchange: () => onChange(box.checked) });
  return h('div.settings-row', {}, h('label.check', {}, box, label));
};
const fmtIso = (v) => (v < 0.01 ? v.toFixed(4) : v.toFixed(3));

/** A log-scaled isovalue slider with its value, which can be typed (macOS IsoRow). */
function isoRow(title, value, lo, hi, onChange) {
  const toPos = (v) => Math.log(Math.max(v, lo) / lo) / Math.log(hi / lo);
  const fromPos = (p) => lo * Math.pow(hi / lo, p);
  const slider = h('input', { type: 'range', min: 0, max: 1, step: 0.001, value: toPos(value) });
  const out = sliderValueField({ value, min: lo * 0.1, max: hi * 5, digits: (v) => (v < 0.01 ? 4 : 3), label: title, width: 60,
    commit: (v) => { slider.value = toPos(v); onChange(v); } });
  slider.addEventListener('input', () => out.show(Number(fmtIso(fromPos(Number(slider.value))))));
  slider.addEventListener('change', () => onChange(Number(fmtIso(fromPos(Number(slider.value))))));
  return row(title, slider, out);
}

// ---------- Appearance (was the inspector's Scene section): interface theme, sidebar colour ----------
function appearancePage(app) {
  const ui = select([['system', 'Same as Windows'], ['light', 'Light'], ['dark', 'Dark']].map(([value, label]) => ({ value, label })), app.settings.uiTheme || 'system',
    (v) => { app.settings.uiTheme = v; app.applyUITheme(); app.saveSettingsSoon(); });
  const well = liveInput(h('input', { type: 'color', title: 'Tints the library and inspector sidebars, strongest at the top' }), (v) => { setSidebarTint(app, v); sync(); });
  const none = h('button.btn', { title: 'Plain sidebars without a colour wash', onclick: () => { setSidebarTint(app, 'none'); sync(); } }, 'None');
  const reset = h('button.btn', { title: `Back to the default slate blue (${SIDEBAR_TINT_DEFAULT})`, onclick: () => { setSidebarTint(app, SIDEBAR_TINT_DEFAULT); sync(); } }, 'Reset');
  const sync = () => {
    const t = sidebarTint(app);
    if (document.activeElement !== well) well.value = t === 'none' ? SIDEBAR_TINT_DEFAULT.toLowerCase() : t.toLowerCase();
    none.disabled = t === 'none'; reset.disabled = t === SIDEBAR_TINT_DEFAULT;
  };
  sync();
  const tintRow = row('Sidebar colour', well, none, reset);
  tintRow.classList.add('sidebar-tint-row');
  return [
    group('Colour vision',
      check('Colour-blind-safe colours', app.viewport.options.colourSafe, (v) => app.viewport.setOptions({ colourSafe: v })),
      caption('Protein and nucleic acid chains, rainbows, B-factors, charts and pass/fail marks in colours that stay apart with colour-vision deficiency. Element colours don’t change.')),
    group('Interface',
      row('Theme', ui),
      tintRow,
      caption('The scene colours of the 3D view (Auto, Light, Dark, Black, White) and its background are in ⋯ Display at the top left of the view.')),
  ];
}

// ---------- General (macOS GeneralPrefs ▸ Crashes, 7432581) ----------
function generalPage(app) {
  // window-restore.js: app.settings.startWith 'empty' (default) or 'reopen'.
  const start = select([['empty', 'Empty document'], ['reopen', 'Reopen last documents']].map(([value, label]) => ({ value, label })),
    app.settings.startWith === 'reopen' ? 'reopen' : 'empty', (v) => { app.settings.startWith = v; app.saveSettingsSoon?.(); });
  return [
    group('Start',
      row('At start', start),
      caption('VibeView normally starts with an empty document. “Reopen last documents” brings back the documents that were open when it quit, with their view and unsaved changes. After a crash VibeView always offers to restore them.')),
    group('Calculations',
      check('Notify me when a calculation ends', app.settings.jobNotifications !== false, (v) => { app.settings.jobNotifications = v; app.saveSettingsSoon?.(); }),
      caption('A Windows notification for calculations longer than 10 seconds, only while another window is in front.')),
    group('Files',
      check('Use Windows file dialogs for saving', app.settings.nativeSaveDialogs === true, (v) => { app.settings.nativeSaveDialogs = v; app.saveSettingsSoon?.(); }),
      caption('Save As, Save Session and every export normally use VibeView’s own Save dialog. Turn this on to use the standard Windows Save dialog instead. Opening files always uses the Windows dialog.')),
    explorerGroup(),
    // macOS 45c7706 (Settings ▸ General ▸ Updates); main/update-check.js reads settings.json `checkForUpdates`.
    group('Updates',
      check('Check for updates automatically', app.settings.checkForUpdates !== false, (v) => { app.settings.checkForUpdates = v; app.saveSettingsSoon?.(); }),
      caption('Once a day at launch VibeView asks GitHub whether a newer Windows release is out (nothing about you or your PC is sent). It can then download the installer, compare it with the checksum of the release and start it; you are asked before each step, and nothing is installed by itself. The installer is not signed with a certificate. The portable version only opens the release page. Help ▸ Check for Updates… checks now.')),
    group('Confidential',
      check('Never go online', app.settings.neverOnline === true, (v) => { app.settings.neverOnline = v; api.saveSettings(app.settings); }),
      caption('For unpublished structures: VibeView then refuses name lookups, Identify, the update check, the xtb download and every connection to a cluster, whoever asks. Links you click still open in your browser.')),
    group('Crashes',
      check('Offer to report crashes on GitHub', app.settings.offerCrashReports !== false, (v) => { app.settings.offerCrashReports = v; app.saveSettingsSoon?.(); }),
      caption('After VibeView quits unexpectedly (or its engine or window process crashes), the next start offers to open a GitHub issue with the version, Windows and a short log excerpt filled in, your user name and folders hidden. Nothing is sent until you submit it. Help ▸ Report a Problem… works any time.'),
      h('div.settings-row', {}, h('button.btn', { onclick: () => window.vibeview?.reportProblem?.() }, 'Report a Problem…'))),
  ];
}

/** Thumbnails and previews in File Explorer (shell-extension/): shown only where the installer has registered them. */
function explorerGroup() {
  const box = group('File Explorer');
  box.hidden = true;
  Promise.resolve(window.vibeview?.explorerPictures?.()).then((on) => {
    if (typeof on !== 'boolean') return;
    box.lastElementChild.append(
      check('Show molecules in File Explorer', on, (v) => { window.vibeview.explorerPictures(v).catch((e) => console.error('explorerPictures:', e)); }),
      caption('Pictures of molecule files in folders, and the molecule in the preview pane (Alt+P). Turned off, files that already have a picture keep it until Windows clears its thumbnails.'));
    box.hidden = false;
  }).catch(() => { /* no such setting here */ });
  return box;
}

// ---------- Viewer ----------
function viewerPage(app) {
  const vp = app.viewport;
  const o = vp.options;
  const set = (patch) => vp.setOptions(patch); // the viewport saves app.settings.view
  const lookChecks = [['Depth cueing', 'depthCueing'], ['Shadows', 'shadows'], ['Outline', 'outline']].map(([label, key]) => {
    const r = check(label, o[key], (v) => { set({ [key]: v }); resetBtn.disabled = isDefaultLook(vp.options); });
    r.querySelector('input').dataset.key = key;
    return r;
  });
  const resetBtn = h('button.btn', {
    title: 'Sizes, effect strengths, shadows, outline and depth blur back to their defaults', disabled: isDefaultLook(o),
    onclick: () => {
      resetLook(app); resetBtn.disabled = true;
      for (const r of lookChecks) { const i = r.querySelector('input'); i.checked = !!vp.options[i.dataset.key]; }
    },
  }, 'Reset Look');
  return [
    group('Defaults',
      row('Style', select([['ballAndStick', 'Ball and stick'], ['tube', 'Tube'], ['wireframe', 'Wireframe'], ['spaceFilling', 'Space filling']].map(([value, label]) => ({ value, label })), o.style, (v) => set({ style: v }))),
      row('Material', select([['glossy', 'Glossy'], ['satin', 'Satin'], ['matte', 'Matte'], ['ceramic', 'Ceramic'], ['metallic', 'Metallic']].map(([value, label]) => ({ value, label })), o.material, (v) => set({ material: v }))),
      check('Ambient occlusion', o.ambientOcclusion, (v) => set({ ambientOcclusion: v })),
      check('Show axes', o.showAxes, (v) => set({ showAxes: v })),
      // macOS 930de47: Shadows, Outline and Reset Look edit the stored look itself (here: the live view options).
      ...lookChecks,
      caption('Changing the style, material or effects in a window also updates these defaults. Sizes and effect strengths are set in ⋯ Display (top left of the view).'),
      h('div.settings-row', {}, resetBtn)),
    group('Large structures',
      check('Fast sphere drawing', fastSpheres(app), (v) => {
        app.settings.fastSpheres = v; app.saveSettingsSoon();
        app.emit('fast-spheres', v); // viewport: GPU sphere impostors on or off (applies to open documents too)
      }),
      caption('Above 1,200 atoms, atoms are drawn by the GPU as exact spheres: round at any zoom and much lighter than meshed spheres. Where atoms overlap closely (space filling, zoomed right in) the seams can look slightly faceted; turn this off to use meshed spheres instead. Applies to open documents too.')),
  ];
}

// ---------- Results ----------
function resultsPage(app, rerender) {
  const rd = resultDefaults(app);
  const look = app.settings.orbitalLook;
  const lookChanged = () => { app.saveSettingsSoon(); app.emit('orbital-look', look); app.emit('result-defaults', resultDefaults(app)); };
  const colours = (title, scheme) => row(`${title} colours`,
    liveInput(h('input', { type: 'color', value: look[scheme].positive, title: 'Positive lobe' }), (v) => { look[scheme].positive = v; lookChanged(); }),
    liveInput(h('input', { type: 'color', value: look[scheme].negative, title: 'Negative lobe' }), (v) => { look[scheme].negative = v; lookChanged(); }));
  // Glass look: one hue per kind of orbital, shown as a pale + lobe and a dark − lobe (orbital-look.js).
  const glassHue = (title, key) => liveInput(h('input', { type: 'color', value: look[key], title: `${title} orbitals in the glass look: the + lobe is a pale tint of this colour, the − lobe a dark shade` }), (v) => { look[key] = v; lookChanged(); });
  const setGlass = (v) => { look.glassOpacity = v; lookChanged(); };
  const glassOpacity = liveInput(h('input', { type: 'range', min: GLASS_OPACITY[0], max: GLASS_OPACITY[1], step: 0.01, value: look.glassOpacity }), (v) => setGlass(Number(v)), { preview: (v) => glassOut.show(Number(v)) });
  const glassOut = sliderValueField({ value: look.glassOpacity, min: GLASS_OPACITY[0], max: GLASS_OPACITY[1], digits: 0, scale: 100, suffix: '%', label: 'Glass opacity', width: 52,
    commit: (v) => { glassOpacity.value = v; setGlass(v); } });
  const setShare = (v) => { look.enclosed = v; lookChanged(); };
  const share = h('input', { type: 'range', min: ENCLOSED[0], max: ENCLOSED[1], step: 0.01, value: look.enclosed || GLASS_ENCLOSED,
    oninput: () => shareOut.show(Number(share.value)), onchange: () => setShare(Number(share.value)) });
  const shareOut = sliderValueField({ value: look.enclosed || GLASS_ENCLOSED, min: ENCLOSED[0], max: ENCLOSED[1], digits: 0, scale: 100, suffix: '%', label: 'Density enclosed', width: 52,
    commit: (v) => { share.value = v; setShare(v); } });
  const opts = (pairs) => pairs.map(([value, label]) => ({ value, label }));
  const s = rd.surface;
  const probe = h('input', { type: 'range', min: 0.5, max: 3, step: 0.1, value: s.probe,
    oninput: () => probeOut.show(Number(probe.value)),
    onchange: () => setResultDefault(app, 'surface', { probe: Number(probe.value) }) });
  const probeOut = sliderValueField({ value: s.probe, min: 0.5, max: 3, digits: 1, suffix: 'Å', label: 'Probe radius', width: 56,
    commit: (v) => { probe.value = v; setResultDefault(app, 'surface', { probe: v }); } });
  const surfOpacity = h('input', { type: 'range', min: 0.15, max: 0.9, step: 0.01, value: s.opacity,
    oninput: () => opacityOut.show(Number(surfOpacity.value)),
    onchange: () => setResultDefault(app, 'surface', { opacity: Number(surfOpacity.value) }) });
  const opacityOut = sliderValueField({ value: s.opacity, min: 0.15, max: 0.9, digits: 0, scale: 100, suffix: '%', label: 'Surface opacity', width: 52,
    commit: (v) => { surfOpacity.value = v; setResultDefault(app, 'surface', { opacity: v }); } });
  return [
    group('Orbitals',
      row('Size by', select([{ value: 'iso', label: 'Isovalue' }, { value: 'share', label: '% of the density' }], look.enclosed ? 'share' : 'iso',
        (v) => { look.enclosed = v === 'share' ? GLASS_ENCLOSED : null; lookChanged(); rerender(); })),
      look.enclosed ? row('Density enclosed', share, shareOut)
        : isoRow('Isovalue', rd.orbitalIsovalue, 0.005, 0.1, (v) => { setResultDefault(app, 'orbitalIsovalue', v); lookChanged(); }),
      row('Look', select(opts(ORBITAL_MODES), look.mode, (v) => { setLookMode(look, v); lookChanged(); rerender(); })),
      row('Grid quality', select(GRID_QUALITIES.map(([value, label, sp]) => ({ value, label: `${label} · ${sp.toFixed(2)} Å` })), look.quality, (v) => { look.quality = v; lookChanged(); })),
      colours('Occupied', 'occupied'),
      colours('Virtual', 'virtual'),
      row('Glass hues', glassHue('Occupied', 'glassOccupied'), glassHue('Virtual', 'glassVirtual')),
      row('Glass opacity', glassOpacity, glassOut),
      caption('Used by new documents; the look and quality controls on the Orbitals tab change these too. Finer grids give smoother surfaces but take longer.')),
    group('Densities',
      isoRow('Electron density', rd.totalIso, 0.0005, 0.1, (v) => setResultDefault(app, 'totalIso', v)),
      isoRow('Spin density', rd.spinIso, 0.0002, 0.05, (v) => setResultDefault(app, 'spinIso', v)),
      isoRow('ESP-mapped density', rd.espIso, 0.0002, 0.05, (v) => setResultDefault(app, 'espIso', v)),
      isoRow('Difference, hole and electron', rd.excitedIso, 0.0002, 0.05, (v) => setResultDefault(app, 'excitedIso', v)),
      isoRow('Natural transition orbitals', rd.ntoIso, 0.005, 0.1, (v) => setResultDefault(app, 'ntoIso', v)),
      caption('The isovalue a density starts at when it is first shown (a.u.).')),
    group('Molecular surface',
      row('Type', select(opts(SURFACE_KINDS), s.kind, (v) => setResultDefault(app, 'surface', { kind: v }))),
      row('Colour', select(opts(SURFACE_COLOURINGS), s.colouring, (v) => setResultDefault(app, 'surface', { colouring: v }))),
      row('Look', select(opts(SURFACE_MODES), s.mode, (v) => { setResultDefault(app, 'surface', { mode: v }); rerender(); })),
      s.mode === 'transparent' ? row('Opacity', surfOpacity, opacityOut) : null,
      row('Probe radius', probe, probeOut),
      caption('How a surface first appears. 1.4 Å is a water molecule; the probe only matters for the solvent excluded and accessible types. Electrostatic colouring falls back to element colours when the file has no charges.')),
    group('MD trajectories',
      check('Keep molecules whole', rd.mdWhole, (v) => setResultDefault(app, 'mdWhole', v)),
      check('Remove drift (superpose on the first frame)', rd.mdAlign, (v) => setResultDefault(app, 'mdAlign', v)),
      // The MD tab's slider and `traj speed` set any speed from 1 to 240: it joins the list then.
      row('Playback speed', select([...new Set([...MD_SPEEDS, rd.mdSpeed])].sort((a, b) => a - b).map((v) => ({ value: v, label: `${v} frames/s` })), rd.mdSpeed, (v) => setResultDefault(app, 'mdSpeed', Number(v)))),
      check('Sync playback to the display (V-Sync)', rd.mdVSync, (v) => setResultDefault(app, 'mdVSync', v)),
      row('Memory for frames', select(MD_BUDGETS.map(([value, label]) => ({ value, label })), rd.mdBudgetMB, (v) => setResultDefault(app, 'mdBudgetMB', Number(v)))),
      caption('A trajectory bigger than this keeps every 2nd, 3rd… frame. The frames kept are exact, nothing is compressed; you lose time resolution, not accuracy. Each frame takes 12 bytes per atom: 1,000 frames of 50,000 atoms is 600 MB. With no limit, a huge file can use all your memory.')),
    h('div.settings-foot', {}, h('button.btn', {
      title: `Isovalues ${RESULT_FACTORY.totalIso} / ${RESULT_FACTORY.spinIso} / ${RESULT_FACTORY.espIso} / ${RESULT_FACTORY.excitedIso} / ${RESULT_FACTORY.ntoIso}, surface and MD defaults, orbital look`,
      onclick: () => { resetResultDefaults(app); app.emit('orbital-look', app.settings.orbitalLook); rerender(); app.status('Result defaults restored'); },
    }, 'Restore Defaults')),
  ];
}

/** Smoke hook: "settings[:appearance|viewer|results[:bottom]]" opens the dialog on that section for the screenshot. */
export async function smokeSettings(app, spec, log) {
  const id = String(spec).split(':')[1] || 'results';
  const dlg = openSettings(app, id);
  if (String(spec).split(':')[2] === 'bottom') { const p = document.querySelector('.settings-pane'); if (p) p.scrollTop = p.scrollHeight; }
  const ok = !!document.querySelector('.settings-dlg') && document.querySelectorAll('.settings-group').length > 0;
  log?.(`settings ${id}: ${document.querySelectorAll('.settings-group').length} groups, defaults ${JSON.stringify(resultDefaults(app))}`);
  return { ok, dlg };
}
