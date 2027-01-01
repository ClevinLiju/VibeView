# VibeView for Windows: engine ↔ front-end protocol (v1)

The Windows app has two processes:

- **`vibeview-engine.exe`**: the Swift executable target `Sources/VibeViewEngine`. It links the portable
  core (MolCore, MolIO, MolBuild, MolAnalysis, MolCompute, MolCommand) and has no UI.
- **The desktop front end**: Electron + three.js, under `windows/`. It spawns the engine and renders everything.

## Transport
- The front end spawns the engine with `vibeview-engine.exe --stdio`. Messages are newline-delimited
  JSON (one UTF-8 JSON object per line, no embedded newlines) on stdin and stdout. stderr is free-form
  diagnostics. The front end writes it to a log and never parses it.
- Requests: `{"id": <int>, "method": "<name>", "params": {...}}`
- Responses: `{"id": <int>, "result": {...}}` or `{"id": <int>, "error": {"code": "<slug>", "message": "<human text>"}}`
- Notifications (engine → front end, no `id`): `{"event": "<name>", "params": {...}}`
- The engine handles requests concurrently. Responses can arrive out of order, so match them by `id`.
  Long work (surfaces, xtb, lookup) must not block other requests.
- `cancel` with `{"id": <request id>}` cancels an in-flight request. That request then answers with error code `cancelled`.
- A path, folder, file name or console line with a NUL character is refused with `bad_request`, whatever the method.
- Error codes: `bad_request`, `not_found`, `parse_error`, `io_error`, `not_installed`, `offline`, `timeout`, `cancelled`, `internal`.
- Numbers are plain JSON numbers. Large float arrays (mesh vertices, normals, grids, spectra) are sent
  as **base64 of little-endian Float32** (indices: little-endian Uint32), with fields named `*B64`.
- Units: Å, Hartree (with eV alongside where useful), cm⁻¹, Debye, degrees.

## Documents
The engine holds documents in memory. Each has a `docId` (string), the current molecule, an undo/redo
stack (`MoleculeDocumentModel`), and, when loaded from a file, the `LoadedMolecularFile`
(result, wavefunction, volumes, companions).

### Shared JSON shapes
```
Molecule  = { "title": str, "charge": int, "multiplicity": int,
              "atoms": [ { "z": int, "symbol": str, "pos": [x,y,z], "charge": num, "label": str|null } ],
              "bonds": [ { "a": int, "b": int, "order": 1|1.5|2|3 } ] }        // 0-based atom indices
              // atoms of a built peptide, DNA or solvent box: + "residue": [name, chain, number]
              // + "cell": { origin, a, b, c: [x,y,z], lengths, angles, volume, density } | null   (crystals)
DocSummary = { "docId": str, "title": str, "path": str|null, "format": str|null, "program": str|null,
               "formula": str, "atomCount": int, "frameCount": int, "canUndo": bool, "canRedo": bool,
               "hasWavefunction": bool, "volumeNames": [str], "modeCount": int, "orbitalCount": int,
               "excitedStateCount": int, "nmrNucleusCount": int, "companions": [ { "fileName": str, "role": str, "used": bool, "note": str } ] }
Mesh      = { "sign": 1|-1, "isovalue": num, "vertexCount": int, "triangleCount": int,
              "positionsB64": str, "normalsB64": str, "indicesB64": str, "colorsB64": str|null }  // colors RGBA float
Spectrum  = { "xLabel": str, "yLabel": str, "xAxisReversed": bool, "xB64": str, "yB64": str,
              "sticks": [ { "x": num, "height": num, "label": str|null, "sourceIndex": int } ] }
```

## Methods
| Method | Params | Result |
|---|---|---|
| `engine.info` | – | `{ "version": str, "protocol": 1, "platform": str, "formats": { "read": [ {id, name, extensions[]} ], "write": [...] }, "programs": { "xtb": path\|null, "orca": path\|null, "gaussian": path\|null, "qchem": path\|null } }` |
| `doc.new` | `{}` | `DocSummary` |
| `doc.open` | `{ "path": str, "companions": bool=true }` | `DocSummary` |
| `doc.openText` | `{ "text": str, "format": str\|null, "fileName": str\|null }` | `DocSummary` |
| `doc.close` | `{ docId }` | `{}` |
| `doc.save` | `{ docId, "path": str, "format": str\|null }` (null = from extension) | `{ "path": str }` |
| `doc.export` | `{ docId, "format": str }` | `{ "text": str }` |
| `doc.molecule` | `{ docId, "frame": int\|null }` (null = current) | `Molecule` |
| `doc.summary` | `{ docId }` | `DocSummary` |
| `doc.undo` / `doc.redo` | `{ docId }` | `{ "summary": DocSummary, "molecule": Molecule }` |
| `doc.result` | `{ docId }` | `{ "energies": [num], "normalTermination": bool, "dipole": [x,y,z]\|null, "routeSection": str, "info": { "levelOfTheory": str\|null, "rows": [ {label, value} ] }, "thermo": {...}\|null, "charges": { scheme: [num] } }` |
| `doc.frames` | `{ docId }` | `{ "count": int, "energies": [num], "profile": { "coordinates": [num], "relativeKcal": [num], "xLabel": str }\|null, "frameEnergies": [num\|null] (one per frame), "populations": [num]\|null (Boltzmann, by those energies at 298.15 K; `kind` "conformers"), "steps": [ { "maxForce", "rmsForce", "maxStep", "rmsStep", "energyChange", "gradientNorm", "converged" }\|null ]\|null, "converged": bool\|null, "kind": "conformers" (GOAT's *.finalensemble.xyz)\|"models"\|"optimization"\|"steps"\|"trajectory", "home": int (the frame it opens on) }` |
| `doc.frameCoordinates` | `{ docId }` | `{ "count": int, "atomCounts": [int], "positionsB64": base64 Float32 x,y,z of all frames back to back (Å), "sameTopology": [bool], "sameElements": [bool], "bondChanges": [int] }`: each compared with the frame before (false and 0 for the first). For smooth playback; at most 50 million atom positions |
| `edit.apply` | `{ docId, "op": EditOp }` | `{ "summary": DocSummary, "molecule": Molecule }` (one undo step) |
| `edit.copyFragment` | `{ docId, "atoms": [int], "frame"?: int }` | `{ "fragment": Fragment, "atoms": [int] (copied: selection + its terminal H), "text": molfile (cut bonds capped with H, SMILES in the comment line), "xyz", "smiles", "formula", "atomCount", "attachments": int }` (document unchanged). `Fragment` = `{ "format": "vibeview.fragment", "version": 1, "molecule": Molecule, "attachments": [ { "atom", "direction": [x,y,z] (towards the atom left behind), "element", "order" } ], "smiles", "formula" }` |
| `edit.pasteFragment` | `{ docId, "fragment": Fragment | "text": str (Fragment JSON, SMILES, XYZ, MOL/SDF, PDB…), "replaceAtom"?: int, "attachHydrogen"?: int, "direction"?: [x,y,z], "relax"?: bool, "capHydrogens"?: bool=true }` | `{ "summary", "molecule", "newAtoms": [int], "message", "source" }` (one undo step). Without `replaceAtom`: added beside the structure along `direction`; with it: that terminal atom is replaced, the fragment attached along the old bond (rules: MolBuild/ClipboardFragment.swift). Non-terminal atom → `bad_request` |
| `edit.parseFragment` | `{ "text" }` | `{ "fragment", "source", "formula", "smiles", "atomCount" }`. `text` may be fragment JSON, bare `symbol x y z` lines (no count line; Gaussian charge/multiplicity line, freeze codes and ORCA `* xyz` blocks allowed; `source` "coordinates"), a one-line SMILES, or the text of any readable file (outputs, CIF, POSCAR…; `source` = its format) (MolIO ClipboardStructure) |
| `geometry.modifyPreview` | `{ docId, "atoms": [int] (2, 3 or 4), "moving"?: "smaller"\|"last"\|"first"\|"both" = "smaller", "value"?: num }` | `{ "kind", "value": num (as it is), "moving": [int], "target"?: num, "positions"?: [x0,y0,z0,…] }`: what `modifyGeometry` would do; `target` and `positions` (the whole structure) only with `value`. The document is not changed |
| `geometry.chain` | `{ docId, "atoms": [int] }` | `{ "chain": [int]\|null }`: bonded atoms in the order of the chain they form |
| `build.fragments` | – | `{ "fragments": [ { "id": str, "name": str, "category": str, "molecule": Molecule } ] }` |
| `analysis.measure` | `{ docId, "atoms": [int] }` (2, 3 or 4 atoms) | `{ "kind": "distance"\|"angle"\|"dihedral", "value": num }` |
| `analysis.symmetry` | `{ docId, "tolerance": num=0.1 }` | `{ "pointGroup": str, "elements": [str] }` |
| `analysis.symmetryElements` | `{ docId, "tolerance": num=0.1 }` | elements with geometry for drawing, see "Symmetry elements" in the change log |
| `analysis.orbitals` | `{ docId }` | `{ "columns": [ { "spin": "alpha"\|"beta"\|"restricted", "levels": [ { "energy": num, "energyEV": num, "orbitalIndices": [int], "occupation": num, "isHOMO": bool, "isLUMO": bool } ] } ], "homoLumoGapEV": num\|null }` (0-based orbital indices) |
| `analysis.orbitalSurface` | `{ docId, "orbital": int, "spin": "alpha"\|"beta", "isovalue": num=0.02, "enclosed"?: 0.01–0.999, "quality": "draft"\|"normal"\|"high"\|"ultra", "smoothing": int=0, "localized"?: bool, "method"?: "ibo"\|"pm" }`, or `{ docId, "track": int, "pathFrame": int, … }` | `{ "meshes": [Mesh, Mesh], "isovalue": num, "energy": num, "isOccupied": bool, "isHOMO": bool, "isLUMO": bool }` (cancellable) |
| `analysis.densitySurface` | `{ docId, "kind": "total"\|"spin"\|"elf"\|"nci", "isovalue": num, "quality": str, "esp": bool }` | `{ "meshes": [Mesh], "isovalue", "info", "source", "espMin", "espMax" }` (cancellable, progress; ELF isovalue 0–1, default 0.8; NCI: reduced gradient s 0–2, default 0.5, mesh with per-vertex sign(λ₂)ρ `colorsB64`) |
| `analysis.localizedOrbitals` | `{ docId, "spin": "alpha"\|"beta", "method": "ibo"\|"pm"="ibo" }` | `{ spin, method, methodUsed, note, orbitals: [{index, label, energy, energyEV, atoms: [{atom, population}]}], sweeps, converged, objectiveBefore, objectiveAfter, occupiedCount }` (cached; `analysis.orbitalSurface {localized: true, method}` draws one). Intrinsic bond orbitals need elements H–Kr: otherwise `methodUsed` is "pm" and `note` says why |
| `analysis.orbitalMakeup` | `{ docId, "spin"?, "localized"?: bool, "method"? }` | `{ spin, "texts": [str] }`: atom and s/p/d shares of every orbital of the set, "" where the file has no coefficients (cancellable) |
| `analysis.pathOrbitals` | `{ docId, "program": "xtb"\|"orca"\|"gaussian"="xtb", "method"?, "basis"?, "maxPoints"?: int=15, "nprocs"? }` | see "Orbitals along a path" in the change log (long, cancellable, progress) |
| `analysis.pathOrbitalSettings` / `analysis.clearPathOrbitals` | `{ docId }` | `{ frameCount, fromProfile, method, basis, maxPoints, nprocs }` / `{}` |
| `doc.profile` | `{ docId }` | relaxed scan / IRC: `{ kind: "scan"\|"irc", coordinateLabel, points: [{coordinate, energy, relativeKcal, hasGeometry}], peakIndex, barriers: {forward, reverse}?, hasGeometry }` or null |
| `doc.profileCoordinates` / `doc.profileMolecule` | `{ docId }` / `{ docId, index }` | the profile geometries, shaped like `doc.frameCoordinates` / `doc.molecule` |
| `analysis.wavefunction` | `{ docId, "numerical": bool=true, "addCharges": bool=false }` | population analysis, bond orders and dipole, see "Wavefunction analysis" in the change log (cancellable, progress) |
| `analysis.excitedStates` | `{ docId }` | `{ "hasWavefunction", "hasSpin", "homo", "states": [{index, energyEV, wavelengthNM, oscillatorStrength, multiplicity, amplitudes: [{from, to, coefficient, spin, label, share}], canDraw, reason}] }` |
| `analysis.excitedDensity` | `{ docId, "state": int, "kind": str, "isovalue"?: num, "quality"?: str, "pair"?: int }` | `{ "surfaces": [{role, meshes}], "meshes", "ntoWeights", "pairWeight", "printedFraction", "holeElectronDistance", "info" }` (cancellable, progress) |
| `analysis.nmr` | `{ docId, "referenceId"?: str, "reference"?: {"<Z>": num|null}, "equivalence": "none"|"methyl"|"topological" = "topological", "multiplets": bool=true, "protonMHz": num=400 }` | chemical shifts, signals and stick spectra per nucleus, see "NMR" in the change log |
| `analysis.nmrCompare`, `analysis.dipole`, `analysis.espExtrema`, `analysis.dos`, `cube.save`, `cube.combine` | see "Dipole, ESP extrema, density of states, cube files, clipping" in the change log | |
| `analysis.nmrReference` | `{ "path": str }` | `{ id, title, note, values: {"<Z>": σ}, levelOfTheory, count }` (mean σ per element of a reference calculation) |
| `analysis.volumeSurface` | `{ docId, "name": str, "isovalue": num }` | `{ "meshes": [Mesh] }` (cube files) |
| `analysis.modes` | `{ docId }` | `{ "modes": [ { "index": int, "frequency": num, "irIntensity": num, "ramanActivity": num\|null, "symmetry": str\|null, "label": str, "displacements": [[x,y,z]] } ] }` |
| `analysis.spectrum` | `{ docId, "kind": "ir"\|"raman"\|"uvvis"\|"dos", "fwhm": num\|null, "scale": num=1 }` | `Spectrum` |
| `analysis.thermo` | `{ docId, "temperature": num=298.15, "pressure": num=1, "frequencyScale": num=1 }` | thermochemistry table `{ "rows": [ {label, hartree, kcal} ] }` |
| `analysis.secondaryStructure` | `{ docId, "frame": int\|null, "source": "auto"\|"file"\|"computed" = "auto" }` | see "Protein secondary structure" in the change log |
| `analysis.molecularSurface` | `{ docId, "kind": "ses"\|"sas"\|"vdw" = "ses", "probe": num=1.4, "colouring": str="element", "atoms": [int]?, "hydrogens": bool=true, "charges": [num]?, "chargeScheme": str?, "spacing": num?, "frame": int? }` | see "Molecular surfaces" in the change log (cancellable, progress) |
| `build.groups` | `{ "element": int\|null }` | see "Element groups" in the change log |
| `fragments.list` / `.save` / `.fromSmiles` / `.rename` / `.setAnchor` / `.delete` | see "My Fragments" in the change log | the user's saved fragments |
| `render.rayTrace` | see "Ray-traced images" in the change log | ray-traced picture (cancellable, progress) |
| `layer.load` / `.add` / `.addFrames` / `.list` / `.remove` / `.align` / `.reset` / `.rmsd` | see "Layers" in the change log | overlay structures, Kabsch alignment, RMSD |
| `zmatrix.get` / `.edit` / `.parse` / `.apply` / `.addAtom` | see "Z-matrix" in the change log | |
| `xyztext.get` / `.parse` / `.apply` | see "XYZ text" in the change log | Coordinates tab ▸ XYZ |
| `doc.exportFormats` / `doc.exportAs` | see "Export" in the change log | |
| `calc.programs` | – | same as `engine.info.programs` |
| `calc.orcaVersion` | – | `{ "path": str|null, "version": "7.0.0"|null, "major": int|null }`: `orca --version`, else the folder name (`orca_6_1_0` → 6.1.0) |
| `calc.setFolder` | `{ "path": str|null }` | `{ "path", "default" }`: the calculations folder (Settings ▸ Calculations; default `%USERPROFILE%\calcs\vibeview`) |
| `autoopt.uff` | `{ docId, "steps"?: 8, "tolerance"?, "frozen"?: [int] }` | `{ "moved", "converged", "energy", "rmsGradient", "summary", "molecule"? }`: a UFF burst, merged into the "Auto-Optimise" undo step |
| `autoopt.surff` | `{ docId, "optimizer"?: "L-Opt"|"Opt", "convergence"?: "loose"|"normal"|"tight", "maxIterations"?, "folder"?, "name"?, "deleteConverged"? }` | `{ "stopped": true }` when the document changed meanwhile, else `{ "positions", "energy", "seconds", "converged", "directory" }`. ORCA 7 only (`not_installed` otherwise). Not ordered with the edits. |
| `autoopt.apply` | `{ docId, "positions": [[x,y,z]] }` | `{ "applied", "summary"?, "molecule"? }`: commits a SURFF result if the document is still what the run started from |
| `command.agentRefusal` | `{ "line": str }` | `{ "refusal": str|null, "networkPath": str|null }`: why an AI agent in View & build mode may not run the line (MolCommand AgentPolicy), and the first path on another computer in it |
| `calc.parseGeometry` | `{ "text": str or "path": str, "fileName"?: str, "open"?: bool, "title"?: str }` | reads a geometry or an input file for Calculation Setup: `{ "ok", "atomCount", "errors": [{line, message}], "warnings": [str], "text" (with "path"), "fileName" }` and, when `ok`, `{ "formula", "format", "formatLabel", "charge", "multiplicity", "chargeGiven", "nuclearCharge", "electrons", "consistent", "dummyCount", "program", "title", "method", "basis", "task", "route", "keywords", "setup", "maxZ", "elements": [int], "xyz", "preflight" }`; `setup.notCarried` lists the settings of the file that the dialog has no field for. `open` also opens the geometry (`docId`, `summary`). Text that can't be read is no error: `ok` is false |
| `calc.preview` | `{ docId, "spec": CalcSpecJSON }`, or `"geometry": { "text", "fileName"? }` instead of `docId` (also `calc.run`) | `{ "input": str, "errors": [str], "notes": [str], "files": [str], "commandLine": str }`; `notes`: things to know about an input that can be written (a solvent the program doesn't list, frequencies with frozen atoms) |
| `calc.solvents` | `{ "program", "model", "method"?, "solvent"? }` | `{ "solvents": [ { "name", "aliases": [str], "epsilon": num\|null } ], "match": str\|null }`: the solvents the program's manual lists for the model, and its name for `solvent` (given in any program's spelling) |
| `calc.run` | `{ docId, "spec": CalcSpecJSON, "directory": str\|null, "inputText": str\|null }` | `{ "jobId": str, "directory": str }`. Streams `job.log` events. When it finishes, sends `job.finished`. |
| `calc.cancel` | `{ jobId }` | `{}` |
| `xtb.run` | `{ docId, "settings": XTBSettingsJSON }` | `{ "jobId": str, "directory": str }`. Same events. On success the document gets the optimized geometry (one undo step). |
| `lookup.suggest` | `{ "query": str, "limit": int=8, "source": "auto"\|"pubchem"\|"pdb"\|"alphafold"\|"cod"\|"chembl"\|"drugbank"\|"cactus"\|"scifinder" = "auto" }` | `{ "candidates": [ LookupCandidate ], "source", "resolvedSource", "notice": str\|null, "error": str\|null, "errorCode": str\|null }` (see Lookup below) |
| `lookup.structure` | `{ "id": str }` (or the older `{ "cid": int }`) | `Molecule` |
| `lookup.download` | `{ "id": "pdb:<ID>", "alphafold:<accession>" or "cod:<number>", "directory": str\|null }` | `{ "path", "fileName", "downloadedFormat": "pdb"\|"cif" }`; open it with `doc.open` |
| `lookup.sources` | – | `[ { "id", "name", "available": bool, "hint" } ]` |
| `command.execute` | `{ docId, "line": str, "agent"?: "safe"\|"full", "autoOptimise"?: bool, "autoOptimiseForceField"?: "surff"\|"uff" }` (the last two: how the window has auto-optimise set, for `autoopt`) | `{ "results": [ { "command": str, "success": bool, "messages": [ {level, text} ] } ], "molecule": Molecule\|null, "view": ViewChange\|null }` |
| `command.complete` | `{ docId, "line": str, "cursor": int }` | `{ "completions": [str], "replaceFrom": int }` |
| `files.list` | `{ "folder": str }` | `{ "folder", "exists", "readable", "entries": [ { "name", "path", "isFolder", "format": str|null (by content for .out/.log/.inp), "formatName" } ], "writable": [ { "format", "name", "ext" } ] }` (Files browser; `readable` false: there, but without the permission to look inside. Links count as what they lead to, broken ones are left out) |
| `files.convert` | `{ "path": str, "format": str (format id, extension or gaussian/orca/qchem) | "destination": str }` | `{ "path", "name", "format", "formatName", "frames", "atoms" }`: written next to the file (or to `destination`), never overwriting (`name_2.ext`). Ensembles keep every frame in XYZ/PDB/SDF; outputs give their final geometry with the job's charge and multiplicity. Outputs are no targets (`bad_request`); missing file → `not_found` |
| `session.save` / `session.load` | `{ "path": str, "docs": [docId]... }` | session JSON (same schema as `.vibeview` on macOS). `session.load` fails with `needs_approval` (message: the paths) when the session leads to files on another computer; repeat it with `"network": "allow"` or `"skip"` |

