'use strict';
const { Menu, shell } = require('electron');
const path = require('path');

/** Application menu. Items send command ids to the renderer, which owns all app state. */
function buildMenu({ send, recent, openPath, clearRecent, logDir, dev, quit, reportProblem, checkUpdates }) {
  const c = (label, cmd, accelerator, extra = {}) => ({ label, accelerator, click: () => send(cmd), ...extra });
  const recentItems = recent.length
    ? [...recent.map((p, i) => ({ label: `${i < 9 ? '&' + (i + 1) + ' ' : ''}${path.basename(p).replace(/&/g, '&&')}`, sublabel: p, toolTip: p, click: () => openPath(p) })),
      { type: 'separator' }, { label: 'Clear Recent', click: clearRecent }]
    : [{ label: 'No recent files', enabled: false }];

  const template = [
    {
      label: '&File',
      submenu: [
        c('&New', 'file.new', 'Ctrl+N'),
        c('&Open…', 'file.open', 'Ctrl+O'),
        { label: 'Open &Recent', submenu: recentItems },
        c('Open &Collection…', 'file.openCollection'),
        c('Add &Layer…', 'file.addLayer', 'Ctrl+Alt+O'),
        c('Load &MD Trajectory…', 'file.loadTrajectory'),
        { type: 'separator' },
        c('&Save', 'file.save', 'Ctrl+S'),
        c('Save &As…', 'file.saveAs', 'Ctrl+Shift+S'),
        c('Save Session…', 'file.saveSession'),
        { type: 'separator' },
        c('&Export…', 'file.export', 'Ctrl+Shift+E'),
        c('Export &Image…', 'file.exportImage', 'Ctrl+E'),
        c('Export &Animation (GIF)…', 'file.exportAnimation'),
        c('Export S&upporting Information…', 'file.supportingInfo'),
        c('Con&vert Gaussian .com to .gjf…', 'file.convertCom'),
        { type: 'separator' },
        c('&Close Document', 'file.close', 'Ctrl+W'),
        { label: 'E&xit', accelerator: 'Alt+F4', click: () => quit() },
      ],
    },
    {
      label: '&Edit',
      submenu: [
        c('&Undo', 'edit.undo', 'Ctrl+Z'),
        c('&Redo', 'edit.redo', 'Ctrl+Y'),
        { type: 'separator' },
        // Text fields get the usual cut/copy/paste; elsewhere these copy and paste structure fragments (clipboard.js).
        c('Cu&t', 'edit.cut', 'Ctrl+X'), c('&Copy', 'edit.copy', 'Ctrl+C'), c('&Paste', 'edit.paste', 'Ctrl+V'),
        c('Paste Replacing &Atom', 'edit.pasteReplace', 'Ctrl+Shift+V'),
        // The selection, or the whole structure, as text for other programs (renderer clipboard.js copyAs).
        { label: 'Copy A&s', submenu: [c('&XYZ', 'edit.copyAs.xyz'), c('&MDL Molfile', 'edit.copyAs.mol'), c('&SMILES', 'edit.copyAs.smiles')] },
        c('Copy Ima&ge', 'edit.copyImage', 'Ctrl+Shift+P'),
        c('&Delete Selection', 'edit.delete'),
        { type: 'separator' },
        c('Select &All', 'edit.selectAll', 'Ctrl+A'),
        c('Select &None', 'edit.selectNone', 'Ctrl+Shift+A'),
        c('&Invert Selection', 'edit.selectInvert', 'Ctrl+I'),
        { type: 'separator' },
        c('Add &Hydrogens', 'build.addHydrogens', 'Ctrl+Shift+H'),
        c('&Clean Up Geometry', 'build.cleanUp', 'Ctrl+Shift+K'),
        c('S&ymmetrize', 'build.symmetrize'),
        c('Set Charge and &Multiplicity…', 'build.charge'),
        { type: 'separator' },
        c('Se&ttings…', 'settings.open', 'Ctrl+,'),
        { label: 'A&ppearance…', click: () => send('settings.open', 'appearance') },
        c('AI A&gents…', 'settings.agents'),
      ],
    },
    {
      label: '&View',
      submenu: [
        // Kept short enough for the menu to fit under the title bar of a small screen.
        { label: 'S&tyle', submenu: [
          c('&Ball and Stick', 'view.style.ballAndStick', 'Alt+1'),
          c('&Tube', 'view.style.tube', 'Alt+2'),
          c('&Wireframe', 'view.style.wireframe', 'Alt+3'),
          c('&Space Filling', 'view.style.spaceFilling', 'Alt+4'),
        ] },
        c('&Display Settings…', 'view.display'),   // the ⋯ Display popover over the 3D view (look-panel.js)
        { type: 'separator' },
        c('&Fit to Window', 'view.fit', 'Ctrl+0'),
        { label: 'Standard &Views', submenu: [
          c('Along +X', 'view.axis.x'), c('Along +Y', 'view.axis.y'), c('Along +Z', 'view.axis.z'),
          c('Along −X', 'view.axis.-x'), c('Along −Y', 'view.axis.-y'), c('Along −Z', 'view.axis.-z'),
        ] },
        c('&Orthographic Projection', 'view.ortho', 'Ctrl+Shift+O'),
        c('Colour-Blind-Safe Colours (on or off)', 'view.colourSafe'),
        // Atomic charges from the output (renderer charges.js); a scheme the file lacks says so.
        { label: 'C&harges', submenu: [
          c('&Colour by Charge', 'charges.colour'),
          c('Charge &Labels', 'charges.labels'),
          c('&Next Scheme', 'charges.next'),
          { type: 'separator' },
          ...['Mulliken', 'Löwdin', 'Hirshfeld', 'CM5', 'NBO', 'APT', 'ChelpG', 'MK', 'ESP', 'xtb'].map((s) => c(s, 'charges.scheme.' + s)),
          { type: 'separator' },
          c('Compare &Schemes…', 'charges.compare'),
        ] },
        // Crystals: CIF, POSCAR, extended XYZ (renderer unit-cell.js); without a cell the renderer says so.
        { label: '&Periodic Cell', submenu: [
          c('Show &Unit Cell (on or off)', 'cell.toggle'),
          { type: 'separator' },
          c('Supercell &2×2×2', 'cell.supercell.2x2x2'),
          c('Supercell &3×3×3', 'cell.supercell.3x3x3'),
          c('Supercell 2×2×&1', 'cell.supercell.2x2x1'),
          { type: 'separator' },
          c('&Wrap Atoms into Cell', 'cell.wrap'),
          { type: 'separator' },
          c('Thermal &Ellipsoids (on or off)', 'cell.ellipsoids'),
        ] },
        // Molecular surfaces (renderer surfaces.js); colour and look are in Inspector ▸ Surface.
        { label: 'Molecular Sur&face', submenu: [
          c('Solvent &Excluded', 'surface.ses'),
          c('Solvent &Accessible', 'surface.sas'),
          c('&Van der Waals', 'surface.vdw'),
          { type: 'separator' },
          c('&Hide Surface', 'surface.off'),
        ] },
        { type: 'separator' },
        c('&Library (Left Sidebar)', 'panel.library', 'Ctrl+Alt+L'),
        c('&Inspector (Right Sidebar)', 'panel.inspector', 'Ctrl+Alt+I'),
        c('&Results', 'panel.results', 'Ctrl+Alt+R'),
        c('&Console', 'panel.console', 'Ctrl+Shift+C'),
        c('&2D Structure', 'view.drawing2d', 'Ctrl+Alt+D'),
        c('Se&quence', 'view.sequence', 'Ctrl+Alt+S'),   // renderer sequence-viewer.js
        c('Li&gand Diagram…', 'view.ligandDiagram'),   // renderer ligand-diagram.js
        c('&Ramachandran Plot…', 'view.ramachandran'),   // renderer ramachandran.js
        c('Show Coor&dinates', 'view.coordinates'),   // Coordinates tab on XYZ (renderer zmatrix.js)
        c('La&yers', 'panel.layers'),
        c('Command &Palette…', 'panel.palette', 'Ctrl+K'),
        { type: 'separator' },
        { label: 'Interface Si&ze', submenu: [
          { role: 'zoomIn', label: '&Larger' }, { role: 'zoomOut', label: '&Smaller' }, { role: 'resetZoom', label: '&Actual Size', accelerator: 'Ctrl+Shift+0' },
        ] },
        { role: 'togglefullscreen' },
        ...(dev ? [{ type: 'separator' }, { role: 'reload' }, { role: 'toggleDevTools' }] : [{ type: 'separator' }, { role: 'toggleDevTools', accelerator: 'Ctrl+Shift+I' }]),
      ],
    },
    {
      label: '&Build',
      submenu: [
        c('&Select', 'tool.select', 'Ctrl+1'),
        c('&Place', 'tool.place', 'Ctrl+2'),
        c('&Link', 'tool.link', 'Ctrl+3'),
        c('&Gauge', 'tool.gauge', 'Ctrl+4'),
        c('&Delete', 'tool.delete', 'Ctrl+5'),
        { type: 'separator' },
        c('Periodic &Table…', 'build.periodic', 'Ctrl+T'),
        c('&Name → Structure…', 'lookup.open', 'Ctrl+L'),
        c('Structure → Na&me (Identify)', 'lookup.identify', 'Ctrl+Shift+L'),
        c('From SM&ILES…', 'build.fromSMILES', 'Ctrl+Alt+M'),
        c('&2D Editor…', 'build.sketch', 'Ctrl+Alt+K'),
        c('From &Z-Matrix…', 'build.zmatrix'),
        c('Metal C&omplex…', 'build.complex'),   // renderer structure-builders.js
        c('Peptide or D&NA…', 'build.polymer'),
        c('Add Sol&vent…', 'build.solvent'),
        c('Z-Matrix &Editor', 'results.zmatrix'),
        c('In&vert Stereocentre', 'build.invertCenter'),   // renderer identity.js
        { type: 'separator' },
        c('Auto-&Optimise While Editing', 'build.autoOptimise'),
      ],
    },
    {
      label: '&Calculate',
      submenu: [
        c('&Optimise with xtb', 'calc.xtbQuick', 'Ctrl+Shift+X'),
        c('&xtb Settings…', 'calc.xtb'),
        c('&Calculation Setup…', 'calc.setup', 'Ctrl+Alt+C'),
        c('Conformer &Search (GOAT)…', 'calc.conformerSearch'),
        { type: 'separator' },
        c('&Job Log', 'calc.jobs', 'Ctrl+Alt+J'),
        c('&Energy Diagram…', 'calc.energyDiagram', 'Ctrl+Alt+E'),
        { type: 'separator' },
        c('Program &Locations…', 'calc.programs'),
        c('&Install xtb…', 'calc.installXtb'),
        c('Point &Group', 'analysis.symmetry'),
      ],
    },
    {
      label: '&Help',
      submenu: [
        c('&Keyboard Shortcuts', 'help.shortcuts', 'Ctrl+/'),   // F1 too (renderer shortcuts.js)
        { label: 'Open &Logs Folder', click: () => shell.openPath(logDir) },
        // Opens a prefilled GitHub issue in the browser (main/crash-report.js); nothing is sent automatically.
        { label: '&Report a Problem…', click: () => reportProblem?.() },
        // GitHub's windows-v* releases (main/update-check.js); also once a day at launch.
        { label: 'Check for &Updates…', click: () => checkUpdates?.() },
        { type: 'separator' },
        c('&About VibeView', 'help.about'),
      ],
    },
  ];
  return Menu.buildFromTemplate(template);
}

module.exports = { buildMenu };
