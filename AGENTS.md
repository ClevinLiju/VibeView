# AGENTS.md

A guide for AI agents (and people) who **work on** VibeView's code or **drive** the running app.

VibeView is a native macOS molecular builder and viewer (Swift 6 toolchain, Swift 5 language mode, SwiftUI +
SceneKit, SwiftPM). Apple Silicon, macOS 14+. MIT licensed.

---

## Part 1: Driving VibeView from an AI agent (MCP)

VibeView ships an MCP server, `vibeview-mcp` (stdio). Any MCP client can use it: Claude Code, Claude Desktop,
Gemini CLI, Codex CLI, Cursor, LM Studio (local open-weight models), and others. The server forwards tool calls
to the running app.

### Setup

1. In VibeView, open **Settings ▸ Agents** and turn on **Allow AI agents to control VibeView**. That pane also
   shows the server path and has copy buttons for the configs below.
2. Point your client at the server. For an installed app the path is
   `/Applications/VibeView.app/Contents/MacOS/vibeview-mcp`; for a dev build it is `.build/debug/vibeview-mcp`.

| Client | How |
|---|---|
| Claude Code | `claude mcp add vibeview -- /Applications/VibeView.app/Contents/MacOS/vibeview-mcp` |
| Claude Desktop | `~/Library/Application Support/Claude/claude_desktop_config.json` → `{"mcpServers": {"vibeview": {"command": "/Applications/VibeView.app/Contents/MacOS/vibeview-mcp"}}}` |
| Gemini CLI | `~/.gemini/settings.json` → same `mcpServers` block |
| Codex CLI | `~/.codex/config.toml` → `[mcp_servers.vibeview]` then `command = "/Applications/VibeView.app/Contents/MacOS/vibeview-mcp"` |
| LM Studio / Cursor | `mcp.json` → same `mcpServers` block |
| ChatGPT (web/desktop) | Only connects to *remote* MCP servers. `vibeview-mcp` is local by design; use Codex CLI or another local client instead. |

If VibeView isn't running, the server launches it and waits up to 10 s for the agent socket.

### Tools

| Tool | What it does |
|---|---|
| `vibeview_status` | Open windows and what's in each: atoms, formula, SMILES, charge, selection, layers with RMSD, calculation results, trajectory, surface, and `busy` (computations still running, with progress). **Call this first.** |
| `vibeview_run_command` | Runs any command-line command (see the reference below). Separate several commands with `;`. Commands that start a calculation or a grid return at once; `wait: true` (with `timeout`, 600 s by default) answers when it has finished. |
| `vibeview_help` | Lists every command with its usage. |
| `vibeview_load_smiles` | Builds 3D from SMILES (offline, UFF-cleaned). `target`: `replace`, `new` or `layer`. |
| `vibeview_open_file` | Opens a file in a new window, or `as_layer: true` to overlay it on the front window. |
| `vibeview_screenshot` | PNG of the 3D view. |
| `vibeview_draw_2d` | 2D skeletal drawing (PNG + SVG) of the structure, or of a given SMILES. |
| `vibeview_get_structure` | The structure as text: `xyz`, `mol`, `sdf`, `pdb`, `cml` or `com` (Gaussian input, 3D), or `smiles`, `cdxml` (ChemDraw) or `mol2d`. |
| `vibeview_get_results` | The calculation's results as JSON: energy, ZPE, H, G (Hartree), vibrations, frontier orbitals, excited states, dipole, charges, level of theory. Options: `temperature`, `pressure`, `frequency_scale`, `quasi_rrho`. Read `missing` and `notes` first. |
| `vibeview_compare_structures` | Adds files as layers, aligns them (`heavy`/`all`) and reports each RMSD. |

Every tool takes an optional `window` (an index from `vibeview_status`, which marks the front window with `"front": true`); the default is the front window. Windows are numbered in the order they were opened, so a number stays valid while its window is open.
Tools that return data also give it as `structuredContent` with an `outputSchema` (protocol 2025-06-18). Calls with a
`progressToken` get progress notifications while they wait, and `notifications/cancelled` stops a call: a waiting question
is taken away, and with `wait` the computations the command started are cancelled.

