// Command catalog (menu, palette, toolbar) and the dispatcher.
import { openComConvert } from './com-convert.js';
import { attachCheckpoint } from './results.js';
import { api, request } from './api.js';
import { openPalette } from './palette.js';
import { openPeriodicTable } from './sidebar.js';
import { detectSymmetry } from './inspector.js';
import { invertSelected, showStereoLabels } from './identity.js';
import { openLookup, openCalcSetup, openXTBSettings, runXTB, defaultXTBSettings, openJobLog, openChargeDialog, openAbout, openShortcuts, openProgramPaths, openInstallXtb } from './dialogs.js';
import { toast } from './dom.js';
import { openZMatrixDialog, showZMatrixTab, showCoordinates } from './zmatrix.js';
import { myFragments } from './my-fragments.js';
import { openExport, copyView } from './export.js';
import { identifyActive } from './naming.js';
import { toggleDrawingSection } from './drawing2d.js';
import { openAgentSettings } from './agent.js';
import { openSettings } from './settings-dialog.js';
import { openFromSMILES } from './smiles-build.js';
import { openSketchEditor } from './sketch-editor.js';
import { chooseCollection, openCollection } from './collections.js';
import { openEnergyDiagram } from './energy-diagram.js';
import { runChargeCommand } from './charges.js';
import { analyseWavefunction } from './wavefunction.js';
import { showDensity } from './densities.js';
import { runCellCommand } from './unit-cell.js';
import { toggleEllipsoids } from './disorder.js';
import { toggleSequence } from './sequence-viewer.js';
import { openLigandDiagram } from './ligand-diagram.js';
import { openRamachandran } from './ramachandran.js';
import { openComplexBuilder, openPolymerBuilder, openSolventBuilder } from './structure-builders.js';
import { openSupportingInfo } from './supporting-info.js';

