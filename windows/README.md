# VibeView for Windows: front end

The Windows desktop app is an Electron + three.js front end. All chemistry (file parsing, editing and undo,
orbitals and surfaces, spectra, xtb/ORCA jobs, PubChem lookup, the command console) runs in the headless
Swift engine `vibeview-engine.exe` (`Sources/VibeViewEngine`). The two talk newline-delimited JSON over
stdio; the contract is [`docs/WINDOWS_PROTOCOL.md`](../docs/WINDOWS_PROTOCOL.md).

## Requirements

- Node.js LTS (20 or 22) with npm. Newer npm releases (11.x) run dependency install scripts only when they are
  approved; `package.json` approves `electron` and `esbuild` in `allowScripts`. Don't run `npm ci` while a dev
  Electron from `node_modules` is open (`build.ps1` refuses), because the half-deleted folder breaks both.
- For the real engine: the Swift toolchain for Windows (see `docs/WINDOWS.md`). Without it the app falls
  back to a small mock engine (`dev/mock-engine.js`) so the UI can still be developed.

## Commands (run inside `windows/`)

| Command | What it does |
|---|---|
| `npm install` | Installs Electron, three.js, esbuild and electron-builder (exact versions are pinned). |
| `npm run build` | Bundles `renderer/src` into `renderer/dist/bundle.js` and creates `build/icon.ico` if it is missing. |
| `npm run dev` | Build, then start the app with the menu's reload/DevTools items. |
| `npm run dev:mock` | Same, but always with the mock engine. |
| `npm run smoke` | Headless check: opens `water_optfreq.out`, renders, writes `dist/smoke.png` and `dist/smoke-viewport.png`, exits. |
| `npm run lint` | ESLint over all scripts, for real mistakes only (`eslint.config.mjs`). |
| `npm test` | Builds, then runs the tests in `dev/`, two at a time: the interface tests, the updater, the agent bridge and the small ones. `node dev/test.js ui-edit` runs one. Needs the staged engine or `VIBEVIEW_ENGINE`. |
| `npm run icon` | Rebuilds the app icon (`build/icon.ico`, `build/icon.png`) by scaling `build/icon-master.png`, the macOS icon. |
| `npm run dist` | Builds the NSIS installer and the portable zip in `dist/`. Run `scripts/windows/stage-engine.ps1` first so `windows/engine/` holds the engine and its Swift runtime DLLs. |

## Finding the engine

`main/engine.js` looks, in order, at:

1. `VIBEVIEW_ENGINE` (full path to an exe; development builds only, the installed app ignores it)
2. `resources/engine/vibeview-engine.exe` in a packaged app
3. `windows/engine/vibeview-engine.exe`
4. the newest `vibeview-engine.exe` in any `..\.build*` scratch folder: `{debug,release}\`, the
   `x86_64-unknown-windows-msvc\{debug,release}\` subfolder, or `out\Products\{Debug,Release}-windows-x86_64\`
   (the swift-build layout of SwiftPM 6.x)
5. in development only: `dev/mock-engine.js` (the status bar then shows "Mock engine")

`--mock-engine` or `VIBEVIEW_MOCK_ENGINE=1` forces the mock (not in the installed app). Engine stderr goes to
`%APPDATA%\VibeView\logs\engine-*.log` (Help > Open Logs Folder). If the engine crashes it is restarted
(up to 5 times) and open documents are restored from disk or from the last molecule the front end holds.

## Command-line flags

- `VibeView.exe file.xyz other.out`: open files (a second launch hands them to the running window).
- `--smoke-test <file> --screenshot <out.png> [--size 1400x900]`: hidden window, open the file through the
  engine, render, write a screenshot of the window (`out.png`) and of the viewport at 1200×900
  (`out-viewport.png`), print a one-line summary and exit (code 0 on success). `VIBEVIEW_SMOKE_TAB=orbitals`
  (or `vibrations`, `trajectory`, …) selects a results tab first; `VIBEVIEW_SMOKE_ORBITAL=HOMO` also computes
  that orbital surface. `VIBEVIEW_SMOKE_EXPORT=all` (or a list of `struct`, `image`, `csv`, `gif`, `webm`, `chart`) runs File >
  Export on every open document: each structure format (all frames where the format allows) is written next to the
  screenshot and re-opened in the engine, plus PNG/JPEG, the CSV tables and animated GIFs of the trajectory and of a
  vibrational mode (800×600, 12 fps). Several files can follow `--smoke-test`.
- `--dev`: adds Reload/DevTools to the View menu.
- `VIBEVIEW_CRASH_AUTO=print`: instead of asking to report the last run's crash, prints the headline and the GitHub
  issue link to stdout (also in smoke mode). `VIBEVIEW_CRASH_DIR=dir` keeps the crash state files
  (`crash-events.jsonl`, `crash-last.json`) in `dir` instead of `%APPDATA%\VibeView`; with
  `VIBEVIEW_CRASH_UNEXPECTED=1` (print mode only) the last run counts as an unexpected quit. The installed app ignores these two.
- `VIBEVIEW_UPDATE_AUTO=print`: checks GitHub for the newest `windows-v*` release at launch (main/update-check.js) and
  prints `update-check: current …, latest …, newer …` and the release page to stdout instead of asking (also in smoke
  mode); `VIBEVIEW_UPDATE_CURRENT=0.6.0` pretends to be that version. Otherwise the check runs once a day at launch in
  the installed app (Settings ▸ General ▸ Updates) and from Help ▸ Check for Updates…; a newer release is offered
  with Download and Install (main/update-install.js; not in the portable copy), View Release (the release page in the
  browser), Later or Skip This Version. Nothing is installed without being asked for twice.
  `VIBEVIEW_UPDATE_SERVER=http://127.0.0.1:<port>` stands in for GitHub in a development build (dev/update-test.js).

