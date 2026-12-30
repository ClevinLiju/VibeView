<p align="center">
  <img src="docs/icon.png" width="160" alt="VibeView icon: two water molecules forming a W">
</p>

<h1 align="center">VibeView for Windows</h1>

VibeView is a molecular builder and viewer for computational chemistry on Windows. You sketch a structure, set up a calculation and look at the results (orbitals, vibrations, spectra) in one app.

Licensed under the MIT License (see `LICENSE`).

## What's new in 0.9.5

**New**

- **InChI and InChIKey** without going online, **R/S and E/Z labels** on the 3D view and the 2D drawing, and **Invert Centre**. Sulfoxide and P=O stereocentres are kept in SMILES, and atoms can be **isotopes** (²H, ¹³C…; not used for frequencies or thermochemistry). In a few unusual fused ring systems an R/S label can be wrong.
- **Calculation Setup:** hold atoms, bonds, angles or dihedrals fixed, search each program's own solvents or enter one by its dielectric constant, set up the reaction path (IRC), and choose which excited state to optimise. The keywords come from the programs' manuals but have not been run in every program: try a short job first.
- **Crystals:** the components of a disordered structure (the major ones are shown first), thermal ellipsoids at any probability, and a search in the **Crystallography Open Database** (Look Up ▸ COD).
- **Builders** (Build menu): metal complexes with cis/trans, fac/mer and Δ/Λ isomers, a box or shell of 12 solvents at their experimental density, and peptides or B-DNA from a sequence. They are starting structures: optimise or equilibrate them before you use them.
- **Proteins:** superpose two by their sequences (Layers ▸ Protein), and a Ramachandran plot linked to the 3D view. Its regions are approximate and no validation score.
- **Analysis:** a dipole arrow, minima and maxima of the electrostatic potential, density of states, peak labels on spectra, and computed against measured NMR shifts.
- **Cubes:** save orbitals and densities as cube files, and add, subtract or scale volumes on the same grid.
- **Clipping plane** (Display ▸ Clipping) to look inside a structure or surface, also in exported pictures.
- **Updates:** Help ▸ Check for Updates… can download the next version, check it against its checksum and start the installer after asking you. The installer is still not signed.
- **Units:** a notice when the coordinates of an XYZ file look like nm or bohr, with a one-click conversion.
- **Conformers:** populations at 298 K for ORCA's conformer search (GOAT).

**Security**

- At **View & build**, an AI agent could write files, and open files on other computers, with specially written commands. In **Ask me**, allowing a file on another computer gave that request full rights. With Full control, agents could reach VibeView's own folders through a network path. If you let agents use VibeView, please update.

**Fixed**

- **Files:** many damaged files crashed or froze VibeView. DCD trajectories over 341 atoms, trajectories cut off in the last frame, PDB files with more than 99,999 atoms or left-justified names, and more kinds of CSV now open.
- **3D from SMILES:** some molecules with fused rings were built with a wrong stereocentre and no warning, among them dexamethasone, sucrose and naloxone. Rebuild such structures if you made them with an earlier version. When a configuration can't be built, VibeView now says so.
- **Structures:** wrong or missing cis/trans marks in polyenes and rings, isomers that shared one SMILES (inositols, decalins, xylitol and ribitol), rings attached at the wrong atom, pasted pieces that became ions, and a straight water molecule from the SMILES `O`.
- **Calculations:** Gaussian relaxed scans ignored the start value, old xtb results were taken as new, and settings that an opened input can't carry over are now listed.
- **Name lookup** gave benzene for the SMILES of cyclohexane.
- **Interface:** Delete Atom deleted the whole selection, the Files panel stayed empty for whole drives and some folders, picking was off in the orthographic view, and shortcuts acted behind open dialogs.

## What's new in 0.9.1

- **Choose the folder on the cluster for each job:** in Calculation Setup, type its path or browse the cluster's folders. The folder may already exist: files in it are never overwritten, and a job that can't be sent leaves it as it was.
- **Orbitals of more Gaussian outputs:** a checkpoint with another name is found by the output's `%chk` line, and used only if its atoms and energy are the output's. When there are no orbitals, **Choose Checkpoint…** takes any `.chk` or `.fchk`, and **Compute Orbitals…** sets up a single point at the same geometry. For a `.chk` that `formchk` can't read here, such as one from a cluster, VibeView now says what to do.
- **Fixed:** the View menu closed at once and could change the style by itself on smaller screens (styles and interface size are now in submenus). **Convert To** in the Files panel opened in the corner of the window, partly out of sight; it now opens beside its row.

## What's new in 0.9.0