export const CATALOG = [
  { id: 'file.new', title: 'New document', category: 'File', key: 'Ctrl+N' },
  { id: 'file.open', title: 'Open…', category: 'File', key: 'Ctrl+O' },
  { id: 'file.openCollection', title: 'Open collection… (SDF, SMILES or CSV as a grid with search and substructure filter)', category: 'File', keywords: 'library sdf smi csv table grid browse substructure search compounds dataset' },
  { id: 'file.addLayer', title: 'Add layer… (overlay structures, align, RMSD)', category: 'File', key: 'Ctrl+Alt+O', keywords: 'layers overlay conformer superpose align rmsd compare ensemble pose kabsch' },
  { id: 'file.loadTrajectory', title: 'Load MD trajectory… (XTC, TRR, DCD, AMBER on the open structure)', category: 'File', keywords: 'md molecular dynamics gromacs xtc trr dcd charmm namd openmm amber mdcrd gro play frames rmsd radius gyration' },
  { id: 'results.md', title: 'MD trajectory player', category: 'Results', keywords: 'md molecular dynamics frames play rmsd radius gyration' },
  { id: 'file.save', title: 'Save', category: 'File', key: 'Ctrl+S' },
  { id: 'file.saveAs', title: 'Save as…', category: 'File', key: 'Ctrl+Shift+S' },
  { id: 'file.saveSession', title: 'Save session…', category: 'File' },
  { id: 'file.exportImage', title: 'Export image…', category: 'File', key: 'Ctrl+E', keywords: 'png screenshot picture' },
  { id: 'file.export', title: 'Export… (structure formats, image, animation, data)', category: 'File', key: 'Ctrl+Shift+E', keywords: 'xyz sdf pdb mol cml molden cube gjf inp csv jpeg' },
  { id: 'file.exportAnimation', title: 'Export animation (GIF / video)…', category: 'File', keywords: 'gif webm mp4 movie trajectory vibration spin' },
  { id: 'file.supportingInfo', title: 'Export supporting information… (coordinates, energies, level of theory)', category: 'File', keywords: 'si esi paper publication cartesian table csv gibbs enthalpy zpe imaginary frequencies' },
  { id: 'file.exportConsoleHelp', title: 'Export from the console (export image|gif|mp4|csv|structure)…', category: 'File', keywords: 'command line tiff dpi transparent publication 4k' },
  { id: 'file.convertCom', title: 'Convert Gaussian .com to .gjf…', category: 'File', keywords: 'gaussian input rename com gjf drop' },
  { id: 'file.close', title: 'Close document', category: 'File', key: 'Ctrl+W' },
  { id: 'edit.undo', title: 'Undo', category: 'Edit', key: 'Ctrl+Z' },
  { id: 'edit.redo', title: 'Redo', category: 'Edit', key: 'Ctrl+Y' },
  { id: 'edit.cut', title: 'Cut selected atoms', category: 'Edit', key: 'Ctrl+X', keywords: 'clipboard fragment' },
  { id: 'edit.copy', title: 'Copy selected atoms, or the whole structure (fragment + molfile)', category: 'Edit', key: 'Ctrl+C', keywords: 'clipboard fragment group molfile smiles' },
  { id: 'edit.paste', title: 'Paste (fragment, coordinates, SMILES, or a structure file’s text)', category: 'Edit', key: 'Ctrl+V', keywords: 'clipboard fragment smiles xyz mol coordinates gaussian orca output cif poscar' },
  { id: 'edit.pasteReplace', title: 'Paste replacing the selected atom', category: 'Edit', key: 'Ctrl+Shift+V', keywords: 'clipboard fragment substituent replace hydrogen group tms' },
  { id: 'edit.copyImage', title: 'Copy image of the 3D view', category: 'Edit', key: 'Ctrl+Shift+P', keywords: 'clipboard picture png paste powerpoint word' },
  { id: 'edit.copyAs.xyz', title: 'Copy as XYZ (selection or whole structure)', category: 'Edit', keywords: 'clipboard coordinates text' },
  { id: 'edit.copyAs.mol', title: 'Copy as MDL molfile', category: 'Edit', keywords: 'clipboard molfile chemdraw' },
  { id: 'edit.copyAs.smiles', title: 'Copy as SMILES', category: 'Edit', keywords: 'clipboard smiles text' },
  { id: 'edit.delete', title: 'Delete selected atoms', category: 'Edit', key: 'Del' },
  { id: 'edit.selectAll', title: 'Select all', category: 'Edit', key: 'Ctrl+A' },
  { id: 'edit.selectNone', title: 'Select none', category: 'Edit', key: 'Ctrl+Shift+A' },
  { id: 'edit.selectInvert', title: 'Invert selection', category: 'Edit', key: 'Ctrl+I' },
  { id: 'build.addHydrogens', title: 'Add hydrogens', category: 'Build', key: 'Ctrl+Shift+H' },
  { id: 'build.cleanUp', title: 'Clean up geometry (force field)', category: 'Build', key: 'Ctrl+Shift+K', keywords: 'uff relax' },
  { id: 'build.symmetrize', title: 'Symmetrize', category: 'Build' },
  { id: 'build.invertCenter', title: 'Invert the selected stereocentre', category: 'Build', keywords: 'chiral enantiomer epimer mirror r s cip stereo' },
  { id: 'build.charge', title: 'Set charge and multiplicity…', category: 'Build' },
  { id: 'build.periodic', title: 'Periodic table…', category: 'Build', key: 'Ctrl+T' },
  { id: 'build.saveFragment', title: 'Save selection or structure as fragment…', category: 'Build', keywords: 'my fragments library save group substituent' },
  { id: 'build.fragmentFromSmiles', title: 'New fragment from SMILES…', category: 'Build', keywords: 'my fragments library smiles group substituent' },
  { id: 'build.zmatrix', title: 'Build from Z-matrix…', category: 'Build', keywords: 'zmatrix internal coordinates gaussian orca paste molden' },
  { id: 'results.zmatrix', title: 'Z-matrix editor', category: 'Results', keywords: 'zmatrix internal coordinates table molden' },
  { id: 'view.coordinates', title: 'Show coordinates (XYZ)', category: 'View', keywords: 'coordinates xyz cartesian text edit copy coords' },
  { id: 'results.wavefunction', title: 'Wavefunction analysis (charges, bond orders, dipole)', category: 'Results', keywords: 'wfn mulliken lowdin löwdin becke mayer wiberg bond order population dipole spin' },
  { id: 'results.densityESP', title: 'Show ESP on the electron density', category: 'Results', keywords: 'electrostatic potential mep esp map density' },
  { id: 'tool.select', title: 'Select tool', category: 'Tool', key: 'Ctrl+1' },
  { id: 'tool.place', title: 'Place tool', category: 'Tool', key: 'Ctrl+2', keywords: 'sketch draw' },
  { id: 'tool.link', title: 'Link tool (bonds)', category: 'Tool', key: 'Ctrl+3' },
  { id: 'tool.gauge', title: 'Gauge tool (measure)', category: 'Tool', key: 'Ctrl+4' },
  { id: 'tool.delete', title: 'Delete tool', category: 'Tool', key: 'Ctrl+5' },
  { id: 'lookup.open', title: 'Name → structure: look up by name…', category: 'Build', key: 'Ctrl+L', keywords: 'pubchem cas smiles cid iupac name structure' },
  { id: 'build.fromSMILES', title: 'Structure from SMILES… (offline, 3D with stereo)', category: 'Build', key: 'Ctrl+Alt+M', keywords: 'smiles 3d build offline stereo chiral isomeric uff' },
  { id: 'build.sketch', title: '2D editor… (draw a molecule, render it in 3D)', category: 'Build', key: 'Ctrl+Alt+K', keywords: 'sketch draw 2d chemdraw editor wedge hash ring chain render 3d' },
  { id: 'lookup.identify', title: 'Structure → name: identify on PubChem', category: 'Build', key: 'Ctrl+Shift+L', keywords: 'name iupac identify inchi inchikey smiles cid what is this' },
  { id: 'view.style.ballAndStick', title: 'Ball and stick', category: 'View', key: 'Alt+1' },
  { id: 'view.style.tube', title: 'Tube', category: 'View', key: 'Alt+2', keywords: 'licorice stick' },
  { id: 'view.style.wireframe', title: 'Wireframe', category: 'View', key: 'Alt+3' },
  { id: 'view.style.spaceFilling', title: 'Space filling', category: 'View', key: 'Alt+4', keywords: 'cpk vdw' },
  { id: 'view.style.cartoon', title: 'Cartoon (protein ribbons)', category: 'View', keywords: 'protein ribbon helix sheet secondary structure' },
  { id: 'view.fit', title: 'Fit to window', category: 'View', key: 'Ctrl+0' },
  { id: 'view.axis.x', title: 'View along X', category: 'View' },
  { id: 'view.axis.y', title: 'View along Y', category: 'View' },
  { id: 'view.axis.z', title: 'View along Z', category: 'View' },
  { id: 'view.colourSafe', title: 'Colour-blind-safe colours (on or off)', category: 'View', keywords: 'palette deficiency deuteranopia protanopia accessibility color' },
  { id: 'view.ortho', title: 'Toggle orthographic projection', category: 'View', key: 'Ctrl+Shift+O' },
  { id: 'view.labels.none', title: 'Labels: none', category: 'View' },
  { id: 'view.labels.element', title: 'Labels: element', category: 'View' },
  { id: 'view.labels.elementIndex', title: 'Labels: element + index', category: 'View' },
  { id: 'view.labels.charge', title: 'Labels: partial charge', category: 'View' },
  { id: 'view.labels.stereo', title: 'Stereo labels: R/S and E/Z (on or off)', category: 'View', keywords: 'cip chiral configuration stereocentre label' },
  { id: 'charges.colour', title: 'Charges: colour atoms by charge (on or off)', category: 'View', keywords: 'partial atomic population mulliken lowdin hirshfeld cm5 nbo apt chelpg esp mk xtb color' },
  { id: 'charges.labels', title: 'Charges: show charges as labels (on or off)', category: 'View', keywords: 'partial atomic population label' },
  { id: 'charges.next', title: 'Charges: next scheme', category: 'View', keywords: 'partial atomic population mulliken lowdin hirshfeld cm5 nbo apt chelpg esp mk xtb' },
  { id: 'charges.compare', title: 'Charges: compare schemes (every atom)…', category: 'View', keywords: 'partial atomic population table csv mulliken lowdin hirshfeld cm5 nbo chelpg' },
  { id: 'cell.toggle', title: 'Unit cell: show or hide', category: 'View', keywords: 'crystal periodic lattice box cif poscar vasp' },
  { id: 'cell.supercell.2x2x2', title: 'Unit cell: supercell 2×2×2', category: 'View', keywords: 'crystal periodic lattice repeat' },
  { id: 'cell.supercell.3x3x3', title: 'Unit cell: supercell 3×3×3', category: 'View', keywords: 'crystal periodic lattice repeat' },
  { id: 'cell.wrap', title: 'Unit cell: wrap atoms into the cell', category: 'View', keywords: 'crystal periodic lattice fold' },
  { id: 'cell.ellipsoids', title: 'Thermal ellipsoids (on or off)', category: 'View', keywords: 'crystal ortep adp displacement anisotropic uij probability' },
  { id: 'surface.ses', title: 'Surface: Solvent excluded', category: 'View', keywords: 'molecular surface connolly ses accessible excluded' },
  { id: 'surface.sas', title: 'Surface: Solvent accessible', category: 'View', keywords: 'molecular surface sas accessible probe' },
  { id: 'surface.vdw', title: 'Surface: Van der Waals', category: 'View', keywords: 'molecular surface vdw' },
  { id: 'surface.off', title: 'Hide surface', category: 'View', keywords: 'molecular surface' },
  { id: 'view.hydrogens', title: 'Show or hide hydrogens', category: 'View' },
  { id: 'view.dihedralPlanes', title: 'Show or hide dihedral planes', category: 'View', keywords: 'gauge measure torsion monitor plane' },
  { id: 'view.hydrogenBonds', title: 'Show or hide hydrogen bonds', category: 'View', keywords: 'hbond interaction contact dashed' },
  { id: 'view.theme.light', title: 'Background: light', category: 'View' },
  { id: 'view.theme.dark', title: 'Background: dark', category: 'View' },
  { id: 'view.theme.white', title: 'Background: white', category: 'View' },
  { id: 'view.theme.black', title: 'Background: black', category: 'View' },
  { id: 'panel.library', title: 'Show or hide the library', category: 'Window', key: 'Ctrl+Alt+L' },
  { id: 'panel.inspector', title: 'Show or hide the inspector', category: 'Window', key: 'Ctrl+Alt+I' },
  { id: 'panel.results', title: 'Show or hide results', category: 'Window', key: 'Ctrl+Alt+R' },
  { id: 'panel.console', title: 'Show or hide the console', category: 'Window', key: 'Ctrl+Shift+C' },
  { id: 'view.drawing2d', title: 'Show or hide the 2D structure', category: 'View', key: 'Ctrl+Alt+D', keywords: 'skeletal drawing chemdraw smiles svg cdxml molfile 2d' },
  { id: 'view.sequence', title: 'Show or hide the sequence', category: 'View', key: 'Ctrl+Alt+S', keywords: 'protein dna rna chain residue amino acid fasta motif seqres' },
  { id: 'view.ramachandran', title: 'Ramachandran plot… (φ and ψ of a protein)', category: 'View', keywords: 'protein backbone torsion phi psi angle outlier dihedral' },
  { id: 'build.complex', title: 'Metal complex… (geometry, metal, ligands, isomers)', category: 'Build', keywords: 'coordination octahedral square planar tetrahedral ligand cis trans fac mer delta lambda' },
  { id: 'build.polymer', title: 'Peptide or DNA… (from a sequence)', category: 'Build', keywords: 'protein helix strand amino acid residue nucleic b-dna double strand fasta' },
  { id: 'build.solvent', title: 'Add solvent… (box or shell)', category: 'Build', keywords: 'solvate water box periodic explicit packing methanol dmso' },
  { id: 'view.ligandDiagram', title: 'Ligand diagram… (contacts of a ligand with its residues, in 2D)', category: 'View', keywords: 'protein binding site interaction hydrogen bond salt bridge stacking ligplot pose 2d residue' },
  { id: 'panel.layers', title: 'Show or hide the layers panel', category: 'Window', keywords: 'overlay conformer rmsd align' },
  { id: 'layers.alignAll', title: 'Align all layers on the structure (RMSD)', category: 'Analysis', keywords: 'layers superpose kabsch rmsd overlay' },
  { id: 'layers.snapshot', title: 'Add a snapshot of the structure as a layer', category: 'Analysis', keywords: 'layers overlay compare copy' },
  { id: 'layers.frames', title: 'Add first and last frames as layers', category: 'Analysis', keywords: 'layers optimisation optimization trajectory overlay rmsd' },
  { id: 'results.orbitals', title: 'Orbitals', category: 'Results' },
  { id: 'results.vibrations', title: 'Vibrations and IR/Raman', category: 'Results' },
  { id: 'results.uvvis', title: 'UV-Vis spectrum', category: 'Results' },
  { id: 'results.vibrations:vcd', title: 'VCD spectrum', category: 'Results', keywords: 'vibrational circular dichroism rotational strength chiral enantiomer' },
  { id: 'results.uvvis:ecd', title: 'ECD spectrum', category: 'Results', keywords: 'electronic circular dichroism rotatory strength chiral enantiomer cd' },
  { id: 'results.nmr', title: 'NMR spectrum', category: 'Results', keywords: 'nmr shift shielding spectrum coupling tms ppm' },
  { id: 'results.trajectory', title: 'Trajectory / energy profile', category: 'Results' },
  { id: 'calc.xtbQuick', title: 'Optimise with xtb', category: 'Calculate', key: 'Ctrl+Shift+X' },
  { id: 'calc.conformerSearch', title: 'Conformer search (GOAT)…', category: 'Calculate', keywords: 'goat orca conformers ensemble surff xtb' },
  { id: 'build.autoOptimise', title: 'Auto-optimise while editing (on/off)', category: 'Build', keywords: 'autoopt relax surff uff orca force field minimise optimize' },
  { id: 'calc.xtb', title: 'xtb settings…', category: 'Calculate' },
  { id: 'results.checkpoint', title: 'Choose Gaussian checkpoint…', category: 'Calculate', keywords: 'chk fchk formchk orbitals surfaces log output' },
  { id: 'calc.setup', title: 'Calculation setup…', category: 'Calculate', key: 'Ctrl+Alt+C', keywords: 'orca gaussian qchem input' },
  { id: 'calc.jobs', title: 'Job log', category: 'Calculate', key: 'Ctrl+Alt+J' },
  { id: 'calc.energyDiagram', title: 'Energy diagram… (reaction profile from output files)', category: 'Calculate', key: 'Ctrl+Alt+E', keywords: 'reaction profile pes transition state barrier gibbs enthalpy zpe kcal export' },
  { id: 'calc.programs', title: 'Program locations…', category: 'Calculate', keywords: 'xtb orca gaussian qchem path exe settings' },
  { id: 'settings.open', title: 'Settings…', category: 'Edit', keywords: 'settings preferences options defaults results orbital isovalue density surface md trajectory memory viewer sphere' },
  { id: 'settings.agents', title: 'AI agents… (MCP: Claude, Gemini CLI, Codex, Cursor, LM Studio)', category: 'Edit', keywords: 'ai agent mcp claude gemini codex cursor lm studio llm automation settings permission' },
  { id: 'calc.installXtb', title: 'Install xtb…', category: 'Calculate', keywords: 'download xtb grimme gfn' },
  { id: 'analysis.symmetry', title: 'Detect point group', category: 'Analysis', keywords: 'symmetry' },
  { id: 'help.shortcuts', title: 'Keyboard shortcuts', category: 'Help', key: 'Ctrl+/', keywords: 'keys hotkeys accelerators f1 help' },
  { id: 'help.logs', title: 'Open logs folder', category: 'Help' },
  { id: 'help.reportProblem', title: 'Report a problem… (GitHub issue)', category: 'Help', keywords: 'bug crash issue github feedback report' },
  { id: 'help.about', title: 'About VibeView', category: 'Help' },
];