## Interface tests

`dev/ui-test.js edit|views|update` starts the real app off the screen in a throwaway profile and uses it with keys, clicks and
menu items. Message boxes and Windows' file dialogs are answered by the test. Any error or warning in the page's console fails
the step it happens in. Every menu item that ends with "…" is found and tried by itself: it must open something, name all its
buttons and fields, and close with Escape. `VV_UI_KEEP=<folder>` keeps a picture after each step.

## More test switches

- `VIBEVIEW_SMOKE_ZMATRIX` also takes the Coordinates tab's XYZ steps: `coords[:xyz|zmatrix|table]`,
  `xyztype:<line>:<new text>` (edits one line of the XYZ text, logs the "Line N: …" problem if any) and `xyzapply`.
- `VIBEVIEW_FRAGMENTS_DIR=dir` (not in the installed app): the engine keeps My Fragments (one JSON per fragment, the macOS format) in `dir`
  instead of `%APPDATA%\VibeView\Fragments`. Smoke runs: `VIBEVIEW_SMOKE_BUILD` steps `myfrag:save=<name>[@atoms]`,
  `myfrag:smiles=<SMILES>|<name>`, `myfrag:pin=<id>`, `myfrag:anchor=<name>:<atom>`, `myfrag:dialog=anchor:<name>`,
  `myfrag:menu=<name>` (my-fragments.js).

## Layout