Python: `scripts/vibeview.py` (in the app: `Contents/Resources/vibeview.py`) is a client without dependencies for scripts
and the terminal (`python3 vibeview.py status`).

Whatever an agent runs is echoed in that window's command line as `agent › …` and in the status bar, so the
user can see what happened.

### Command reference (most useful)

Atom numbers in commands are **1-based** (`3`, `1-5`, `C`, `H`, `all`). Quote any SMILES that contains `\` or spaces.

```
open <files>            save <file>             undo / redo
smiles                  print the structure's SMILES
smiles 'CCO' [replace|new|layer]               build 3D from SMILES (keeps @/@@ and / \ stereo)
draw                    show the 2D panel;  draw flat | draw tilt
draw 'c1ccccc1'         preview a SMILES in the 2D panel
draw fig.svg|png|pdf|cdxml|mol ['SMILES'] [numbers] [mono]   save a 2D drawing (cdxml = ChemDraw, mol = 2D molfile)
focus <atom> | focus off   zoom to a residue/ligand/water, show neighbours and polar contacts
layer add <files>       overlay structures (XYZ/SDF ensembles add one layer per frame)
layer snapshot          copy the current structure into a layer
layer align [heavy|all] superpose every layer on the structure (Kabsch) and show RMSD
layer list | show N | hide N | opacity N|all|0 0.5 | tint N red|element | remove N|all
rmsd [heavy|all] [file] RMSD of every layer, or of one file, against the structure
convert <file> <fmt|out.ext>   write a file as xyz/pdb/mol/sdf/mol2/cml/cif/vasp/com/inp/qcin (next to it, never overwrites)
sequence [show|hide|find <motif|number>|fasta [chain]]   the chains' letters; find selects the residues
assembly [list|asu|<id>]   build a biological assembly from the file's symmetry operations; asu goes back
ligand [list | diagram [<name>] | close]   2D diagram of a ligand and its contacts
cell [show|hide|wrap]   periodic cell: parameters, volume, density (CIF, POSCAR, extended XYZ)
supercell 2 | 2 2 1     repeat the periodic cell
select <atoms>          color <atoms> <colour>  style ball|stick|spacefill|wire|cartoon
label on|off [atoms|charges]   measure 1 2 [3] [4]   addh    xtb opt (optimise)
charges [<scheme>|list|off]   colour by partial charge: Mulliken, Löwdin, Hirshfeld, CM5, NBO, APT, ChelpG, MK, xtb
surface [ses|sas|vdw|off] [element|chain|hydrophobicity|charge|uniform] [solid|transparent|mesh] [selection]
density total|esp|spin|elf|nci|off [iso]   electron/ESP/spin density, ELF (0–1) or NCI (s) from the wavefunction
autoopt [on|off] [uff|surff]   relax continuously while editing (SURFF with ORCA 7, else UFF)
wfn [charges mulliken|lowdin|becke]   wavefunction analysis: charges, bond orders, dipole (colour atoms by them)
nmr [H|C…] [labels|off] chemical shifts from computed shieldings (NMR tab); labels writes δ on the atoms
name                    identify the structure on PubChem (name, IUPAC, CAS, InChIKey)
excited <n> [difference|hole|nto|nto-electron|off]   draw an excited state (TD-DFT output + wavefunction)
traj load <file> | <frame> | first | last | play | stop | speed <fps>|max | vsync on|off | whole on|off | align on|off | use | off   MD trajectories
orbital homo|lumo|<n>|off | orbital keep [<n>|off] | orbital look glass|solid|… | orbital iso 0.03|80% | orbital localised [on|off|ibo|pm]
orbital path [xtb|orca|gaussian|off]   follow the localised orbitals along IRC/scan frames (a single point per frame; Full control only)
vibration <n>   export image fig.png [width 2000] [transparent]
export image fig.png width 3000 raytrace [samples 16]   ray-traced picture (soft shadows, AO), in the background
help [command]
```

Layer 0 in `layer opacity` is the document's own structure. Atoms are matched by file order when the element
sequences agree. Otherwise they're matched through the bond graph, which handles symmetry (flipped rings,
swapped methyls), and hydrogens are then paired by position.

### Security model

- The app listens on a Unix-domain socket, `~/Library/Application Support/VibeView/agent.sock`, with mode `0600`
  inside a `0700` folder. It also checks the peer's user id. Nothing listens on the network.
- The socket exists only while the setting is on.
- **Agents can** (same pane) sets what agents may do. **View & build** (the default) refuses commands that write
  files, start work or list folders: `save`, `export`, `convert`, `xtb`, `orbital path`, `close`, `ls`, `autoopt` (except `autoopt off`)
  and `draw <file>`; they fail with `not_allowed` and a note in the window's command line. **Ask me** shows the user each such command and
  waits up to 110 s for the answer (`not_allowed` when they refuse, `timeout` when nobody answers). **Full control** allows
  everything, until VibeView quits (the default), for an hour, or for good. The rules are in
  `Sources/MolCommand/AgentPolicy.swift`. `vibeview_status` reports the mode as
  `agent_permission` (and `full_control_ends`).
- In every mode agents can't write programs, scripts, hidden files, or into `~/Library`, `/Applications` and other system
  folders (`AgentFilePolicy`).
- Requests and their outcome are logged to `~/Library/Logs/VibeView/agents.log` (this user only).

### Wire protocol (if you build your own client)

One JSON object per line over the socket.

- Request: `{"id": 1, "method": "<m>", "params": {...}}`
- Reply: `{"id": 1, "result": {...}}` or `{"id": 1, "error": {"code": "...", "message": "..."}}`

With `"progress": true` in the request, lines `{"id": 1, "progress": {"seconds": 3.2, "message": "…"}}` may come before the
reply. `{"id": 2, "method": "cancel", "params": {"id": 1}}` on the same connection stops request 1.

Methods:

- `ping`, `state`, `commands`
- `run {command, wait?, timeout?, window?}`
- `load_smiles {smiles, target?, window?}`
- `open {path, as_layer?, window?}`
- `screenshot {width?, height?, window?}` → `png_base64`
- `draw {smiles?, atom_numbers?, window?}` → `svg`, `png_base64`, `smiles`
- `structure {format?, window?}` → `text`
- `results {temperature?, pressure?, frequency_scale?, quasi_rrho?, window?}`

The code is in `Sources/VibeViewApp/Agents/` (app side: `AgentServer.swift` the methods, `AgentConnection.swift` the
connection, waiting and cancelling, `AgentPermission.swift` the levels, the question and the log) and `Sources/VibeViewMCP/main.swift`
(MCP side).

---

## Part 2: Working on the code

### Build and test

Use full Xcode's toolchain. The Command Line Tools lack SwiftUI's macro plugins, so the app target fails without it.

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
swift build                          # app, checks and MCP server
swift run vibeview-check             # all checks (~1060); pass a substring to filter: swift run vibeview-check depict
swift run vibeview-check live        # network checks (PubChem etc.), only when asked for by name
scripts/make-app.sh [out-dir]        # release VibeView.app (bundles vibeview-mcp, Quick Look), ad-hoc signed
```

