# AGENTS.md (Windows)

A guide for AI agents (and people) who **drive** VibeView for Windows from an MCP client. For working on the code,
see [docs/WINDOWS.md](docs/WINDOWS.md) and [windows/README.md](windows/README.md).

---

## Driving VibeView from an AI agent (MCP)

VibeView ships an MCP server, `vibeview-mcp` (stdio). Any MCP client can use it: Claude Code, Claude Desktop,
Gemini CLI, Codex CLI, Cursor, LM Studio (local open-weight models), and others. The server forwards tool calls
to the running app.

### Setup

1. In VibeView, open **Edit ▸ AI Agents…** and turn on **Allow AI agents to control VibeView (MCP)**. The dialog
   also shows the server path and has copy buttons for the configs below. While the bridge is on, the status bar
   shows an **Agents** pill (click it to reopen the dialog).
2. Point your client at the server. It is a Node script run by VibeView's own executable in Node mode:

   - Installed app: `%LOCALAPPDATA%\Programs\VibeView\resources\mcp\vibeview-mcp.js`, run with
     `%LOCALAPPDATA%\Programs\VibeView\VibeView.exe` and the environment variable `ELECTRON_RUN_AS_NODE=1`.
     `resources\mcp\vibeview-mcp.cmd` does both, for clients that can start a `.cmd`.
   - Development: `windows\mcp\vibeview-mcp.js`, run with `windows\node_modules\electron\dist\electron.exe`
     (or any Node 18+), or `windows\mcp\vibeview-mcp.cmd`.

   The paths below assume the default per-user install; the dialog shows the real ones.

| Client | How |
|---|---|
| Claude Code | `claude mcp add vibeview -e ELECTRON_RUN_AS_NODE=1 -- "%LOCALAPPDATA%\Programs\VibeView\VibeView.exe" "%LOCALAPPDATA%\Programs\VibeView\resources\mcp\vibeview-mcp.js"` (use the expanded paths: **Copy Claude Code Command**) |
| Claude Desktop | `%APPDATA%\Claude\claude_desktop_config.json` → the JSON block below (**Copy JSON Config**) |
| Gemini CLI | `%USERPROFILE%\.gemini\settings.json` → same `mcpServers` block |
| Codex CLI | `%USERPROFILE%\.codex\config.toml` → the TOML block below (**Copy Codex Config**) |
| Cursor | `%USERPROFILE%\.cursor\mcp.json` → same `mcpServers` block |
| LM Studio | Program ▸ Install ▸ Edit `mcp.json` → same `mcpServers` block |
| ChatGPT (web/desktop) | Only connects to *remote* MCP servers. `vibeview-mcp` is local by design; use Codex CLI or another local client instead. |

```json
{
  "mcpServers": {
    "vibeview": {
      "command": "C:\\Users\\you\\AppData\\Local\\Programs\\VibeView\\VibeView.exe",
      "args": ["C:\\Users\\you\\AppData\\Local\\Programs\\VibeView\\resources\\mcp\\vibeview-mcp.js"],
      "env": { "ELECTRON_RUN_AS_NODE": "1" }
    }
  }
}
```

```toml
[mcp_servers.vibeview]
command = "C:\\Users\\you\\AppData\\Local\\Programs\\VibeView\\VibeView.exe"
args = ["C:\\Users\\you\\AppData\\Local\\Programs\\VibeView\\resources\\mcp\\vibeview-mcp.js"]
env = { ELECTRON_RUN_AS_NODE = "1" }
```

If VibeView isn't running, the server starts it and waits up to 10 s for the agent pipe. (The setting is saved, so
an app started this way listens straight away.)

### Tools

