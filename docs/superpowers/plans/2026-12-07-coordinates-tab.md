# Coordinates Tab Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Turn the Results panel's Z-Matrix tab into a Coordinates tab with Table, Z-matrix and an editable XYZ view (Copy / Revert / Apply / Open as New Document).

**Architecture:** A new MolIO `XYZText` enum generates, validates and applies the XYZ text (pure, checkable). The app's `ZMatrixView` gains an XYZ pane driven by an editor-level `coordinatesMode`, so the View menu and a `coords` command can open it.

**Tech Stack:** Swift 5 mode, SwiftUI, SwiftPM; checks via `swift run vibeview-check`.

**Spec:** `docs/superpowers/specs/2026-12-07-coordinates-tab-design.md`

## Global Constraints

- Build with `export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`.
- Mutate the molecule only through `replaceMolecule(_:actionName:)` so undo works (one undo step per Apply).
- User-facing text in plain British-leaning English, matching the existing UI.
- No Co-Authored-By / Claude attribution lines in commits.
- Coordinates in Å, 6 decimals in the generated XYZ.

## Review Focus

- Positions-only Apply must place atoms **exactly** at the typed coordinates — no Kabsch superposition (unlike `ZMatrixText.apply`, which aligns). Test: `io.xyztext.applyKeepsExactPositions`.
- Bare coordinate lines with no count/title header (pasted from another program) must parse. Test: `io.xyztext.parsesBareLines`.
- Count line disagreeing with the atom lines is tolerated (atom lines win). Test: `io.xyztext.toleratesWrongCount`.
- Windows line endings / trailing blank lines / tabs parse. Test: in `io.xyztext.parsesBareLines` (use `\r\n` and a trailing blank line).
- A draft must not be overwritten when the structure changes underneath it (UI; verified manually in Task 2 step 6).

---

### Task 1: `XYZText` in MolIO

**Files:**
- Create: `Sources/MolIO/XYZText.swift`
- Create: `Sources/MolChecks/IOChecks+XYZText.swift`
- Modify: `Sources/MolChecks/IOChecks.swift:7` (append `+ ioXYZText` to `io`)

**Interfaces:**
- Produces:
  - `public struct XYZTextError: Error, Equatable, LocalizedError { public let line: Int; public let message: String }` — `errorDescription` = `"Line \(line): \(message)"`.
  - `public enum XYZText`
    - `static func make(_ m: Molecule) -> String` — count line, title line (newlines stripped), then `El` padded to 3 + `%12.6f %12.6f %12.6f` per atom, trailing newline.
    - `static func parse(_ text: String) throws -> Molecule` — throws `XYZTextError`. If the first non-blank line is a lone integer it is the count line and the next line is the title; otherwise every non-blank line is an atom line and the title is empty. Atom line: element symbol or atomic number + 3 numbers (extra columns ignored). Atom count comes from the atom lines. Messages: `"expected an element and three numbers"`, `"unknown element 'Xx'"`, `"'abc' is not a number"`, and `"no atoms"` (line 1). Reuse `IOElements.atomicNumber(label:)` and `parseFortranDouble`.
    - `static func apply(_ parsed: Molecule, onto m: Molecule) -> (Molecule, ZMatrixText.ApplyMode)` — same count and element sequence → `.positions`: copy of `m` with each position set exactly to the parsed one. Otherwise → `.replace`: the parsed molecule with `perceiveBonds()` + `perceiveBondOrders()`, keeping `m`'s title, charge and multiplicity.

- [ ] **Step 1: Write the failing checks** in `IOChecks+XYZText.swift` as `extension Checks { static let ioXYZText: [Check] = [...] }`:
  - `io.xyztext.makeRoundTrips` — water molecule → `make` → `parse`: 3 atoms, elements O,H,H, positions within 1e-6; first line `"3"`.
  - `io.xyztext.parsesBareLines` — `"O 0 0 0.1173\r\nH 0 0.7572 -0.4692\r\nH 0 -0.7572 -0.4692\r\n\r\n"` → 3 atoms, title `""`.
  - `io.xyztext.toleratesWrongCount` — header says `5`, three atom lines → 3 atoms.
  - `io.xyztext.reportsLine` — line 4 is `"H 0 abc 0"` → `XYZTextError(line: 4, …)` whose message contains `"abc"`; `"Qq 0 0 0"` on line 3 → line 3, contains `"Qq"`; `""` → line 1 `"no atoms"`.
  - `io.xyztext.applyKeepsExactPositions` — water with bonds and a colour/label on atom 0; parsed text with atom 1 moved to (0, 1.0, -0.5) → mode `.positions`, atom 1 exactly (0, 1.0, -0.5), bond count unchanged, atom 0 label unchanged.
  - `io.xyztext.applyRebuildsOnNewAtoms` — water + a 4th line `"H 0 0 1.1"` → mode `.replace`, 4 atoms, title/charge kept from the original.