`EditOp` (tagged by `"type"`):
`addAtom {z, pos}`, `deleteAtoms {atoms}`, `setElement {atom, z}`, `addBond {a, b, order}`,
`deleteBond {a, b}`, `setBondOrder {a, b, order}`, `placeFragment {fragmentId, at: atom|null, pos: [x,y,z]|null}`
(the MolBuild placement rules: replace an H, replace a heavy atom in place, or put the fragment in empty space),
`growAtom {from, z}`, `setDistance {atoms:[2], value}`, `setAngle {atoms:[3], value}`, `setDihedral {atoms:[4], value}`,
`modifyGeometry {atoms:[2–4], value, moving?}` (see `geometry.modifyPreview`),
`moveAtoms {atoms, delta:[x,y,z]}`, `rotateAtoms {atoms, axisPoint, axis, degrees}`, `addHydrogens {}`,
`cleanUp {steps: int=200}` (UFF), `symmetrize {tolerance}`, `setIsotope {atoms: [int], isotope: int|null}`, `invertCenter {atom}`, `setCharge {charge, multiplicity}`, `replaceMolecule {molecule}`.

`ViewChange` (sent back by console commands that change display state the engine can't apply itself):
`{ "style": "ball"|"stick"|"spacefill"|"wire"|"cartoon"|null, "labels": str|null, "fit": bool, "view": "x"|"y"|"z"|null, "orbital": {...}|null, "background": [r,g,b,a]|null }`.

`CalcSpecJSON` mirrors `MolIO.CalcSpec`:
`{ program, task, method, basis, title, dispersion, solvation: {model, solvent, custom?: {epsilon, refractiveIndex, acidity, basicity, surfaceTension, aromaticity, halogenicity}}|null, unrestricted, excitedStates: {roots, triplets, tammDancoff, root?, rootTriplet?, followRoot?}|null, scan, frozenAtoms: [int], frozenCoordinates: [[int]] (2 atoms a bond, 3 an angle, 4 a dihedral, held at the present value), irc: {direction: "both"|"forward"|"reverse"|"downhill", maxPoints, stepSize (Bohr)|null, hessian: "calculate"|"numerical"|"every"|"read", hessianFile, massWeighted|null, algorithm|null}, tightOptimization, nprocs, memoryMB, extraKeywords, extraInput }`.
`setup` of `calc.parseGeometry` uses the same names.
`XTBSettingsJSON` is the Codable encoding of `MolCompute.XTBSettings` (enum raw values as strings).

## Events
- `job.log` `{ jobId, "stream": "stdout"|"stderr"|"file", "file": str|null, "line": str }`
- `job.finished` `{ jobId, "exitCode": int, "ok": bool, "error": str|null, "docId": str|null, "summary": DocSummary|null }`.
  A finished `calc.run` loads its results with `CalcJobResults.collect` into a **new** document and returns its summary.
- `engine.log` `{ "level": str, "text": str }`
- `doc.wavefunction`: a background formchk conversion finished (see "Gaussian checkpoints" in the change log).
- `request.progress` `{ "id": int, "fraction": num }`: progress (0…1) of a long request (`id` is the request id; same id as
  `cancel`). Sent at most ~6 times a second, only when the fraction moved by 0.5 % or more; none for short work. See
  "Progress of long requests" in the change log.

## Versioning
`engine.info.protocol` is bumped on breaking changes. Additive fields are allowed at any time, and
the front end must ignore unknown fields.

## Change log
Engine implementation notes (agent "engine", `Sources/VibeViewEngine`). Protocol stays at **1**. Everything below
is either a clarification of something the table leaves open, or an additive field/method.

**Transport and errors**
- A line that is not valid JSON gets `{"id": null, "error": {"code": "parse_error", …}}`. A request without an integer
  `id` gets `id: null` (or the id as sent) and `bad_request`. An unknown method gets `bad_request`.
- `cancel {id}` answers immediately with `{"cancelled": bool}` (false when that request had already finished). The
  cancelled request then answers with error `cancelled`. A request that finishes after its cancel answers `cancelled` too, and
  documents it had just opened are closed again. The exception is work that already changed something: the ordered
  methods below, `layer.*`, `fragments.*`, `md.load`, `md.close`, `calc.run`, `xtb.run`, `session.save`,
  `files.convert`, `collection.open`, `collection.close`, `drawing.export`, `command.writeExport` and
  `cluster.submit`/`.cancel`/`.save`/`.delete` send their result, so `cancelled` from them means nothing was changed.
- At end of stdin the engine waits for in-flight requests to answer, cancels running jobs (kills xtb/ORCA), then exits 0.
  While it waits longer than 5 s it writes an empty line now and then (readers skip empty lines); when stdout can't be
  written any more the front end is gone and the engine exits, which ends its jobs.
  `--wait-jobs` makes it wait for the jobs instead (useful when piping a script in). Other flags: `--version`, `--help`,
  `--selftest [--data <Sources/MolChecks/TestData>]` (prints `PASS`/`FAIL` lines and exits 0 or 1).
- **Ordering.** Requests on one document that read or change its editable state (`doc.close`, `doc.save`, `doc.export`,
  `doc.exportAs`, `doc.molecule`, `doc.summary`, `doc.undo`, `doc.redo`, `doc.setSelection`, `edit.apply`, `edit.copyFragment`,
  `edit.pasteFragment`, `command.execute`, `structure.fromSMILES`, `structure.fromSketch`, `structure.build`, `zmatrix.get`/`.edit`/`.apply`/`.addAtom`,
  `xyztext.get`/`.apply`, `crystal.supercell`/`.wrap`, `protein.setAssembly`, `autoopt.uff`/`.apply`) run one at a
  time in the order they arrived, so the front end can send edits back to back without awaiting each one. Other methods
  (surfaces, spectra, lookup, …) and other documents are not held up by them.
- `job.started`, `job.log` and `job.finished` for a job are never sent before the response that returned its `jobId`
  (`calc.run`, `xtb.run`, or `command.execute` with `xtb opt`).
- Cancelling a long `edit.apply` (e.g. `cleanUp` of a large molecule), `command.execute` or surface request answers
  `cancelled` at once. The abandoned computation may finish in the background, but its result is discarded and nothing is
  committed to the document.
- Set `VIBEVIEW_ENGINE_VERBOSE=1` for a per-request trace on stderr.
- JSON objects are written with sorted keys; integers that are whole numbers are printed without a decimal point.

**Additional methods** (additive)
- `engine.ping` → `{"pong": true}`.
- `engine.info` also returns `pid` (the engine's process id).
- `doc.list` → `{"docs": [DocSummary]}`.
- `doc.setSelection {docId, atoms}` → `{"selection": [int]}` (the console's `sel` refers to it).
- `calc.setProgramPath {program: "xtb"|"orca"|"gaussian"|"qchem"|"formchk", path: str|null}` → same as `calc.programs`. It's kept in
  memory for the engine's lifetime, so the front end re-sends saved settings after spawning. Lookup order is: this path, then the
  `VIBEVIEW_XTB`/`VIBEVIEW_ORCA`/`VIBEVIEW_GAUSSIAN`/`VIBEVIEW_QCHEM` env vars, then MolCompute's search (PATH, conda), then on
  Windows `*.exe|bat|cmd` in PATH, `C:\orca*`, `%ProgramFiles%\orca*`, `%LOCALAPPDATA%\Programs\…` and conda `Library\bin`.
- `calc.setDefaults {programs?: {gaussian|orca|qchem|xtb: {method?, basis?}}, nprocs?, memoryMB?}` → `{}`. What the Calculation
  Setup dialog remembers, for inputs written outside it (`doc.save`, `doc.export`, `doc.exportAs`, `files.convert`, the console's
  `save` and `convert`). Each call replaces the previous one; `nprocs` / `memoryMB` 0 or left out = not written. Kept in memory like the
  program paths, so the front end sends it again after spawning the engine (`App.sendCalcDefaults`, setting `calcDefaults`). Methods and basis sets are written as given.
- `jobs.list` → `{"jobs": [{jobId, kind: "calc"|"xtb"|"formchk", docId, directory, status, commandLine}]}`.
- Event `job.started {jobId, directory, commandLine}` is sent when the process has launched (before the first `job.log`).

**Documents**
- `doc.new` also accepts an optional `molecule` (Molecule) and `title`.
- DocSummary extra fields: `bondCount`, `undoName`, `redoName`, `isDirty`, `charge`, `multiplicity`, `isUnrestricted`,
  `hasResult`, `levelOfTheory`, `selection`. Each companion also has `path`. `frameCount` is at least 1. `orbitalCount`
  is the number of alpha (or restricted) MOs in the wavefunction, or else in the parsed orbital table.
- `doc.open` detects the format from the contents first. If that reader fails, it retries with the format the file
  extension names (an ORCA `.inp` whose first line is a `# comment` otherwise looks like a Gaussian route).
- `doc.open` sends `request.progress` while it reads a big output (ORCA outputs report line by line, printed orbitals
  included; other formats jump from 0.1 to the end) and is cancellable: `cancel` stops the read within a few thousand
  lines and the request answers `cancelled` without creating a document. The front end shows this on the "Opening …"
  card for files of 1 MB and more (renderer/src/opening.js).
- `format` values are `MoleculeFileFormat` raw values (`xyz`, `pdb`, `mol`, `sdf`, `cml`, `gaussianInput`, `orcaInput`, `qchemInput`, …).
  `doc.save`/`doc.export`/`doc.openText` accept either a raw value or a file extension. Only the formats in `engine.info.formats.write` can be saved.
  A document opened from a Gaussian input is written as Gaussian input with its own route, Link 0 lines, ModRedundant and
  other sections and further `--Link1--` steps; only the structure (and charge, multiplicity) is replaced.
  Saving a structure format makes it the document's path; saving from a calculation output keeps the output as the path.
- The current molecule carries bond orders. Formats that state them (PDB, MOL/SDF, CML, Gaussian input) keep the
  file's orders. For the others (XYZ, calculation outputs, Molden, fchk, cube, …) orders are perceived on load, also when
  the parser already supplied single-bond connectivity (up to 2000 atoms). Atoms far closer together than in any real
  structure (coordinates in nm or in fractions of a cell read as Å) get no bonds.
- `doc.molecule {frame}`: frames are 0-based. A single-structure document accepts `frame: 0`. Frames come with bonds
  (perceived when the file has none) but without perceived bond orders. The current molecule is the one with orders.
- `doc.result` extras: `dipoleMagnitude`, `spinDensities`, `program`, `programVersion`, `finalEnergy`, `homoLumoGapEV`,
  `optimizationConverged`, `messages`, `hasResult`, and `excitedStates: [{index, energyEV, wavelengthNM, oscillatorStrength,
  multiplicity, symmetry}]`. `charges` uses the canonical scheme names of MolCore `ChargeScheme` (`Mulliken`, `Löwdin`, `Hirshfeld`, `CM5`, `NBO`, `APT`, `ChelpG`, `MK`, `ESP`, `xtb`; others as the parser names them); `chargeSchemes: [{name, help}]` lists, in that display order, the schemes with one value per atom of the shown structure (see "Atomic charge schemes" in the change log). `spinDensities` use one spelling per scheme (`Mulliken`, `Loewdin`, `Hirshfeld`, …). `thermo` is the program's printed thermochemistry (`ThermochemistrySummary` field names,
  Hartree), or null. For thermochemistry recomputed at another T/p, use `analysis.thermo`.
- `doc.frames.profile` is relative to the first point (kcal/mol), with `coordinates` = step index and `xLabel`.

**Editing** (`edit.apply`)
- `addAtom {z, pos, addHydrogens: bool = true}`: by default it behaves like a Sketch click in empty space (a free atom
  filled with hydrogens, `Builder.placeElement`). Pass `addHydrogens: false` for a bare atom.
- Extra ops: `placeElement {z, at: atom|null, pos}` (the same click rules as `placeFragment`, for an element),
  `setPositions {positions: [[x,y,z]] per atom}` (commits a drag as one undo step), `removeHydrogens {atoms?}`,
  `setTitle {title}`. `addHydrogens` accepts optional `atoms`, `cleanUp` optional `frozen`, `setElement`/`setBondOrder`
  optional `adjustHydrogens` (default true), and `replaceMolecule` optional `perceiveBonds` and `name` (undo label).
- `rotateAtoms.axisPoint` defaults to the centroid of `atoms`. `setDistance`/`setAngle`/`setDihedral` move whichever side is
  smaller (MolBuild `…MovingSmaller`).
- Bond `order` accepts 1, 1.5, 2, 3 or "single"/"aromatic"/"double"/"triple".
- An out-of-range atom index or an invalid valence gives `bad_request` with a readable message, and an unknown
  `fragmentId` gives `not_found`. `bad_request` is also the answer for `deleteBond`/`setBondOrder` on atoms that aren't bonded and
  `setDistance`/`setAngle`/`setDihedral` with repeated atoms.
- `build.fragments` also returns `categories: [{id, title}]` and, per fragment, `categoryTitle`, `anchor`, `leaving`.
- **Element groups** (GaussView-style picker after choosing an element; MolBuild `GroupLibrary`, `Sources/MolBuild/Groups.swift`,
  engine side `Methods+Groups.swift`). `build.groups {element?: int}` → `{groups: [{id, name, label, element, kind:
  "atom"|"group", hybridization: "sp"|"sp2"|"sp3"|null, bondOrder: 1|2|3, anchor, leaving, molecule}]}`. Ids are
  `<Symbol>.<key>` (`C.sp2`, `C.methyl`, `N.dimethylamino`, `O.carbonyl`, …); `molecule` is the template with all
  hydrogens (what an empty-space click places), `anchor` the attachment atom and `leaving` its hydrogen that marks the
  open valence. Edit op `placeGroup {groupId, at: atom|null, pos: [x,y,z]|null}` (unknown id → `not_found`): empty space →
  the template; a hydrogen → replaced by the group (bond length from covalent radii, torsion chosen to avoid clashes);
  a heavy atom with a free valence → a functional group is bonded to it; any other heavy atom → replaced in place
  (an atom template keeps its hybridization's hydrogen count and geometry). `bondOrder` 2/3 groups (`=O`, `=CH₂`, `=NH`,
  `=S`, `≡N`, `≡CH`) take further hydrogens off the host, re-place the host's remaining hydrogens in sp²/sp geometry and
  keep the planes coplanar; a host without spare hydrogens (e.g. an aromatic C) gives `bad_request`. sp²/sp atom
  templates leave valences open, and when bonded to a host with a free valence the bond order is raised (C sp² on an H of
  a C sp² → ethylene, planar). Undo label: "Place <group name>".

**Analysis**
- `analysis.measure` accepts an optional `frame` and returns `unit`.
- `analysis.symmetry` extras: `order`, `principalAxis`, `elementDetails: [{name, axis}]`, `symmetryNumber`. Element names
  are `E`, `i`, `Cn` (`C∞`), `σ`, `Sn`: generators, not every operation.
- `analysis.orbitals` levels also carry `label` ("HOMO", "LUMO+1", …) and `degeneracy`. Each column carries
  `homoLumoGapEV`, and the result carries `canDrawSurfaces`.
- `analysis.orbitalSurface`: `spin` defaults to "alpha". `isovalue` is taken as |iso|. Mesh 0 is the + lobe and mesh 1
  is the − lobe, and either can be empty (`vertexCount` 0). There's an optional `maxTriangles` (400000). Extras: `energyEV`,
  `occupation`, `timings`, `gridPoints`, `source: "wavefunction"|"cube"`. Without a wavefunction, an orbital cube named
  `MO <n+1>` is used.
- Orbital and density surfaces compute the grid only where the surface runs (`MolAnalysis.SurfaceBand`; same mesh as from the full
  grid) and keep it, so that another isovalue adds a few blocks at most. Full grids: `enclosedFraction`, cube files, charges.
- `analysis.densitySurface`: `isovalue` defaults to 0.02 (total) / 0.004 (spin) / 0.002 (`esp: true`), in e/Bohr³ (macOS Settings ▸ Results factory
  values). The file's density matrix is used when it has one (fchk `Total/Spin SCF Density`), else the occupied MOs; a closed
  shell answers `kind: "spin"` with not_found "Closed shell: …". `kind: "spin"` returns two
  meshes `[+, −]`. With `esp: true` the total-density mesh has `colorsB64` (red negative … blue positive) plus
  `scalarsB64` (ESP, Hartree/e, Float32) and `scalarRange`. Optional `espMin`/`espMax` fix the colour range. The response
  then has `espMin`/`espMax` (ESP extremes on the surface, Hartree/e) and `info` ends with them in a.u. and kcal/mol.
- `analysis.volumeSurface`: grids that go below −|iso| (orbitals, spin densities) return two meshes `[+, −]`, and
  positive-only grids return one. Override with `signed: bool`. Extras: `min`, `max`, `counts`. Volume names are the cube
  file's (`cube`, `cube 2`, …) or, for companions, the cube file name.
- Mesh extra fields: `scalarsB64` and `scalarRange` when per-vertex scalars exist.
- `analysis.modes` also returns `geometry` (the Molecule the displacements refer to) and, per mode, `isImaginary`,
  `reducedMass` and `forceConstant`. `label` is MolAnalysis' `VibrationalModeAnalysis` label (e.g. "O–H stretch (sym)").
- `analysis.spectrum`: optional `shape` ("lorentzian"|"gaussian"), `xMin`/`xMax`, `points`, and `excitationNM` (Raman),
  `axis` (uvvis: "wavelengthNM" default | "energyEV" | "wavenumber"). Defaults: IR/Raman fwhm 10 cm⁻¹, 0–4000 cm⁻¹,
  2000 points; UV-vis fwhm 0.3 eV; DOS fwhm 0.3 eV. `scale` multiplies frequencies (IR/Raman). The result adds `pointCount`.
  DOS from a wavefunction adds `occupiedYB64` (occupied-only curve on the same x grid). Missing data gives `not_found`.
  Line shapes (0.4.1): `shape` also takes "voigt" (`gaussianFWHM`, `lorentzianFWHM`, each default `fwhm`/2),
  "pseudoVoigt" (`eta`, default 0.5) and "sticks"; an unknown shape is `bad_request` (DOS: Gaussian/Lorentzian only).
  IR takes `transmittance: bool` and `minimumPercent` (default 15). The result adds `shape`, effective `fwhm`,
  `normalization` ("height"|"area"), `transmittance`, and `baseline: 100` for %T.
- `analysis.thermo` also takes `symmetryNumber` and `quasiRRHO: bool`. It returns rows (Electronic energy, ZPE, thermal
  corrections to E/H/G, E+ZPE, E+thermal, H, G, T·S) plus `entropy`, `heatCapacity` (cal/(mol·K)),
  `rotationalConstantsGHz`, `symmetryNumber`, `isLinear` and `frequenciesUsed`.

**Calculations and jobs**
- CalcSpecJSON: enum fields use the MolIO raw values (`program` gaussian/orca/qchem/xtb; `task` energy/optimize/frequencies/
  optimizeAndFrequencies/transitionState/scan/irc/gradient; `dispersion` d3zero/d3bj/d4 or null/"none"; `solvation.model`
  pcm/cpcm/smd/alpb/gbsa). `scan` is `{atoms, start, end, steps}`. `extraKeywords` may be an array or a space-separated
  string. Also accepted: `charge`, `multiplicity` (override the document's), `checkpointName`, `computeFrequenciesAfterTS`.
- `calc.preview` extras: `fileContents: [{name, contents}]`, `outputFile`, and `executable` (resolved path or null).
  Gaussian also gets `warnings: [str]` (adaptations to the installed build, then input-check messages), `check: [InputIssue]`
  and `gaussian: {name, maxMemoryMB: int|null, hasDef2AndGD3: bool}|null` (the located build, from its PE header: 32-bit
  and link year). `InputIssue = {severity: "error"|"warning", line: int|null (1-based), message, fixable: bool}`.
- Gaussian adaptation (`GaussianInstallProfile.adapt`, applied to the spec by `calc.preview` and `calc.run`): a 32-bit build
  gets `%mem` of at most 1500 MB (G09W stops right after Link 1 with 1700 MB or more, so the output has no atoms); builds
  before G09 rev. D.01 (link year < 2013, e.g. G09W A.02) get `def2-SVP`→`SVP`, `def2-TZVP`→`TZVP`, `def2-QZVP`→`QZVP`
  and no `EmpiricalDispersion` (both are Link 1 syntax errors there). Each change is a `warnings` line.
- The Gaussian command line names the output file: `g09 job.gjf job.log` (or g16). With one argument, Windows G09 passes the
  absolute output path to l1.exe unquoted, so in a folder with a space ("VibeView Jobs") the output went to a file named
  after the first word (`C:\Users\<user>\VibeView`) and job.log held only the header: the "no atoms" error.
- `calc.checkInput {program: "gaussian", text}` → `{issues: [InputIssue], repaired: str|null, fixes: [str], gaussian}`:
  structural check of an edited input (Link 0, route, title, charge/multiplicity, molecule, blank-line terminators,
  Geom=Connectivity section, ModRedundant, `--Link1--` steps, %mem against the build, def2/GD3 on old builds). `repaired`
  is the text with the fixable problems repaired (missing title section, missing blank line after a section or at the end,
  %mem above the limit), null when nothing is fixable. Other programs return no issues.
  When `errors` isn't empty, `input` is "".
- `calc.run` fails with `needs_approval` (message: the keywords and paths) when the input or the xtb command line can start other programs (`InputPrograms`) or names
  files on another computer (`ReferencedPath.networkPaths`); repeat it with
  `"allowPrograms": true` once the user agreed.
- `calc.run`/`xtb.run`: `directory` defaults to `<calculations folder>/<name>-<program>-<yyyyMMdd-HHmmss>`, the folder being
  `%USERPROFILE%/calcs/vibeview` unless `calc.setFolder {path}` named another (names use `_`, never spaces; xtb Settings > Output can name
  another folder: the renderer passes `<folder>\<name>-xtb-<stamp>`). `xtb.run` also takes `deleteLogs: bool` (default false):
  after a successful run the `.log` files of the run folder (xtbopt.log, xtbsiman.log…) are deleted and `job.finished`
  lists them in `removedLogs`. `calc.run` also takes
  `baseName` (default "job") and returns `commandLine`, `inputFile` and `outputFile`. A missing program is answered at once
  with `not_installed`. Invalid specs or settings give `bad_request`. For Gaussian, `calc.run` also returns `warnings`,
  `repairs` (fixes applied to `inputText`, which is otherwise written as given) and `check` (InputIssue list of the file
  written); warnings and repairs are also sent as `job.log` stderr lines starting with "VibeView: ". A failed Gaussian
  job's `job.finished.error` is Gaussian's own reason ("syntax error at 'EmpiricalDispersion=GD3BJ'", "stopped right
  after Link 1", "End of file in ZSymb. (l101.exe)") instead of "no atoms".
- `job.finished` extras: `cancelled`, `directory`. For xtb: `energy`, `gradientNorm`, `homoLumoGapEV`, `converged`, `cycles`
  and `frequencies`, plus `errorCode` on failure and `applied` (false when the atoms or bonds changed during the run,
  so the optimised geometry was left in the job folder). `xtb.run`'s `docId` is the source document, which received the optimized
  coordinates (undo step "xtb Optimization", topology kept). `calc.run`'s `docId` is a new document even when the job failed,
  as long as some output could be read. `ok` = exit code 0 and normal termination.

**Gaussian checkpoints (automatic formchk)**
- A Gaussian `.chk` is converted to `.fchk` with `formchk` so orbitals work without a manual step. formchk is looked up in this
  order: `calc.setProgramPath {program: "formchk", path}`, the `VIBEVIEW_FORMCHK` env var, the `GAUSS_EXEDIR` folders, the folder of
  the Gaussian executable, PATH, then on Windows `C:\G16W`, `C:\G09W` and the same names under `%ProgramFiles%`. `calc.programs`
  and `engine.info.programs` gain a `formchk` key (path or null). When `GAUSS_EXEDIR` is unset, it is set to formchk's folder.
- formchk runs in the checkpoint's folder as `formchk <stem>.chk <temp>.fchk` (10-minute timeout, cancellable). The result
  replaces `<stem>.fchk` next to the `.chk` only when that file is missing or older than the `.chk`. A newer `.fchk` is never
  overwritten, and an up-to-date one is used as it is.
- After a Gaussian `calc.run`, the conversion runs before the results are read (its lines appear in `job.log`), so the new
  document has the wavefunction. `job.finished` adds `fchk` (path or null) and `formchkError` (str or null). A failed or
  missing formchk doesn't fail the job.
- `doc.open` of a Gaussian log whose `.chk` companion has no up-to-date `.fchk` answers at once. The summary then has
  `formchkPending: true`, and the conversion runs in the background (listed by `jobs.list` with `kind: "formchk"`).
  When it ends, the engine sends the event **`doc.wavefunction`**
  `{docId, jobId, chk, ok, fchk: str|null, error: str|null, errorCode?, summary: DocSummary}`. With `ok: true` the document now
  has the wavefunction (`summary.hasWavefunction`). `analysis.orbitals`, orbital and density surfaces and DOS then work, and the
  companions list the `.fchk` as used. With `ok: false` the document is unchanged apart from a note on the `.chk` companion. When
  formchk isn't found, nothing runs and no event is sent: the `.chk` companion keeps its "run formchk" hint, plus a note on how to
  point the engine at formchk. `doc.close` cancels a pending conversion, and a closed document gets no event. The event is never
  sent before the `doc.open` response. The same applies to files opened by the console `open` command and by `session.load`.
- DocSummary extra field: `formchkPending: bool`.
- A log without a checkpoint of its own name uses the one its last `%chk` line names, if that is next to it and has the log's atoms and
  final SCF energy (within 2·10⁻⁶ Eh). `doc.attachCheckpoint {docId, path, force?}` → DocSummary takes any .chk/.fchk the user names:
  `other_calculation` when atoms or energy differ (`force` accepts another energy, never other atoms), `checkpoint_unreadable` when
  formchk can't read it (written by another Gaussian version or on another kind of computer).

**Lookup**
- `lookup.suggest` candidates also carry `matchedQuery` and `depictionURL`. When nothing is found, `error` explains why
  and `errorCode` holds the protocol code (`offline`, `timeout`, `not_found`, …).
- `lookup.structure {id | cid, title?}` returns a Molecule with bonds and bond orders (perceived if missing). It doesn't create a
  document: use `doc.new {molecule}` or `edit.apply replaceMolecule`. For a PDB id it is the entry's first model (no residue
  information); to open a protein as a document use `lookup.download`, then `doc.open`.
- `LookupCandidate = {id: "<source>:<identifier>", source, sourceName, identifier, cid (0 when not from PubChem), title,
  iupacName, formula, molecularWeight, canonicalSMILES, synonyms, casNumber, matchKind, matchedQuery, depictionURL,
  thumbnailB64, thumbnailMIME ("image/png" PubChem/CACTUS, "image/jpeg" RCSB, "image/svg+xml" ChEMBL), details: [str]
  (e.g. "X-Ray diffraction · 1.50 Å · 327 atoms · released 1981-04-30", organisms), webURL, drugBankID, chemblID,
  sourceNote, isMacromolecule}`. Ids returned by a search stay valid for `lookup.structure`/`lookup.download`;
  `pubchem:<cid>`, `pdb:<ID>`, `alphafold:<accession>` and `chembl:<ID>` also work without a search.
- `alphafold` (AlphaFold DB, alphafold.ebi.ac.uk): a UniProt accession (`P69905`, `AF-P69905-F1`), or a protein name searched in
  UniProt's reviewed entries; only proteins with a model are listed (UniProt REST API). `isMacromolecule` is true;
  `lookup.download` saves the database's public model file as `AF-<accession>.pdb`. `auto` sends accessions there (PubChem when there is no entry). For a name, `auto` lists PubChem's hits first when one is
  exact, with up to 3 PDB entries after them; otherwise the PDB entries come first. Requests carry `User-Agent: VibeView`.
- `cod` searches the Crystallography Open Database (CC0): seven digits (an entry), a formula (sent in Hill order), a cell
  (`a b c α β γ`, ±1 % and ±1°) or text; `auto` goes there only for `cod 1000041`. One request at a time, 2 s apart, one retry, at most
  8 MB. `lookup.download` saves the entry as `COD-<number>.cif`. Search on demand, not while typing.
- Sources. `pubchem`: as before. `pdb`: a PDB ID (`1CRN`, `pdb:1crn`, `pdb_00001crn`) or RCSB full-text search
  (search.rcsb.org v2); metadata from the RCSB GraphQL API; thumbnail cdn.rcsb.org `<id>_assembly-1.jpeg`.
  `lookup.download` saves files.rcsb.org `<ID>.pdb`, or `<ID>.cif` when the entry has no PDB-format file, to `directory`
  (default `%LOCALAPPDATA%\VibeView\Downloads`). `chembl`: EBI ChEMBL REST, by CHEMBL ID or name search; structures are
  PubChem's 3D conformer for the record's InChIKey, else the ChEMBL molfile with hydrogens added and embedded in 3D.
  `drugbank`: no free API, so DrugBank IDs and names are resolved through PubChem (PubChem lists DrugBank IDs as synonyms);
  candidates carry a `sourceNote` saying so, and the structure is PubChem's. `cactus`: NCI/CADD Chemical Identifier Resolver
  (one candidate, 3D SD file). `scifinder`: always `errorCode: "unavailable"` with an explanation (no public API; needs an
  institutional CAS subscription; CAS numbers resolve through PubChem). `auto`: PDB ID → pdb (PubChem when no entry
  exists), `CHEMBL\d+` → chembl, `DB\d{5}` → drugbank, everything else → PubChem; names also run an RCSB text search, and
  up to 3 PDB entries follow the PubChem hits (all of them when PubChem has none); CACTUS is tried when PubChem finds
  nothing. CAS-number queries add the SciFinder `notice`. Requests have timeouts (10–20 s, downloads 60–120 s); errors map
  to `offline`, `timeout`, `not_found`.
- **mmCIF.** `.cif`/`.mmcif` files (and text starting with `data_`) are read by `MolIO.MMCIFFormat` into the same model as PDB
  files, so the document `format` is `pdb`: `_atom_site` (auth chain/residue numbers and names, altLoc selection, all
  models), `_struct_conf`/`_struct_sheet_range` (helices and strands for `analysis.secondaryStructure` source "file"),
  `_pdbx_struct_assembly_gen` + `_pdbx_struct_oper_list` (assemblies, operator expressions such as `(1-60)` and
  `(X0)(1-60)`), `_cell`. Chain IDs may have several characters. Small-molecule CIF (fractional coordinates) gives
  `parse_error`. Save on a `.cif` document asks for a new file instead of overwriting it.

**Console**
- `command.execute` result extras: `summary` (DocSummary after the line), `cwd`, `opened: [DocSummary]` (from `open …`, files
  are opened as new documents), `jobs: [jobId]` (from `xtb opt`, which starts an xtb job; options `gfn0|gfn1|gfn2|gfnff`,
  `crude…extreme`, `alpb=<solvent>`, `gbsa=<solvent>`, `chrg=N`, `uhf=N`, `cycles=N`, `threads=N`, `sp`, `hess`). Results may
  include `value: {number, unit} | {text} | {atoms}`. `molecule` is non-null only when the line changed the structure.
- `ViewChange` (null when nothing visual changed): `labels` is "atoms" | "charges" | "none" (off). `orbital` is
  `{index (0-based), number (1-based), spin, label}`. `background` is always null, because no console command sets it. Extra keys:
  `vibration: {mode: int|null (0-based; null = stop), frequency}`, `hydrogens: bool`, `hidden: [{atoms, hidden}]`,
  `colors: [{atoms, rgba}]`, `measurements: [[atoms]]`, `rotate: [{axis, degrees}]` (camera turns), `selection: [int]`,
  `exportImage: {path, width, height}|null` (the front end renders the PNG), `close: bool`.
- `command.complete`: `cursor` and `replaceFrom` are UTF-16 offsets (JavaScript string indices). Also returns `cwd`.

**Sessions**
- `session.save {path, docs?: [docId], views?: {docId: object}}`. `docs` defaults to all open documents, and `views` holds
  each document's front-end view state (opaque to the engine). Returns `{path, session}`. The file keeps the macOS top-level
  keys (`format: "vibeview-session"`, `version: 1`, `appVersion`, `saved`, `molecule`, `sourceFile`, `renderOptions`,
  `monitors`, plus `camera`/`orbitalLook`/`activeOrbitalIndex`/`activeModeIndex`/`orbitalIsovalue`/`frameIndex` when the
  first document's view has them). It adds `documents: [{title, sourceFile, format, molecule, view}]`.
- `session.load {path}` → `{session, docs: [{docId, summary, view}]}`. Each document's `sourceFile` is re-opened when it
  exists. If the saved molecule differs, it's applied as the undo step "Restore Session". Otherwise a document is created
  from the saved molecule. macOS sessions (without `documents`) load as one document whose `view` holds the top-level view keys.

**Export** (agent "export", `Sources/VibeViewEngine/Methods+Export.swift`; additive)
- `doc.exportFormats {docId}` → `{formats: [{id, name, extensions, multiFrame, available, note, volumes?}]}`: the
  `engine.info.formats.write` list plus `molden` (geometry, basis set and MOs when the document has a wavefunction, normal
  modes, and all frames as `[GEOMETRIES]`) and `cube` (`available` only when the document has volumes; `volumes` names them).
  `multiFrame` is true for `xyz`, `sdf`, `pdb` (MODEL records) and `molden`.
- `doc.exportAs {docId, format, frames: "current"|"all"|[int] = "current", atoms: [int]|null, energies: bool = true,
  volume: str|null}` → `{text, format, extension, frameCount, atomCount}`. `current` is the edited document molecule (with
  bond orders); frame indices are 0-based file frames (bonds perceived). Single-structure formats write the last requested
  frame. `atoms` writes only those atoms (bonds between them kept; charge 0 / multiplicity 1 when it's a fragment).
  With `energies`, XYZ title lines and SD data items (`ENERGY_HARTREE`, `FRAME`) carry the frame energies (aligned with the
  last frames when the result lists more energies than geometries). Molden writes the wavefunction and modes only for the
  whole molecule. Ordered per document like `doc.export`. It returns text only; the front end writes it to the path the
  user chose in a Save dialog.

**Calculation catalog, edited input, program paths** (additive)
- `spec.method` and `spec.basis` are written verbatim in the program's spelling (Gaussian route `method/basis`, ORCA `!` line,
  Q-Chem `METHOD`/`BASIS` in `$rem`, the method lower-cased). The front end's catalog (`windows/renderer/src/calc-catalog.js`)
  picks the keyword per program; the engine accepts any keyword. Rules the engine applies:
  - Basis-free methods need no `basis`, and a basis sent with them is dropped: semiempirical (`PM7`, `PM6`, `PM3`, `AM1`,
    `PM3MM`, `RM1`, `MNDO`, `ZINDO`, …), xtb (`GFN*`), every `*-3c` composite (`HF-3c`, `PBEh-3c`, `B97-3c`, `r2SCAN-3c`,
    `wB97X-3c`, …) and Gaussian's composite models (`CBS-QB3`, `CBS-4M`, `CBS-APNO`, `G1`…`G4`, `G3MP2`, `G3B3`, `G4MP2`, `W1U`,
    `W1BD`, `W1RO`). Any other method with an empty basis gives the error "basis set is empty".
  - `dispersion`: Gaussian `d3zero` → `EmpiricalDispersion=GD3`, `d3bj` → `GD3BJ`, `d4` is ignored (no Gaussian keyword);
    ORCA `D3ZERO`/`D3BJ`/`D4`; Q-Chem `DFT_D D3_ZERO`/`D3_BJ`/`D4`. Methods with built-in dispersion (wB97X-D, B97-D3, …)
    should be sent with `dispersion: null`.
  - `unrestricted: true`: Gaussian prefixes `U` (not for names starting with `U`/`RO`, nor for composite models); ORCA adds
    `UKS` for DFT and `UHF` for wavefunction methods (HF, MP2, RI-…, SCS-…, CC…, DLPNO-…, QCISD, CIS, CASSCF, NEVPT), nothing for
    basis-free methods; Q-Chem `UNRESTRICTED true`.
  - `extraKeywords`: Gaussian/ORCA keywords appended to the route / `!` line (e.g. the ORCA `/C` auxiliary basis, `RIJCOSX def2/J`);
    for Q-Chem each entry is one `$rem` line (e.g. `ECP def2-ECP`). The engine adds no SCF/optimisation iteration limits of its
    own; the front end puts those into `extraKeywords`/`extraInput`.
- `calc.run {inputText}`: the input file as the user edited it in the setup dialog. It is written verbatim as the input file
  (a final newline is added) instead of the generated one; everything else (file names, command line, output parsing) still
  comes from `spec`. Blank `inputText` gives `bad_request`. For Gaussian, a `%chk=` line in the edited text decides which
  checkpoint is converted with formchk.
- `calc.preview.commandLine` and `executable` name the program `calc.run` will start (the located or configured executable,
  e.g. `C:\G09W\g09.exe` rather than `g16`). When none is found, the command line uses the default name (`g16`, `orca`, …) and
  `executable` is null.
- Program paths (`calc.programs`, `engine.info.programs`, `calc.preview.executable`, command lines) are native paths: on
  Windows with backslashes and without doubled separators (`C:\G09W\g09.exe`, UNC `\\server\share\…`).
- Gaussian output name: Gaussian on Unix writes `<base>.log`, the Windows builds (G09W/G16W) write `<base>.out`. A finished
  Gaussian job reads whichever exists (the newer one when both do) and tails both while it runs. The result document's
  path/fileName are the file actually read. `calc.run.outputFile` stays the planned `<base>.log`.

**Protein secondary structure** (`Sources/VibeViewEngine/Methods+Structure.swift`; used by the cartoon view)
- `analysis.secondaryStructure {docId, frame?: int, source?: "auto"|"file"|"computed" = "auto"}` (cancellable) →
  `{atomCount, residueCount, residueSource: "file"|"topology", source: "file"|"computed"|"none", ss: str, chain: [str],
  seq: [int], iCode: [str], name: [str], n: [int], ca: [int], c: [int], o: [int], segments: [[start, end]],
  polymerAtoms: [int], waterAtoms: [int], helixCount: int, strandCount: int, chains: [str], atomChain: [int],
  assembly: {id: str, chains: [str], parts: [{chains: [str], operators: [[12 numbers]]}]}|null}`.
- Residues come from the PDB file's ATOM/HETATM records when the document was opened from a `.pdb` file with `doc.open`
  (atoms matched by coordinates, `frame` selects the MODEL). Otherwise (other formats,
  `doc.openText`, or no matching records) the backbone is perceived from the bond graph: N–CA–C(=O) residues linked by C–N
  bonds, chains `A`, `B`, … numbered from 1, `name` "UNK". Fewer than 3 such residues count as no protein (`residueCount` 0,
  `source` "none", empty arrays).
- Per-residue arrays are parallel and in chain order. `n`/`ca`/`c`/`o` are 0-based atom indices (`o` may be -1).
  `segments` are half-open residue ranges `[start, end)` of continuous backbone; a new segment starts at a chain change or
  when C(i)–N(i+1) > 2.0 Å (CA(i)–CA(i+1) > 4.3 Å when a residue lacks its N or C). A residue needs a CA and an N or a C.
  From file records, residues are standard amino acids (also when written as HETATM) plus any residue peptide-linked to a
  neighbour (modified residues such as MSE); a lone non-standard group is a ligand even when it has N/CA/C atom names.
- `ss` has one character per residue: `H` α-helix, `G` 3₁₀-helix, `I` π-helix, `E` strand, `B` isolated bridge, `T` turn,
  `L` loop. With `source: "auto"` the file's HELIX/SHEET records are used when present (`source` "file"; HELIX class 5 → `G`,
  class 3 → `I`, else `H`; SHEET → `E`; all other residues `L`), otherwise a simplified DSSP runs (`source` "computed"; backbone
  H-bond energies, the amide H is placed when the file has none). `"file"` never runs DSSP (`source` "none" and all `L` without
  records), and `"computed"` ignores the records. `helixCount`/`strandCount` count runs of H/G/I and of E within segments.
- `polymerAtoms`: residue atoms plus the hydrogens bonded to them. `waterAtoms`: atoms of HOH/WAT/DOD/H2O/SOL/TIP*/SPC
  residues and their hydrogens. An invalid `source` or an out-of-range `frame` gives `bad_request`.
- `chains`: chain names (residue chains first, then chains met only on other atoms); `atomChain[i]` indexes it, -1 when
  the atom has no record. `assembly`: biological assembly 1 from the file's REMARK 350 (null without one, or when the residues
  are not from the file); operators are row-major 3×4 matrices `[r11 r12 r13 t1 r21 … t3]` in Å applied to the part's chains.
  The front end shows only the assembly's chains in cartoon mode and draws the non-identity operators as copies.
- Nucleic acids follow the protein residues in the same arrays: `ss` `N`, `ca` = C4', `c` = C3', `o` = C1', `n` = -1, and `tip` = the end
  of the base (N1 of purines, N3 of pyrimidines; -1 for amino acids). `nucleotideCount` of the `residueCount` residues are
  nucleotides; each linked strand is a segment. They come from file records only: standard names, or modified residues linked
  O3'–P to a neighbour (a lone ATP is a ligand).
- `bFactor`: mean B factor per residue (null when the residues are not from the file or it has none). `predicted`: the file is a
  predicted model (AlphaFold, ESMFold), whose B factors are the confidence pLDDT, 0–100.
- `groups` (Methods+ResidueGroups.swift; residue hover names and residue focus, renderer residue-focus.js):
  `{name: [str], chain: [str], seq: [int], iCode: [str], water: [bool], atomGroup: [int]}`, one entry per residue group of
  every kind (amino acids, ligands, waters). From file records a group is a run of consecutive ATOM/HETATM records with the
  same chain, number, insertion code and name; otherwise the perceived residues. `atomGroup[i]` indexes the arrays, -1 when
  the atom has no residue (e.g. hydrogens added later).

**PDB reading** (`MolIO.PDBFormat`). Only one alternate location per residue is kept (the altLoc label with the highest summed
occupancy, ties to the first label; blank altLoc atoms always kept). A multi-MODEL file opens on model 1, the other models are
frames (the Trajectory tab starts at model 1). Ligands and other non-standard residues get perceived bond orders
(`PDBLigandBondOrders`: geometry-based implicit hydrogens, then valence matching and aromaticity) unless their CONECT
records state multiplicities; standard residues keep their templates.

**Z-matrix** (`Sources/VibeViewEngine/Methods+ZMatrix.swift`, MolCore `ZMatrix`). Rows are 0-based, and `order[row]` is the
document atom index shown in that row. Every edit is one undo step.
- `zmatrix.get {docId, ordering?: "connectivity"|"input" = "connectivity", order?: [int], refs?: [[int|null]], variables?: bool = false}`
  → `ZMatrixJSON` = `{atomCount, ordering, order: [int], refs: [[bondRow, angleRow, dihedralRow]] (null where absent),
  refsUsed: bool, rows: [{row, atom, z, symbol, label, bondRow, bondAtom, bond, bonded: bool, angleRow, angleAtom, angle,
  dihedralRow, dihedralAtom, dihedral}], gaussian: str, gaussianVariables: str, orca: str, charge, multiplicity}`.
  `*Atom` fields are document atom indices, `bond` is in Å, angles in degrees (null where the row has none). `order` is used
  when it is a permutation of all atoms, and `refs` (one entry per row, distinct earlier rows) only together with such an
  `order`. `gaussian` is the bare Gaussian Z-matrix (with `R2`/`A3`/`D4` variables when `variables` is true),
  `gaussianVariables` always the variable form, `orca` a `* int charge mult … *` block. More than 4000 atoms gives `bad_request`.
- `zmatrix.edit {docId, ordering?, order?, refs?, row, field: "bond"|"angle"|"dihedral", value}` or `{…, changes: [{row, field,
  value}]}` → `{summary, molecule, zmatrix: ZMatrixJSON}` (undo "Edit Z-Matrix"). Atoms that don't depend on the edited rows
  keep their positions. `bad_request` for a row out of range, a row without that field (rows 0–2), a distance ≤ 0.01 Å or an
  angle outside (0, 180]. Dihedrals are wrapped to (−180, 180].
- `zmatrix.parse {text}` → `{molecule, rowCount, dummyCount, variables: {name: value}, source, chargeGiven, atomCount}`. It
  accepts a bare Gaussian Z-matrix (`source` "gaussian"; variables section optional, optional leading `charge mult` line, dummy
  atoms `X`), a whole Gaussian input (`gaussianInput`), an ORCA `* int` block or input (`orcaInput`) and bare ORCA internal rows
  (`orcaInternal`). Bonds are perceived. Text that can't be read gives `parse_error`.
- `zmatrix.apply {docId?, text, newDocument?: bool, order?: [int], title?}` → `{summary, molecule, mode: "new"|"positions"|"replace",
  docId, source}`. Without `docId`, or with `newDocument`, a new document is created (`mode` "new"). Otherwise, when `order`
  maps the parsed rows onto the document atoms with the same elements, only positions change (`positions`, undo "Edit
  Z-Matrix"); else the structure is replaced (`replace`, undo "Z-Matrix"). Charge and multiplicity come from the text when it
  states them.
- `zmatrix.addAtom {docId, z, bondAtom?, angleAtom?, dihedralAtom?, bond?, angle?, dihedral?, bondOrder?, addHydrogens?: bool = false,
  dryRun?: bool = false}` → `{defaults: {bondAtom, angleAtom, dihedralAtom, bond, angle, dihedral, hybridization, position},
  position: [x,y,z], atom?: int, summary?, molecule?}`. Reference atoms are document indices. Missing ones default to the last
  selected (or last) atom and its neighbours, the distance to the covalent bond length, the angle to the reference atom's
  hybridization, and the dihedral to the roomiest staggered position. `dryRun` returns only `defaults` and `position`. Undo
  "Add Atom (Z-Matrix)".

**XYZ text** (`Sources/VibeViewEngine/Methods+XYZText.swift`, MolIO `XYZText`; Coordinates tab ▸ XYZ, macOS 506a568/78d12bb/28876fd).
- `xyztext.get {docId, full?: bool}` → `{text, atomCount, editable: bool, maxEditableAtoms: 5000}`: count line, title line, `El  x y z` (Å, 6
  decimals). Above 5,000 atoms `text` is only sent with `full` (the front end then offers Copy and Open as New Document only).
- `xyztext.parse {text}` → `{ok: true, atomCount, title}` or `{ok: false, error: {line, message, text: "Line N: …"}}` (never an
  RPC error for bad text). A lone integer on the first line is the count line (ignored: the atom lines decide; the next line is
  the title unless it is an atom and the count only adds up with it). Also reads Gaussian freeze-flag lines (`C -1 x y z`) and
  Standard orientation rows (`1 6 0 x y z`).
- `xyztext.apply {docId?, text, newDocument?: bool, title?}` → `{summary, molecule, mode: "positions"|"replace"|"new", docId,
  message}`. Same count and elements in the same order: positions only (bonds, colours, labels kept; undo "Edit Coordinates").
  Otherwise the structure is rebuilt with bonds from distances, keeping title, charge, multiplicity and cell (undo "Replace
  from XYZ"). Without `docId` or with `newDocument` a new document is created. Bad text gives `parse_error` "Line N: …".

**Jobs: input files, viewers, geometry check, ORCA orbitals** (`Sources/VibeViewEngine/Methods+Jobs.swift`, `Methods+Calc.swift`)
- `calc.preview` adds `inputFile` (the name the input is written to). For xtb, `input` is the editable preview: the command line
  as a comment, then the XYZ file (`# xtb job.xyz --opt --chrg 0 …`, `# job.xyz:`, blank line, XYZ; `MolBuild.XTBInputPreview`).
- `calc.run` adds `inputEdited: bool` (the text was edited by hand; recorded for `job.files`) and `orcaMolden: bool = true`.
  For xtb, `inputText` is that preview: the arguments come from its command line (it must name xtb and the input file), the
  XYZ part is written as the input; a malformed preview gives `bad_request`. A release-layout xtb (`<prefix>\bin\xtb.exe` with
  `<prefix>\share\xtb`) gets `XTBPATH` unless one is set. The response adds `orcaMolden`.
- `calc.checkInput {program: "xtb", text, inputFile?}` → `issues` with one error when the preview can't be read back.
- After an ORCA `calc.run` that wrote `<base>.gbw` (and was not cancelled), `orca_2mkl <base> -molden` runs in the job folder
  (`orca_2mkl.exe` next to `orca.exe`, else on PATH; status `postprocessing`; its lines in `job.log`), so `CalcJobResults.collect`
  loads `<base>.molden.input` as the wavefunction. `job.finished` adds `molden` (path|null) and `moldenError` (str|null); a failed
  conversion doesn't fail the job. A `.gbw`/`.chk` companion is reported "not needed" once orbitals came from another file.
- The program's stderr is saved as `<base>.stderr.txt` in the job folder when there was any; `job.finished.errorFile` names it.
- `calc.preflight {docId}` → `{warnings: [{kind: "isolatedAtom"|"stretchedBond"|"fragments", atoms: [int], message, distance?,
  ratio?, sizes?}], text: str|null}`: an atom with no neighbour within 3 Å, a stored bond longer than 1.6 × the sum of the
  covalent radii, or several disconnected fragments (`MolBuild.GeometryPreflight`). `text` is the confirmation message (at most
  five problems, ends "Run anyway?"), null when the geometry looks fine. The front end asks before Run (calc setup, xtb).
- `job.files {jobId | directory}` → `{directory, files: [{name, size, modified (ms), role, path}], inputFile, outputFile, errorFile,
  moldenFile, commandLine, status, program, inputEdited}`. `role`: `input`, `output`, `error`, `orbitals`, `geometry`, `data`,
  `binary`, `other`. `directory` works for jobs the engine no longer knows (after a restart); the named files are null then.
- `job.readFile {jobId | directory, name, maxBytes = 4 MB (max 64 MB)}` → `{name, path, size, truncated, text}`. `name` is a plain
  file name in the job folder (paths give `bad_request`), binary files give `bad_request`; a larger file returns its last
  `maxBytes` (from the first full line) with `truncated: true`.
- `jobs.list` entries add `program`, `inputFile`, `outputFile`, `errorFile`, `moldenFile`, `inputEdited`.
- Cancel and timeout stop the whole process tree. On Windows each started program is put in a job object
  (`JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE`): cancel terminates the job (Gaussian's links, ORCA's `orca_*` helpers, `mpiexec`/`smpd`
  and the MPI ranks, also when their parent already exited); helpers still running when the program exits are stopped when the
  job closes; when the job object can't be created, `taskkill /T /F` is used. The result no longer waits for a pipe a leftover
  child holds open (3 s after a stop, 30 s otherwise).
- xtb installed by the app (Calculate > Install xtb…, `windows/main/xtb-install.js`) lives in `%APPDATA%\VibeView\xtb\{bin,share}`
  (`ProgramLocator.managedDirectory`), which the xtb search includes.

**2D structure drawing** (agent "drawing2d", `Sources/VibeViewEngine/Methods+Drawing.swift`; MolCore `Depictor`,
`StructureDrawing`, `Depiction.cdxml()` / `.molfile2D()` ported from the macOS app; additive)
- `drawing.depict { docId | molecule | smiles, frame?, atoms?: [int], selection?: [int], explicitHydrogens=false,
  atomNumbers=false, colorByElement=true, subscriptDigits=false, bondLength=30 }` → `{ status: "ok"|"empty"|"tooLarge"|"error", message?, subset:
  "all"|"atoms"|"selection"|"ligand"|"smiles", smiles (canonical, as lookup.identify), svg, width, height, bondLength (px),
  atomIndex: [int], atomX: [num], atomY: [num], bondAtoms: [a0,b0,a1,b1…], formula, drawnAtomCount, heavyAtomCount,
  hydrogensAdded, limit, title }`. ChemDraw-style skeletal drawing: regular rings (fused, peri-fused, spiro; bridged
  systems relaxed), 120° zig-zag chains, hydrogens folded into heteroatom labels (OH, NH2, H3N+), Kekulé double bonds
  drawn inside rings. `atomIndex[k]` is the source atom of drawn atom k (-1 for a hydrogen added for the drawing);
  `atomX/atomY` are its position in the SVG's px coordinates (y down), for highlighting. Structures without any
  hydrogen (PDB ligands, heavy-atom sketches) get their hydrogens completed on a copy first (as in `lookup.identify`).
  `atoms` draws only those atoms (plus their hydrogens). Structures with more than 300 heavy atoms are not drawn whole:
  the `selection` is drawn when it is non-empty and fits, otherwise the largest small piece (2–150 heavy atoms, carbon
  preferred: the ligand), otherwise `status: "tooLarge"` with a message.
  `sketch: { atoms, bonds }` (as in `structure.fromSketch`) instead of a document draws the 2D editor's sketch where its
  atoms are (subset "sketch", no `smiles`).
- `drawing.export { …same as drawing.depict…, format: "svg"|"cdxml"|"mol" }` → `{ status, format, text, extension,
  mime, subset, message, smiles }`. CDXML uses the ACS Document 1996 settings (opens editable in ChemDraw); the 2D
  molfile is V2000 with the drawing's coordinates (1.5 Å bonds) and `M  CHG` lines.
  Stereo (0.6.0, agent "stereo"): `drawing.depict` also returns `atomZ`, `atomCharge`, `atomLabel` (free-text label or null), `bondOrders` (1/2/3) and
  `wedges: [[bondIndex, narrowAtom, 1 (wedge) | 6 (hash)]]`; tetrahedral centres are drawn as wedges/hashes (read from the
  3D coordinates, or from @/@@ of a `smiles`), E/Z double bonds keep their geometry, and `smiles` includes @/@@ and / .
  The SVG draws wedges (polygon) and hashes, CDXML uses `Display="WedgeBegin"|"WedgedHashBegin"`, the molfile stereo
  field 1/6.
  A centre has four different substituents; two of them may differ in their own configuration only (xylitol). Atoms of a ring
  that are cis or trans to each other count as well (1,4-dimethylcyclohexane, inositol, decalin). Other marks and wedges say
  nothing and are left out of `smiles`.
  Free-text labels: an atom of a molecule may carry `pseudoLabel` ("R1", "Ar"; present only when set), drawn instead of
  its symbol. MOL/SDF files keep it as `R#` + `M  RGP` (R1…R999 on generic atoms) or as an atom alias (`A  n`);
  `subscriptDigits` draws R1 with a subscript 1.

**SMILES → 3D and the 2D editor** (agent "stereo", `Sources/VibeViewEngine/Methods+SMILES.swift`; MolBuild `SMILES3D`,
 MolCore `Stereo.swift`; additive)
- `structure.fromSMILES { smiles, target: "none"|"replace"|"new"|"layer" = "none", docId?, name? }` → `{ molecule,
  formula, atomCount, smiles (canonical, with stereo), stereo: { centres, doubleBonds }, target, summary? (replace: the
  document; new: the new document), layer? }`. Offline: the 2D depiction is lifted into 3D and relaxed with UFF; @/@@ and
  /  are kept. Limit 250 heavy atoms. `replace` is one undo step ("Structure from SMILES").
- `structure.fromSketch { atoms: [{ z, x, y, charge?, label? }], bonds: [{ a, b, order: 1|2|3, stereo?: "wedge"|"hash" }],
  build=false, layout=false, target?, docId?, name? }` → `{ smiles, formula, stereo, hydrogens: [int] }` plus `points`
  (layout: clean-up coordinates) and, with `build`, the structure.fromSMILES fields. Wedges start at `a` (the
  stereocentre); E/Z comes from the drawn double bonds. Used by the 2D editor (sketch-editor.js).
- Console: `smiles` prints the canonical SMILES (with stereo); `smiles 'SMILES' [replace|new|layer]` builds it (new
  documents come back in `opened`, layers in view change `layers: { added: [layer] }`); `draw` → view change
  `drawing: { action: "panel" }`, `draw edit` / `draw 'SMILES'` → `{ action: "edit", smiles? }`; `draw file.svg|cdxml|mol
  ['SMILES'] [numbers] [mono]` writes a 2D drawing.

**Symmetry elements** (agent "symmetry", `Sources/VibeViewEngine/Methods+Symmetry.swift`; MolCore
`PointGroup+Display.swift`, `Symmetry.refined` ported from the macOS app; additive)
- `analysis.symmetryElements { docId, tolerance=0.1, maxAtoms=400 }` → `{ pointGroup, order, tolerance, center: [x,y,z],
  radius, principalAxis: [x,y,z]|null, elements: [ { index, kind: "rotation"|"improper"|"reflection"|"inversion",
  symbol, label, order: int|null, direction: [x,y,z]|null, position: [x,y,z] } ] }`. Every element passes through
  `center` (the mass-weighted centre, = `position`); `direction` is the unit axis (rotation, improper) or plane normal
  (reflection), null for the inversion centre. `symbol` is `Cn` (`C∞`), `Sn`, `σh`, `σv`, `σd`, `σ` or `i`; `label` is
  the list text ("C6 axis", "σv mirror plane", "S6 improper axis", "i inversion centre"). Planes: σh ⟂ the principal
  axis; vertical planes are σd in Dnd and Td, alternate σv (the class with more atoms in it) / σd in Dnh and C2kv (k>1),
  else σv; Oh: σh ⟂ a C4 axis, else σd; D2h and Ih planes are σ; Cs, Cnh and Th planes σh. Generators as in
  `analysis.symmetry` (one entry per distinct axis / plane; the identity is left out). Axes and normals are refined to
  the atoms by least squares (pairing from the detected operation), so they sit on the atoms of a nearly symmetric
  structure; a refinement that would fit the atoms worse keeps the detected direction. `radius` = largest atom distance
  from the centre + 0.8 Å (draw axes `2·radius + 1` long, plane discs `radius + 0.4`). Above `maxAtoms` the answer is
  `{ pointGroup: null, tooLarge: true, atomCount, elements: [] }`.
- Console `symmetry [show [n...] | hide] [tol=<Å>]` (alias `pointgroup`): prints the point group and the numbered
  elements; `show`/`hide` add the view change `symmetry: { action: "show"|"hide", elements: [0-based]|null (all),
  tolerance }` to the `command.execute` result (the front end draws them, `windows/renderer/src/symmetry-layer.js`).

**Layers** (agent "layers", `Sources/VibeViewEngine/Methods+Layers.swift`; MolCore `Alignment.swift` ported from the
macOS app; additive)
- Overlay structures (conformers, optimisation frames, poses from another program) on a document. The engine keeps each
  layer's file coordinates and its aligned coordinates per document; opacity, tint and visibility are front-end state
  (`windows/renderer/src/layers.js`, drawn by `layer-overlay.js`). A layer is `{ layerId, name, formula, atomCount,
  molecule: Molecule (aligned coordinates when aligned), fit: Fit|null, problem: str|null }`, with `Fit = { atoms:
  "heavy"|"all", rmsd, heavyRmsd, matched, method: "order"|"connectivity", reordered: bool, summary }` (`summary`:
  "0.214 Å over 12 heavy atoms", plus "(heavy x Å)" for an all-atom fit and ", atoms matched by bonds" when reordered).
- Alignment options on every aligning call: `atoms: "heavy"|"all"` (default heavy; hydrogens follow a heavy-atom fit but
  don't count; H2-only molecules fall back to all atoms), `matching: "auto"|"order"|"graph"` (default auto: the file
  order when both list the same elements in the same order, and every element- and bond-preserving mapping of the
  heavy-atom skeleton (up to 2000 mappings / 1.5 s), keeping the lowest RMSD, so flipped phenyls and swapped methyls pair
  the way that fits best; in an all-atom fit the hydrogens are then paired by position after the heavy-atom fit, preferring
  hydrogens on matched heavy atoms). `frame: int` aligns on that frame of the document instead of its structure.
- `layer.load { docId, path, align=true, atoms, matching, frame, maxFrames=60 }` → `{ layers: [new layers], added,
  ensemble: bool, truncated: bool }`. Any readable format. XYZ, SDF and multi-model PDB files with several structures
  give one layer per structure (named "<file> #k"; SDF records with a title "<title> (<file> #k)"); other files
  (calculation outputs, inputs, …) give their final geometry. Layers that can't be aligned are still added, with `fit:
  null` and the reason in `problem`.
- `layer.add { docId, molecule?, name?, align=false, frame? }` → `{ layer }`. Without `molecule`: a snapshot of the
  structure (or of `frame`), named "Snapshot n". The front end also uses it to re-send layers after an engine restart.
- `layer.addFrames { docId, frames: [int] | "first" | "last" | "firstLast" | "all" (first 60), align=true }` →
  `{ layers }`, named "Frame k" (1-based). `not_found` for an index out of range; `bad_request` without frames.
- `layer.list { docId }` → `{ layers }`; `layer.remove { docId, layerId | all: true }` → `{ layers }` (what is left).
- `layer.align { docId, layerId?, atoms, matching, frame }` → `{ layers (the aligned ones), aligned, failed }`.
  A failed fit sets `problem` ("can't align: different numbers of heavy atoms (5 vs 7)", "can't align: the atoms don't
  correspond (different elements or bonds)") and puts the layer back on its file coordinates.
- `layer.reset { docId, layerId }` → `{ layer }` back on its file coordinates (`fit` and `problem` null).
- `layer.rmsd { docId, path | molecule, atoms, matching, frame }` → `{ rmsd, heavyRmsd, matched, method, reordered,
  atoms, summary, positions: [x0,y0,z0,…] (superposed) }` without adding a layer (first structure of the file);
  `bad_request` with the reason when the structures don't correspond.
- Console: `layer [list | add <files…> | snapshot | frames [first|last|firstLast|all] | align [heavy|all] [auto|order|graph]
  | opacity <n|all> <0-1> | show|hide <n|all> | tint <n|all> <colour|element> | remove <n|all>]` and
  `rmsd [heavy|all] [file]` are handled by the front end (layers.js, before `command.execute`), since they change
  display state; relative paths are taken from the document's folder.
- UI: File > Add Layer… (Ctrl+Alt+O), View > Layers, palette entries, Shift+drop of files (or a drop on the panel) adds
  them as layers. Smoke test: `VIBEVIEW_SMOKE_LAYER="<file>[|heavy|all][|auto|order|graph][|menu|tints]"`.

### Collections and energy diagrams (0.6.0, Methods+Collections.swift)
- `collection.open { path }` → `{ collectionId, fileName, path, kind: "sdf"|"smiles"|"csv", count, columns: [str],
  truncated, failed, smilesColumn }`. SDF (broken records kept as entries without a structure), SMILES ("SMILES [name]"
  per line, `#` comments, an unparsable header skipped), CSV/TSV/semicolon tables with a SMILES column (found by name,
  else by content); up to 100 000 entries, parsed on all cores.
- `collection.rows { collectionId, indices: [int] | offset, limit }` → `{ rows: [{ index, name, smiles, formula, mass,
  valid, problem, threeD, atomCount, properties: [[name, value]] }] }`.
- `collection.depict { collectionId, indices (≤400), bondLength=20 }` → `{ items: [{ index, svg|null, width, height,
  message }] }` (2D drawings computed on demand, cached; transparent background).
- `collection.filter { collectionId, text, substructure, sort: "index"|"name"|"formula"|"mass"|"smiles"|"prop:<column>",
  descending }` → `{ indices, count, total, substructureStatus, queryValid }`. Cancellable. Substructure: SMILES on heavy
  atoms with aromaticity perceived on both sides; `*` any atom, `[#N]` atom by number, `~` any bond.
- `collection.entry { collectionId, index, open=true }` → `{ summary, how: "file3D"|"smiles3D", name }` (a new document;
  SDF 3D coordinates kept, otherwise MolBuild SMILES3D), or `{ molecule, how }` with `open: false`.
- `collection.close { collectionId }`.
- `energy.read { paths }` → `{ entries: [{ path, fileName, label, energies: { electronic, zpe, enthalpy, gibbs } (Eh),
  imaginaryModes, imaginaryFrequencies, isTransitionState (exactly one imaginary mode), hasFrequencies,
  thermoSource: "printed"|"computed"|"none", temperature, formula }], problems: [str] }`. Without printed
  thermochemistry, ZPE/H/G are computed from the frequencies (RRHO, 298.15 K, 1 atm).
- `energy.diagram { levels: [{ label, energy (Eh), ts }], unit: "kcal"|"kJ"|"eV"|"hartree", kind:
  "electronic"|"zpe"|"enthalpy"|"gibbs", reference, decimals, title, showValues, showAxis, highlightTS, width=760,
  height=460, format: "svg"|"pdf", colors?: { accent, foreground, muted, background|null } }` → `{ svg | pdfB64,
  relative, formatted, unit, width, height }` (MolAnalysis/EnergyDiagram.swift; PNG is rasterised by the front end).
- UI: File > Open Collection… (collections.js; grid / table, virtual scrolling, opening an entry hides the window behind
  a pill in the corner), Calculate > Energy Diagram… (Ctrl+Alt+E, energy-diagram.js). Smoke tests:
  `VIBEVIEW_SMOKE_COLLECTION="<file>[|substructure[|table|open]]"`,
  `VIBEVIEW_SMOKE_ENERGY="<f1>,<f2>,…[|label1;label2;…[|title[|unit]]]"`.

**Atomic charge schemes** (agent "charges", macOS 412ed36; MolCore `ChargeSchemes.swift`, engine `Methods+Charges.swift`,
MolCommand `ChargesCommand.swift`, renderer `charges.js`):
- Parsers: Gaussian `ESP charges:` (named `ChelpG` / `MK` / `ESP` after the route's Pop= keyword), ORCA `CHELPG Charges`.
- `doc.result`: `charges` keyed by canonical scheme name, `chargeSchemes: [{name, help}]` in display order (only schemes
  with one value per atom of the shown structure).
- `command.execute` takes `agent: "safe"|"full"` when an AI agent runs the line. `safe` answers `not_allowed` for what
  `command.agentRefusal` refuses; with either, commands don't write programs or scripts, or into the Start menu or VibeView's
  own folders (MolCommand AgentFilePolicy).
- `command.execute` takes `chargeScheme` (the scheme the front end shows). `charges [<scheme>|list|off]`: `list` prints
  the schemes (active one in brackets) and the per-atom values; `charges <scheme>` (any spelling: loewdin, natural,
  chelpg…) gives the view change `charges: {scheme}`; `charges off` gives `charges: {off: true}` (element colours).
- UI: Inspector ▸ Atomic charges (scheme, colour by charge, labels, symmetric range ± with presets and legend, range/sum,
  the selected atom in every scheme), Compare schemes… (every atom × scheme, copy as CSV), Results ▸ Summary row,
  View ▸ Charges, palette `Charges: …`. Viewport option `chargeRange` (0 = largest |q|). Smoke test:
  `VIBEVIEW_SMOKE_CHARGES='{"scheme":"ChelpG","labels":true,"range":0.5,"select":[0],"compare":true}'`.

**Docking formats** (MolIO `DockingFormats.swift`)
- `mol2` (Tripos MOL2, read and write): several molecules are frames; partial charges and bond orders are kept, SYBYL atom types are
  worked out from the bonds when writing. `pdbqt` (AutoDock, read only): Vina's poses are frames titled `name · −8.1 kcal/mol`, with
  the partial charges.
- PDB files written by VibeView keep a total charge or multiplicity in
  `REMARK 999 VIBEVIEW CHARGE AND MULTIPLICITY <charge> <multiplicity>`, and read it back.

**More program outputs** (MolIO `VaspOutput`, `EspressoOutput`, `CP2KOutput`, `Psi4Output`, `MopacOutput`, `TurbomoleOutput`,
`PeriodicOutputCommon`; all read only, found by content)
- `vaspOutput` (OUTCAR, vasprun.xml), `espressoOutput` (pw.x), `cp2kOutput`, `psi4Output`, `mopacOutput` (.out and .arc),
  `turbomoleOutput` (dscf, ridft, ricc2, statpt, aoforce) and `turbomoleData` (the "$" groups of `coord`, `gradient` and
  `control`, whose `file=` groups are read from the same folder). Steps carry their own `cell`.
- `energies` are Hartree throughout. When a program's number isn't a plain total energy, `doc.result` `info.rows` has a row
  "Energy shown" (`CalculationInfo.energyLabel`): VASP energy(sigma->0), pw.x with smearing, MOPAC's heat of formation.
- VASP eigenvectors are mass-weighted and become Cartesian displacements; with Born charges in the OUTCAR the IR intensities
  follow from them. The three translations of the cell are left out. MOPAC and pw.x runs have no IR intensities here.
- CP2K keeps later structures in `<project>-pos-1.xyz` (and cells in `<project>-1.cell`): companions, merged by every reader of the
  file (opening, converting, aligning) when they are in the same folder. Without them only the starting structure is shown and a message names the missing file.
- Psi4 frequencies by finite differences: only the reference geometry is kept, not the displaced ones.

**Periodic structures** (agent "crystals", macOS 412ed36; MolCore `UnitCell.swift`, MolIO `CrystalFormats.swift`, engine
`Methods+Crystal.swift`, MolCommand `CrystalCommand.swift`, renderer `unit-cell.js`):
- Formats: `crystalCIF` (small-molecule CIF, symmetry operations expanded, told apart from PDBx/mmCIF by content:
  `_cell_length_a` + `_atom_site_fract_x`), `poscar` (VASP 4/5 POSCAR/CONTCAR, `.vasp`, `.poscar` or a file named
  POSCAR*/CONTCAR*), extended XYZ (`Lattice="…"` in the comment line, read and written). Both new formats are writable:
  `.cif` always writes a P1 crystal CIF (mmCIF stays read-only), `.vasp`/POSCAR/CONTCAR write VASP 5 direct
  coordinates; a structure without a cell is boxed (10 Å margin). Crystals get bonds but no perceived bond orders.
- `Molecule.cell` (see the shape above; `density` in g/cm³, null when unknown). `edit.apply` keeps the cell.
- `crystal.supercell { docId, n: [na, nb, nc] }` (1…20 each, at most 200,000 atoms) and `crystal.wrap { docId }` →
  `{ summary, molecule }`, one undo step each ("Supercell 2×2×2", "Wrap into Cell"); bonds are perceived again.
- Console: `cell [show|hide|wrap]` (prints lengths, angles, volume, density; `show|hide` gives the view change
  `unitCell: true|false`), `supercell n | na nb nc`.
- UI: the cell box (thin lines, a/b/c stubs in red/green/blue with labels; framed by Fit), Inspector ▸ Unit Cell
  (a, b, c, α, β, γ, volume, density, Show cell, supercell n×m×k, Wrap Atoms), View ▸ Periodic Cell, palette
  `Unit cell: …`, Export ▸ Crystal CIF (P1) / VASP POSCAR. Viewport option `showUnitCell` (default true). Smoke test:
  `VIBEVIEW_SMOKE_CELL="supercell:2x2x2[;wrap][;hide]"`.

**Disorder, ellipsoids, units** (0.9.5; MolCore `Disorder.swift`, `Displacement.swift`; MolIO `CrystalSites.swift`, `AltLocs.swift`,
`LengthUnits.swift`; engine `Methods+Disorder.swift`; MolCommand `DisorderCommand.swift`; renderer `disorder.js`, `ellipsoid-layer.js`):
- Atoms may carry `occupancy`, `alt: [assembly, component]`, `u` (Å², Cartesian: `[Uiso]` or `[U11, U22, U33, U12, U13, U23]`) and, with
  six values, `axes` (nine numbers: three principal axes, each as long as the r.m.s. displacement along it; null: not positive
  definite). `Molecule.disorder` is null or `{assemblies: [{name, sites, major, components: [{name, occupancy, shown}]}], hidden, text}`.
- A molecule holds the atoms shown, at first the component with the highest occupancy of each assembly; the others are kept beside
  it, so formula, exports and calculations follow what is shown. Alternatives are never bonded to each other. Sources: CIF
  `_atom_site_disorder_assembly/_group` (a negative group: disorder about a symmetry element) and `_atom_site_occupancy`, PDB altLoc,
  mmCIF `label_alt_id`. Displacements: CIF Uij, Bij or β, PDB ANISOU, mmCIF `atom_site_anisotrop`.
- `crystal.setDisorder {docId, show: "major"|"all"|"component", component?, assembly?}` → `{summary, molecule, message}`, one undo step;
  without `assembly` for all of them.
- `doc.unitHint {docId}` → `{unit: "nm"|"bohr"|null, factor}`: only for XYZ files, which state no unit. `doc.convertUnits {docId, from}` →
  `{summary, molecule}`, one undo step; the other frames of the file follow.
- Console: `disorder [major|all|<component>] [in <assembly>]`, `ellipsoids [on|off] [<probability>%]` (view change
  `ellipsoids: {on, probability?}`). Viewport option `ellipsoids` (probability in %, 0 = off). The ray tracer gets ellipsoids as
  meshes, without the ellipse lines.

### Progress of long requests (0.6.3, RequestProgress.swift)
- Event `request.progress {id, fraction}` for a running request, keyed by its request id. Methods that report it run their
  work inside `Engine.withProgress { p in … }`, which hands a `MolAnalysis.GridProgress` to the computation (orbital
  evaluators call `begin(nx)` and `step()` per x-slab) and polls it every 150 ms; cancelling the request (`cancel {id}`)
  also cancels the `GridProgress`, so the grid stops at the next slab. Reporting now: `analysis.orbitalSurface` (grid
  evaluation; a cached grid reports nothing). Other grid methods (densities, molecular surfaces) can opt in the same way.
- Electron main maps the engine id back to the renderer's cancel token (`engine-progress` IPC, `vibeview.onProgress(fn(token,
  fraction))` in preload). Renderer: `requestWithProgress(method, params, {label, app})` (api.js) starts a status-bar activity
  (`app.activity.start(label, {cancel}) → {progress(f|null), label(s), done()}`, activity.js): bar, title, percentage,
  elapsed time after 3 s and a Cancel button; the newest of several runs is shown with "+N more".
- MCP `vibeview_status` lists running activities under `busy: [{task, progress?}]`.

### Molecular surfaces (0.6.3, Methods+Surface.swift, MolAnalysis/MolecularSurface.swift)
- `analysis.molecularSurface {docId, kind?: "ses"|"sas"|"vdw" = "ses", probe?: num = 1.4 (0…5 Å), colouring?:
  "uniform"|"element"|"chain"|"hydrophobicity"|"charge" = "element", atoms?: [int] (0-based; selection-only surface),
  hydrogens?: bool = true, charges?: [num] (one per atom, for "charge"), chargeScheme?: str, spacing?: num (Å; default
  automatic, 0.2 Å for small molecules to 0.7 Å above 20 000 atoms), frame?: int}` (cancellable, reports
  `request.progress`) → `{mesh: Mesh, ownersB64, valuesB64?, valueRange?, chains?, kind, title, colouring, probe, spacing,
  area (Å²), volume (Å³), atomCount, excludedSolvent, seconds}`.
  - Grid signed distance field to the (probe-grown) vdW spheres; the SE surface from an exact Euclidean distance transform
    (Felzenszwalb–Huttenlocher with nearest-seed tracking); marching cubes, two Taubin smoothing passes. Closed mesh,
    outward normals.
  - `ownersB64`: Uint32 per vertex, the atom (0-based, whole structure) whose sphere the vertex lies on. `valuesB64`:
    Float32 per vertex for `chain` (chain / molecule number), `hydrophobicity` (Kyte–Doolittle of the residue from the
    PDB/mmCIF records, NaN off amino acids; `valueRange` 4.5) and `charge` (Coulomb potential of the charges, e/Å;
    `valueRange` = 95th percentile of |φ|). The front end makes the colours (element colours follow the atoms' own).
  - Whole-structure surfaces leave out solvent and ions (molecules of up to 3 atoms beside one of 50 or more) and, with
    `hydrogens: false`, hydrogen atoms. Errors: `not_found` for "charge" without charges, `bad_request` for bad options,
    "The structure is too large for a surface." above 16 million grid points.
- Console: `surface [ses|sas|vdw|off] [element|chain|hydrophobicity|charge|uniform] [solid|transparent|mesh|dots]
  [selection|all] [probe=<Å>]` (MolCommand/SurfaceCommand.swift) → view change `surface: {kind?, colouring?, mode?, probe?,
  atoms?, all?}` or `surface: {off: true}`; the renderer (surfaces.js) merges it into the window's surface settings.
- UI: Inspector ▸ Surface (on/off, type, colour, look, opacity, probe radius, legend, Selection only / Whole structure,
  area and volume), View ▸ Molecular Surface, palette `Surface: …`. New surfaces start from Settings ▸ Results
  (`resultDefaults(app).surface`). The surface is rebuilt after edits and when hydrogens are shown or hidden. Smoke test:
  `VIBEVIEW_SMOKE_SURFACE='{"kind":"ses","colouring":"chain","mode":"solid","select":[0,1],"selectionOnly":true,"impostorMin":0}'`.
- Sphere impostors (renderer impostors.js, macOS AtomImpostors.swift): above 1,200 atoms the ball-and-stick, tube and
  space-filling atoms are camera-facing quads ray-cast to exact spheres in the fragment shader (normal, view position and
  `gl_FragDepth`); the AO G-buffer draws a low-poly proxy sharing the instance matrices instead. Settings ▸ Viewer ▸ Fast
  sphere drawing (`settings.fastSpheres`, default on) turns them off; the cartoon style and wireframe keep meshes.

### Densities and excited states (0.6.3, Methods+Density.swift; macOS 7638c55 / 0f385af)
- `ExcitedState.amplitudes` (MolCore): the occupied → virtual pairs the output prints, 1-based MO numbers, `spin` for
  unrestricted runs; Gaussian `8 -> 9  0.70461` (de-excitations `<-` dropped), ORCA `7a -> 8a : 0.998 (c= -0.999)` (ORCA
  counts MOs from 0; the signed `c` is kept, else √weight). MolAnalysis `ExcitedStateDensities`: NTOs from the SVD of the
  amplitude matrix, hole / electron / difference densities, NTO grids, centroids.
- `analysis.excitedDensity` `kind`: `difference` (two meshes `[+, −]`), `hole`, `electron`, `holeElectron` (surfaces
  `hole` and `electron`, one positive mesh each, plus `holeElectronDistance` in Å between their centroids), `holeNTO` /
  `electronNTO` (pair `pair`, default 0, two lobes). Default isovalues 0.002 (densities) / 0.04 (NTOs). Errors: bad_request
  "No such excited state."; not_found "The output doesn't list the orbital pairs of this state.", "Open the formatted
  checkpoint (.fchk) or Molden file …", "The orbitals in the output don't match the wavefunction file." `info` is the summary
  line ("S1 difference density at 0.002 a.u. · main NTO pair 98%").
- Density grids are cached per document, wavefunction, kind and grid quality (384 MB, least recently used first), so a new
  isovalue only re-runs marching cubes. Both density methods report `request.progress`.
- Console: `density total|spin|esp|off [iso]`, `excited <n> [difference|hole|electron|nto|nto-electron|off] [iso]` give the
  view change `density: {kind, isovalue?}` / `{state (0-based), kind, isovalue?}` / `{off: true}`.
- UI (densities.js): Orbitals ▸ Density (None, Electron density, ESP-mapped density, Spin density) with a log isovalue slider;
  UV-Vis: the selected state's orbital pairs and a picture picker (Difference density, Hole and electron, Hole NTO, Electron
  NTO); a picture on show follows the selected state. Densities use the orbital look's display mode and opacity with their own
  colours (spin blue/orange, difference green/blue, hole blue, electron green; NTOs the occupied/virtual orbital colours).

**Wavefunction analysis** (macOS 8e4b2b9 Results/WavefunctionSection.swift; MolAnalysis `WavefunctionAnalysis.swift`,
`AOIntegrals.swift`; engine `Methods+WfnAnalysis.swift`; renderer `wavefunction.js`)

- `analysis.wavefunction {docId, numerical?: bool = true, addCharges?: bool}` analyses the document's wavefunction (.fchk,
  Molden, .wfn/.wfx or orbitals printed in the log): Mulliken and Löwdin charges from the density matrix and overlap
  integrals, Becke charges from a fuzzy-cell grid (`numerical`), spin populations for open shells, Mayer bond orders and
  Wiberg indices in the Löwdin basis, and the dipole. The result is cached per document wavefunction; the request reports
  `request.progress` and is cancellable. Errors: not_found "no wavefunction: …", or when occupied orbitals have no
  coefficients (Gaussian pop=regular).
- Response: `basisFunctionCount`, `shellCount`, `primitiveCount`, `pureFunctions`, `electronCount`, `alphaElectrons`,
  `betaElectrons`, `isUnrestricted`, `isOpenShell`, `electronsFromDensity` (Tr PS), `integratedElectrons` (∫ρ, null without
  `numerical`), `maxNormalizationError`, `spinContamination` (⟨S²⟩, UHF only), `frontier: [{label: ""|"α"|"β", homo, lumo,
  homoIndex}]` (Hartree), `gap`, `dipoleDebye: [x, y, z]`, `dipoleTotalDebye`, `nuclearCharges`, `ecpCoreElectrons`,
  `molecularCharge`, `mayerValences`, `schemes: [{key: mulliken|lowdin|becke, title, chargeScheme}]`, `charges: {key: [q]}`,
  `spinPopulations: {key: [s]}` (empty for closed shells), `bonds: [{a, b, mayer, wiberg}]` (pairs with Mayer ≥ 0.1, largest
  first), `atoms: [{z, symbol, atom, name}]` and `matchesStructure`. Arrays are per wavefunction nucleus; `atoms[k].atom` is
  the structure atom (0-based) it corresponds to (same index when the elements agree, else the nearest atom of the element
  within 0.3 Å; null if none) and `name` is "O1"-style with the structure's numbering.
- `addCharges: true` writes the charges into the document's result as the charge schemes `chargeScheme` ("Mulliken
  (wavefunction)", "Löwdin (wavefunction)", "Becke"), so `doc.result` lists them (`chargesAdded` names them); bad_request
  when the wavefunction's atoms don't match the structure.
- Console: `wfn` (alias `population`) prints electrons, dipole, the charges per atom and bonds with Mayer ≥ 0.5 once the
  analysis has run, else answers "analysing the wavefunction; run `wfn` again…"; `wfn charges mulliken|lowdin|becke`
  colours the atoms by them. Both give the view change `wfn: {analyse: true, charges?: key}`. `name` (alias `identify`)
  gives the view change `identify: true`: the front end runs `lookup.identify` and prints the name, IUPAC name, CAS,
  InChIKey and CID. `density mep` is an alias of `density esp`.
- UI (wavefunction.js): Summary ▸ Wavefunction (shown when the document has a wavefunction; starts the analysis): basis,
  electrons, Tr(PS), ∫ρ, ⟨S²⟩, HOMO–LUMO per spin, dipole; the atomic-charge table (spin populations beside it for open
  shells; click a row to select the atom) with "Colour atoms by…" and Copy; Mayer / Wiberg bond orders (40, then "Show all")
  with Copy. Palette: "Wavefunction analysis", "Show ESP on the electron density". Settings ▸ Results ▸ Densities has the
  ESP-mapped density isovalue (factory 0.002).

**MD trajectories** (agent "md", macOS 7638c55 + 0f385af; MolCore `MDTrajectory.swift`, MolIO `MDFormats.swift`, engine
`Methods+MD.swift`, renderer `md.js`):
- Formats: GROMACS XTC (compressed) and TRR, DCD (CHARMM/NAMD/OpenMM, either byte order), AMBER ASCII mdcrd (`.mdcrd`,
  `.crd`, `.trj`; needs the structure's atom count) and multi-frame GRO. `gro` is a structure format too (read: first
  frame; write: `GROFormat.write`, not in the export list, as on macOS). `DropKind.trajectory` for xtc/trr/dcd/mdcrd.
- `md.probe {path}` → `{format, title, atomCount|null, topology|null, topologyAtoms|null}`: the structure that goes with a
  trajectory (same name with .gro/.pdb/.cif/.mmcif/.ent, else the only structure in the folder with the same atom count).
- `md.load {docId, path, budgetMB?=1024, every?}` → info. Above the budget every n-th frame is kept (`stride`); 0 = no
  limit. Cancellable (`requestWithProgress`). A single-frame GRO gives `{loaded: false}`; a wrong atom count is a
  `bad_request`. info: `{loaded, path, fileName, format, frames, atoms, stride, cut, hasTime, times|null, hasBox, fitAtoms,
  fitKind: ca|heavy, droppedBonds: [[a, b]], addedBonds: [[a, b]], bytes}`; `cut`: the file stops in the middle of a frame
  (a run that is still going, or was killed) and only its complete frames were read; `droppedBonds` are bonds of the structure
  that come apart in the run (ions, close waters), not drawn while frames play; `addedBonds` are bonds across the
  periodic box (molecules the file itself splits, rectangular or triclinic; `MDFrames.periodicBonds` on frame 1, macOS
  a2142de) that hold for the run: they keep molecules whole and are drawn while `whole` is on.
- `md.frames {docId, start, count, whole?=true, align?=false}` → `{start, count, atomCount, positionsB64}` (Float32 xyz,
  frame after frame; at most ~6 M numbers per call). `whole` joins molecules split by the periodic box, `align`
  superposes every frame on the first over the fit atoms (protein CA, else the solute's heavy atoms).
- `md.series {docId, measure: rmsd|rg, whole?}` → `{frames, x (ps or frame number), y (Å), xLabel, yLabel, atoms}`,
  at most ~1500 points. `md.frameMolecule {docId, frame, whole?, align?}` → molecule (Use This Frame; the renderer
  applies it as `replaceMolecule`). `md.info {docId}`, `md.close {docId}`.
- Files: `files.list` lists .xtc/.trr/.dcd/.mdcrd (no content sniffing). Sessions keep `trajectoryFile` and `mdFrame`
  (0-based) in the document view and at the top level, as macOS does.
- UI: opening a trajectory opens its structure then the frames; dropping one on a window with the same atoms plays it
  there; File ▸ Load MD Trajectory…; Results ▸ MD (transport, loop, speed 1–240 frames/s, Max, V-Sync, Smooth, Keep molecules whole,
  Remove drift, RMSD / radius-of-gyration chart, Use This Frame, Close Trajectory). Defaults from Settings ▸ Results
  (`mdWhole`, `mdAlign`, `mdSpeed`, `mdBudgetMB`). The renderer fetches frames in batches of ≤ 1 M numbers and keeps up
  to 256 MB of them. Console (front end): `traj [load <file> | <frame> | first | last | play | stop | speed <fps>|max |
  vsync on|off | whole on|off | align on|off | use | off]` (`traj speed` also sets the default, as on macOS). Smoke test: `VIBEVIEW_SMOKE_MD="play[:ms],rg,frame:N,whole:off,align:on"`.

### NMR (macOS 8e4b2b9; MolCore `NMRData.swift`, MolIO `NMROutputParsing.swift`, MolAnalysis `NMRShifts.swift`, engine `Methods+NMR.swift`, renderer `nmr.js`)
- `CalculationResult.nmr` (optional, Codable): `shieldings: [{atomIndex (0-based), element, isotropic, anisotropy?}]`,
  `couplings: [{a, b, j (Hz)}]`, `levelOfTheory`, `method` ("GIAO", "CSGT" …). Read from Gaussian "Magnetic shielding
  tensor" blocks and the "Total nuclear spin-spin coupling J (Hz)" matrix (last block wins) and from ORCA's "CHEMICAL SHIELDING
  SUMMARY" and SSCC output (summary matrix, else the per-pair `J[a,b](Total) … iso=` lines). `DocSummary.nmrNucleusCount`.
- `analysis.nmr` → `{hasNMR, levelOfTheory, method, couplingCount, atomsMatch, elements: [{element, symbol, label ("¹³C"),
  referenceCompound, xi (% of ¹H), abundance}], referenceSets: [{id, title, note, values: {"<Z>": σ_ref}}], bestReferenceId,
  referenceId, reference: {"<Z>": σ_ref} (the values used), equivalence, signals: [{index, element, atoms, sigma, delta|null,
  count}], entries: [{atom, element, sigma, delta|null, signal}], spectra: {"<Z>": {lines: [{delta, intensity, signal}],
  range: [lo, hi]}}}`. δ = σ_ref − σ; elements without a reference have `delta: null` and no lines. The reference is the
  built-in set `referenceId` (default: the one matching the level of theory, else "generic"; an unknown id starts empty),
  then `reference` overrides per element (typed σ_ref, or the values of a set from `analysis.nmrReference`; null removes
  one). Signals group equivalent nuclei (`methyl`: rotating CH₃/NH₃⁺/SiH₃; `topological`: constitutionally equivalent atoms)
  and are ordered by element then first atom. With `multiplets` the J couplings split abundant nuclei first order (n
  equivalent partners → n+1 lines, binomial intensities summing to the signal's nucleus count; |J| < 0.5 Hz ignored; ¹³C,
  ¹⁵N, ²⁹Si … stay singlets). `range` is the usual shift window of the nucleus widened to the lines; the front end draws the
  Lorentzian curve (peak-height normalised, FWHM in Hz or ppm). `atomsMatch`: the shieldings fit the structure shown (labels
  and atom selection need it). Without NMR data: `{hasNMR: false, referenceSets, …empty}`.
- `analysis.nmrReference {path}` reads another output (e.g. TMS at the same level) → `{id: "file:<name>", title, note,
  values, levelOfTheory, count}`; bad_request when it has no shieldings.
- Console: `nmr [H|C|N|F|P|Si] [labels|off]` lists the signals (built-in reference, equivalent atoms averaged) and gives the
  view change `nmr: {element?, labels?: {"<atom>": "δ"}}` (opens the NMR tab; `labels` = δ text per 0-based atom) or
  `nmr: {labelsOff: true}`.
- UI (nmr.js): Results ▸ NMR (an output with shieldings opens on it): nucleus picker, Reference (built-in sets, sets opened
  with From File…, shared by every document for the session), σ_ref field (typed, per element), Width (Hz/ppm), Equivalent
  nuclei, Multiplets + spectrometer MHz (when couplings exist), δ = σ_ref − σ note, Show δ as Labels (viewport label mode
  `custom` with `labelOverrides`), Zoom (5 … 0.1 ppm around the selected signal; the wheel scrolls), Copy (TSV), Export CSV.
  The spectrum runs from high to low δ; clicking it or a table row selects the signal and its atoms in the 3D view, and atoms
  picked in the view mark their signal. Width, unit, MHz, equivalence and multiplets are remembered (`localStorage`
  `vibeview.nmr`).

### Ray-traced images (macOS 6c6b59a; engine `RayTracer.swift`, `Methods+RayTrace.swift`, renderer `raytrace.js`)
- `render.rayTrace {width, height (1–16384, ≤ 64 megapixels), samples (1–256, 16), aoRays? (2 × samples, ≥ 16; 0 = no
  ambient occlusion), aoDistance? (Å, 3.5), shadows? (true), background? [r, g, b, a] (sRGB 0…1; a = 0 transparent),
  specular?, shininess?, flat?, camera: {origin, forward, up, fovY? (degrees) | tanHalfFovY?, orthographic?,
  orthoHalfHeight?}, spheresB64? (float32 × 8: centre, radius, sRGB colour, alpha), cylindersB64? (float32 × 11: a, b,
  radius, colour, alpha), meshes?: [{positionsB64, normalsB64?, colorsB64? (float32 rgb per vertex), indicesB64? (uint32
  triangles), color?, alpha?}]}` → `{width, height, rgbaB64 (RGBA, straight alpha, top row first), samples, primitives,
  seconds}`. Exact spheres and capped cylinders, triangles, soft key-light shadows, ray-traced ambient occlusion, see-through
  primitives (alpha < 0.9 casts no shadow), jittered antialiasing, on all cores. Reports `request.progress`, cancellable;
  bad_request for an empty scene. The front end builds the scene from the three.js view and draws labels and
  measurements over the result.
- `clip? {normal: [x, y, z], constant}`: what has normal·p + constant < 0 is cut away (see "Dipole, ESP extrema, …").
- Console `export image <file> … raytrace [samples N]` (MolCommand `ImageExportRequest`): the `exportImage` view change
  carries `raytrace: true, samples`; the command answers "ray tracing … in the background" and the front end writes the file
  through `command.writeExport` when the trace is done.

### My Fragments (macOS 2c7e232 / c2e0f36 / ddd0007 / 42261e9; MolBuild `UserFragments.swift`, engine `Methods+MyFragments.swift`, renderer `my-fragments.js`)
The engine keeps the user's fragments as one JSON file each (MolBuild `UserFragments` format, version 1, the same files
as macOS) in `%APPDATA%\VibeView\Fragments` (`VIBEVIEW_FRAGMENTS_DIR` overrides it). Every fragment read or written is
registered with the fragment library, so the `placeFragment` edit op places it like a built-in one. Pins of built-in
fragments are a front-end setting (`pinnedFragments`).
- `fragments.list` → `{directory, fragments: [UserFragment]}` (sorted by name; corrupt or foreign files are skipped).
- `fragments.save {docId, atoms?: [int], name}` → `{fragment}`: the selection, or the whole structure. One selected
  hydrogen: the whole structure, attached through it; a selection cut out of a bigger structure: attached through the
  first cut bond, other cut bonds capped with hydrogens.
- `fragments.fromSmiles {smiles, name?}` → `{fragment}` (attached through the first carbon with a hydrogen).
- `fragments.rename {id, name}`, `fragments.setAnchor {id, anchor, preview?}` (preview: nothing is written) → `{fragment}`.
- `fragments.delete {id}` → `{deleted: bool}`; ids that are not `user-…` are refused (`bad_request`).
- `UserFragment = {id, name, category: "user", categoryTitle, anchor, leaving, molecule, sketch, candidates: [{atom, label}]}`;
  `sketch = {nodes: [{x, y, label, z}], edges: [{a, b, order}], stub: {anchor, x, y}|null}` (unit square; also on every
  `build.fragments` entry, for the icons).

### Tool cards: exact moves and selections (macOS 53e0e84 / e4fc030 / 2296c41; MolBuild `Manipulate.swift`, engine `Methods+Manipulate.swift`, renderer `tool-cards.js`)
- `edit.apply manipulate {atoms?, translate? [x,y,z] Å, rotate? [x,y,z] °, centre? "origin"|"selection"|"atom", atom?}` →
  "Move Atoms" (one undo step). Empty or missing `atoms` = everything; out-of-range indices are ignored. Rotation about the
  fixed X axis, then Y, then Z, through the centre (`selection` = centroid of the moving atoms, the default; `atom` with a
  missing index falls back to it), then the translation. Moving everything carries a periodic cell along.
- `edit.apply alignPrincipalAxes {}` → "Align to Principal Axes": centre of mass to the origin, principal axes (smallest
  moment first) on x, y, z, right-handed; cells turn with the atoms. `edit.apply centerAtOrigin {}` → "Centre at Origin".
- `selection.grow {docId, atoms}` → `{atoms}` (plus every bonded atom); `selection.fragments {docId, atoms}` → `{atoms}`
  (the whole molecules); `selection.parse {docId, spec, selection?}` → `{atoms}`: the console's atom spec (`1-5, 8`,
  `C , O`, `sel`, …); bad_request with a readable message (`unexpected '8'`, out-of-range atoms).
- The front-end console commands `tool`, `shift …` and `select grow|fragment` (tool-cards.js) use these.

### Orbitals (0.8.0, Methods+Localization / +OrbitalMakeup / +OrbitalPath / +OrbitalCommand)
- `analysis.orbitalSurface`: `enclosed` (a share of the orbital's density, 0.01–0.999) replaces `isovalue`; the reply's
  `isovalue` is the one used. `{track, pathFrame}` draws an orbital followed along a path: `pathFrame` is an index into
  the `steps` of `analysis.pathOrbitals`.
- `analysis.pathOrbitals` runs a single point per geometry of an IRC, scan (the profile's points) or other multi-frame
  document, localises the occupied orbitals and matches them from point to point by overlap, with a continuous phase.
  Reply: `{program, steps: [frame index], frameCount, defaultFrame, fromProfile, reacting: [track], tracks: [{title,
  startLabel, endLabel, change (electron pairs), orbitals: [int]}]}`, the most changed track first. xtb runs GFN2 in a
  temporary folder, at most 60 points; ORCA and Gaussian run as one job of kind "path" with a subfolder per point.
  Its `job.started` (with `title`) and `job.log` arrive while the request is still running. `cancel` and `calc.cancel`
  both stop it. A missing program answers `not_installed`.
- `command.execute` takes `shownOrbital: {index, spin, label}` and `pathOrbitals: bool` (what the front end shows) and
  answers `view.orbitalActions`, one step per command in the order typed: `{off: true}`, `{index, number, spin, label}`,
  `{localized: bool, method}`, `{look}`, `{iso}` or `{enclosed}`, `{keep: {index, …} | "off"}`, `{path: "on" | "xtb" |
  "orca" | "gaussian" | "off"}`. `view.orbital` stays the last one shown or hidden.
- Session views may hold `keptOrbitals: [{index (1-based), beta, localized, color: {r, g, b, a}}]`, `localizedOrbitals` and
  `localizationMethod` ("ibo" | "pipekMezey"), as the macOS app writes them.

### Q-Chem orbitals (0.8.5, MolIO/QChemOutputOrbitals)
- `doc.open` on a Q-Chem output gives a wavefunction (`hasWavefunction`) when the job printed its orbitals: a Molden section
  (`MOLDEN_FORMAT TRUE` with `PRINT_ORBITALS`; alone it holds only the atoms), `SCF_FINAL_PRINT 2`, or `PRINT_ORBITALS TRUE`/a number. The last geometry's orbitals count, the most precise form
  first. For the last two the basis set comes from `PRINT_GENERAL_BASIS TRUE`, the input's `$basis` or VibeView's library. A
  `.fchk`, Molden or .wfn file with the same name still goes first. `noSurfacesReason` says what is missing.
- Q-Chem inputs written by VibeView have `PRINT_ORBITALS TRUE` and `MOLDEN_FORMAT TRUE`, unless the additional keywords set them.
- Molden files: the reader finds out whether the contraction coefficients are for normalized primitives (Q-Chem, Molpro,
  Psi4, PySCF) or include the normalization (ORCA), from the norms of the s and p functions.

### Circular dichroism, multiplets and conformer averages (engine `Methods+Spectra.swift`, `Methods+Ensemble.swift`; MolAnalysis `Spectra.swift`, `ConformerEnsemble.swift`)
- `doc.result` excited states have `rotatoryLength` and `rotatoryVelocity` (1e-40 erg·esu·cm/G, null when not printed);
  `analysis.modes` modes have `rotationalStrength` (1e-44 esu²·cm²). `doc.summary` has `hasECD` and `hasVCD` (some strength is at least 0.01 in these units; achiral molecules print numerical noise). Read from Gaussian
  (`td`, `freq=VCD`) and ORCA (CD tables of all versions, VCD table).
- `analysis.spectrum` kinds `vcd` (`scale`, `enantiomer: bool`; y Δε in 1e-3 L mol⁻¹ cm⁻¹) and `ecd` (`axis`, `gauge: "length"|"velocity"`,
  `enantiomer`; y Δε in L mol⁻¹ cm⁻¹; the reply has `gauge` and `gauges`). `uvvis` and `ecd` take `shift` (eV, −5 to 5, added to every
  state). Both use R = 2.2965e-39 cgs · ∫Δε/ν dν. No rotatory strengths: `not_found`.
- `ensemble = {docIds: [id], basis?: "auto"|"G"|"E", temperature?, pressure?, frequencyScale?, quasiRRHO?}` (two or more open
  documents). `analysis.populations {…ensemble}` → `{basis, temperature, rows: [{docId, name, energy, relativeKcal, population, level,
  imaginary, energyFrom}], notes: [str]}`. "auto" is G when all have frequencies, else E. A document without the energy it needs takes
  that of an open document with the same geometry (RMSD below 0.02 Å; `energyFrom` is its name). Different molecules, stereoisomers,
  charges, multiplicities or levels of theory are `bad_request` with a sentence for the user.
- `analysis.spectrum {…, ensemble}` (ir, raman, vcd, uvvis, ecd): the population-weighted mean; its sticks have `conformer` (position in
  `docIds`), and the reply adds `ensemble` (as `analysis.populations`) and `conformers: [{docId, yB64}]` on the same x. For %T the
  intensities are averaged and one Beer–Lambert scale is used for all.
- `analysis.nmr {…, ensemble}`: shieldings and couplings averaged nucleus by nucleus (fast exchange), so all files need the same atom
  order. Every `spectra` entry has `multiplets: [{signal, pattern, constants, label}]` ("dt, J = 15.7, 6.9 Hz"; first order, ¹³C and
  other nuclei decoupled from ¹H) and `strong: [{a, b, ratio}]`, the pairs of signals with Δν < 10 J.

### Sequences, biological assemblies and ligand diagrams (engine `Methods+ProteinSequence`, `+ProteinAssembly`, `+ProteinLigand`; MolIO `PolymerSequence`, `BiologicalAssembly`; MolCore `LigandInteractions`, `LigandDiagramLayout`)
- `protein.sequence {docId}` → `{atomCount, entry, chains, ligands, waters}`. A chain: `{id, kind: "protein"|"dna"|"rna"|"hybrid", name
  (COMPND / _entity), full, letters, names, seq, iCode (null: none), group, residue, ss, modified: [i]}`, one entry per residue in
  every list; `letters` and `ss` are strings (`-`: no atoms). `group` indexes `groups` of `analysis.secondaryStructure` and `residue`
  its residue arrays; -1 without. `full`: the file states the sequence (SEQRES, `_pdbx_poly_seq_scheme`), so residues with `group` -1
  are its unresolved ones; otherwise every number skipped at a chain break is a `·` (at most 60). `ligands: [{group, name, compound,
  chain, seq, iCode, atoms}]`, `waters: [{chain, count, groups}]`.
- `protein.assemblies {docId}` → `{current, fileAtoms, limit, large, assemblies: [{id, details, chains, copies, atoms}]}`;
  `protein.setAssembly {docId, id | null}` → `{summary, molecule, message}` builds one from the atoms on the screen, or goes back to
  those of the file (one undo step; `molecule` null: it was shown already). Over `limit` (200,000) atoms: `bad_request` with the count.
  The front end asks above `large`. Copies are named `A-2`, `A-3`; an atom on a symmetry axis is kept once; the only new bonds are
  disulfides between copies. Molecules carry `assembly` (null: the file's own atoms), and `analysis.secondaryStructure` then gives
  `assembly: null` and the copies as chains of their own. Console `assembly [list|asu|<id>]` answers `view.assembly: {id}`.
- `protein.ligandDiagram {docId, group? | name? | prefer?: [atom], waters?: bool}` → `{status: "ok"|"none"|"tooLarge", message, ligand,
  choices, drawing: {svg, width, height, scale, atoms}, nodes, contacts, view, criteria}`. A contact: `{kind: covalent | metal |
  saltBridge | hydrogenBond | halogenBond | stacking | cationPi | hydrophobic, node, ligandAtoms, ligandNames, partnerAtoms,
  partnerNames, distance, angle, detail, x, y}`. The criteria are PLIP's defaults (LigandInteractions.Criteria); `angle` of a hydrogen
  bond is null when its hydrogen turns freely and is not in the file. Coordinates are px, y down, in the frame of `drawing.svg`.
- Front end: `sequence [show|hide|fasta [chain]|find <motif>]` and `ligand list | ligand diagram [name] | ligand close`
  (sequence-viewer.js, ligand-diagram.js). Smoke runs: `VIBEVIEW_SMOKE_SEQUENCE`, `VIBEVIEW_SMOKE_ASSEMBLY`, `VIBEVIEW_SMOKE_LIGAND`.

### Building complexes, peptides, DNA and solvent boxes; Ramachandran plot; layers by sequence (engine `Methods+Build`, `+Ramachandran`, `+LayerProtein`; MolBuild `MetalComplex`, `PolymerBuilder`, `NucleicAcid`, `SolventBox`; MolCore `Ramachandran`, `ProteinSuperposition`, `ResidueTag`)
- `structure.buildOptions {}` → `{geometries: [{id, name, sites}], ligands: [{id, name, charge, sites}], solvents: [{id, name, density}],
  shapes: [{id, name, phi, psi}]}`.
- `structure.build {kind, target: "none"|"replace"|"new" = "none", docId?, …}` → `{formula, atomCount, charge, message, target, molecule?
  (when placed), summary?, isomers? (names)}`. `kind` "complex": `geometry, metal ("Co3+"), ligands: [id], isomer = 0`; "peptide":
  `sequence, shape = "alpha", mirrored, start: charged|neutral|acetyl, end: charged|neutral|methylamide`; "dna": `sequence, single` (B-DNA);
  "solvent" (needs `docId`): `solvent, padding | edge | count | shell, distance = 2, seed = 1`. Wrong input: `bad_request` with a sentence.
  Replacing is one undo step. Console: `complex`, `build peptide|dna`, `solvate`.
- Atoms may carry `residue`; the residues then reach `analysis.secondaryStructure`, `protein.sequence` and PDB files.
- `protein.ramachandran {docId}` → `{residues: [{phi, psi, kind: general|glycine|proline|preProline, level, mirrored, chain, seq, iCode, name,
  atoms: [C before, N, CA, C, N after]}], step: 5, regions: {kind: [72 strings of 72 digits]}}`. `level` and the digits: 2 no atoms closer than
  the normal contact limits, 1 than the outer ones, 0 colliding; rows are ψ and columns φ from −180°. Console `ramachandran [list|close]` (ramachandran.js).
- `layer.align`, `.load`, `.add`, `.addFrames` and `.rmsd` with `atoms: "protein", chain?, targetChain?` pair the residues by a BLOSUM62 alignment and fit
  their Cα atoms, leaving out pairs beyond 2 Å. `fit`: `{atoms: "protein", rmsd, matched, method: "sequence", aligned, alignedRmsd, identity (%), chain,
  targetChain, summary}`; the layer then has `chains` and `targetChains`. Console `layer align protein [chain] [chain of the structure]`.

### Dipole, ESP extrema, density of states, cube files, clipping (engine `Methods+Dipole`, `+ESPExtrema`, `+DOS`, `+Cube`, `+NMR`)
- `analysis.dipole {docId, frame?}` → `{available, reason?, vector: [x, y, z] (debye, in the coordinates shown), magnitude, centre (Å, centre of
  nuclear charge), source: "file"|"wavefunction", charge, originNote?, text: [line]}`. The vector points from the negative to the positive
  side. A file gives it in the orientation of its own final geometry (Gaussian: the standard orientation), which is laid over the structure
  shown; `available: false` when an atom is then more than 0.05 Å away, for a periodic cell, and without data. `originNote`: charged
  molecules only, with the origin used.
- `analysis.espExtrema {docId, isovalue? (0.002 e/bohr³)}` → `{isovalue, points: [{kind: "max"|"min", position (Å), value (hartree/e), kcal, ring, atom
  (nearest)}], text}`: extrema of the potential on the density surface, maxima first. `ring`: a circle around the axis of a linear molecule.
- `analysis.dos {docId, fwhm? (eV, 0.3), shape? "gaussian"|"lorentzian", xMin?, xMax?, points? (1500), partial?: "element"|"atoms", atoms?}` → `{xMin,
  xMax, pointCount, groups: [label], hasShares, channels: [{spin, states, homoEV, lumoEV, totalB64, occupiedB64, partial: [B64]}]}` (float32,
  states/eV; a doubly occupied orbital is two states). `partial` uses the Mulliken shares, so its curves add up to the total.
- `analysis.nmrCompare {docId, element, text, referenceId?, reference?, equivalence?, ensemble?}` → `{pairs: [{signal, atoms, measured, computed, scaled,
  assigned}], raw: {mae, rmsd, max}, scaled, slope, intercept, r2}` (computed = slope · measured + intercept, three pairs or more). `text`: one signal
  per line, "C1 128.4", "H4,H5 7.26" or shifts alone, which are paired in order of size (`assigned: false`) and must be as many as the signals left.
- `cube.save {docId, path, what, quality? (normal)}` → `{path, info}`; `what`: `{orbital (0-based), spin?, localized?, method?}`, `{density:
  "total"|"spin"|"esp"|"elf"}`, `{state, kind, pair?}` or `{volume: name}`. Atomic units; orbital files have the negative number of atoms and the
  orbital's number. `cube.combine {docId, a, scaleA?, b?, scaleB?}` (`a`, `b`: `{volume}` or `{path}`) → `{name, info, summary}` adds scaleA·a + scaleB·b
  to the document's volumes; `bad_request` when the grids differ.
- `command.execute` takes `shownField` (a `what` of `cube.save`), for `cube save` without a second word. View changes: `dipole {show}`,
  `espExtrema {show, isovalue}`, `clip {on, axis: "view"|"x"|"y"|"z", position (Å from the middle), flip}` (null: unchanged), `volume {show: name}`.
  Console `dipole`, `esp extrema`, `cube`, `clip` (MolCommand `AnalysisCommands.swift`). `cube save` is refused to agents at View & build.

### Calculations on a cluster over SSH (engine `ClusterService`, `Methods+Clusters`; MolCompute `ClusterConfig`, `ClusterTemplate`, `ClusterScripts`, `ClusterQueue`, `SSHClient`)
- `cluster.list` → `{clusters, jobs, sshInstalled, sshMissing, keyHint, placeholders: [{name, meaning}]}`. A cluster: `{id, name, host, user, port,
  scheduler: "slurm"|"pbspro"|"torque", folder, binPath, cores, memoryMB, wallTime, partition, account, modules: {program: str}, templates:
  {program: str}, hostKeyNames}`. A job: `{jobId: "c-…", clusterId, clusterName, remoteId, folder, directory, program, task, title, inputFile,
  outputFile, state, active, reason, sent, checked, started, ended, fetched, cancelAsked, log}` (times in ms); `state` is `unconfirmed` (the
  connection broke while it was sent), `queued`, `running`, `finished`, `failed`, `cancelled` or `lost`. Kept in
  `%APPDATA%\VibeView\Clusters` (`clusters.json`, `jobs.json`, `known_hosts`). They are not in `jobs.list`: closing VibeView doesn’t stop them.
- `cluster.hosts` → `{hosts}` (names after `Host` in the ssh config); `cluster.templates {scheduler}` → `{scripts: {program: str}}`;
  `cluster.save {cluster}` → `{cluster}`; `cluster.delete {clusterId}` (`bad_request` while its jobs are in the queue).
- `cluster.test {cluster}` → `{ok, steps: [{name: "login"|"scheduler"|"folder", ok, text}], scheduler (found), code, hostKey: {type, fingerprint,
  names}|null}`. `hostKey` comes with `code: "host_key_unknown"`; `cluster.acceptHostKey {fingerprint}` → `{name}` takes only a key that was
  returned before and writes it to VibeView’s own known_hosts; `cluster.forgetHostKey {names}` removes keys from that file only.
- `cluster.prepare {clusterId, …calc.run, resources?: {cores, memoryMB, wallTime, partition, account, modules}, script?}` → `{script, resources,
  name, files, warnings, folder}` (`folder`: the one passed in, or a suggested new one in the cluster's working folder);
  `cluster.submit {…, resources, script, folder?}` → `{job, warnings, repairs}` runs the job in `folder`, which is made if it does not
  exist and refused with `remote_exists` if it has a file the job would write. It sends `inputText` and `script` as they are
  (`needs_approval` as in `calc.run`). `calc.preview` and `calc.checkInput` take `remote: true` (the Gaussian of this computer doesn’t matter).
- `cluster.browse {clusterId, path?: "~"|"/"|folder}` → `{path, parent, folders, places, writable, more, left}`: the folders in a folder
  (hidden ones left out, at most 2000; `left` counts names a job's folder can't have), and `places` such as the home folder and `$SCRATCH`.
- `cluster.poll {clusterId}` → `{jobs, trouble}`, one connection for all open jobs of the cluster; new lines of their outputs come as
  `job.log` events (`stream: "file"`). `cluster.cancel {jobId}` → `{job}`. `cluster.fetch {jobId}` → `{job, docId, summary, ok, error, files,
  left: [{name, size}]}`. `cluster.forget {jobId}` only takes it off the list.
- Error codes: `host_key_unknown`, `host_key_changed`, `host_key_other`, `login_refused`, `unreachable`, `ssh_config`, `connection_lost`,
  `connection_failed`, `no_shell`, `no_scheduler`, `remote_folder`, `remote_exists`, `remote_write`, `submit_refused`, `cancel_failed`, `no_output`, `bad_answer`.
- ssh is `C:\Windows\System32\OpenSSH\ssh.exe` with `BatchMode=yes` and `StrictHostKeyChecking=yes`; arguments are a list, the commands go through
  standard input to `/bin/sh -s`. The key of an unknown host is read by a second connection with every way to log in turned off.
  The connecting methods are in `ONLINE_METHODS` (main.js), so `Never go online` refuses them; no agent tool or console command leads to any.
- Development builds only: `VIBEVIEW_SSH` (another ssh program), `VIBEVIEW_SSH_CONFIG`, `VIBEVIEW_CLUSTERS_DIR`. The engine itself can play a cluster:
  `vibeview-engine --fake-cluster <folder> slurm|pbspro|torque <output file>`, then `VIBEVIEW_SSH=<engine>` and `VIBEVIEW_FAKE_SSH=<folder>`; its jobs
  move on each time they are asked about. Smoke hook: `VIBEVIEW_SMOKE_DIALOG=cluster:{"cluster": {…}, "folder"?: "~/project", "stop": "key"|"tested"|"offline"|"settings"|"browse"|"setup"|"queued"|"running"|"jobs"}`.

### InChI, stereo labels, isotopes (engine `Methods+Identity.swift`, MolCore `InChI.swift`, `CIP.swift`, `Isotopes.swift`, MolBuild `InvertCenter.swift`)

- `analysis.identity {docId | molecule | smiles, frame?}` → `{inchi, inchiKey, inchiNote?, inchiError?, hydrogensAdded, isotopicFormula?,
  stereo: {centers: [{atom, label}], doubleBonds: [{a, b, label}]}}`. Works offline with the IUPAC InChI library (`Sources/CInChI`, v1.07.5,
  at most 1023 atoms, 5 s). `label` is `R`, `S`, `r`, `s`, `E`, `Z`, `e`, `z`, or null where CIP rules 1 to 5 don't decide (a centre whose configuration
  a SMILES doesn't state is left out). `smiles` may be an InChI, here and in `structure.fromSMILES`, `drawing.depict` and the console.
- An atom with a stated isotope has `isotope` (mass number) and `mass` (u) in the molecule JSON; others have neither. Edits:
  `setIsotope {atoms, isotope: int|null}`; `invertCenter {atom}`, refused when the atom is no stereocentre or its rings hold the substituents.
- 2D drawing: `stereoLabels: true` writes the labels; the result has `atomIsotope` (0: none). Sketch atoms take `isotope`.
- Console: `inchi`, `stereo [labels on|off | invert <atom>]` (view change `stereoLabels: bool`), `isotope <atoms> <mass|off>`. None writes a file or
  goes online, so agents may use them at View & build.
- SMILES: tetrahedral S, P, As and Se with `@`/`@@`; a lone pair counts as the implicit hydrogen does. N–H imines keep E/Z with a written `[H]`.