| Tool | What it does |
|---|---|
| `vibeview_status` | Open documents and what's in each: atoms, formula, SMILES, charge, selection, layers with RMSD, calculation results, the MD trajectory (file, frames, frame shown), the permission level, and `busy` (computations still running, with progress). **Call this first.** |
| `vibeview_run_command` | Runs any console command (see the reference below). Separate several commands with `;`. |
| `vibeview_help` | Lists every command with its usage. |
| `vibeview_load_smiles` | Builds 3D from SMILES (offline, UFF-cleaned). `target`: `replace`, `new` or `layer`. |
| `vibeview_open_file` | Opens a file in a new document tab, or `as_layer: true` to overlay it on the active one. |
| `vibeview_screenshot` | PNG of the 3D view. |
| `vibeview_draw_2d` | 2D skeletal drawing (PNG + SVG) of the structure, or of a given SMILES. |
| `vibeview_get_structure` | The structure as text: `xyz`, `mol`, `sdf`, `pdb`, `cml` or `gjf` (3D), or `smiles`, `cdxml` (ChemDraw) or `mol2d`. |
| `vibeview_get_results` | The calculation's results as JSON: energy, ZPE, H and G (Hartree; optional `temperature`, `pressure`, `frequency_scale`, `quasi_rrho`), vibrations, frontier orbitals, excited states, dipole, charges. `missing` and `notes` say what the file lacks. |
| `vibeview_compare_structures` | Adds files as layers, aligns them (`heavy`/`all`) and reports each RMSD. |

`vibeview_status`, `vibeview_run_command`, `vibeview_help`, `vibeview_load_smiles`, `vibeview_open_file` and
`vibeview_compare_structures` also return their result as `structuredContent` with an `outputSchema` (MCP 2025-06-18).
A call with a `progressToken` gets a progress notification every second (seconds so far, and what VibeView is doing).
A cancelled call that is still waiting, for its turn or for your answer to Ask me, never runs; `vibeview_run_command` and
`vibeview_load_smiles` also stop at the command that is running, which then changes nothing. Other calls finish, and
calculations that were already started (`xtb opt`) go on: stop those in VibeView.

Every tool takes an optional `window`: on Windows this is a document tab, an index from `vibeview_status`
(in opening order; `active` marks the one shown, which is used when `window` is left out). Whatever an agent runs is echoed in the console as `agent › …` and in
the status bar as `Agent: …`, so the user can see what happened.

### Python

`vibeview.py` (next to `vibeview-mcp.js`: `resources\mcp` in an install, `windows\mcp` in the source) drives the running
VibeView from Python 3.8 or later on Windows, without other packages and without MCP. Copy it next to your script, or
add its folder to `PYTHONPATH`. The setting, the permission level and the log apply to it as to any agent. It does not start VibeView.

```python
import vibeview
vv = vibeview.VibeView()                       # VibeView(progress=print) reports on long requests
vv.load_smiles("CC(=O)Oc1ccccc1C(=O)O")
print(vv.structure("xyz"))                     # also mol, sdf, pdb, cml, gjf, smiles, cdxml, mol2d
vv.screenshot("aspirin.png", width=1600)
vv.run("select C; color C red")                # raises VibeViewError (with .code) when it fails or is refused
```

Also `results(temperature=298.15)`, `status()`, `open(path, as_layer=False)`, `draw("x.svg")`, `compare(paths)`, `commands()` and `request(method, **params)`.
From a terminal: `python vibeview.py status`, `run "measure 1 2"`, `smiles CCO`, `open file.xyz`, `structure mol`, `results`,
`screenshot x.png`, `draw x.svg`, `compare a.xyz b.xyz`. Ctrl+C and a timeout cancel the request in VibeView.

### Command reference (most useful)

