# Tool Cards Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A card for the active tool at the top of the inspector (Orbit, Pick, Shift, Sketch, Link, Gauge), with Shift offering exact translate/rotate like Avogadro's Manipulate.

**Architecture:** Geometry for the cards (exact manipulate, principal-axis alignment, grow-by-one-bond) goes in a new MolBuild `Manipulate` enum with checks. A new `ToolCard` view in `Sources/VibeViewApp/Window/ToolCards.swift` switches on `editor.tool` and sits above the selection sections in `InspectorView.details`. Gauge/Link content moves from the floating panels into the cards; the floating panels remain only when the inspector is hidden.

**Tech Stack:** Swift 5 mode, SwiftUI, SwiftPM; `swift run vibeview-check`.

**Spec:** `docs/superpowers/specs/2026-12-08-tool-cards-design.md`

## Global Constraints

- Build with `export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`; check chrome with the real-SDK build (`-Xlinker -platform_version -Xlinker macos -Xlinker 14.0 -Xlinker $(xcrun --show-sdk-version)`) and `VIBEVIEW_SNAPSHOT_SYSTEM=1` captures, never offscreen snapshots.
- Every structure change through `apply(_:_:)` (one undo step each).
- British-leaning UI English ("Centre", "colour"). Atom numbers 1-based in the UI.
- No Claude attribution lines in commits. Work on branch `coordinates-tab` (all features merge together).

## Review Focus

- Shift Apply with "Selected atoms" but an empty selection must move everything (not nothing). Test: `build.manipulate.emptySelectionMovesAll`.
- Rotation about "Atom N" where N no longer exists (structure edited since) must not crash: the card falls back to the selection centre; `Manipulate.apply` with an out-of-range atom set index is never called (indices filtered). Test: `build.manipulate.ignoresOutOfRangeAtoms`.
- Align to principal axes on a linear or single-atom molecule must not produce NaN. Test: `build.manipulate.principalAxesDegenerate`.
- "Select atoms" field with a bad spec shows the error and leaves the selection alone (UI, Task 2 step 5 capture).
- Hiding the inspector while on Gauge keeps the monitors visible (UI, Task 2 step 6).

---

### Task 1: `Manipulate` in MolBuild

**Files:**
- Create: `Sources/MolBuild/Manipulate.swift`
- Create: `Sources/MolChecks/BuildChecks+Manipulate.swift`
- Modify: `Sources/MolChecks/Harness.swift:37` (append `+ Checks.buildManipulate`)

**Interfaces:**
- Produces:
  - `public enum Manipulate`
    - `static func apply(_ m: inout Molecule, atoms: Set<Int>?, translate: Vec3, rotateDegrees: Vec3, about centre: Vec3)` — `atoms` nil or empty → all atoms; indices outside the molecule ignored. Rotates about the fixed X axis by `rotateDegrees.x`, then Y, then Z, each through `centre`, then adds `translate`.
    - `static func alignToPrincipalAxes(_ m: inout Molecule)` — moves the centre of mass to the origin and rotates so the principal axes (smallest moment first) lie along x, y, z; a right-handed frame (det +1). Fewer than 2 atoms → only centres. Never produces NaN.
    - `static func grow(_ sel: Set<Int>, in m: Molecule) -> Set<Int>` — the selection plus every atom bonded to it.

- [ ] **Step 1: Failing checks** (`extension Checks { static let buildManipulate: [Check] }`, water/ethane built inline):
  - `build.manipulate.translateOnlySelected` — translate (1,2,3) on atoms [0]: atom 0 moves by exactly (1,2,3), others unchanged.
  - `build.manipulate.rotateAboutCentre` — atom at (1,0,0), rotate Z 90° about origin → (0,1,0) within 1e-9; about centre (1,0,0) → unchanged.
  - `build.manipulate.rotationOrderXYZ` — point (0,1,0), rotate X 90° then Y 90° (rotateDegrees (90,90,0)) → (1,0,0)... compute expected with explicit matrices in the check: Rz·Ry·Rx·p; assert within 1e-9.
  - `build.manipulate.emptySelectionMovesAll` — atoms `[]` → every atom moves.
  - `build.manipulate.ignoresOutOfRangeAtoms` — atoms [0, 99] on water → no crash, atom 0 moved.
  - `build.manipulate.principalAxesAligned` — a non-symmetric molecule rotated arbitrarily, aligned → centre of mass at origin within 1e-9 and inertia tensor diagonal (off-diagonals < 1e-6), moments ascending along x,y,z.
  - `build.manipulate.principalAxesDegenerate` — single atom and linear CO2 → no NaN in any position.
  - `build.manipulate.growByOneBond` — ethanol O selected → {O, C, H(O)}.