- [ ] **Step 2:** Add `+ ioXYZText` to `Checks.io`; run `swift run vibeview-check xyztext` — expect a compile failure (`XYZText` not found).
- [ ] **Step 3:** Implement `XYZText.swift` per the interfaces above.
- [ ] **Step 4:** Run `swift run vibeview-check xyztext` — expect `6/6 checks passed`; then the full `swift run vibeview-check` — all pass.
- [ ] **Step 5: Commit** `git add Sources/MolIO/XYZText.swift Sources/MolChecks/IOChecks+XYZText.swift Sources/MolChecks/IOChecks.swift && git commit -m "XYZ text: generate, parse (bare lines, line-numbered errors) and apply onto a structure"`

### Task 2: Coordinates tab, menu item, `coords` command

**Files:**
- Modify: `Sources/VibeViewApp/Results/ResultsPanel.swift:10` — `.zmatrix` title `"Coordinates"`.
- Modify: `Sources/VibeViewApp/Results/ZMatrixView.swift` — three-way picker, XYZ pane, `applyXYZText`.
- Modify: `Sources/VibeViewApp/Core/EditorModel.swift` — `@Published var coordinatesMode: CoordinatesMode = .table` next to `resultsTab` (line ~91).
- Modify: `Sources/VibeViewApp/Shell/VibeViewApp.swift:336` — `"Show Z-Matrix"` → `"Show Coordinates"`, same ⌥⌘Z shortcut, sets `coordinatesMode = .xyz`.
- Modify: `Sources/VibeViewApp/Console/FeatureCommands.swift` — register `coords`.
- Modify: `README.md` — one bullet under "### Sketch in 3D".

**Interfaces:**
- Consumes: `XYZText.make/parse/apply`, `XYZTextError` (Task 1).
- Produces: `enum CoordinatesMode: String, CaseIterable { case table, zmatrix, xyz }` (titles "Table", "Z-matrix", "XYZ"); `EditorModel.applyXYZText(_ text: String) throws -> String` (status message); `EditorModel.showCoordinates(_ mode: CoordinatesMode)` sets mode, `resultsTab = .zmatrix`, `showResults = true`.

- [ ] **Step 1:** Add `CoordinatesMode` and `coordinatesMode` to `EditorModel`; replace `ZMatrixView`'s `@State showText` with `editor.coordinatesMode` (the `showText:` init parameter maps `true` → `.zmatrix` so `PortedPanelsGallery` still compiles). Picker width grows to fit three segments; the Z-matrix format picker shows only in `.zmatrix`.
- [ ] **Step 2:** Add the XYZ pane, modelled on `textPane`: `PlainTextEditor` bound to `xyzDraft ?? XYZText.make(editor.molecule)`; live validation via `try? XYZText.parse` — on error show `error.localizedDescription` in red under the editor and disable Apply; buttons Revert (when edited), Copy, Open as New Document (via existing `openZMatrixAsNewDocument` path generalised, or write `.xyz` to the same temp dir and `DocumentOpener.open`), Apply (disabled when no draft or invalid). The draft is separate from the Z-matrix draft and is kept when the molecule changes.
- [ ] **Step 3:** `applyXYZText`: `parse` → `XYZText.apply(onto: molecule)` → `replaceMolecule(m, actionName: mode == .positions ? "Edit Coordinates" : "Replace from XYZ")`; messages `"Applied: \(n) atoms moved"` / `"Replaced the structure: \(n) atoms from the XYZ text"`.
- [ ] **Step 4:** Menu item rename and `coords` command: `register(CommandDefinition(name: "coords", aliases: ["coordinates", "xyz"], usage: "coords [xyz|zmatrix|table]", summary: "Show the Coordinates tab (XYZ text by default).")` → `e.showCoordinates(mode)`; unknown argument → `CommandError("use xyz, zmatrix or table")`. Check that `xyz` isn't already a command alias (`grep -rn "\"xyz\"" Sources/MolCommand Sources/VibeViewApp/Console`); drop that alias if it clashes.
- [ ] **Step 5:** README bullet under "### Sketch in 3D": `- **Coordinates** (View ▸ Show Coordinates, ⌥⌘Z, or \`coords\`): the structure as XYZ text or a Z-matrix. Copy it, or edit it and press Apply (one undo step): same atoms move in place, added or removed lines rebuild the structure.`
- [ ] **Step 6: Verify in the app.** `swift build`, then launch with `VIBEVIEW_SNAPSHOT_DIR=<scratch> VIBEVIEW_SNAPSHOT_CMD="smiles 'O'; coords"` and look at `window-0.png`: Coordinates tab, XYZ selected, 3 atom lines. Drive via `vibeview-mcp` / console: edit is not possible headlessly, so additionally run `coords zmatrix` and `coords table` snapshots to confirm switching. Run `swift run vibeview-check` — all pass.
- [ ] **Step 7: Commit** `git add -A Sources/VibeViewApp README.md && git commit -m "Coordinates tab: XYZ text alongside the Z-matrix (copy, edit, apply); View ▸ Show Coordinates and the coords command"`