function isEditable(el) {
  return el && (el.tagName === 'INPUT' || el.tagName === 'TEXTAREA' || el.tagName === 'SELECT' || el.isContentEditable);
}

/** A dialog is open and the focus is on none of its text fields: the menu's keys must not edit the structure behind it. */
const behindDialog = () => !isEditable(document.activeElement) && dialogOpen();
/** A dialog is open, whatever has the focus (the palette and the dialogs close before they run a command). */
const dialogOpen = () => !!document.querySelector('.modal-backdrop');

export function installCommands(app) {
  const vp = () => app.viewport;
  const togglePanel = (k) => { app.settings.panels[k] = !app.settings.panels[k]; app.saveSettingsSoon(); app.emit('panels'); if (k === 'console' && app.settings.panels.console) app.consoleFocus?.(); };
  const handlers = {
    'file.new': () => app.newDocument(),
    'file.open': () => app.openDialog(),
    'file.save': () => app.save(),
    'file.saveAs': () => app.save(undefined, { as: true }),
    'file.saveSession': () => app.saveSession(),
    'file.exportImage': () => openExport(app, 'image'),
    'file.export': (arg) => openExport(app, arg?.tab || 'structure', arg || {}),
    'file.exportAnimation': (arg) => openExport(app, 'animation', arg || {}),
    'file.supportingInfo': () => openSupportingInfo(app),   // supporting-info.js
    'file.exportConsoleHelp': () => { if (!app.settings.panels.console) togglePanel('console'); app.consoleRun?.('help export'); },
    'file.convertCom': () => openComConvert(app),   // com-convert.js
    'file.close': () => (dialogOpen() ? undefined : app.closeDoc()),
    'app.quit-request': () => app.quitRequest(),
    // The 2D editor (sketch-editor.js) takes undo/redo while it is open.
    'edit.undo': () => (app.sketchEditor ? app.sketchEditor.menuUndo(false) : isEditable(document.activeElement) ? document.execCommand('undo') : behindDialog() ? undefined : app.undo()),
    'edit.redo': () => (app.sketchEditor ? app.sketchEditor.menuUndo(true) : isEditable(document.activeElement) ? document.execCommand('redo') : behindDialog() ? undefined : app.redo()),
    'edit.cut': () => (behindDialog() ? undefined : app.clipboard?.copy({ cut: true })),   // clipboard.js
    'edit.copy': () => (behindDialog() ? api.editRole('copy') : app.clipboard?.copy()),
    'edit.paste': () => (behindDialog() ? undefined : app.clipboard?.paste()),
    'edit.pasteReplace': () => (dialogOpen() ? undefined : app.clipboard?.paste({ replace: true })),
    'edit.copyImage': () => copyView(app),
    'edit.copyAs.xyz': () => app.clipboard?.copyAs('xyz'),   // clipboard.js
    'edit.copyAs.mol': () => app.clipboard?.copyAs('mol'),
    'edit.copyAs.smiles': () => app.clipboard?.copyAs('smiles'),
    'edit.delete': () => (isEditable(document.activeElement) ? document.execCommand('delete') : behindDialog() ? undefined : app.deleteSelection()),
    'edit.selectAll': () => (isEditable(document.activeElement) ? document.activeElement.select?.() : behindDialog() ? undefined : app.selectAll()),
    'edit.selectNone': () => (behindDialog() ? undefined : app.selectNone()),
    'edit.selectInvert': () => (behindDialog() ? undefined : app.selectInvert()),
    'build.addHydrogens': () => (dialogOpen() ? undefined : app.edit({ type: 'addHydrogens' }, { message: 'Hydrogens added' })),
    'build.cleanUp': async () => { if (dialogOpen()) return; app.setBusy('Cleaning up the geometry…'); try { await app.edit({ type: 'cleanUp', steps: 200 }, { keepSelection: true, message: 'Geometry cleaned up' }); } finally { app.setBusy(null); } },
    'build.symmetrize': () => (dialogOpen() ? undefined : app.edit({ type: 'symmetrize', tolerance: app.symmetryTolerance ?? 0.1 }, { keepSelection: true, message: 'Symmetrized' }).then(() => detectSymmetry(app))),
    'build.invertCenter': () => (dialogOpen() ? undefined : invertSelected(app)),   // identity.js
    'view.labels.stereo': () => showStereoLabels(app, !app.stereoLabels),
    'build.charge': () => openChargeDialog(app),
    'build.periodic': () => openPeriodicTable(app),
    'build.saveFragment': () => myFragments(app).saveAsFragment(),   // My Fragments (my-fragments.js)
    'build.fragmentFromSmiles': () => myFragments(app).fromSMILES(),
    'build.zmatrix': () => openZMatrixDialog(app),
    'results.zmatrix': () => showZMatrixTab(app),
    'view.coordinates': () => showCoordinates(app, 'xyz'), // View ▸ Show Coordinates (zmatrix.js)
    'results.wavefunction': () => {   // Summary ▸ Wavefunction (wavefunction.js)
      const d = app.active;
      if (!d?.summary?.hasWavefunction) { toast('Needs the wavefunction: open the .fchk, Molden or .wfn file.', { kind: 'warn' }); return; }
      app.emit('results-tab', 'summary'); analyseWavefunction(app, d);
    },
    'results.densityESP': () => {   // Orbitals ▸ Density (densities.js)
      const d = app.active;
      if (!d?.summary?.hasWavefunction) { toast('Needs the wavefunction: open the .fchk, Molden or .wfn file.', { kind: 'warn' }); return; }
      app.emit('results-tab', 'orbitals'); showDensity(app, d, { kind: 'esp' });
    },
    'lookup.open': (q) => openLookup(app, typeof q === 'string' ? q : ''),
    'lookup.identify': () => identifyActive(app, { announce: true }),
    'build.fromSMILES': (s) => openFromSMILES(app, typeof s === 'string' ? s : ''),   // smiles-build.js
    'build.sketch': (o) => openSketchEditor(app, o && typeof o === 'object' ? o : {}),   // sketch-editor.js
    'view.fit': () => vp().fit(),
    'view.colourSafe': () => { const on = !vp().options.colourSafe; vp().setOptions({ colourSafe: on }); app.status(`Colour-blind-safe colours ${on ? 'on' : 'off'}`); },
    'view.ortho': () => vp().setOptions({ projection: vp().options.projection === 'orthographic' ? 'perspective' : 'orthographic' }),
    'view.hydrogens': () => vp().setOptions({ showHydrogens: !vp().options.showHydrogens }),
    'view.hydrogenBonds': () => vp().setOptions({ showHydrogenBonds: !vp().options.showHydrogenBonds }),
    'view.dihedralPlanes': () => { for (const m of app.active?.measurements || []) delete m.planes; vp().setOptions({ dihedralPlanes: !vp().options.dihedralPlanes }); },
    'panel.library': () => togglePanel('library'),
    'panel.inspector': () => togglePanel('inspector'),
    'panel.results': () => togglePanel('results'),
    'panel.console': () => togglePanel('console'),
    'view.sequence': () => toggleSequence(app),   // sequence-viewer.js
    'view.ligandDiagram': () => openLigandDiagram(app),   // ligand-diagram.js
    'view.ramachandran': () => openRamachandran(app),
    'build.complex': () => (dialogOpen() ? undefined : openComplexBuilder(app)),   // structure-builders.js
    'build.polymer': () => (dialogOpen() ? undefined : openPolymerBuilder(app)),
    'build.solvent': () => (dialogOpen() ? undefined : openSolventBuilder(app)),
    'view.drawing2d': (o) => toggleDrawingSection(app, o && typeof o === 'object' ? o : {}),
    'file.addLayer': () => app.layers?.chooseFiles(),   // layers.js
    'file.loadTrajectory': () => app.md?.choose(),   // md.js
    'file.openCollection': (p) => (typeof p === 'string' ? openCollection(app, p) : chooseCollection(app)),   // collections.js
    'calc.energyDiagram': () => openEnergyDiagram(app),   // energy-diagram.js
    'panel.layers': () => app.layers?.togglePanel(),
    'layers.alignAll': () => { app.layers?.showPanel(); return app.layers?.align(); },
    'layers.snapshot': () => app.layers?.addSnapshot(),
    'layers.frames': () => app.layers?.addFrames('firstLast'),
    'panel.palette': () => openPalette(app, CATALOG),
    'calc.xtbQuick': () => (dialogOpen() ? undefined : runXTB(app, defaultXTBSettings(app))),
    'calc.xtb': () => openXTBSettings(app),
    'calc.setup': () => openCalcSetup(app),
    'results.checkpoint': () => (app.active?.summary.format === 'gaussianOutput' ? attachCheckpoint(app, app.active) : app.status('Open the Gaussian output first (.log or .out)')),
    'calc.conformerSearch': () => openCalcSetup(app, 'orca', { task: 'conformerSearch' }),   // ORCA GOAT
    'build.autoOptimise': () => app.autoOptimise?.set(),   // auto-optimise.js
    'calc.jobs': (arg) => openJobLog(app, arg),
    'calc.programs': () => openProgramPaths(app),
    'calc.installXtb': () => openInstallXtb(app),
    'analysis.symmetry': () => detectSymmetry(app),
    'help.shortcuts': () => openShortcuts(),
    'help.logs': () => api.openLogsFolder(),
    'help.reportProblem': () => api.reportProblem?.(),   // main/crash-report.js
    'help.about': () => openAbout(app),
    'settings.agents': () => openAgentSettings(app), // agent.js
    'settings.open': (arg) => openSettings(app, arg), // settings-dialog.js (Viewer, Results, …)
  };
  app.on('command', (id, arg) => {
    if (handlers[id]) return handlers[id](arg);
    let m;
    if ((m = id.match(/^tool\.(\w+)$/))) return app.setTool(m[1]);
    if ((m = id.match(/^charges\.(.+)$/))) return runChargeCommand(app, m[1]);   // charges.js (View ▸ Charges)
    if (id === 'cell.ellipsoids') return toggleEllipsoids(app);
    if ((m = id.match(/^cell\.(.+)$/))) return runCellCommand(app, m[1]);   // unit-cell.js (View ▸ Periodic Cell)
    if ((m = id.match(/^surface\.(ses|sas|vdw|off)$/))) return m[1] === 'off' ? app.surfaceLayer?.hide() : app.surfaceLayer?.show({ kind: m[1] });   // surfaces.js
    if ((m = id.match(/^view\.style\.(\w+)$/))) return vp().setOptions({ style: m[1] });
    if ((m = id.match(/^view\.axis\.(-?\w)$/))) return vp().viewAlong(m[1]);
    if ((m = id.match(/^view\.labels\.(\w+)$/))) return vp().setOptions({ labelMode: m[1] });
    if ((m = id.match(/^view\.theme\.(\w+)$/))) return vp().setOptions({ theme: m[1], background: null });
    if ((m = id.match(/^results\.(\w+(?::\w+)?)$/))) return app.emit('results-tab', m[1]);
    console.warn('unknown command', id);
    toast(`Not available: ${id}`, { kind: 'warn' });
  });
  api.onMenu((cmd, arg) => app.command(cmd, arg));
  // Keys that are not menu accelerators.
  window.addEventListener('keydown', (e) => {
    if (isEditable(e.target) || document.querySelector('.modal-backdrop')) return;   // not behind a dialog
    if (e.key === 'Delete' && !e.ctrlKey && document.activeElement === document.body) { app.deleteSelection(); }
    if (e.key === 'Escape' && document.activeElement === document.body) { app.viewportKey(e); }
  });
}

export { request };