macOS 26 gives its own look (floating glass sidebars) only to binaries that record a 26+ SDK. From Xcode 27,
plain `swift build` records the deployment target (14.0) instead, so a dev build shows the pre-26 look.
`make-app.sh` pins the real SDK. To see the same look in a dev build:
`swift build -Xlinker -platform_version -Xlinker macos -Xlinker 14.0 -Xlinker $(xcrun --show-sdk-version)`.
`VIBEVIEW_SNAPSHOT_DIR` images never show the glass, so check sidebar or chrome styling in the real window.

XCTest isn't used. Checks are plain closures in `Sources/MolChecks/*Checks*.swift`, registered in
`Sources/MolChecks/Harness.swift`. Add a check for every new behaviour. Test files go under
`Sources/MolChecks/TestData/`.

### Running the app headless or under test

| Variable | Effect |
|---|---|
| `VIBEVIEW_AGENTS=1` | Enables the agent socket regardless of the setting. |
| `VIBEVIEW_SOCKET=/short/path.sock` | Overrides the socket path. Keep it under 104 bytes. Set the same variable for `vibeview-mcp`. |
| `VIBEVIEW_AGENT_LOG_DIR=dir` | Writes `agents.log` there instead of `~/Library/Logs/VibeView`. |
| `VIBEVIEW_ORCA_SELFTEST=live` | With `VIBEVIEW_SNAPSHOT_DIR` and a structure file: optimises it with ORCA and records what the live view shows in `orca-selftest.txt`. |
| `VIBEVIEW_SNAPSHOT_DIR=dir` | Writes every window to `dir/window-N.png` after `VIBEVIEW_SNAPSHOT_DELAY` seconds (default 6). Good for checking UI changes. |
| `VIBEVIEW_RESTORE_DIR=dir` | Keeps the window-restore sessions in `dir` instead of `~/Library/Application Support/VibeView/Restore`. Use it for tests so they don't touch the real ones. |
| `VIBEVIEW_RESTORE_AUTO=restore\|skip` | Answers the "didn't quit normally" question without showing it. |
| `VIBEVIEW_CRASH_AUTO=print` | Instead of asking to report a crash from the last run, writes the headline and the GitHub issue link to stderr. |
| `VIBEVIEW_SPECTRUM=raman\|vcd\|ecd` | The spectrum the Vibrations and UV-Vis tabs start with. `VIBEVIEW_AVERAGE=1` starts with the open conformers averaged. For snapshots. |
| `VIBEVIEW_MDRATE=1` | Writes `MDRATE <n>` to stderr once a second while an MD trajectory plays: frames actually shown per second. |
| `VIBEVIEW_UPDATE_AUTO=print` | Checks GitHub for a newer release at launch and writes the result to stderr instead of asking. `VIBEVIEW_UPDATE_CURRENT=0.6.0` pretends to be that version. |
| `VIBEVIEW_DEBUG_IO=1` | Logs file opening to stderr. |
| `VIBEVIEW_LEAKTEST=<file>` | With `VIBEVIEW_SNAPSHOT_DIR`: opens the file, draws and keeps an orbital, closes the window and writes `leaktest.txt` saying whether its editor was freed (`VIBEVIEW_LEAKTEST_PLAIN=1` skips the orbital, `VIBEVIEW_LEAKTEST_WAIT=<s>` waits longer). |
| `VIBEVIEW_TEST_XTC` / `_DCD` / `_TRR` | Opt-in check `io.md.localFiles`: reads a real trajectory (topology next to it) and prints what it found. |
| `VIBEVIEW_WRITE_MD_SAMPLE=dir` | With `swift run vibeview-check io.md.local`: writes a demo `hb_demo.pdb` + `hb_demo.xtc` (made-up motion) for trying the MD tab. |

