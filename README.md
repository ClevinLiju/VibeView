<p align="center">
  <img src="docs/icon.png" width="160" alt="VibeView icon: two water molecules forming a W">
</p>

<h1 align="center">VibeView</h1>

<p align="center">A native macOS molecular builder and viewer for computational chemistry.<br>
Sketch a structure, set up a calculation, and explore the results (orbitals, densities, vibrations, spectra, proteins, MD trajectories) in one app.</p>

![Hemoglobin 4HHB chains A and B as a cartoon coloured by chain, hemes in ball and stick, waters as spheres](docs/screenshots/window-protein.png)

**Contents:** [Install](#install) · [Build structures](#build-structures) · [View and compare](#view-and-compare) · [Calculate](#calculate) · [Results](#results) · [Automate](#automate) · [Build from source](#build-from-source)

## Install

Paste this into Terminal:

```sh
curl -fsSL https://raw.githubusercontent.com/ClevinLiju/VibeView/main/scripts/install.sh | bash
```

It downloads the latest release, installs VibeView in `/Applications` and opens it. [xtb](https://github.com/grimme-lab/xtb) is optional and not installed with it; options that need it say "xtb not installed" when you point at them. Requires an Apple Silicon Mac with macOS 14 or later.

<details>
<summary>Other ways to install</summary>

```sh
# an older version: only the newest release stays published, so earlier ones are built from source (needs Xcode)
curl -fsSL https://raw.githubusercontent.com/ClevinLiju/VibeView/main/scripts/install.sh | bash -s -- --from-source --version v0.5.3
# build from source instead (needs Xcode; also works on Intel Macs)
curl -fsSL https://raw.githubusercontent.com/ClevinLiju/VibeView/main/scripts/install.sh | bash -s -- --from-source
# uninstall
curl -fsSL https://raw.githubusercontent.com/ClevinLiju/VibeView/main/scripts/install.sh | bash -s -- --uninstall
```

To read the script first: `curl -fsSLO https://raw.githubusercontent.com/ClevinLiju/VibeView/main/scripts/install.sh`, then `less install.sh`, then `bash install.sh`.

**From the DMG:** download `VibeView-<version>.dmg` from [Releases](https://github.com/ClevinLiju/VibeView/releases), open it and drag VibeView to Applications. The app is ad-hoc signed (not notarized), so on first launch right-click it ▸ Open ▸ Open, or use System Settings ▸ Privacy & Security ▸ Open Anyway, or run `xattr -dr com.apple.quarantine /Applications/VibeView.app`. See [docs/INSTALL.md](docs/INSTALL.md).
</details>

## Build structures

### Sketch in 3D

- **Elements, a periodic table and a fragment library.** Click empty space to place an atom, click a hydrogen to substitute it, or click a heavy atom to replace it in place (an NH₂ fragment on a benzene carbon gives pyridine). ⌥-click an atom to grow a new bonded atom.
- **My Fragments** (top of the library): save the structure or a selection as a fragment (+ or right-click ▸ Save as Fragment…), build one from SMILES, or right-click a built-in fragment ▸ Add to My Fragments. Select one hydrogen before saving to choose where it attaches; a selection cut from a bigger structure attaches where it was cut; right-click ▸ Set Attachment Point… changes it later. Saved in `~/Library/Application Support/VibeView/Fragments/`.
- **Link** bonds any two atoms as single, double or triple; ⌥-click a bond to delete it.
- **Pick** (lasso) and **Shift** move or rotate the selection. Every edit is undoable.
- **Gauge** (⌘6) measures and changes distances, angles and dihedrals. Click the atoms, or right-click ▸ Modify Bond / Angle / Dihedral, and the measurement opens in the right sidebar: drag its slider or type a value, and choose which end moves. The atoms are numbered, the ones that will move are highlighted, and each drag is one undo step. Measurements stay on screen until you remove them.
- **Colours** per atom, per selection or per element (right-click ▸ Colour).
- **Tool cards:** the inspector shows the active tool's controls on top. Shift moves or rotates by exact amounts (Å, degrees) around the origin, the selection's centre or an atom, and can centre the structure or turn its principal axes onto x, y and z; Pick selects by element, whole fragment, one bond further or atom numbers (`1-5, 8`); Orbit looks along an axis; Sketch adds hydrogens or cleans up the geometry; Link and Gauge keep their bond order and measurements there.
- **Auto-optimise while editing** (Structure ▸ Auto-Optimise, the Sketch card, or `autoopt on`): the structure relaxes as you build, and the whole relaxation undoes in one step. With ORCA 7 it uses **SURFF** (ORCA's Simple, Universal and Robust Force Field: every element, polarisable charges, hydrogen and halogen bonds; about 0.15 s per edit for small molecules), with VibeView's bonds as the topology (an edit stops a run that's still going; if a run fails, UFF relaxes that structure and SURFF is tried again after the next edit); otherwise the built-in UFF, which you can watch settle. Atoms moved with the Shift tool stay put. Settings ▸ Auto-Optimise picks the force field, SURFF's optimiser (L-Opt or Opt), convergence (loose, normal, tight) and maximum cycles (1000 by default; ORCA's own limit of 3 per atom often stops L-Opt short), where SURFF runs are saved (`~/calcs/vibeview/surff_runs`), and whether runs that converge are deleted (on by default; failed runs are kept).
- **Coordinates** (View ▸ Show Coordinates, ⌥⌘Z, or `coords`): the structure as XYZ text, a Z-matrix or a table. Copy it, or edit it and press Apply (one undo step): the same atoms move in place, added or removed lines rebuild the structure.

<p align="center"><img src="docs/screenshots/modify-dihedral.png" width="62%" alt="Gauge card editing a dihedral on cis-2-butene with numbered atoms, highlighted moving methyl group and two dihedral planes"></p>

<p align="center"><img src="docs/screenshots/tool-cards.png" width="62%" alt="The Shift tool card in the inspector: translate and rotate by exact amounts, around the origin, the selection or an atom"></p>

<p align="center"><img src="docs/screenshots/my-fragments.png" width="62%" alt="My Fragments at the top of the library sidebar: a pinned benzene, a Boc group made from SMILES and a methyl cut from a structure"></p>

<p align="center"><img src="docs/screenshots/settings-auto-optimise.png" width="56%" alt="Settings ▸ Auto-Optimise: SURFF with ORCA 7.0.0 found, SURFF optimiser (L-Opt, normal convergence, up to 1000 cycles), SURFF runs saved in ~/calcs/vibeview/surff_runs, converged runs deleted"></p>

<p align="center"><img src="docs/screenshots/window-coordinates.png" width="62%" alt="The Coordinates tab showing ibuprofen as XYZ text, with Copy, Open as New Document and Apply"></p>

### Draw in 2D, SMILES and ChemDraw

The **2D panel** (⌥⌘D) shows the structure as a ChemDraw-style skeletal formula with its SMILES.

- Paste a SMILES to draw it, then **Build 3D** (offline, UFF-cleaned): replace the structure, open a new window, or add it as a layer.
- **Edit** is a 2D molecular editor (atoms, bonds, chains, rings, elements, charges, free-text labels, Clean). Press **Render 3D** when you're done, or start from the 3D structure.
- **Atom labels:** the Label tool (or T over an atom) puts any text on an atom, such as R1, Ar or OTs. Labels are kept when you build in 3D, in MOL and SDF files, and in ChemDraw exports; trailing digits can be drawn as subscripts.
- **Tilt 3D** turns the flat drawing into sticks you can rotate.
- Copy or export as **SMILES, ChemDraw (.cdxml), 2D molfile, SVG, PNG or PDF**.
- **Stereochemistry:** `@`/`@@` centres and `/` `\` double bonds in SMILES are kept when building 3D, written back out from 3D structures, and drawn as wedges and hashes (also in ChemDraw and molfile exports).

![Ibuprofen in 3D next to its 2D drawing and SMILES](docs/screenshots/drawing-smiles.png)

<p align="center">
  <img src="docs/screenshots/sketch-editor.png" width="49%" alt="2D editor with paracetamol, tool palette and Render 3D">
  <img src="docs/screenshots/drawing-tilt.png" width="49%" alt="Caffeine's 2D drawing shown as sticks and tilted in 3D">
</p>
<p align="center"><sub>Left: the 2D editor with Render 3D. Right: Tilt 3D.</sub></p>

### Collections

File ▸ **Open Collection…** opens an SDF, SMILES or CSV/TSV file (with a SMILES column) as a grid of 2D drawings or a table. Search names, SMILES and properties, filter by substructure (type a SMILES such as `C(=O)O`), and open any entry in 3D.

### Find a structure online

Search PubChem, the RCSB PDB, ChEMBL, DrugBank (through PubChem), NCI CACTUS or the AlphaFold database (by UniProt accession) by name, CAS number, SMILES or ID; Auto picks the database from what you type. Insert a small molecule into your structure or open it; PDB entries open as their own document. A misspelt name finds the nearest real one ("ibuprofn" → ibuprofen); a class name lists its isomers ("xylene" → o-, m-, p-xylene); an exact hit comes with its close variants (salts, hydrates, stereoisomers) but not labelled isotopologues or long complexes, and machine-made PubChem titles are replaced by the common name.

The other way round, Inspector ▸ **Name** ▸ Identify asks PubChem what the structure on screen is: common and IUPAC name, CAS number, formula, InChIKey and SMILES, with a link to the record. Only the structure is sent; hydrogens are added first to structures that have none. The console has `name`.

<p align="center"><img src="docs/screenshots/lookup-pdb.png" width="62%" alt="Find a Structure searching the RCSB PDB for hemoglobin, with entry images"></p>

## View and compare

Two pills float over the 3D view. The **display pill** (top left) holds the style, hydrogens, labels, every display setting (⋯), and the 2D and Layers panels. The **tool pill** (top right) holds the tools and the Inspector button; the active tool's controls show at the top of the inspector, right below it. **Search** (⌘K) sits in the title bar, and calculations are in the **Calculate** menu. The inspector floats as a rounded card that matches the library sidebar; drag its left edge to resize it.

- **Fine-tune the look** in ⋯ Display: atom size and bond thickness, ambient occlusion (strength, radius), shadows, depth cueing (fog strength and where it starts), depth blur and an outline (width, colour). Sliders appear under each effect while it is on, changes are remembered for new windows, and Reset Look puts them back.
- Styles: ball and stick, tubes, wireframe, space filling (van der Waals radii) and cartoon. **Style: Auto** picks cartoon for proteins and ball and stick otherwise. From 300 atoms the atoms and bonds are drawn as merged meshes with the same detail (a 1,000-atom structure redraws in about 1 ms instead of 24); above 1,200 atoms the atoms are drawn as GPU sphere impostors: perfectly round at any zoom and far lighter than meshed spheres, so proteins, solvated boxes and large supercells stay smooth to rotate. Settings ▸ Viewer ▸ Fast sphere drawing switches back to meshed spheres.
- **Files** (right sidebar ▸ Files): add folders with **+** and browse the structures and calculation outputs in them, subfolders included. Each file shows an icon for what it holds (structure, ensemble, protein, input, output, orbitals, grid, Hessian), tinted by program: blue Gaussian, orange ORCA, teal Q-Chem, pink xtb. Click a file to open it; right-click for Open as Layer, **Convert To** (XYZ, PDB, MOL, SDF, CML, Gaussian, ORCA or Q-Chem input, written next to the file without overwriting; inputs are written exactly as the Calculation Setup sheet would, with its last method, basis, cores and memory), Show in Finder or Remove Folder. The console's `convert opt.log xyz` does the same. The folders are remembered between launches.
- **Drag and drop:** drop structure files on a window to open them (⌥-drop, or drop while Layers is open, to overlay them as layers), a `.vibeview` session to restore it, a SMILES or CSV list to open it as a collection, an MD trajectory to play it on the window's structure, and a folder to add it to Files. The Files sidebar and the Dock icon take folders too, and text dragged from a browser (coordinates or a SMILES) is added to the structure.
- **Copy and paste:** ⌘C in the 3D view copies the selection (or the whole structure) as XYZ, with a molfile for chemistry apps; Edit ▸ Copy SMILES copies the SMILES. ⌘V (or ⌥⌘V from anywhere in the window) pastes bare `C 0.0 0.0 0.0` lines (Gaussian and ORCA geometry blocks included), any structure file's text, or a SMILES. An empty window takes the structure; otherwise the pasted atoms go beside it, selected. **⇧⌘V** pastes over the selected hydrogen (or any atom with one bond): the copied group takes its place, joined where it was cut and turned clear of its neighbours. Right-click ▸ Replace with Copied Group does the same.
- **Big files open in the background:** a large output (tens of MB, such as a CASSCF run with printed orbitals) is read off the main thread while a small "Opening …" card shows its size, how far the read has got, and a Cancel button that stops it; the other windows keep working.
- **Windows come back:** the windows open when you quit reopen on the next launch, with their view and unsaved changes (Settings ▸ General ▸ Reopen windows). After a crash, VibeView offers to restore them.
- **Keyboard shortcuts:** Help ▸ Keyboard Shortcuts (⌘/) lists them all, with a search field.
- **Defaults for results:** Settings ▸ Results sets how orbitals start (isovalue, look, grid quality, colours), the starting isovalues of electron, spin and excited-state densities, how a molecular surface first appears (type, colouring, look, probe radius), and MD playback (whole molecules, drift removal, speed).
- **Progress:** orbitals, densities, surfaces and the wavefunction analysis show a progress bar in the window's status bar, with the percentage, the elapsed time and a button to cancel. Starting a new job clears what a cancelled or failed one left there.
- **Exact values:** the number beside a slider (isovalues, NCI's s, opacity, amplitude, widths, atom size…) is a text field: type a value and press Return.
- **Read-only files:** a calculation output you edit is never autosaved back over itself; closing asks whether to save, and Save writes a format VibeView can write.
- **Gaussian inputs** are written as `.com` (`.gjf` opens too). Saving an input you opened keeps its route, Link 0 lines (`%chk`, `%mem`…), ModRedundant and other sections and any Link1 steps, and replaces only the structure; a moved structure is written as Cartesian coordinates.
- **Ray-traced pictures:** File ▸ Export Image… ▸ **Ray-traced** renders the view with exact spheres and cylinders, soft shadows and ray-traced ambient occlusion, at 1–4× the window size (Draft, Good or Best quality). It runs in the background with a progress bar; a 2800-pixel picture usually takes seconds. Labels and measurements aren't drawn. The console has `export image fig.png width 3000 raytrace samples 64`.
- Ambient occlusion and the corner axes are on by default; materials, background, labels, bond orders, aromatic style (Kekulé, dashed, ring, or ring with dashes; an aromatic bond outside any ring circle stays dashed), depth cueing, orthographic view, a scale bar and hydrogen bonds are in ⋯.
- **Colour-blind-safe colours** and **Never go online** (no lookups, name searches or update checks) are switches in Settings ▸ General. Panel edges follow macOS's Increase Contrast.
- The default **Classic** interface follows macOS light or dark mode; its sidebars carry a colour wash, strongest at the top, whatever is on the desktop behind the window. The colour is slate blue by default; change it in Settings ▸ General ▸ Sidebar colour.
- **Graphite** (Settings ▸ General ▸ Interface): a flat, dark workspace with card panels and 2D drawings on white paper.

<p align="center"><img src="docs/screenshots/display-look.png" width="30%" alt="The ⋯ Display popover: atom size, bond thickness and the effect sliders under each switch"></p>

### Proteins

- Cartoons from the file's helix/sheet records or a simplified DSSP; ligand bond orders are worked out.
- **Sequence** (View ▸ Show Sequence, or `sequence`): the letters of every chain with its helices and strands, residues missing from the model and modified ones marked. Click or drag to select residues in 3D, find a motif (`GXG`, `[ST]XX[DE]`) or a residue number, copy or save FASTA.
- **Biological assemblies** (Inspector ▸ Biomolecule, or `assembly 1`): builds the assembly the file describes from its symmetry operations; `assembly asu` goes back to the coordinates in the file.
- **2D ligand diagram** (View ▸ Ligand Diagram…, or `ligand diagram HEM`): the ligand's skeletal drawing with the residues around it and its hydrogen bonds, salt bridges, metal, stacking and hydrophobic contacts, with distances. Drag the residues, list the contacts, export PDF, PNG or CSV.
- **DNA and RNA** are drawn as a ribbon through the backbone with a rung for each base.
- **Colour by B factor or by AlphaFold confidence** (pLDDT; predicted models use it from the start), with a colour key on the view.
- Chains get their own colours, ligand carbons take their chain's colour, and waters are small spheres.
- **Glycans as 3D-SNFG symbols** on the cartoon: blue cube GlcNAc, green sphere mannose, yellow sphere galactose, red cone fucose, purple diamond sialic acid, orange star xylose…, placed on each sugar ring with grey sticks for the glycosidic links.
- Hover to name the residue ("Water · HOH 301 · A", "GLU 43 · A · OE1").
- **Click** a water, ligand, residue or any part of the ribbon to **focus** it: the view zooms in, the residues around it are drawn as atoms, and polar contacts are drawn as dashed lines.

![A water in hemoglobin focused, with the residues it contacts and dashed hydrogen-bond lines](docs/screenshots/protein-focus.png)

![Hen lysozyme (1HEW) as a cartoon with its bound chitotriose drawn as three blue GlcNAc cubes joined by link sticks](docs/screenshots/protein-glycans.png)

### Molecular surfaces

Inspector ▸ **Surface** (or View ▸ Molecular Surface, or the console's `surface`) wraps the structure, or just the selected atoms, in a surface:

- **Solvent excluded** (the "molecular" surface a 1.4 Å water probe touches), **solvent accessible** (where the probe's centre can go) or **van der Waals**.
- Coloured by **element**, **chain** (or separate molecule), **hydrophobicity** (Kyte–Doolittle, from the PDB residues) or **electrostatics**: the Coulomb potential of the atomic charges picked under Atomic Charges, red negative to blue positive.
- Solid, transparent (the cartoon shows through), mesh or dots. The area and enclosed volume are shown, and the surface follows edits and trajectory frames.

![Hemoglobin αβ dimer inside its solvent-excluded surface coloured by hydrophobicity, with the Surface section of the inspector](docs/screenshots/window-surface.png)

### Layers and RMSD

Overlay conformers, optimisation frames or poses from another program (⇧⌘L). Each layer has its own opacity and tint. **Align** superposes them on heavy atoms or all atoms and reports the RMSD, matching atoms through the bonds when the file order differs and pairing symmetric groups the way that fits best. XYZ and SDF ensembles become one layer per structure.

![Ibuprofen with two overlaid conformers and their RMSD in the Layers panel](docs/screenshots/layers-rmsd.png)

### Molecular dynamics

Open a **GROMACS XTC or TRR**, a **DCD** (CHARMM, NAMD, OpenMM) or an **AMBER mdcrd** trajectory and VibeView finds the structure it belongs to (a same-named or same-sized PDB, GRO or mmCIF in the folder); or open the structure and drop the trajectory on its window (File ▸ Load MD Trajectory…). Multi-frame **GRO** files carry their own atoms.

The **MD** tab plays the frames (loop, a speed slider from 1 to 240 frames per second or Maximum, frame slider; with **V-Sync**, on by default, frames are timed to the display's refresh, up to 120 Hz on ProMotion screens, and skipped when the speed is above what the screen or a large system can show), keeps molecules whole across the periodic box (also when the file itself splits them, in rectangular or triclinic boxes), removes drift by superposing every frame on the first, and charts the **RMSD** or **radius of gyration** (protein Cα atoms, else the solute's heavy atoms); click the chart to jump to a frame. **Use This Frame** makes the frame the structure, to save it or set up a calculation. A trajectory that would need more memory than the limit in Settings ▸ Results (1 GB by default; raise it or turn it off) keeps every 2nd, 3rd… frame: the frames kept are exact, only the time resolution drops. The console's `traj` does all this too (`traj speed 10`, `traj speed max`, `traj vsync off`).

![The MD tab playing a hemoglobin trajectory, with the RMSD chart and the frame slider](docs/screenshots/window-md.png)

### Crystals and periodic structures

Open a crystallographic **CIF** (the symmetry operations are applied to fill the cell), a **VASP POSCAR/CONTCAR** (VASP 4 or 5, direct or Cartesian, selective dynamics) or an **extended XYZ** file with a `Lattice=` line. The unit cell is drawn as a box. Inspector ▸ Unit Cell shows the lengths, angles, volume and density, makes supercells and wraps atoms back into the cell; Structure ▸ Periodic Cell has the same, and the console has `cell` and `supercell 2 2 1`. Crystal structures keep single bonds. Save or convert to `.cif` (P1) or `.vasp` (POSCAR); a molecule written to either is boxed with 10 Å to spare.

### Symmetry

The inspector shows the point group and lists its elements. Tick any combination to draw them (rotation axes as rods, mirror planes as discs); each element is least-squares fitted to the atoms. **Symmetrise** snaps the coordinates to the exact group.

![Benzene (D6h) with the C6 axis, σh and a σv plane drawn](docs/screenshots/symmetry-elements.png)

## Calculate

- Everything is in the **Calculate** menu: New Calculation (⌥⌘C), Conformer Search (GOAT), Optimise with xtb, xtb Settings, Job Queue and Energy Diagram.
- Every calculation is written to **`~/calcs/vibeview`** (one folder per job, e.g. `aspirin-orca-20261209-143012`; change it in Settings ▸ Calculations). Folder and file names VibeView makes use `_` instead of spaces.
- Job setup for **xtb, ORCA, Gaussian and Q-Chem**; the generated input is editable, and "Revert to Generated" undoes your edits. Solvent models: PCM (CPCM in ORCA, ALPB in xtb) and SMD; with ORCA 7 or later, also IEF-PCM through ORCA's MOIST toolkit.
- **Conformer search with ORCA's GOAT**: Calculate ▸ Conformer Search (GOAT)… sets up `! SURFF GOAT` with ORCA 7 (1-butanol: about 40 s on one core), with a switch to GFN2-xTB (`! GFN2-XTB GOAT`, about 5 min; ORCA runs xtb itself, and it is used automatically with ORCA 6). When the run finishes, the final ensemble opens with every conformer and its energy, lowest first; the output stays one click away in the job queue. ORCA's GFN1-xTB (`XTB1`) and GFN-FF are in the method list too.
- An **xtb settings** sheet (GFN level, optimisation level, cycles, solvent, charge/UHF, temperature, threads) with a command preview. Choose where runs are saved and whether `.log` files are deleted after a successful run.
- A **job queue** with a live log viewer (search, follow mode, Reveal in Finder). Outputs open straight back in VibeView. Cancelling a job stops the whole calculation, including the programs it started (ORCA's modules, Gaussian's links). Quitting while calculations run asks whether to stop them, or to let the running ones finish on their own (their results stay in the job folders).
- **Watch an optimisation run:** the window it was started from shows the step, the energy curve and the newest geometry as the calculation goes. The document itself changes only when the job ends. The Dock icon shows that jobs are running, and a notification says when one ends (Settings ▸ Calculations).
- An input that makes the calculation start another program (Gaussian's `External`, ORCA's `ProgExt`, xtb's `--driver`…) is run only after you confirm it.
- After ORCA jobs, orbitals are converted to Molden automatically (`orca_2mkl`); Gaussian input is checked as you type, with a Repair button.

<p align="center">
  <img src="docs/screenshots/xtb-settings.png" width="34%" alt="xtb settings sheet">
  <img src="docs/screenshots/periodic-table.png" width="62%" alt="Periodic table picker">
</p>

## Results

**Reads** Gaussian, ORCA, Q-Chem, xtb, NWChem, GAMESS, GAMESS-UK, DIRAC, VASP (OUTCAR, vasprun.xml), Quantum ESPRESSO, CP2K, Psi4, MOPAC, Turbomole (outputs, `control`, `coord`, `gradient`), Molden, fchk, AIM `.wfn`/`.wfx`, cube, XYZ (extended XYZ cells too), PDB, PDBx/mmCIF, crystal CIF, VASP POSCAR/CONTCAR, GROMACS GRO, MOL and SDF (V2000 and V3000), MOL2, PDBQT and CML, plus XTC, TRR, DCD and AMBER trajectories. Same-named companion files (`.molden.input`, `.hess`, `.fchk`, `.wfn`…) load automatically. **Writes** XYZ, PDB, MOL, SDF, MOL2, CML, CIF, POSCAR, GRO and Gaussian, ORCA and Q-Chem inputs; any readable file converts to these from the Files sidebar or with `convert`.

### Orbitals

Occupied orbitals in red/blue and virtual orbitals in green/yellow, as solid, transparent, **glass**, wireframe or point surfaces, with an energy-level diagram. Glass draws see-through lobes with dark rims and a glossy finish, one hue per kind (pale positive lobe, dark negative one); on a dark background the rims lighten instead, so the lobes still stand out. How see-through glass is, and its two hues, are set in Settings ▸ Results. The isovalue can be a fixed |ψ| or **% density**: the lobes then enclose that share of the orbital's electron (80 % to start), so compact and diffuse orbitals come out alike in size. The shown orbital is named on the 3D view with a ✕ to hide it; clicking it again in the list, Esc, Hide or `orbital off` do the same. **Keep** (or ⌘-click in the list) leaves an orbital on the view in its own colour, so several can be shown together — the bonds of a reaction centre, say; kept orbitals get a colour dot in the list, a ✕ chip on the view, and their colour can be changed in the panel. From the command line: `orbital keep [homo-1]`, `orbital keep off`, `orbital look glass`, `orbital iso 80%` or `orbital iso 0.03`. Orbitals come from the `.fchk`, Molden, `.wfn`/`.wfx` or cube file, or straight from an output that prints its MO coefficients (Gaussian `pop=full`, with `gfinput` or a standard basis set; ORCA `Print[P_MOs]` with `PrintBasis`), so no checkpoint is needed. A companion file of the same run is preferred when there is one, since printed coefficients have only 5–6 decimals. Natural orbitals (CASSCF, MP2 and other correlated densities) keep their fractional occupations ("NO 1.80"), and the HOMO is the highest orbital at least half full.

![VibeView showing the HOMO of formaldehyde with the orbital list](docs/screenshots/window-orbitals.png)

<p align="center">
  <img src="docs/screenshots/orbital-homo-solid.png" width="32%" alt="HOMO, solid">
  <img src="docs/screenshots/orbital-lumo-solid.png" width="32%" alt="LUMO, solid">
  <img src="docs/screenshots/orbital-lumo-wireframe.png" width="32%" alt="LUMO, wireframe">
</p>
<p align="center"><sub>Formaldehyde, B3LYP/def2-SVP: HOMO (solid), LUMO (solid) and LUMO (wireframe)</sub></p>

**Localised orbitals:** switch the Orbitals tab from Canonical to **IBO** or **Pipek–Mezey** (or `orbital localised [ibo|pm]`) and the occupied orbitals are rotated into bonds, lone pairs and cores, each named by where it sits ("C1–O2 bond (2)", "O2 lone pair (1)", "C1 core"). They span the same space, so the density is unchanged; their energies are ⟨F⟩ from the canonical ones. Empty orbitals stay canonical. **IBO** (the default) gives intrinsic bond orbitals, localised on intrinsic atomic orbitals built from the STO-3G minimal basis, so they hardly depend on the basis set (G. Knizia, *J. Chem. Theory Comput.* **9**, 4834 (2013)); it covers H–Kr and works on valence-only wavefunctions (xtb, ECPs), and past Kr VibeView uses Pipek–Mezey and says so. **Pipek–Mezey** localises on Mulliken populations (*J. Chem. Phys.* **90**, 4916 (1989)).

**What an orbital is made of:** rest the pointer on an orbital in the list to see the atoms it sits on and their main angular momentum ("O2 61 % p, C1 22 % p", Mulliken shares); the status line under the picture shows it for the orbital drawn.

![Localised orbitals of formaldehyde: the C–O σ bond, with the Canonical / Localised switch in the Orbitals tab](docs/screenshots/window-localized.png)

### Electron and spin density

Orbitals ▸ **Density** draws the total electron density, the density coloured by the **electrostatic potential** (red negative, blue positive, with the range on the surface in a.u. and kcal/mol), or for open-shell structures the **spin density** (α − β: blue where α electrons are in excess, orange for β), from the `.fchk` or Molden file. The file's own density matrix is used when it has one (correct for ROHF and post-HF densities), otherwise the occupied orbitals. Large orbital and density grids are computed on the GPU (Metal), checked against the CPU result so the surfaces are the same; small ones stay on the CPU, which is quicker for them. The console has `density spin 0.004` and `density esp`.

The same menu draws two bonding pictures from the wavefunction, with analytic density gradients on the GPU:
- **ELF**, the electron localisation function (isovalue 0–1, 0.8 by default): atomic shells, bonds and lone pairs (`density elf 0.85`).
- **NCI**, non-covalent interactions: the reduced density gradient surface (s = 0.5) coloured by sign(λ₂)ρ, blue for hydrogen bonds, green for van der Waals contacts, red for steric clashes (`density nci`).

<p align="center">
  <img src="docs/screenshots/window-nci.png" width="49%" alt="NCI of the water dimer: a blue disc at the hydrogen bond">
  <img src="docs/screenshots/window-elf.png" width="49%" alt="ELF of the water dimer: oxygen lone pairs and O–H bonds">
</p>
<p align="center"><sub>Water dimer, B3LYP-D3/def2-SVP (ORCA 7): NCI (left, the hydrogen bond in blue) and ELF at 0.8 (right)</sub></p>

![Spin density of the OH radical, with the Density picker in the Orbitals tab](docs/screenshots/window-spin-density.png)

![Formaldehyde's electron density coloured by the electrostatic potential: negative at the oxygen, positive at the hydrogens](docs/screenshots/window-esp.png)

### Wavefunction analysis

With a wavefunction loaded, Summary ▸ **Wavefunction** works out the electron count (Tr PS and a numerical integral), frontier orbitals, ⟨S²⟩ for unrestricted runs, the dipole moment, **Mulliken, Löwdin and Becke charges** (plus spin populations for open shells) and **Mayer or Wiberg bond orders**. Click a row to select its atoms, copy the tables, or colour the atoms by any of the computed charges (they join the inspector's Atomic Charges schemes). The console has `wfn` and `wfn charges becke`.

![Summary tab with the wavefunction analysis of formaldehyde beside the calculation overview](docs/screenshots/window-wavefunction.png)

### Vibrations and spectra

Pick a mode, or click its peak, and the molecule vibrates (on the GPU, so rotation stays smooth). IR (%T or absorbance), Raman and UV-Vis with Gaussian, Lorentzian, Voigt or pseudo-Voigt line shapes. Optimisations play back with per-step forces and an energy chart. **Relaxed scans and IRCs** (ORCA and Gaussian) get a profile chart against the scanned bond, angle or dihedral, or the reaction coordinate, with the TS or highest point marked and the barriers from each end; step through the points to see each geometry, copy the data as CSV, or use a geometry. **Follow Orbitals Along the Path** (under the chart, or `orbital path [xtb|orca|gaussian]`) runs a single point at each point: **with xtb** (fast, up to 60 points sampled evenly), or **with ORCA or Gaussian** at a level of theory you choose (it starts from the document's own; 15 points by default), queued in the Job Queue where each run can be watched or cancelled, with the orbitals converted afterwards (orca_2mkl, formchk). It then takes each point's intrinsic bond orbitals and matches them from point to point by overlap, keeping their phase. The orbitals that change most are the ones taking part in the reaction: they are kept on the view in their own colours and follow the point slider, so bonds can be watched breaking and forming (after G. Knizia and J. E. M. N. Klein, *Angew. Chem. Int. Ed.* **54**, 5518 (2015)). The ⋯ menu lists every orbital with how much it changes. Each choice needs its program; a missing one says "not installed" when you point at it. ORCA IRC paths read their geometries from `<job>_IRC_Full_trj.xyz`; Gaussian scans and IRCs take them from the log, and a Gaussian scan without a summary table is plotted against the ModRedundant coordinate measured on each point.

**Circular dichroism:** outputs with rotational or rotatory strengths get **VCD** next to IR and Raman, and **ECD** next to UV-Vis (length or velocity gauge, an energy shift, and the mirror image for the other enantiomer).

**Conformer averages:** with conformers of one molecule open in several windows, **Average…** in the Vibrations, UV-Vis and NMR tabs draws their Boltzmann-weighted spectrum, by G or by E, with each conformer's own spectrum behind it. It refuses to mix different molecules, stereoisomers, charges or levels of theory, and says why.

Every spectrum zooms (pinch, ⌘-scroll, drag across a range, double-click for all of it) and exports as PNG, PDF or CSV.

**Measured spectra:** the Measured… button in the Vibrations and UV-Vis tabs draws your own IR, Raman, VCD, UV-Vis or ECD spectrum over the calculated one, from a JCAMP-DX file (`.dx`, `.jdx`) or two columns of numbers (`.csv`, `.txt`), scaled to the same height if you like.

**Thermochemistry:** the Thermo tab gives ZPE, H, S and G at any temperature, pressure or 1 mol/L standard state, frequency scale, and with or without quasi-RRHO entropies. When conformers of the same molecule are open in other windows it lists their relative free energies and Boltzmann populations. File ▸ Export ▸ **Supporting Information…** writes the coordinates, energies, level of theory and imaginary frequencies of the open calculations as one text for a paper, or as a CSV table.

![The IRC path of HCN ⇌ HNC (ORCA 7, GFN2-xTB) with the transition state marked and the barriers from each end](docs/screenshots/window-irc-profile.png)

![Vibrations tab with the broadened IR spectrum and normal-mode table](docs/screenshots/window-vibrations-ir.png)

![UV-Vis tab with the broadened absorption spectrum and excited-state table](docs/screenshots/window-uvvis.png)

### Excited states

Select a state in the UV-Vis tab to see its main orbital pairs (HOMO → LUMO 98 %…) and draw it: the **difference density** (green where the excitation adds density, blue where it removes it), the **hole and electron** densities with the distance between their centres (large for charge-transfer states), or the main **natural transition orbitals** with their share of the excitation. Works for TD-DFT/TDA/CIS outputs from Gaussian and ORCA together with their `.fchk` or Molden file; `excited 2 hole` does it from the console.

![Formaldehyde's n→π* state: the difference density next to the UV-Vis spectrum and the state's orbital pairs](docs/screenshots/window-excited-state.png)

### NMR

Outputs with NMR shieldings (Gaussian `NMR`, with `spinspin` for couplings; ORCA `NMR` with the SSCC block) open on the **NMR** tab. Shifts are δ = σ_ref − σ, using reference shieldings computed at the same level (B3LYP/def2-SVP and B3LYP/pcSseg-1 are built in, picked from the output's level of theory), generic values, a typed σ_ref, or the output of a reference calculation such as TMS (From File…). Equivalent nuclei (rotating methyls, or all constitutionally equivalent atoms) are averaged, and computed J couplings to ¹H, ¹⁹F and ³¹P split the signals into first-order multiplets at a chosen spectrometer frequency, named over the peaks (dd, J = 7.2, 2.7 Hz), with integrals under ¹H spectra. The spectrum reads right to left and zooms in on a signal; click a peak or a row to select its nuclei, show δ as labels on the atoms, or copy or export the table as CSV. The console has `nmr`, `nmr C` and `nmr labels`.

![NMR tab for ethanol: ¹H spectrum, shift table and δ labels on the atoms](docs/screenshots/window-nmr.png)

### Atomic charges

Outputs that report atomic charges (Mulliken, Löwdin, Hirshfeld, CM5, NBO, APT, ChelpG, MK or xtb) get an **Atomic Charges** section in the inspector. Pick the scheme, colour the atoms on a red–white–blue scale (with a legend and a fixed or automatic range), or show the values as labels. Select one atom to compare its charge across every scheme in the file. View ▸ Charges and the console's `charges loewdin` do the same.

### Energy diagrams

**Energy Diagram** (⌥⌘E, or Calculate ▸ Energy Diagram…) turns a set of output files into a reaction profile. Drop or paste the files, drag them into order and rename the levels; transition states (one imaginary mode) are picked out automatically. Choose electronic energy, E + ZPE, H or G, the units and the zero level, then copy the image or export PNG, PDF or SVG.

## Automate

- **Command line** (⌘⇧C) with history and Tab completion: `open`, `save`, `smiles`, `draw fig.svg`, `layer add`, `rmsd`, `focus`, `symmetry`, `cell`, `supercell`, `surface ses chain`, `density spin`, `excited 1`, `traj play`, `export image fig.png 4k`, `export image fig.png raytrace`, and more (`help` lists them).
- **AI agents (MCP):** turn on Settings ▸ AI Agents and point Claude, Gemini CLI, Codex, LM Studio or any MCP client at the bundled `vibeview-mcp`. Agents can build from SMILES, open files, run commands, read a calculation's results as data, compare structures and take screenshots; what they do shows up in the command line. By default agents can view and build but not save files, start calculations (auto-optimise included) or list folders; switch **Agents can** to **Ask me** to be asked about each such command, or to **Full control** (until VibeView quits, for an hour, or for good). Requests are kept in a log on your Mac. See [AGENTS.md](AGENTS.md).
- **Python:** `vibeview.py` (Settings ▸ AI Agents ▸ Show Python Client) drives the running app from scripts and the terminal, under the same switch.
- **Sessions** (`.vibeview`), File ▸ Open Recent, and **Quick Look** previews in Finder, also for files that Avogadro, ChemDraw or macOS (`.log`) claim; files that aren't structures preview as text, and very large outputs from their first 64 MB.

<p align="center">
  <img src="docs/screenshots/console.png" width="49%" alt="Built-in command line">
  <img src="docs/screenshots/settings-agents.png" width="49%" alt="Settings window, AI Agents section">
</p>

<p align="center"><img src="docs/screenshots/graphite.png" width="80%" alt="Graphite interface with caffeine and its 2D drawing on white paper"></p>
<p align="center"><sub>The Graphite interface style</sub></p>

## Build from source

Requires macOS 14+ and **Xcode** (the Command Line Tools alone lack SwiftUI's macro plugins).

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
swift build
swift run VibeView
swift run vibeview-check    # self-checks (pass a filter to run part of them)
scripts/make-app.sh         # dist/VibeView.app (includes vibeview-mcp and Quick Look)
scripts/make-dmg.sh         # dist/VibeView-<version>.dmg
```

Optional programs for calculations (viewing and building work without them): xtb (`conda install -c conda-forge xtb` or `brew install xtb`), ORCA and Gaussian, installed separately.

<details>
<summary>Project layout and developer variables</summary>

- `Sources/MolCore`: chemistry model, SMILES, 2D depiction, alignment
- `Sources/MolIO`: file formats, MD trajectories
- `Sources/MolBuild`: builder tools, SMILES → 3D
- `Sources/MolRender`: SceneKit rendering
- `Sources/MolAnalysis`: orbitals, densities, molecular surfaces, spectra, protein analysis
- `Sources/MolCompute`: xtb runner, database lookups
- `Sources/MolCommand`: command-line language
- `Sources/VibeViewApp`: the app (product `VibeView`)
- `Sources/VibeViewMCP`: the MCP server (`vibeview-mcp`)
- `Extensions/QuickLook`: Quick Look preview extension
- `scripts/`: packaging (app bundle, icon, DMG)

Environment variables for development: `VIBEVIEW_SNAPSHOT_DIR` and `VIBEVIEW_SNAPSHOT_DELAY` (window snapshots), `VIBEVIEW_README_SHOTS` (documentation screenshots), `VIBEVIEW_AGENTS=1` and `VIBEVIEW_SOCKET` (agent socket), `VIBEVIEW_RESTORE_DIR` and `VIBEVIEW_RESTORE_AUTO` (window restore), `VIBEVIEW_DEBUG_IO`. See [AGENTS.md](AGENTS.md) for more.
</details>

## Updates

Once a day at launch VibeView checks GitHub for a newer release and offers to download it (Later and Skip This Version are there too); VibeView ▸ Check for Updates… checks straight away. Only GitHub's public release list is fetched, and nothing about you or your Mac is sent. Settings ▸ General ▸ Updates turns the automatic check off.

## Reporting problems

If VibeView quits unexpectedly, the next launch offers to report it: **Report on GitHub…** opens a new issue in your browser with the version, macOS and where it crashed filled in, and copies the full crash report (with your home folder hidden) to the clipboard. Nothing is sent until you submit the issue. **Help ▸ Report a Problem…** opens an issue any time, and Settings ▸ General turns the crash offer off.

## About

VibeView is an independent, clean-room project, not affiliated with or derived from any commercial molecular viewer. Features were designed from public file-format documentation and general chemistry knowledge. The test fixtures under `Sources/MolChecks/TestData` are hand-written or produced by small ORCA 6.1.1 runs.

Licensed under the MIT License (see `LICENSE`).