```
main/            Electron main process
  main.js        window (glass on Windows 11; an opaque page while it is maximised or full screen, `window-filled`),
                 single-instance lock, IPC, dialogs, recent files, smoke test
  engine.js      spawns the engine, matches responses by id, timeouts, cancel, restart, stderr log
  menu.js        File / Edit / View / Build / Calculate / Help menus (Help ▸ Report a Problem…)
  crash-report.js  crash detection (running.marker, crash-events.jsonl: renderer/GPU/engine crashes, local
                 minidumps) and the "report on GitHub" offer at the next start: a prefilled, scrubbed issue the
                 user reviews in the browser (nothing is sent automatically)
  page-protocol.js  serves the page from app://vibeview/ (the renderer folder only), and copies the browser storage of the
                 file:// page of 0.8.1 and earlier once
  agent-server.js  the named pipe for AI agents: token, permission level and its end, cancellation (see ../AGENTS.md)
  preload.js     the narrow window.vibeview bridge (contextIsolation on, nodeIntegration off, sandbox on)
  xtb-install.js Calculate > Install xtb…: downloads the official xtb Windows build, a fixed version with its SHA-256 in the source, to %APPDATA%\VibeView\xtb
  atomic-write.js  writes a file next to its target and renames it, so a crash never leaves half a file
  com-convert.js File > Convert Gaussian .com to .gjf…: checks and copies (dev/com-convert-test.js); dialog in src/com-convert.js
mcp/
  vibeview-mcp.js  MCP server (stdio); vibeview.py: Python client. Both talk to agent-server.js and ship in resources\mcp
renderer/
  index.html, styles.css, orbitals.css
  src/main.js        entry point and the smoke test
  src/app.js         documents, edits (all via edit.apply), tools, selection, picking, jobs
  src/viewport.js    three.js scene: instanced spheres/cylinders, bond orders, picking, labels,
                     measurements, isosurfaces, vibrations, arrows, PNG export, SAO
  src/shell.js       toolbar, document tabs, status bar, splitters, drag and drop
  src/sidebar.js     element tiles, periodic table, fragment library thumbnails, recent files
  src/my-fragments.js  My Fragments: saved / pinned / SMILES fragments, attachment point (engine fragments.*)
  src/fragment-sketch.js  skeletal fragment icons (engine FragmentSketch geometry; stub points right)
  src/inspector.js   style, labels, colours, theme, molecule info, measurements
  src/tool-cards.js  the active tool's card at the top of the inspector (Select: pick, view, move exactly; Place, Link,
                     Gauge, Delete), console `tool`, `shift`, `select grow|fragment`
  src/viewport-pills.js  tool pill (top right, beside the inspector) and display pill (top left) over the 3D view
  src/look-panel.js  the display pill's ⋯ popover: look, effects with their sliders, guides, Reset Look
  src/look-settings.js  tunable look: defaults, ranges, fog range, blur and AO mappings (dev/look-settings-test.mjs)
  src/look-effects.js  depth cueing, key-light shadows, depth blur and outline passes for the viewport
  src/symmetry-layer.js  symmetry elements: inspector checklist + axes/planes/inversion centre in 3D
  src/dipole-layer.js  dipole arrow, its Summary row, console `dipole`
  src/esp-extrema.js  minima and maxima of the potential: markers, list, console `esp extrema`
  src/ellipsoid-layer.js  thermal ellipsoids: scale, axes, ellipse lines (dev/ellipsoid-test.mjs)
  src/disorder.js  Inspector ▸ Crystal Sites (alternative positions, ellipsoids), notice for XYZ files in nm or bohr
  src/clip-plane.js  clipping plane, caps of cut atoms and bonds, picking, console `clip` (dev/clip-peaks-test.mjs)
  src/dos.js         Orbitals ▸ DOS: density of states and its parts by element or selected atoms
  src/peak-labels.js  peak labels of the spectra (dev/clip-peaks-test.mjs)
  src/nmr-compare.js  NMR ▸ Compare…: measured against computed shifts
  src/cubes.js       volumes of the Orbitals tab: Save Cube…, Combine Volumes…, console `cube`
  src/layers.js      Layers panel: overlay structures, Align (heavy/all atoms), RMSD, console layer/rmsd
  src/layer-overlay.js  three.js drawing of the layers (opacity, tint, visibility)
  src/clipboard.js   Cut/Copy/Paste of atom fragments (molfile + SMILES text, fragment JSON in an HTML flavour),
                     Paste Replacing Atom (Ctrl+Shift+V / right-click ▸ Replace with Copied Fragment)
  src/results.js     Summary, Orbitals, Vibrations + IR/Raman, UV-Vis, Trajectory tabs
  src/orbitals.js    kept orbitals and their colours, the orbital named on the view, localised orbitals (IBO, Pipek–Mezey)
  src/orbital-look.js  orbital surfaces: glass, solid, transparent, wireframe, points; isovalue or % of the density
  src/orbital-path.js  Follow Orbitals Along the Path (engine Methods+OrbitalPath: xtb, ORCA or Gaussian at each point)
  src/aromatic-rings.js  aromatic bonds drawn as rings
  src/slider-value.js  the typed value beside a slider
  src/chart.js       canvas spectra, profiles and orbital level diagrams (no chart library)
  src/export.js      File > Export: structure formats (doc.exportAs), PNG/JPEG, GIF/WebM/MP4 animations, CSV tables
  src/raytrace.js    ray-traced image export: the three.js scene as spheres/cylinders/triangles for render.rayTrace
  src/unit-cell.js   crystals: unit cell box + a/b/c labels, Inspector ▸ Unit Cell (supercell, wrap), View ▸ Periodic Cell
  src/gif.js         GIF89a encoder: median-cut palette, optional dithering, LZW, changed-rectangle frames
  src/console.js     console with history and Tab completion (command.complete)
  src/palette.js     Ctrl+K command palette (fuzzy search)
  src/live-view.js   running optimisations: step, energy curve and newest geometry over the 3D view; taskbar progress
  src/dialogs.js     name lookup, calculation setup, xtb settings, image export, job log, about
  src/elements*.js   element table (Jmol colours, covalent and vdW radii) from MolCore
dev/mock-engine.js   protocol subset for UI work without the Swift build
dev/agent-bridge-test.js, dev/mcp-test.js   the agent bridge without the app, and end to end
build/make-icon.js   builds the app icon from build/icon-master.png (same as macOS)
scripts/build.js     esbuild bundling
```