- [ ] **Step 2:** Register; `swift run vibeview-check manipulate` → compile failure (no `Manipulate`).
- [ ] **Step 3:** Implement (rotation via `simd_quatd(angle:axis:)` per axis; principal axes via `Geometry.principalAxes`, flip the third axis if det < 0).
- [ ] **Step 4:** `swift run vibeview-check manipulate` → `8/8 checks passed`; full suite green.
- [ ] **Step 5: Commit** "Manipulate: exact translate/rotate of atoms, align to principal axes, grow selection by one bond".

### Task 2: Tool cards in the inspector

**Files:**
- Create: `Sources/VibeViewApp/Window/ToolCards.swift`
- Modify: `Sources/VibeViewApp/Window/InspectorView.swift` (`details`: `ToolCard(editor:)` first, then a `Divider`)
- Modify: `Sources/VibeViewApp/Interaction/MeasurePanel.swift` (extract the bodies of `MeasurePanel`/`LinkPanel` into `GaugeControls`/`LinkControls` used by both the floating panels and the cards)
- Modify: `Sources/VibeViewApp/Bridges/ViewportBridge.swift:307-309` (floating Gauge/Link only when `!editor.showInspector`)
- Modify: `Sources/VibeViewApp/Window/LibrarySidebar.swift` (remove `SketchHint`; its text moves to the Sketch card)
- Modify: `README.md` ("### Sketch in 3D")

**Interfaces:**
- Consumes: `Manipulate.apply/alignToPrincipalAxes/grow` (Task 1); `AtomSpec.parse(_:)` + `evaluateChecked(in:selection:)` (MolCommand); `Cleanup.minimize(_:)` (MolBuild); existing `standardView`, `fitView`, `toggleProjection`, `selectAll`, `invertSelection`, `atomsOfElement`, `centerAtOrigin`, `addHydrogens`, `Molecule.fragment(containing:)`.
- Produces: `struct ToolCard: View`; `EditorModel.manipulate(translate: Vec3, rotateDegrees: Vec3, about: ManipulateCentre, scope: ManipulateScope)` with `enum ManipulateCentre { case origin, selection, atom(Int) }`, `enum ManipulateScope { case selection, everything }`; `EditorModel.alignPrincipalAxes()`, `EditorModel.growSelection()`, `EditorModel.selectFragment()`, `EditorModel.cleanUpGeometry()`.

- [ ] **Step 1:** `EditorModel` actions in `ToolCards.swift` (extension), each one `apply` with names "Move Atoms", "Align to Principal Axes", "Clean Up"; `cleanUpGeometry` disabled above 500 atoms (synchronous UFF). Centre for `.selection` = centroid of the scope atoms; `.atom(n)` out of range → selection centre.
- [ ] **Step 2:** Cards: header row (tool symbol + title, as `Label`), then content per the spec. Shift fields are `@State` Doubles in the card (reset per window), steppers 0.1 Å / 1°.
- [ ] **Step 3:** Gauge/Link: extract controls, use in cards; floating panels only when the inspector is hidden. With a non-Gauge tool and monitors present, show a "Measurements" section (the monitor list) under the tool card.
- [ ] **Step 4:** Remove `SketchHint` from the library sidebar; README bullet: `- **Tool cards:** the inspector shows the active tool's controls on top — Shift moves or rotates by exact amounts (Å, degrees) around the origin, the selection or an atom; Pick selects by element, fragment, one bond further or atom numbers; Orbit looks along an axis.`
- [ ] **Step 5: Verify in the app** (real-SDK build, `VIBEVIEW_SNAPSHOT_SYSTEM=1`): one capture per tool with `VIBEVIEW_SNAPSHOT_CMD="smiles 'CCO'"` and the tool set (add a `VIBEVIEW_TOOL=<rawValue>` dev hook in `WindowSnapshots` next to `OPEN_SETTINGS`). Check every card renders and nothing is clipped at the default inspector width (260).
- [ ] **Step 6:** Capture Gauge with the inspector hidden (`VIBEVIEW_SNAPSHOT_CMD` + toggling `showInspector` in the hook): floating Gauge panel visible. Full suite green.
- [ ] **Step 7: Commit** "Tool cards: the inspector shows the active tool's controls (Shift moves/rotates by exact amounts, Pick, Orbit, Sketch, Link, Gauge)".