- **More programs:** outputs of **VASP** (OUTCAR, vasprun.xml), **Quantum ESPRESSO** (pw.x), **CP2K**, **Psi4**, **MOPAC** (.out, .arc) and **Turbomole** (also `coord`, `gradient` and `control`): geometry steps with their cells, energies, vibrations, charges and orbital energies, where the file has them. Files without an extension are recognised by name and content; choose All files in the Open dialog to see them.
- **ECD and VCD spectra** from Gaussian and ORCA: length or velocity gauge, mirror image, energy shift, and your measured spectrum on top.
- **NMR spectra with multiplets:** first-order patterns from the computed J couplings with their names (d, J = 7.2 Hz), ¹H integrals, any spectrometer frequency.
- **Conformer averages:** open the outputs of several conformers and see the Boltzmann-weighted IR, Raman, VCD, UV-Vis, ECD or NMR spectrum, with each conformer behind it.
- **Zoom every spectrum** (Ctrl+wheel) and export it as PNG, SVG or CSV.
- **Sequence viewer** (Ctrl+Alt+S): every chain with numbering, secondary structure and the cartoon's colours, unresolved residues in grey. It follows the 3D selection and the other way round, finds motifs (`HXXK`) and copies FASTA.
- **Biological assemblies:** switch between the file's atoms and any assembly it describes, built as real atoms (up to 200,000).
- **Ligand diagram:** a ligand in 2D with the residues around it: hydrogen bonds, salt bridges, metal coordination, stacking, cation–π, halogen bonds and hydrophobic contacts, with PLIP's default criteria. Export as SVG, PNG or CSV.
- **Faster:** wavefunction analysis, localised orbitals, density, ELF and electrostatic potential surfaces of large molecules. Orbital and density surfaces appear 2 to 6 times sooner in most cases, with the same shape: only the part of the grid that the surface passes through is computed. Stepping through the orbital list with the arrow keys follows almost at once.
- **Run on a cluster:** send ORCA, Gaussian, Q-Chem and xtb jobs to a computing cluster with Slurm, PBS Pro/OpenPBS or Torque. Add it in Settings ▸ Clusters, then choose it under Calculation Setup ▸ Run on. Choose the folder on the cluster for each job by typing its path or browsing the cluster's folders (a new one in the cluster's working folder is suggested; files already there are never overwritten). You see and can edit the job script before it is sent; the Job Log follows the job (queue reason, output as it grows), and the results open when it is done. Jobs go on when VibeView is closed; fetch those results from the Job Log after the next start. It uses the OpenSSH of Windows with your SSH key and never asks for a password. AI agents can't reach your clusters.
- **Molecules in File Explorer:** thumbnails of molecule files (XYZ, PDB, CIF, MOL, SDF, MOL2, CML, cube, Molden, fchk, wfn, GRO, VASP `.vasp`, VibeView sessions…), and in the preview pane (Alt+P) a molecule you can turn and zoom. `.log` and `.out` files keep Windows' text preview, and file types that already have thumbnails from another program keep those. Switch it off in Settings ▸ General ▸ File Explorer. The portable version does not add it.
- **The 3D view without a mouse:** F6 goes to it, arrow keys turn it (Shift+arrows now move it), Page Down and Ctrl+arrows go from atom to atom, Space selects. Atoms, selection and measurements are announced to screen readers. F1 lists every key.
- **Fixed:** electrostatic potential maps were wrong with effective core potentials and for xtb; peak heights in NMR plots; false O–O bonds in some PDB ligands; the double bonds of haem.

## What's new in 0.8.5

**New**

- **Q-Chem orbitals:** orbitals are read straight from a Q-Chem output, from `PRINT_ORBITALS TRUE` (best with `MOLDEN_FORMAT TRUE`) or `SCF_FINAL_PRINT 2`. Q-Chem inputs written by VibeView now ask for them.
- **Atom labels in the 2D editor:** write R1, Ar, Boc or any text on an atom (the **AI** button, or T with the pointer on the atom). Labels are kept in MOL files (R groups as `M  RGP`), SVG and CDXML, and `Subscript trailing digits` draws R₁.
- **Live view:** while an optimisation runs, a card over the 3D view shows the step, the energy and its curve, and the molecule moves along. The taskbar shows the progress, and a notification tells you when a calculation has ended while you were in another window.
- **Supporting information:** File ▸ Export Supporting Information… writes level of theory, energies, thermochemistry, imaginary frequencies and coordinates of the open outputs as text or CSV.
- **Measured spectra:** lay a CSV or JCAMP-DX file over the computed IR, Raman or UV-Vis spectrum.
- **DNA and RNA** as ribbons with their bases, **AlphaFold** models by UniProt code or protein name, coloured by confidence (pLDDT), and any PDB file coloured by B-factor.
- **MOL2 and docking files:** MOL2 opens and saves; PDBQT files open on the best pose, with the affinities.
- **Thermochemistry:** 1 mol/L standard state, quasi-RRHO entropies, and Boltzmann populations of the open conformers.
- **Colour-blind-safe colours** (Settings ▸ Appearance), and support for Windows high contrast.
- **AI agents:** the calculation's results as JSON (`vibeview_get_results`), a Python client (`vibeview.py`), progress and cancelling, and **Ask me**, which shows you each restricted command before it runs. Full control now ends when VibeView closes, unless you choose otherwise.
- **Never go online** (Settings ▸ General) turns off every lookup, the update check and the xtb download.

**Fixed**