To check UI work end to end: launch `.build/debug/VibeView` with the agent and snapshot variables, drive it
through `vibeview-mcp`, then look at the snapshot PNG.

### Module map

| Module | Contents |
|---|---|
| `MolCore` | Molecule model (with an optional periodic `cell`, `UnitCell.swift`), SMILES read/write, rings, bond orders/Kekulé, geometry/Kabsch, **2D depiction** (`Depiction2D.swift`), **skeletal drawing + SVG** (`StructureDrawing.swift`), **alignment/RMSD with atom matching** (`Alignment.swift`), ligand contacts and their 2D layout (`LigandInteractions.swift`, `LigandDiagramLayout.swift`), MD frames (`MDTrajectory.swift`: whole molecules, alignment, RMSD). Foundation + simd only: it is also compiled into the Quick Look extension. |
| `MolIO` | The calculation setup (`CalcSetup`: input files for Gaussian, ORCA, Q-Chem and xtb, one model for the sheet, the job queue and Convert To). Every file format (Gaussian, ORCA, Q-Chem, xtb, NWChem, GAMESS, GAMESS-UK, DIRAC, Psi4, MOPAC and Turbomole with `ProgramOutputCommon.swift`, VASP, Quantum ESPRESSO and CP2K with `PeriodicOutputCommon.swift`, Molden, fchk, AIM .wfn/.wfx, cube, XYZ, PDB, mmCIF, crystal CIF and POSCAR in `CrystalFormats.swift`, MOL/SDF, CML, GRO and the XTC/TRR/DCD/mdcrd trajectories in `MDFormats.swift`), orbitals from printed MO coefficients (`GaussianLogOrbitals.swift`, `OrcaOutputOrbitals.swift`, basis library `StandardBasisLibrary.swift`), NMR shieldings/couplings (`NMROutputParsing.swift`), pasted-text detection (`ClipboardStructure.swift`) measured spectra (`MeasuredSpectrum.swift`), the steps of a running optimisation (`OptimizationSteps.swift`), programs an input would start (`InputPrograms.swift`) and drop routing (`DropKind.swift`), biological assemblies (`BiologicalAssembly.swift`) and stated sequences (`PolymerSequence.swift`). |
| `MolBuild` | Editing operations, fragments, UFF cleanup, **SMILES → 3D** (`SMILES3D.swift`), copied groups pasted over an atom (`ClipboardFragment.swift`). |
| `MolAnalysis` | Orbitals, densities (big grids on the GPU in `GPUOrbitalGrid.swift`; `VIBEVIEW_GPU_GRIDS=0` turns it off) and excited-state NTOs (`ExcitedStateDensities.swift`), molecular surfaces (`MolecularSurface.swift`), population analysis and bond orders (`WavefunctionAnalysis.swift`, `AOIntegrals.swift`), ESP-mapped density (`DensitySurfaces.swift`), NMR shifts and multiplets (`NMRShifts.swift`, `NMRCurve.swift`), conformer averages (`ConformerEnsemble.swift`, `ConformerMean.swift`), sequences (`StructureSequence.swift`), ligand diagrams (`LigandDiagram.swift`), spectra, thermochemistry, supporting information (`SupportingInformation.swift`) and results as JSON (`ResultsJSON.swift`), protein and nucleic-acid analysis. |
| `MolRender` | SceneKit renderer: styles, picking, labels, isosurfaces, export, **overlay layers** (`OverlayLayers.swift`), GPU sphere impostors for big structures (`AtomImpostors.swift`), CPU ray tracer for exports (`RayTracer.swift`, scene from the view in `RayTraceExport.swift`). |
| `MolCompute` | Program lookup (`ProgramLocator`), process running, xtb runner, database lookups (PubChem, RCSB, ChEMBL…), structure → name (`PubChemIdentify.swift`), the Never go online switch (`OnlineAccess.swift`; send every request through `portableData`). |
| `MolCommand` | Command-line language: tokenizer, registry, standard commands. |
| `VibeViewApp` | SwiftUI app. `Drawing/` is the 2D/SMILES panel, `Layers/` the layers panel and logic, `Proteins/` the sequence panel, assemblies and the ligand diagram window, `Agents/` the MCP socket and settings, `Console/FeatureCommands.swift` the `smiles`/`draw`/`layer`/`rmsd` commands. |
| `VibeViewMCP` | `vibeview-mcp`. Foundation only. |

### Conventions

- `EditorModel` is the per-window state. Mutate the molecule only through `apply(_:_:)` or `replaceMolecule`,
  so undo works.
- Atom indices are 0-based in code and 1-based in commands and UI.
- Positions are in Å. Depiction coordinates are in bond lengths (1.0 = one bond).
- Clean-room rule: never inspect or copy GaussView (see `docs/CONTRACTS.md`). Use original names and wording.
- Write user-facing text in plain British-leaning English ("colour"), matching the existing UI.
- When a task changes the UI or adds features, update `README.md` too.