## Mouse and keyboard

- The tools sit in the pill at the top right of the 3D view, next to the inspector; the inspector's **tool card** shows the
  active tool's controls on top (macOS e4fc030). Select: All / None / Invert, by element, whole fragment, Grow (one bond
  further), atom numbers (`1-5, 8`, `C,O`); View (fit, look along X/Y/Z, orthographic); **Move exactly**: translate and
  rotate by typed amounts (Å, degrees) around the origin, the centre of the moving atoms or an atom, Apply = one undo step,
  plus Centre at Origin and Principal Axes. Place shows what is placed, Add Hydrogens and Clean Up; Link the bond order;
  Gauge the measurements (they float in the view while the inspector is hidden or on Files). The display pill (top left)
  holds style, hydrogens, labels, more display settings (⋯), the 2D structure and layers. Both side panels float as
  rounded cards.
- **Fine-tune the look** in ⋯ Display (macOS fd5a9b1): atom size and bond thickness, ambient occlusion (strength,
  radius), shadows, depth cueing (fog strength and where it starts), depth blur and an outline (width, colour). Sliders
  appear under each effect while it is on, changes are remembered for new windows and kept in sessions, and Reset Look
  puts them back. Settings ▸ Viewer has the Depth cueing, Shadows and Outline switches and Reset Look too.
- Left drag rotates (Alt: roll), right or middle drag pans, Ctrl+right drag or the wheel zooms.
- Select tool: click, Shift-click adds, Ctrl-click toggles, double-click selects a fragment, Shift-drag on empty
  space draws a selection box. Dragging selected atoms moves them, Alt-drag rotates them (one undo step).
- Place tool: click empty space to add the current element or fragment, click an atom to change it, Ctrl-click
  to grow a bonded atom; typing an element symbol (C, N, Cl…) picks it.
- Link tool: click two atoms to bond them (1/2/3 set the order), click a bond to cycle its order, Ctrl-click to
  delete it. Gauge tool: 2, 3 or 4 atoms; edit the value in the inspector to move the structure.
- F1 lists all shortcuts.

## Packaging notes

`package.json` holds the electron-builder config: `appId` `io.github.vibeview.windows`, per-user NSIS
installer with desktop and Start-menu shortcuts, a portable zip, file associations for
`.xyz .pdb .mol .sdf .cml .gjf .log .out .fchk .cube .molden .wfn .wfx .vibeview`, and `engine/**` copied to
`resources/engine/`.

The `electronFuses` in it turn off `NODE_OPTIONS` and `--inspect` in `VibeView.exe` and make it refuse an altered `app.asar`.
`GrantFileProtocolExtraPrivileges` is off too: the page comes from `app://`, not `file://`. A development run has the app id
`io.github.vibeview.windows.dev`, so Windows never gives its shortcut or icon to the installed app.
`RunAsNode` stays on: `vibeview-mcp` runs as `VibeView.exe` in Node mode.

`.github/workflows/windows.yml` builds and tests every push to `windows-port`. A `windows-v*` tag also makes a draft release
with the installer, the zip, `SHA256SUMS.txt` and a provenance attestation; publish it on GitHub after looking at it.