- Copying a 2D drawing as an image, and the other Copy buttons, no longer fail with "write permission denied".
- A maximised window could turn black behind the panels: it now has a solid background instead of the glass one while it fills the screen.
- Q-Chem vibrations: real outputs were read without their normal modes. Orbital energies printed with symmetry labels (`1 A1`), and restricted open shells, are read correctly too.
- ORCA excited states: open-shell TD-DFT, spin-flip TD-DFT, EOM- and STEOM-CCSD, CASSCF and NEVPT2 states are read, and an excited-state optimisation shows the states of its last geometry instead of those of every step.
- ORCA scans of two or more coordinates open (they stopped with "truncated scan surface table"), and so do outputs without the ORCA banner.
- Molden files from Q-Chem, Molpro, Psi4 and PySCF gave distorted orbitals, because their contraction coefficients were read the way ORCA writes them. VibeView now finds out which kind a file uses. Coordinates marked `(Angs)` are no longer taken for Bohr.
- If the calculation engine crashes, the documents reopen by themselves, with their results and unsaved changes.
- PDB files keep the total charge, and MOL2 files their bond orders.

**Safer**

- VibeView asks before it runs an input that names files on another computer, or an xtb command line that starts other programs.
- The installed app refuses to start if its program files were altered, its page no longer has access to local files, and the xtb download is a fixed version with a checksum.
- Agents can't save scripts, programs or shortcuts, not even with Full control. What they do is kept in `agents.log`.

## Features

The features added in 0.9.5 are listed under What's new above.

- **Sketching:** element tiles, a periodic table, and functional groups for each element, sorted by hybridization. A fragment library, and building a molecule from a Z-matrix.
  - A 2D editor (Ctrl+Alt+K) with rings, chains, wedges and hashes; Render 3D builds the drawing in 3D.
  - **Atom labels:** the **AI** button (or T, or Shift+L, with the pointer on an atom) writes free text on an atom: R1, Ar, OMe… An empty label brings the element back. MOL files keep R groups as `M  RGP`; SVG, CDXML and the 2D panel draw the same labels, with subscripts if you like.
  - Structure from SMILES (Ctrl+Alt+M), offline: @/@@ and / \ stereo is kept when building 3D.
  - Copy, cut and paste fragments (Ctrl+C/X/V). With a terminal atom selected, Paste (or Ctrl+Shift+V) puts the copied fragment in its place: copy a TMS group and paste it over a hydrogen.
  - **My Fragments** at the top of the library sidebar: save the structure or the selection as a fragment, make one from a SMILES, or pin a library fragment (right-click ▸ Add to My Fragments). Right-click a saved fragment to rename it or move its attachment point. The Place tool attaches them like any library fragment.
- **Editing:** link, gauge (distance, angle and dihedral monitors, each with a slider that changes the value live) and selection tools. All edits can be undone.
  - The inspector shows the active tool's card on top. Select ▸ **Move exactly** translates and rotates by exact amounts (Å, degrees) around the origin, the selection's centre or an atom, and can centre the structure or turn its principal axes onto x, y and z. Console: `shift 1 0 0`, `shift rotate 0 0 90 atom 3`, `shift principal`.
  - **Coordinates** (View ▸ Show Coordinates, or `coords`): the structure as XYZ text, a Z-matrix (Gaussian or ORCA style) or a table. Copy it, or edit the text and press Apply (one undo step).
- **Name lookup:** name → structure (search by name, CAS number, SMILES or CID) and structure → name (IUPAC name, common name, SMILES, InChIKey, CAS) through PubChem.
- **Calculations:** job setup for xtb, ORCA, Gaussian and Q-Chem, with or without a molecule in the viewer (paste a geometry or import a .txt, .xyz or input file).
  - Large lists of functionals and basis sets for each program.
  - An input preview you can edit; the edited text is what runs.
  - Nothing is preselected: the input appears once you choose the program, task, method and basis set, and options left blank (cores, memory, solvation…) are not written. For a structure opened from a Gaussian, ORCA or Q-Chem input, the setup shows what that file asks for.
  - A live job log, and a **live view** of optimisations: a card over the 3D view with the step, the energy and its curve, while the molecule moves along. Progress on the taskbar, and a Windows notification when a calculation longer than 10 s ends while you are in another window (Settings ▸ General).
  - Gaussian checkpoints are turned into `.fchk` files with `formchk` automatically. A checkpoint with another name is found by the output's `%chk` line and used only if its atoms and energy are the output's; **Choose Checkpoint…** in the Orbitals tab takes any other. A `.chk` from another computer or Gaussian version has to be converted there.
