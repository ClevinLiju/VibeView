<p align="center">
  <img src="docs/icon.png" width="160" alt="VibeView icon: two water molecules forming a W">
</p>

<h1 align="center">VibeView for Windows</h1>

VibeView is a molecular builder and viewer for computational chemistry on Windows. You sketch a structure, set up a calculation and look at the results (orbitals, vibrations, spectra) in one app.

Licensed under the MIT License (see `LICENSE`).

## Features

- **Sketching:** element tiles, a periodic table, and functional groups for each element, sorted by hybridization. A fragment library, and building a molecule from a Z-matrix.
- **Editing:** link, gauge (distance, angle and dihedral monitors, each with a slider that changes the value live) and selection tools. All edits can be undone.
- **Name lookup:** name → structure (search by name, CAS number, SMILES or CID) and structure → name (IUPAC name, common name, SMILES, InChIKey, CAS) through PubChem.
- **Calculations:** job setup for xtb, ORCA, Gaussian and Q-Chem, with or without a molecule in the viewer (paste a geometry or import a .txt, .xyz or input file).
  - Large lists of functionals and basis sets for each program.
  - An input preview you can edit; the edited text is what runs.
  - A live job log.
  - Gaussian checkpoints are turned into `.fchk` files with `formchk` automatically.
- **Reading files:** Gaussian, ORCA, Q-Chem, xtb, GAMESS-UK, GAMESS (US), NWChem, DIRAC, Molden, fchk, AIM .wfn/.wfx, cube, XYZ, PDB, MOL, SDF and CML. Companion files with the same name (`.molden.input`, `.hess`, `.fchk`, `.wfn`…) load automatically. Orbital surfaces can also come from MO coefficients printed in Gaussian (pop=full) and ORCA outputs.
- **Display:**
  - Ball-and-stick, spacefill and Kekulé bonds.
  - Protein cartoon with helices and sheets.
  - Orbitals and density surfaces.
  - Each open document keeps its own camera.
  - Light gray background by default, as on macOS.
  - Hydrogen bonds and other contacts drawn as dashed lines.
  - Symmetry elements (axes, mirror planes, inversion centre) drawn in 3D, each with its own checkbox.
  - A 2D structure panel with SMILES and SVG/CDXML/MOL export.
- **Layers:** overlay conformers, optimisation frames or poses from another program (Ctrl+Alt+O). Each layer has its own opacity and tint. Align superposes them on heavy atoms or all atoms and reports the RMSD, matching atoms through the bonds when the file order differs and pairing symmetric groups the way that fits best. XYZ and SDF ensembles become one layer per structure.
- **Analysis:** vibrations and IR/Raman spectra, point-group detection, hydrogen bonds and a Z-matrix view.
- **Export:** XYZ, PDB, MOL/SDF, CML, Gaussian/ORCA/Q-Chem inputs and Molden. Images, and animated GIFs of optimisation trajectories and vibrations.
- **Command line:** a built-in console with history and Tab completion.

## Screenshots

![Formaldehyde HOMO drawn as an orbital surface, with the orbital energy diagram below](docs/screenshots/orbital.png)
*Orbitals: the HOMO of formaldehyde from an ORCA TD-DFT run, with the energy level diagram and surface controls.*

![Formaldehyde normal modes with the simulated IR spectrum](docs/screenshots/vibrations.png)
*Vibrations: normal modes from an ORCA frequency job, each with its character, and the broadened IR spectrum.*

![Crambin (PDB 1CRN) drawn as a protein cartoon](docs/screenshots/protein.png)
*Proteins: crambin (PDB 1CRN) as a cartoon with helices and sheets.*

![Two toluene conformers overlaid as layers and aligned, with their RMSD](docs/screenshots/layers-rmsd.png)
*Layers: two toluene conformers with shuffled atom order, matched through the bonds, aligned on heavy atoms and shown with their RMSD.*

![Caffeine with its 2D structure enlarged, SMILES and export buttons](docs/screenshots/structure-2d.png)
*2D structure: the depiction of caffeine with its SMILES, enlarged from the inspector section, ready to copy or save as SVG, CDXML or MOL.*

![Benzene with its D6h symmetry elements drawn in 3D and listed with checkboxes](docs/screenshots/symmetry-elements.png)
*Symmetry: the D6h elements of benzene (C6, C2 axes, mirror planes, inversion centre, S6), each with its own checkbox.*

![Ethanol measurements with a slider for each distance, angle and dihedral](docs/screenshots/gauge-sliders.png)
*Gauge: every measurement has a slider that changes the bond, angle or dihedral live; here the H–C–C–O dihedral was set to 60°.*

![Acetic acid dimer with its two hydrogen bonds drawn as dashed lines](docs/screenshots/hydrogen-bonds.png)
*Hydrogen bonds: the acetic acid dimer, with its two O–H···O bonds drawn dashed on the light gray background.*

![Calculation Setup dialog with an editable ORCA input for ethanol](docs/screenshots/calculation.png)
*Calculations: ORCA job setup for ethanol, with the input file you can edit before it runs.*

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
swift run molscope-check            # chemistry self-checks
swift run vibeview-engine --selftest
```

## Layout

- `windows/`: the Electron + three.js desktop app.
- `Sources/VibeViewEngine`: the headless Swift engine (`vibeview-engine.exe`) the app talks to over JSON on stdio. [docs/WINDOWS_PROTOCOL.md](docs/WINDOWS_PROTOCOL.md) defines the protocol.
- `Sources/MolCore`, `MolIO`, `MolBuild`, `MolAnalysis`, `MolCompute`, `MolCommand`, `MolSIMD`: the chemistry libraries.
- `Sources/MolChecks`: self-checks (`molscope-check`).
- `scripts/windows/`: build, staging and prerequisite scripts.
- [docs/WINDOWS.md](docs/WINDOWS.md): architecture and build details.

## Releasing

1. Bump the number in `VERSION`.
2. Commit, then tag: `git tag vX.Y.Z && git push --tags`.
3. The GitHub Actions workflow (`.github/workflows/build.yml`) builds, runs the checks, builds the installer and attaches `VibeView-Setup-<version>.exe` to a new GitHub Release.
