<p align="center">
  <img src="docs/icon.png" width="160" alt="VibeView icon: two water molecules forming a W">
</p>

<h1 align="center">VibeView</h1>

VibeView is a native macOS (and Linux) molecular builder and viewer for computational chemistry: sketch a structure, set up a calculation, and look at the results (orbitals, vibrations, spectra) in one app.

Licensed under the MIT License (see `LICENSE`).

## Features

- **Sketching:** element tiles, a full periodic table, and a fragment library with thumbnails drawn from each fragment's own geometry.
  - Click empty space to place.
  - Click a hydrogen to substitute it.
  - Click a heavy atom to *replace it in place*: for example, an NH₂ fragment on a benzene carbon gives pyridine.
  - ⌥-click an atom to grow a new bonded atom.
- **Link tool:** bond any two atoms, even across fragments, as single, double or triple. ⌥-click a bond to delete it.
- **Modify bonds, angles and dihedrals:** right-click the structure and choose Modify Bond, Modify Angle or Modify Dihedral. The picked atoms are numbered in the view; drag the slider or type a value to see the change live, choose which end moves (the atoms that will move are highlighted), and OK it as one undo step. Dihedrals are drawn as two planes hinged on the middle bond.
- **Gauge tool (⌘6):** distance, angle and dihedral monitors that stay on screen. Type a new value and the smaller side of the structure moves.
- **Viewport controls:** the window has no toolbar; two pills sit over the 3D view. The **edit pill** (top left) holds the tools (Orbit, Pick, Shift, Sketch, Link), the element chip, **Compute** (hydrogens, xtb, calculation setup, jobs) and ⌘K. The **display pill** (top right) holds the style (Auto picks cartoon for proteins), hydrogens, labels, the illustrative look, every display setting (⋯), and the 2D, Layers and Inspector panels. A rail below it has fit, image, reset and pick, and an XYZ axis gizmo always sits in the bottom-right corner.
- **Interface style:** Settings ▸ General ▸ Interface switches between Classic (follows macOS) and Graphite: a flat, near-black workspace with card panels, a dark 3D background and 2D drawings on white paper.
- **Colours:** give any atom, the selection, or every atom of an element its own colour (right-click ▸ Colour, or the inspector), and set the viewer background per window (Inspector ▸ Display) or for new windows (Settings).
- **Selection:** Pick (lasso) and Shift tools. Shift drags the selected atoms, and ⌥-drag rotates them. All edits are undoable.
- **Deleting atoms:** Delete/Backspace, ⌘⌫, the right-click menu, or `delete` in the console.
- **Find a Structure:** search PubChem, the RCSB PDB, ChEMBL, DrugBank (through PubChem's cross-references) or NCI CACTUS by name, CAS number, SMILES or ID; Auto picks the database from what you type. Candidates come with a picture and details; sketch with a small molecule, insert it, or open it. PDB entries download and open as their own document. SciFinder has no public API, so it isn't searched.
- **2D drawing and SMILES (⌥⌘D):** a side panel draws the structure as a ChemDraw-style skeletal formula and shows its SMILES.
  - Type or paste a SMILES to draw it, then **Build 3D**: replace the structure, open it in a new window, or add it as a layer. This works offline, with a UFF cleanup.
  - **Edit** is a 2D molecular editor. Draw atoms, bonds, chains and rings, change elements, add charges, and tidy it with Clean. Then press **Render 3D**, or start from the 3D structure's own drawing.
  - Convert any structure to SMILES, ChemDraw (.cdxml), a 2D molfile, SVG, PNG or PDF.
  - **Tilt 3D** shows the flat drawing as sticks you can turn, for a quick 3D look without a real geometry.
  - Atom numbers, element colours and explicit hydrogens can be turned on. Copy the drawing as PDF, PNG or SVG, or export it, ready for a paper or slides.
  - From the command line: `smiles`, `smiles 'CCO'`, `draw fig.svg`.
- **Layers (⇧⌘L):** overlay other structures on this one, such as conformers, optimisation frames or poses from another program.
  - Each layer has its own opacity and either a tint or element colours, and the structure's own opacity can be lowered too.
  - **Align** superposes every layer on heavy atoms or on all atoms, and shows the RMSD.
  - Atoms are matched by file order, or through the bonds when the order differs. Symmetric groups are paired the way that fits best.
  - Add layers by dropping files on the panel (or ⌥-dropping them on the view), with File ▸ Add Layer… (⇧⌘A), or from a snapshot of the structure. XYZ or SDF ensembles become one layer per structure.
  - From the command line: `layer add`, `layer align`, `rmsd`.
- **AI agents (MCP):** let Claude, Gemini CLI, Codex, LM Studio or any other MCP client drive VibeView. Turn on Settings ▸ Agents and point the client at the bundled `vibeview-mcp`.
  - Agents can build molecules from SMILES, open files, run any command, compare structures and take screenshots. What they do shows up in the command line.
  - Setup is in [AGENTS.md](AGENTS.md).
- **Command line:** a built-in console (⌘⇧C) with history, Tab completion, colored output, and `open`/`cd`/`ls` relative to the document's folder.
  - `export image fig.png` saves the current view; the extension picks PNG, JPEG, TIFF or HEIC. Options include `width`/`height`, `scale`, `dpi`, `transparent`, `fit`, `look whitepaper`, `quality`, and the `4k` and `publication` presets.
- **Calculations:** job setup for xtb, ORCA, Gaussian and Q-Chem.
  - The generated input file is editable before you save or run it, and "Revert to Generated" undoes your edits.
  - An xtb settings sheet covers GFN level, optimization level, max cycles, solvent, charge/UHF, electronic temperature, threads and extra arguments, with a command preview.
  - Max-iteration fields for ORCA and Gaussian.
  - xtb runs are saved where you choose (xtb settings ▸ Output). By default they go next to the document, or in ~/Documents/VibeView Calculations for unsaved structures. You can also have the .log files deleted after a successful run.
  - A live log viewer with search, follow mode, Reveal in Finder and Open in Console. Every job's input and output files open in a viewer, and the output opens in VibeView.
  - After an ORCA job, the orbitals are converted to Molden format automatically (`orca_2mkl`), so they show up straight away.
  - Before a job runs, VibeView warns about atoms that have drifted away from the rest of the structure.
  - Gaussian input is checked as you edit it, with a Repair button; when a Gaussian job fails, its own error message is shown.
- **Reading files:** Gaussian, ORCA, Q-Chem, xtb, Molden, fchk, cube, XYZ, PDB, PDBx/mmCIF, MOL, SDF and CML. Same-named companion files (`.molden.input`, `.hess`, `.fchk`…) load automatically.
- **Orbitals:** occupied and virtual color schemes, which you can change. Solid, transparent, wireframe or points display, and a grid-quality slider.
- **Spectra:** IR and Raman (IR as %transmittance or absorbance) and UV-Vis, with Gaussian, Lorentzian, Voigt or pseudo-Voigt line shapes, or sticks only.
- **Optimizations:** play the steps once, looped or back and forth, with smooth animation between frames, per-step forces and convergence, and the converged step marked on the energy chart.
- **Proteins:** cartoon style (helices, strands, loops) from the file's records or a simplified DSSP; ligand bond orders are worked out.
  - Chains get their own colours (Auto colouring), and ligand carbons take their chain's colour. Waters are small blue spheres.
  - Hovering names the residue ("Water · HOH 301 · A", "GLU 43 · A · OE1").
  - Click a water, ligand, residue or any part of the ribbon to **focus** it. The view zooms in, the residues around it are drawn as atoms, and polar contacts appear as dashed lines. Click empty space to leave.
  - **Depth clipping** (Inspector) shows just a slice around the centre of rotation, so you can see into a pocket.
- **Symmetry:** the inspector lists the point group's elements (Cn axes, mirror planes, Sn axes, inversion centre). Tick any combination to draw them (axes as rods, mirror planes as discs), or use All and None. From the command line: `symmetry show 2 9 10` or `symmetry hide`.
- **Analysis:** vibrations, point group detection and Symmetrize, hydrogen bonds, a clipping slab and a scale bar in Å, nm, pm or bohr.
- **Sessions:** save and restore sessions (`.vibeview` JSON). Recent files are under File ▸ Open Recent.
- **Quick Look:** previews in Finder.

## Screenshots

### 2D drawing and SMILES

The 2D panel (⌥⌘D) draws the structure as a skeletal formula and shows its SMILES. Paste a SMILES to draw it, then **Build 3D**. Copy or export the drawing as PDF, PNG, SVG, ChemDraw (.cdxml) or a 2D molfile.

![Ibuprofen in 3D next to its 2D drawing and SMILES](docs/screenshots/drawing-smiles.png)

<p align="center">
  <img src="docs/screenshots/sketch-editor.png" width="49%" alt="2D editor with paracetamol, tool palette and Render 3D">
  <img src="docs/screenshots/drawing-tilt.png" width="49%" alt="Caffeine's 2D drawing shown as sticks and tilted in 3D">
</p>
<p align="center"><sub><b>Edit</b>: a 2D molecular editor (atoms, bonds, chains, rings, charges) with <b>Render 3D</b>. <b>Tilt 3D</b>: the flat drawing as sticks you can turn.</sub></p>

### Layers and RMSD

Overlay conformers, optimisation frames or poses from another program as layers. Each layer has its own opacity and tint. **Align** superposes them on heavy atoms or all atoms and reports the RMSD, matching atoms through the bonds when the file order differs.

![Ibuprofen with two overlaid conformers and their RMSD in the Layers panel](docs/screenshots/layers-rmsd.png)

### Protein focus

Chains get their own colours, and waters are small spheres. Click a water, ligand, residue or any part of the ribbon to zoom in. The residues around it are drawn as atoms, and polar contacts appear as dashed lines.

![A water in hemoglobin focused, with the residues it contacts and dashed hydrogen-bond lines](docs/screenshots/protein-focus.png)

### Symmetry elements

The inspector lists the point group's elements. Tick any combination to draw them: rotation axes as rods, mirror planes as discs. Each element is least-squares fitted to the atoms, so near-symmetric structures line up too.

![Benzene (D6h) with the C6 axis, σh and a σv plane drawn](docs/screenshots/symmetry-elements.png)

### AI agents and the Graphite look

Turn on Settings ▸ AI Agents and point Claude, Gemini CLI, Codex or LM Studio at the bundled `vibeview-mcp` (see [AGENTS.md](AGENTS.md)). Settings ▸ General ▸ Interface ▸ **Graphite** gives a flat, near-black workspace with 2D drawings on white paper.

<p align="center">
  <img src="docs/screenshots/settings-agents.png" width="44%" alt="Settings window, AI Agents section">
  <img src="docs/screenshots/graphite.png" width="54%" alt="Graphite interface with caffeine and its 2D drawing on white paper">
</p>

### Modify bonds, angles and dihedrals

Right-click the structure for Modify Bond, Angle or Dihedral. The picked atoms are numbered, the highlighted atoms are the ones that move, and the dihedral is shown as two planes.

<p align="center"><img src="docs/screenshots/modify-dihedral.png" width="70%" alt="Modify Dihedral panel on cis-2-butene with numbered atoms, highlighted moving methyl group and two dihedral planes"></p>

### Find a structure in public databases

<p align="center"><img src="docs/screenshots/lookup-pdb.png" width="70%" alt="Find a Structure searching the RCSB PDB for hemoglobin, with entry images"></p>

### Orbitals

Orbitals load straight from ORCA/Gaussian output. Same-named Molden or fchk files are picked up automatically. Occupied orbitals are drawn red/blue and virtual orbitals green/yellow, as solid, transparent, wireframe or point surfaces.

![VibeView showing the HOMO of formaldehyde with the orbital list](docs/screenshots/window-orbitals.png)

<p align="center">
  <img src="docs/screenshots/orbital-homo-solid.png" width="32%" alt="HOMO, solid">
  <img src="docs/screenshots/orbital-lumo-solid.png" width="32%" alt="LUMO, solid">
  <img src="docs/screenshots/orbital-lumo-wireframe.png" width="32%" alt="LUMO, wireframe">
</p>
<p align="center"><sub>Formaldehyde, B3LYP/def2-SVP: HOMO (solid), LUMO (solid) and LUMO (wireframe)</sub></p>

### Vibrations and IR spectra

Pick a mode in the table, or click its peak, and the molecule vibrates. The animation runs on the GPU, so the view stays smooth while you rotate. Spectra use adjustable line shapes and frequency scaling.

![Vibrations tab with the broadened IR spectrum and normal-mode table](docs/screenshots/window-vibrations-ir.png)

### UV-Vis from TD-DFT

![UV-Vis tab with the broadened absorption spectrum and excited-state table](docs/screenshots/window-uvvis.png)

### Proteins and large structures

PDB and mmCIF files open with full connectivity, residue and ligand bond orders, and a cartoon view (Style: Auto picks it for proteins). Merged geometry keeps structures with thousands of atoms responsive. This is chains A and B of hemoglobin (4HHB, 2,392 atoms), coloured by chain, with the hemes in ball and stick and the waters as spheres.

![Hemoglobin 4HHB chains A and B as a cartoon coloured by chain, hemes in ball and stick, waters as spheres](docs/screenshots/window-protein.png)

### Building, command line and xtb

<p align="center">
  <img src="docs/screenshots/periodic-table.png" width="62%" alt="Periodic table picker">
  <img src="docs/screenshots/kekule-naphthalene.png" width="34%" alt="Naphthalene with Kekulé bonds">
</p>

<p align="center">
  <img src="docs/screenshots/console.png" width="58%" alt="Built-in command line">
  <img src="docs/screenshots/xtb-settings.png" width="38%" alt="xtb settings sheet">
</p>
<p align="center"><sub>The periodic table coloured by element category, aromatic rings as Kekulé structures, the built-in command line (⌘⇧C), and the xtb settings sheet with its command preview</sub></p>

## Quick install

Paste this into Terminal:

```sh
curl -fsSL https://raw.githubusercontent.com/ClevinLiju/VibeView/main/scripts/install.sh | bash
```

It downloads the latest release, installs VibeView in `/Applications`, and opens it. If [xtb](https://github.com/grimme-lab/xtb) isn't already on your PATH, in a conda environment or in Homebrew, it asks whether to download the official xtb build. The download is checked against its published SHA-256 before installing. Pass `--with-xtb` or `--no-xtb` to skip the question. It also clears the download quarantine flag, so the first launch shows no Gatekeeper prompt. Requires an Apple Silicon Mac with macOS 14 or later.

Other options:

```sh
# install a specific version
curl -fsSL https://raw.githubusercontent.com/ClevinLiju/VibeView/main/scripts/install.sh | bash -s -- --version v0.3.0
# build from source instead (needs Xcode; also works on Intel Macs)
curl -fsSL https://raw.githubusercontent.com/ClevinLiju/VibeView/main/scripts/install.sh | bash -s -- --from-source
# uninstall
curl -fsSL https://raw.githubusercontent.com/ClevinLiju/VibeView/main/scripts/install.sh | bash -s -- --uninstall
```

To read the script before running it, download it first:
`curl -fsSLO https://raw.githubusercontent.com/ClevinLiju/VibeView/main/scripts/install.sh`, then `less install.sh`, then `bash install.sh`.

## Install from DMG

Download `VibeView-<version>.dmg`, open it and drag VibeView to Applications.

The app is ad-hoc signed (not notarized), so on first launch macOS will warn about it:

- Right-click (or Control-click) VibeView in Applications, choose Open, then Open; or
- System Settings ▸ Privacy & Security ▸ Open Anyway; or
- `xattr -dr com.apple.quarantine /Applications/VibeView.app`

See [docs/INSTALL.md](docs/INSTALL.md) for details.

## Build from source

Requires macOS 14+ and Xcode or the Command Line Tools with Swift 6.

```sh
swift build
swift run VibeView
swift run vibeview-check    # self-checks
scripts/make-app.sh         # dist/VibeView.app
scripts/make-dmg.sh         # dist/VibeView-<version>.dmg
```

## Linux

VibeView also runs natively on Linux (GTK 4 + OpenGL) with the same scientific core. Build and install it with:

```sh
scripts/linux-build.sh && scripts/linux-install.sh
```

See [docs/INSTALL-LINUX.md](docs/INSTALL-LINUX.md) for the required packages, the Swift toolchain and the differences from macOS.

## Optional external programs

VibeView can run calculations if the programs are installed; viewing and building work without them.

- xtb: `conda install -c conda-forge xtb` or `brew install xtb`
- ORCA (installed separately from the ORCA download site)
- Gaussian (commercial, installed separately)

## Developer environment variables

- `VIBEVIEW_SNAPSHOT_DIR`: write window snapshots to this directory
- `VIBEVIEW_SNAPSHOT_DELAY`: delay before taking snapshots
- `VIBEVIEW_GALLERY`: gallery mode
- `VIBEVIEW_SELFTEST`: run the built-in self-test
- `VIBEVIEW_DEBUG_IO`: debug output for file reading

## Project layout

Internal modules keep their `Mol*` prefix:

- `Sources/MolCore`: chemistry model
- `Sources/MolIO`: file formats
- `Sources/MolCommand`: command-line language
- `Sources/MolBuild`: builder tools
- `Sources/MolRender`: SceneKit rendering
- `Sources/MolAnalysis`: orbitals, spectra, symmetry
- `Sources/MolCompute`: xtb runner, PubChem lookup
- `Sources/VibeViewApp`: the app (product `VibeView`)
- `Extensions/QuickLook`: Quick Look preview extension
- `scripts/`: packaging (app bundle, icon, DMG)


## About

VibeView is an independent, clean-room project, not affiliated with or derived from any commercial molecular viewer. Features were designed from public file-format documentation and general chemistry knowledge. The test fixtures under `Sources/MolChecks/TestData` are either hand-written or produced by small ORCA 6.1.1 runs.

The check suite runs with `swift run vibeview-check` (pass a filter to run part of it).