Atom numbers in commands are **1-based** (`3`, `1-5`, `C`, `H`, `all`). Quote any SMILES that contains `\` or spaces.

```
open <files>            save <file> [format]     undo / redo
smiles                  print the structure's SMILES
smiles 'CCO' [replace|new|layer]               build 3D from SMILES (keeps @/@@ and / \ stereo)
draw                    show the 2D panel;  draw 'c1ccccc1'  preview a SMILES
draw fig.svg|cdxml|mol ['SMILES'] [numbers] [mono]   save a 2D drawing (cdxml = ChemDraw, mol = 2D molfile)
layer add <files>       overlay structures (XYZ/SDF ensembles add one layer per frame)
layer snapshot          copy the current structure into a layer
layer align [heavy|all] superpose every layer on the structure (Kabsch) and show RMSD
layer list | show N | hide N | opacity N|all 0.5 | tint N red|element | remove N|all
rmsd [heavy|all] [file] RMSD of every layer, or of one file, against the structure
traj load <file> | <frame> | first | last | play | stop | speed <fps>|max | vsync on|off | whole on|off | align on|off | use | off   MD trajectories (XTC, TRR, DCD, mdcrd, GRO)
convert <file> <fmt|out.ext>   write a file as xyz/pdb/mol/sdf/mol2/cml/cif/vasp/gjf/inp/qcin (next to it, never overwrites)
cell [show|hide|wrap]   periodic cell: parameters, volume, density (CIF, POSCAR, extended XYZ)
supercell 2 | 2 2 1     repeat the periodic cell
charges [<scheme>|list|off]   colour by partial charge: Mulliken, Löwdin, Hirshfeld, Becke, CM5, NBO, APT, ChelpG, MK, ESP, xtb
surface [ses|sas|vdw|off] [element|chain|hydrophobicity|charge|uniform] [solid|transparent|mesh|dots] [selection|all] [probe=1.4]
density total|esp|spin|elf|nci|off [iso]   electron density, ESP-mapped density, spin density, ELF or NCI from the wavefunction
wfn [charges mulliken|lowdin|becke]   wavefunction analysis: charges, bond orders, dipole (colour atoms by them)
inchi                   InChI and InChIKey, offline
stereo [labels on|off] | stereo invert <atom>   R/S and E/Z;  isotope <atoms> <mass>|off
complex octahedral Co3+ Cl*2 en*2   metal complex;  build peptide|dna <sequence>;  solvate water padding=10 seed=3
layer align protein [chain] [chain]   superpose by sequence;  rmsd protein;  ramachandran [list|close]
disorder [major|all|<component>] [in <assembly>]   ellipsoids [on|off] [50%]   (crystals)
dipole [show|hide]      esp extrema [on|off]   clip [on|off] [view|x|y|z] [Å] [flip]
cube save|add|subtract|scale   volumes as cube files (`help cube`)
name                    identify the structure on PubChem (name, IUPAC, CAS, InChIKey)
excited <n> [difference|hole|electron|nto|nto-electron|off] [iso]   draw an excited state (TD-DFT output + wavefunction)
select <atoms>          color <atoms> <colour>   style ball|stick|spacefill|wire|cartoon
shift dx dy dz [all]    move the selection (or everything) by Å;  shift rotate x y z [origin|centre|atom N] [all]
shift origin|principal  centre the structure / align its principal axes;  select grow|fragment;  tool select|place|link|gauge|delete
label(s) on|off [atoms|charges]   measure 1 2 [3] [4] | measure distance|angle|dihedral <atoms>   addh   clean   xtb opt
autoopt [on|off] [uff|surff]   relax while editing: SURFF with ORCA 7 (Settings ▸ Auto-Optimise), else UFF; up to 500 atoms
orbital homo|lumo|homo-1|<n>|off   show an orbital, or hide it;  orbital keep [homo|<n>|off]   keep several on the view, each in its own colour
orbital localised [ibo|pm|off]   localised orbitals;  orbital look glass|solid|transparent|wireframe|points;  orbital iso 0.05 | 80%
orbital path [xtb|orca|gaussian|off]   follow the orbitals along an IRC or scan
vibration <n>            symmetry [show|hide]
nmr [H|C|N|F|P|Si] [labels|off]   chemical shifts from the computed shieldings; labels writes δ on the atoms
coords [xyz|zmatrix|table]   show the Coordinates tab: the structure as XYZ text (copy, edit, Apply) or as a Z-matrix
export image fig.png [width 2000] [transparent]  help [command]
export image fig.png width 3000 raytrace [samples 16]   ray-traced picture (soft shadows, AO), in the background
```

Put a path with spaces in quotes (`open "C:\My files\a.xyz"`, `layer add "C:\My files\a.xyz"`).

### Security model

- The app listens on a named pipe, `\\.\pipe\vibeview-agent-<your user name>`. VibeView opens no network port. (Windows can offer named pipes to
  other computers over file sharing; without the token a request from there is refused like any other.)
- The pipe exists only while the setting is on (or, in a development build, `VIBEVIEW_AGENTS=1` is set). Every time it opens, the app writes
  a fresh random token to `%APPDATA%\VibeView\agent-token` (your profile folder, readable only by you and
  administrators); requests from programs that don't know that token are refused, so only programs running as your Windows user can drive
  the app. `vibeview-mcp` first makes the program at the other end prove that it knows the token too, and never sends the
  token itself, so a program that took the pipe's name learns nothing.
- **Agents can** (same dialog) sets what agents may do. **View & build** (the default) refuses commands that write
  files, start work or look around the disk: `save` (`write`), `export`, `cube save`, `convert`, `xtb`, `close`, `ls`, `autoopt`
  (except `autoopt off`), `orbital path` (except `orbital path off`), `name` (it sends the structure to PubChem) and `draw [numbers|mono] <file>`, `open` with wildcards, and any path on another computer (`\\server\…`, except WSL); they fail with `not_allowed` and a note in the console.
  **Ask me** is View & build, but VibeView shows you each command it would refuse, and runs it once if you allow it (no
  answer within 100 s counts as no). **Full control** allows everything, except writing programs, scripts or shortcuts (`.bat`, `.ps1`, `.lnk`…) or into the
  Start menu, the Startup folder and VibeView's own folders. `vibeview_status` reports the mode as `agent_permission`. The check runs in the
  main process before the request reaches the window, and again in the engine (`command.agentRefusal`, MolCommand
  AgentPolicy.swift), which knows every alias and unique prefix. The engine checks once more as it runs the line
  (`command.execute` with `agent`).
- **Full control ends by itself.** A new choice of it lasts until VibeView closes; the dialog can set an hour, or never, instead.
  Then agents are back to View & build. The main process keeps the time, the dialog and the **Agents** pill show it, and
  `vibeview_status` gives it as `full_control_ends`. `agents.json` says `full` only for "never" (which is also how files of
  0.8.1 and earlier are read), and holds the end of an hour as `fullUntil`.
- What agents ask for is kept in `%APPDATA%\VibeView\logs\agents.log` (Help ▸ Open Logs Folder), with the outcome.
- **Settings ▸ General ▸ Never go online** stops every lookup, the update check, the xtb download and every connection to a computing cluster, for agents and for you.
- **Clusters** (Settings ▸ Clusters: calculations sent over SSH) are out of reach of agents at every permission level: no tool, pipe method or console command leads to them.

### Wire protocol (if you build your own client)

One JSON object per line over the pipe.

- Request: `{"id": 1, "method": "<m>", "params": {...}, "token": "<contents of agent-token>"}`
- Better, without sending the token: first `{"id": 0, "method": "hello", "params": {"nonce": "<c: 32–128 random hex digits>"}}`
  → `{nonce: s, proof}`. Go on only if `proof` is the hex HMAC-SHA256 of `vibeview-app:<c>:<s>` with the token as key; then
  requests on that connection carry `"proof"`, the same of `vibeview-client:<c>:<s>`, instead of `"token"`.
- Reply: `{"id": 1, "result": {...}}` or `{"id": 1, "error": {"code": "...", "message": "..."}}`
- With `"progress": true` in the request, lines `{"id": 1, "progress": {"seconds": 3, "message": "…"}}` come once a second before the reply.
- `{"id": 2, "method": "cancel", "params": {"id": 1}}` (with the token or proof) on the same connection cancels request 1, as
  described under Tools. It is answered at once with `{found}`; request 1 still gets its reply, with the code `cancelled` if it was stopped.

Methods:

- `ping`, `state`, `commands`
- `run {command, window?}` → `success`, `output`
- `load_smiles {smiles, target?, window?}`
- `open {path, as_layer?, window?}`
- `screenshot {width?, height?, window?}` → `png_base64`
- `draw {smiles?, atom_numbers?, window?}` → `svg`, `png_base64`, `smiles`
- `structure {format?, window?}` → `text`
- `results {temperature?, pressure?, frequency_scale?, quasi_rrho?, window?}` → the calculation's values
- `compare {paths, align_on?, window?}` → `output`, `layers`

The code is in `windows/main/agent-server.js` (pipe, token, permission check), `windows/renderer/src/agent.js`
(requests against the documents, the AI Agents dialog), `windows/mcp/vibeview-mcp.js` (MCP side) and `windows/mcp/vibeview.py`
(Python).

### Running under test

The installed app ignores `VIBEVIEW_AGENTS`, `VIBEVIEW_AGENT_PERMISSION`, `VIBEVIEW_PIPE`, `VIBEVIEW_ENGINE` and the other
development overrides, and `vibeview-mcp` passes no `VIBEVIEW_*` variable on to an installed app it starts.

| Variable | Effect |
|---|---|
| `VIBEVIEW_AGENTS=1` | Turns the agent pipe on regardless of the setting. |
| `VIBEVIEW_AGENT_PERMISSION=safe\|ask\|full` | Overrides the permission level. `VIBEVIEW_AGENT_ANSWER=allow` answers the questions of `ask` in smoke runs (otherwise: no). |
| `VIBEVIEW_PIPE=name` | Overrides the pipe name. Set the same variable for `vibeview-mcp`. The token file is then `agent-token-<name>` instead of `agent-token`. |
| `VIBEVIEW_APP=path` | The program `vibeview-mcp` starts when the app isn't running. |
| `VIBEVIEW_SMOKE_AGENT=<s>[\|settings]` | Smoke mode: stay open while an MCP client drives the app (until 4 s after its last request, at most `<s>` s); `settings` opens the AI Agents dialog for the screenshot. |
| `VIBEVIEW_CRASH_AUTO=print` | Instead of asking to report a crash from the last run, writes the headline and the GitHub issue link to stdout. |
| `VIBEVIEW_UPDATE_AUTO=print` | Checks GitHub for the newest `windows-v*` release at launch and writes the result to stdout instead of asking. `VIBEVIEW_UPDATE_CURRENT=0.6.0` pretends to be that version (development builds are otherwise never checked). |
| `VIBEVIEW_UPDATE_SERVER=<url>` | Stands in for GitHub when an update is downloaded (development builds only). |
| `VIBEVIEW_SMOKE_PROFILE=shared` | Smoke runs normally read the user's settings without writing them and keep browser storage in a temporary folder; `shared` uses the real profile. |
| `VIBEVIEW_SMOKE_GLASS=1` / `VIBEVIEW_MATERIAL=none\|mica\|acrylic` | Show a smoke window on screen with the window material / override the material. |
| `VIBEVIEW_SMOKE_SAVE=<name>\|<folder>` | Smoke mode: drives the in-app Save dialog (save, overwrite sheet, cancel, new folder, typed path) into `<folder>`. |
| `VIBEVIEW_SMOKE_STARTUP=1` | Smoke mode: captures the page when the window chrome is first painted (the moment a normal start shows the window) as `<screenshot>-startup.png`. Every smoke run logs `startup: page script … chrome on screen … engine ready …` (ms after the window was created). |
| `VIBEVIEW_SMOKE_TIMEOUT=<s>` | Smoke mode: give up after `<s>` seconds instead of 90 (large outputs). |

End to end (from `windows/`):

```sh
VIBEVIEW_AGENTS=1 VIBEVIEW_SMOKE_AGENT=80 VIBEVIEW_SMOKE_CONSOLE=info \
  npx electron . --smoke-test ../Sources/MolChecks/TestData/io/orca/water_optfreq.out --screenshot ../.scratch/agent/app.png &
node dev/mcp-test.js ../.scratch/agent --smiles     # MCP conversation: tools/list, status, open, SMILES, screenshot, …
```

`node dev/agent-bridge-test.js` checks the bridge, the MCP server and the Python client without the app (the end of Full
control, cancellation, progress, structured results).

Conventions match the macOS app: atom indices are 0-based in code and 1-based in commands and the UI; positions are
in Å.