- **Reading files:** Gaussian, ORCA (5, 6 and 7.0), Q-Chem, xtb, GAMESS-UK, GAMESS (US), NWChem, DIRAC, VASP, Quantum ESPRESSO, CP2K, Psi4, MOPAC, Turbomole, Molden (deMon's Gaussian-style `.mol` files too), fchk, AIM .wfn/.wfx, cube, XYZ (and extended XYZ), PDB, PDBx/mmCIF, MOL and SDF (V2000 and V3000, query atoms and bonds too), MOL2, PDBQT (docking poses with their affinities, best pose first), CML, crystal CIF, VASP POSCAR/CONTCAR and GROMACS GRO, plus XTC, TRR, DCD and AMBER mdcrd MD trajectories. Companion files with the same name (`.molden.input`, `.hess`, `.fchk`, `.wfn`…) load automatically. Orbital surfaces can also come from MO coefficients printed in Gaussian (pop=full), ORCA (Print[P_MOs] or LargePrint, with PrintBasis) and Q-Chem outputs (`PRINT_ORBITALS TRUE` with `MOLDEN_FORMAT TRUE`; without the latter, or with `SCF_FINAL_PRINT 2`, the basis set must be printed or a common one). Big outputs (tens of MB, such as a CASSCF run with printed orbitals) open in a second or two: the ORCA, Gaussian, Q-Chem and NWChem readers search and split the text byte by byte; while they are read a small "Opening …" card shows the file name, size and progress, with Cancel.
- **Display:**
  - The **⋯** button at the top left of the view opens the Display popover: scene, background, material, labels, atom colours, atom size, bond thickness, bond orders, and the effects (ambient occlusion, shadows, depth cueing…), each with its sliders under the switch.
  - Ball-and-stick, spacefill and Kekulé bonds.
  - Protein cartoon with helices and sheets; DNA and RNA as ribbons with their bases.
  - Orbitals and density surfaces.
  - Big structures (above 1,200 atoms) draw their atoms as GPU sphere impostors: exactly round at any zoom and much lighter than meshed spheres (Settings ▸ Viewer ▸ Fast sphere drawing turns this off).
  - Each open document keeps its own camera.
  - Light gray background by default, as on macOS.
  - Colour-blind-safe colours for surfaces, charts, chains and confidence (Settings ▸ Appearance), and Windows high contrast.
  - Hydrogen bonds and other contacts drawn as dashed lines.
  - Symmetry elements (axes, mirror planes, inversion centre) drawn in 3D, each with its own checkbox.
  - A 2D structure panel with stereo wedges, SMILES and SVG/CDXML/MOL export.
  - A sidebar colour wash (slate blue by default, set in the inspector).
- **Collections:** File ▸ Open Collection… shows an SDF, SMILES or CSV file as a grid or table, with search and a substructure filter; double-click opens an entry in 3D.
- **Energy diagrams** (Ctrl+Alt+E): order output files into a reaction profile, with automatic TS detection, E/ZPE/H/G, units, and PNG/PDF/SVG export.
- **Files browser:** the right sidebar has an Inspector | Files switch; add folders (or drop them on the window), click a file to open it, right-click for Open as Layer, Convert To (XYZ, PDB, MOL, SDF, MOL2, CML, crystal CIF, VASP POSCAR or a Gaussian, ORCA or Q-Chem input, written next to the file without overwriting) or Show in Explorer. Inputs are written like Calculation Setup writes them. Each file has an icon for what it holds, tinted by program (Gaussian, ORCA, Q-Chem, xtb); `.out`/`.log` files are told apart by content. Console: `convert <file> <format|out.ext>`.
- **Copy, paste and drop:** Ctrl+C copies the selection or the whole structure; Edit ▸ Copy As gives XYZ, a molfile or SMILES. Ctrl+V pastes fragments, bare coordinates, SMILES or the text of a structure file or output. Dropped folders join the Files sidebar, `.smi`/`.csv` lists and SDF libraries open as collections, sessions open, dragged text becomes a structure; Shift+drop adds layers.
- **Start:** VibeView starts with an empty document; Settings ▸ General ▸ At start ▸ Reopen last documents brings back the documents open at quit instead. After a crash VibeView offers to restore them. Help ▸ Keyboard Shortcuts (Ctrl+/ or F1) lists every shortcut.
- **Proteins:** click a residue, ligand or water to focus on it with its neighbours and dashed polar contacts; residue names on hover; waters as spheres. **AlphaFold** models open by UniProt code or protein name, coloured by confidence (pLDDT); the Display popover colours any PDB file by B-factor.
- **Layers:** overlay conformers, optimisation frames or poses from another program (Ctrl+Alt+O). Each layer has its own opacity and tint. Align superposes them on heavy atoms or all atoms and reports the RMSD, matching atoms through the bonds when the file order differs and pairing symmetric groups the way that fits best. XYZ and SDF ensembles become one layer per structure.
- **Analysis:** vibrations and IR/Raman spectra, point-group detection, hydrogen bonds and a Z-matrix view.
  - **Measured spectra:** Overlay measured… in the Vibrations and UV-Vis tabs lays a CSV or JCAMP-DX file over the computed spectrum, scaled to it or as measured.
  - **Thermochemistry** at the temperature and pressure you type, or for 1 mol/L, with quasi-RRHO entropies if you want them; with several conformers open, ΔG and Boltzmann populations.
- **Supporting information:** File ▸ Export Supporting Information… collects level of theory, energies, thermochemistry, imaginary frequencies and Cartesian coordinates of the open outputs, as text or CSV.
- **Exact values:** the number beside a slider is a text field: type a value and press Enter.
- **Safe saving:** calculation outputs are never saved over themselves; Save asks for a new file. Saving a Gaussian input you opened keeps its route, Link 0 lines, ModRedundant and other sections and Link1 steps, and replaces only the structure.
- **Gaussian .com files:** Windows runs `.com` files as programs, so VibeView writes `.gjf` and is not the default program for `.com`. It still opens them (File ▸ Open, or drop them on the window), and File ▸ **Convert Gaussian .com to .gjf…** makes `.gjf` copies of the files you drop on it.
- **Files from other people:** a session or an ORCA input that leads to a file on another computer is not followed there without asking, and running a Gaussian or ORCA input that can start other programs (`External`, `ExtOpt`…) asks first.
- **What goes online:** nothing about your structures, unless you look one up or let an AI agent work with VibeView (what it reads goes to its provider): a name search or **Identify** sends the name or the structure to the database you chose (PubChem, ChEMBL, RCSB PDB, Crystallography Open Database…). Once a day VibeView asks GitHub for a newer version (Settings turns this off); it downloads one only when you choose Download and Install. **Settings ▸ General ▸ Never go online** stops all of it, for agents too. Crash reports are opened in the browser for you to read, and nothing is sent by itself.
- **Quitting with calculations running** asks whether to stop them or to quit once they have finished.
- **Atomic charges:** outputs with Mulliken, Löwdin, Hirshfeld, CM5, NBO, APT, ChelpG, MK, ESP or xtb charges get an Atomic charges section in the inspector: pick the scheme, colour the atoms red–white–blue with a legend and a fixed or automatic range, show the values as labels, compare one atom (or every atom, copied as CSV) across schemes. View ▸ Charges and the console's `charges loewdin` do the same.
- **Molecular surfaces:** Inspector ▸ Surface (or View ▸ Molecular Surface, or the console's `surface`) wraps the structure, or just the selected atoms, in a **solvent-excluded** (what a 1.4 Å water probe touches), **solvent-accessible** (where the probe's centre can go) or **van der Waals** surface, coloured by **element**, **chain** (or separate molecule), **hydrophobicity** (Kyte–Doolittle, from the PDB/mmCIF residues) or **electrostatics** (the Coulomb potential of the atomic charges picked under Atomic charges, red negative to blue positive), drawn solid, transparent, as a mesh or as dots, with its area and enclosed volume. The probe radius can be changed; the surface follows edits; long ones show progress and can be cancelled. Console: `surface ses chain`, `surface sas transparent`, `surface off`.
- **Orbitals:** occupied orbitals in red/blue and virtual orbitals in green/yellow, as solid, transparent, **glass**, wireframe or point surfaces, with an energy-level diagram. Glass draws see-through lobes with dark rims and a glossy finish, one hue per kind (pale positive lobe, dark negative one); on a dark background the rims lighten instead. How see-through glass is, and its two hues, are set in Settings ▸ Results. The isovalue can be a fixed |ψ| or **% density**: the lobes then enclose that share of the orbital's electron (80 % to start), so compact and diffuse orbitals come out alike in size. The shown orbital is named on the 3D view with a ✕ to hide it; clicking it again in the list, Esc, Hide or `orbital off` do the same. **Keep** (or Ctrl+click in the list) leaves an orbital on the view in its own colour, so several can be shown together; kept orbitals get a colour dot in the list, a ✕ chip on the view, and their colour can be changed in the panel. They are saved with a session. Console: `orbital keep homo-1`, `orbital keep off`, `orbital look glass`, `orbital iso 80%`, `orbital iso 0.03`.
- **Localised orbitals:** switch the Orbitals tab from Canonical to **IBO** or **Pipek–Mezey** (or `orbital localised [ibo|pm]`) and the occupied orbitals are rotated into bonds, lone pairs and cores, each named by where it sits ("C1–O2 bond (2)", "O2 lone pair (1)", "C1 core"). They span the same space, so the density is unchanged; their energies are ⟨F⟩ from the canonical ones. Empty orbitals stay canonical. **IBO** (the default) gives intrinsic bond orbitals, localised on intrinsic atomic orbitals built from the STO-3G minimal basis, so they hardly depend on the basis set (G. Knizia, *J. Chem. Theory Comput.* **9**, 4834 (2013)); it covers H–Kr and works on valence-only wavefunctions (xtb, ECPs), and past Kr VibeView uses Pipek–Mezey and says so. **Pipek–Mezey** localises on Mulliken populations (*J. Chem. Phys.* **90**, 4916 (1989)).
- **What an orbital is made of:** rest the pointer on an orbital in the list to see the atoms it sits on and their main angular momentum ("O2 61 % p, C1 22 % p", Mulliken shares); the status line of the Orbitals tab shows it for the orbital drawn.
- **Orbitals along a reaction path:** for IRCs, relaxed scans and other multi-step outputs, **Follow Orbitals Along the Path** (or `orbital path [xtb|orca|gaussian]`) runs a single point at each point: **with xtb** (fast, up to 60 points sampled evenly), or **with ORCA or Gaussian** at a level of theory you choose (15 points by default), as a job that can be watched or cancelled, with the orbitals converted afterwards (orca_2mkl, formchk). It then takes each point's intrinsic bond orbitals and matches them from point to point by overlap, keeping their phase. The orbitals that change most are the ones taking part in the reaction: they are kept on the view in their own colours and follow the point slider, so bonds can be watched breaking and forming (after G. Knizia and J. E. M. N. Klein, *Angew. Chem. Int. Ed.* **54**, 5518 (2015)). Each choice needs its program; a missing one says "not installed" when you point at it.
- **Electron and spin density:** Orbitals ▸ **Density** draws the total electron density (optionally coloured by the electrostatic potential) or, for open-shell structures, the **spin density** (α − β: blue where α electrons are in excess, orange for β), from the `.fchk` or Molden file. The file's own density matrix is used when it has one (correct for ROHF and post-HF densities), otherwise the occupied orbitals. Console: `density spin 0.004`.
- **Excited states:** select a state in the UV-Vis tab to see its main orbital pairs (HOMO → LUMO 98 %…) and draw it: the **difference density** (green where the excitation adds density, blue where it removes it), the **hole and electron** densities with the distance between their centres (large for charge-transfer states), or the main **natural transition orbitals** with their share of the excitation. Works for TD-DFT/TDA/CIS outputs from Gaussian and ORCA together with their `.fchk` or Molden file (or a Gaussian log with pop=full); long grids show progress and can be cancelled. Console: `excited 2 hole`, `excited 1 nto`.
- **Molecular dynamics:** open a **GROMACS XTC or TRR**, a **DCD** (CHARMM, NAMD, OpenMM) or an **AMBER mdcrd** trajectory and VibeView finds the structure it belongs to (a same-named or same-sized PDB, GRO or mmCIF in the folder); or open the structure and drop the trajectory on its window (File ▸ Load MD Trajectory…). Multi-frame **GRO** files carry their own atoms. The **MD** tab plays the frames (loop, a speed slider from 1 to 240 frames per second or as fast as it goes, frame slider), keeps molecules whole across the periodic box (also when the file itself splits them, in rectangular or triclinic boxes), removes drift by superposing every frame on the first, and charts the **RMSD** or **radius of gyration** (protein Cα atoms, else the solute's heavy atoms); click the chart to jump to a frame. **Use This Frame** makes the frame the structure, to save it or set up a calculation. A trajectory that would need more memory than the limit in Settings ▸ Results (1 GB by default; raise it or turn it off) keeps every 2nd, 3rd… frame: the frames kept are exact, only the time resolution drops. The console's `traj` does all this too (`traj load run.xtc`, `traj 120`, `traj play`, `traj speed 10`, `traj whole on`, `traj align on`, `traj use`).
- **Crystals:** CIF (symmetry expanded), POSCAR/CONTCAR and extended XYZ open with their unit cell drawn; Inspector ▸ Unit Cell shows a, b, c, α, β, γ, volume and density, builds supercells and wraps atoms into the cell. Console: `cell`, `supercell 2 2 1`.
- **Export:** XYZ, PDB, MOL/SDF, MOL2, CML, crystal CIF (P1), VASP POSCAR, Gaussian/ORCA/Q-Chem inputs and Molden. Images, and animated GIFs of optimisation trajectories and vibrations. File ▸ Export Image… (Ctrl+E) ▸ **Ray-traced** renders the view with exact spheres and cylinders, soft shadows and ambient occlusion (Draft, Good or Best), in the background with a progress bar; text labels are not drawn. Console: `export image fig.png width 3000 raytrace samples 64`.
- **Command line:** a built-in console with history and Tab completion (`open`, `save`, `smiles`, `inchi`, `stereo`, `layer`, `rmsd`, `convert`, `charges`, `orbital`, `cell`, `supercell`, `surface`, `density`, `excited`, `traj`, `export`…; `help` lists them).
- **AI agents (MCP):** Claude Code, Claude Desktop, Gemini CLI, Codex CLI, Cursor, LM Studio and other MCP clients can drive VibeView through the bundled `vibeview-mcp` server (see [Driving VibeView from an AI agent](#driving-vibeview-from-an-ai-agent-mcp)), and Python scripts through `vibeview.py`.

## Screenshots

The screenshots show the dark interface, the first seven in VibeView 0.8.5 and the others in 0.7.0.

![HOMO of p-divinylbenzene drawn from a Q-Chem output, with the orbital energies below](docs/screenshots/orbital-qchem.png)
*Q-Chem orbitals: the HOMO of p-divinylbenzene, read from the job's output alone (a test output of the [cclib](https://github.com/cclib/cclib) project).*

![The 2D editor with the labels R1, R2, Ar and R' on a benzamide](docs/screenshots/atom-labels.png)
*Atom labels: R groups and any other text on the atoms of a 2D drawing.*

![An xtb optimisation with the live card over the 3D view](docs/screenshots/live-view.png)
*Live view: an xtb optimisation at step 91, with the energy curve, while the molecule follows.*

![The supporting information dialog with level of theory, energies and coordinates](docs/screenshots/supporting-info.png)
*Supporting information: energies, thermochemistry and coordinates of the open outputs, ready to paste or save.*

![A measured curve over the computed IR spectrum of formaldehyde](docs/screenshots/measured-spectrum.png)
*Measured spectra: a JCAMP-DX file (orange, a made-up example) over the computed IR spectrum of formaldehyde.*

![The Dickerson dodecamer (PDB 1BNA) as ribbons with bases](docs/screenshots/dna.png)
*DNA: the B-DNA dodecamer (PDB 1BNA) as ribbons with its bases and waters.*

![The AlphaFold model of human p53 coloured by confidence, with the colour key](docs/screenshots/alphafold.png)
*AlphaFold: the predicted structure of human p53 (UniProt P04637), coloured by confidence, with the colour key in the Display popover.*

![Formaldehyde HOMO drawn as an orbital surface, with the orbital energy diagram below](docs/screenshots/orbital.png)
*Orbitals: the HOMO of formaldehyde from an ORCA TD-DFT run, with the energy level diagram and surface controls.*

![Formaldehyde normal modes with the simulated IR spectrum](docs/screenshots/vibrations.png)
*Vibrations: normal modes from an ORCA frequency job, each with its character, and the broadened IR spectrum.*

![Crambin (PDB 1CRN) drawn as a protein cartoon](docs/screenshots/protein.png)
*Proteins: crambin (PDB 1CRN) as a cartoon with helices and sheets.*

![Haemoglobin focused on a heme group with dashed polar contacts](docs/screenshots/protein-focus.png)
*Protein focus: a heme of haemoglobin (PDB 4HHB) with its neighbouring residues and dashed polar contacts with distances.*

![The MD tab with a water box trajectory, playback controls and the radius of gyration chart](docs/screenshots/md-trajectory.png)
*Molecular dynamics: a GROMACS XTC trajectory on its GRO structure in the MD tab, with the frame slider, speed, whole molecules, drift removal and the radius of gyration over time.*

![Two toluene conformers overlaid as layers and aligned, with their RMSD](docs/screenshots/layers-rmsd.png)
*Layers: two toluene conformers with shuffled atom order, matched through the bonds, aligned on heavy atoms and shown with their RMSD.*

![Caffeine with its 2D structure enlarged, SMILES and export buttons](docs/screenshots/structure-2d.png)
*2D structure: the depiction of caffeine with its SMILES, ready to copy or save as SVG, CDXML or MOL.*

![The 2D editor with L-alanine drawn with a wedge](docs/screenshots/sketch-editor.png)
*2D editor: L-alanine with its stereo wedge; Render 3D builds it in the viewer.*

![Toluene with a TMS group pasted in place of the para hydrogen](docs/screenshots/clipboard-tms.png)
*Fragments: a TMS group copied from phenyltrimethylsilane and pasted over the para hydrogen of toluene.*

![My Fragments in the library sidebar with a pinned benzene, a Boc group made from SMILES and a methyl saved from a structure](docs/screenshots/my-fragments.png)
*My Fragments: a pinned benzene, a Boc group made from SMILES and a methyl saved from ethanol; the Boc group has just been attached in place of a hydrogen.*

![Benzene with its D6h symmetry elements drawn in 3D and listed with checkboxes](docs/screenshots/symmetry-elements.png)
*Symmetry: the D6h elements of benzene (C6, C2 axes, mirror planes, inversion centre, S6), each with its own checkbox.*

![Ethanol measurements with a slider for each distance, angle and dihedral](docs/screenshots/gauge-sliders.png)
*Gauge: every measurement has a slider in the Gauge card that changes the bond, angle or dihedral live; here the H–C–C–O dihedral was set to 60°.*

![The Move exactly section of the Select tool card, rotating a selected methyl group by 120° about z](docs/screenshots/tool-cards.png)
*Tool cards: Select ▸ Move exactly translates or rotates the selection by exact amounts around the origin, its centre or an atom; here a methyl group of ethanol is about to turn 120° about z.*

![The Coordinates tab showing ibuprofen as XYZ text, with Copy, Open as New Document and Apply](docs/screenshots/coordinates.png)
*Coordinates: ibuprofen as XYZ text, ready to copy or edit and apply, with the Z-matrix tools beside it.*

![Acetic acid dimer with its two hydrogen bonds drawn as dashed lines](docs/screenshots/hydrogen-bonds.png)
*Hydrogen bonds: the acetic acid dimer, with its two O–H···O bonds drawn dashed.*

![The Display popover open over ibuprofen: scene, material, labels, atom size, bond thickness and the effect switches with their sliders](docs/screenshots/display-look.png)
*Display: the ⋯ popover with the look of the scene (background, material, atom size, bond thickness, bond orders) and the effects, each with its sliders.*

![Haemoglobin rendered by the ray tracer: cartoon chains, hemes and waters with soft shadows](docs/screenshots/raytraced.png)
*Ray-traced export: haemoglobin (PDB 4HHB) from File ▸ Export Image… ▸ Ray-traced (1600 px wide, 32 samples per pixel; cropped).*

![A SMILES collection shown as a grid of 2D drawings](docs/screenshots/collection.png)
*Collections: a SMILES file as a grid, with search, substructure filter and a preview of the selected entry.*

![Energy diagram for the HCN to HNC isomerisation](docs/screenshots/energy-diagram.png)
*Energy diagram: HCN → TS → HNC from three Gaussian outputs, ΔG in kcal/mol, the transition state found from its imaginary frequency.*

![The Files browser in the right sidebar with the test-data folder and its ORCA subfolder open](docs/screenshots/files-browser.png)
*Files browser: folders in the right sidebar (here the repository's test data, with the ORCA folder open); click an output to open it.*

![Calculation Setup dialog with an editable ORCA input for ethanol](docs/screenshots/calculation.png)
*Calculations: ORCA job setup for ethanol, with the input file you can edit before it runs.*

## Driving VibeView from an AI agent (MCP)

VibeView ships an MCP server, `vibeview-mcp`, so an AI agent can build molecules from SMILES, open files, run console commands, take screenshots, draw 2D structures, read the structure as XYZ/MOL/SDF/PDB/CML/GJF/SMILES/CDXML and a calculation's results as JSON, and compare conformers by RMSD.

1. Turn it on in **Edit ▸ AI Agents…** ("Allow AI agents to control VibeView"). The dialog shows the server path and copies ready-made configs for Claude Code, Claude Desktop, Gemini CLI, Codex CLI, Cursor and LM Studio.
2. Choose what agents can do: **View & build** (the default; saving, exporting, calculations and closing documents are refused), **Ask me** (VibeView shows you each of those commands and runs it if you allow it) or **Full control** (until VibeView closes, for an hour, or always).
3. Every agent action shows up in the console as `agent › …` and in the status bar, and is kept in `agents.log` (Help ▸ Open Logs Folder).
4. Python scripts can do the same with `vibeview.py`, which comes with VibeView: `vibeview.VibeView().load_smiles("CCO")`.

The app listens only on a named pipe for your Windows user, with a token in your profile; nothing listens on the network. If VibeView is not running, the MCP server starts it. Tools, commands and the wire protocol are in [AGENTS.md](AGENTS.md).

## Reporting problems

If VibeView quits unexpectedly (or its engine or window process crashes), the next start offers to report it: **Report on GitHub…** opens a new issue in your browser, marked `[Windows]`, with the version, Windows and a short log excerpt filled in, and copies the full report to the clipboard. Your user name, profile folder and computer name are hidden. Nothing is sent until you submit the issue, and you can edit it first. **Help ▸ Report a Problem…** opens an issue any time, and Settings ▸ General turns the crash offer off.

## Install

Requires 64-bit Windows 10 or 11.

1. Download `VibeView-Setup-<version>.exe` from the GitHub Releases page and run it. It installs per user, so no administrator rights are needed. The installer is not code-signed, so SmartScreen may warn you: choose More info ▸ Run anyway.
2. Start VibeView from the Start menu or the desktop shortcut.
3. To uninstall, go to Settings ▸ Apps ▸ Installed apps ▸ VibeView ▸ Uninstall.

The installer includes the Swift and Visual C++ runtimes. External programs (xtb, ORCA, Gaussian, Q-Chem) are installed separately; their locations can be set in Program Locations.

## Building from source

```powershell
scripts\windows\install-prereqs.ps1   # Swift toolchain, Visual Studio build tools, Node.js
scripts\windows\build.ps1             # engine, self-checks, front end, installer in windows\dist\
```

Front-end development commands (run inside `windows\`) are listed in [windows/README.md](windows/README.md).

## Checks

```powershell
scripts\windows\check.ps1 -SelfTest   # builds once, then runs the chemistry checks and the engine self-test in parallel
```

## Layout

- `windows/`: the Electron + three.js desktop app.
- `Sources/VibeViewEngine`: the headless Swift engine (`vibeview-engine.exe`) the app talks to over JSON on stdio. [docs/WINDOWS_PROTOCOL.md](docs/WINDOWS_PROTOCOL.md) defines the protocol.
- `Sources/MolCore`, `MolIO`, `MolBuild`, `MolAnalysis`, `MolCompute`, `MolCommand`, `MolSIMD`: the chemistry libraries.
- `Sources/MolChecks`: self-checks (`molscope-check`).
- `scripts/windows/`: build, staging and prerequisite scripts.
- [docs/WINDOWS.md](docs/WINDOWS.md): architecture and build details.

## Releasing

1. Bump the number in `VERSION`, `windows/package.json` and `windows/package-lock.json`.
2. Commit, then tag: `git tag windows-vX.Y.Z && git push origin windows-vX.Y.Z`.
3. The GitHub Actions workflow (`.github/workflows/windows.yml`) runs the checks, builds the installer and makes a draft release with it, the zip and their checksums. Publish the draft on GitHub, without "Set as the latest release".
