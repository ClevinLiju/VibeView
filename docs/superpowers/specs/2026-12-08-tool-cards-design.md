# Tool cards in the inspector — design

**Why:** the user likes how Avogadro 2 shows controls for the active tool (e.g. Manipulate: translate/rotate by
exact amounts). In VibeView the inspector only follows the selection; Gauge and Link have small panels floating in
the 3D view; Orbit, Pick and Shift have nothing.

**Approaches**
- **A. Tool card at the top of the inspector, selection details below** — picked by the user. Switching tools swaps
  the card; Gauge's and Link's floating panels move into it.
- B. A third inspector tab (Inspector | Tool | Files) that switches on tool change — rejected: hides the selection
  details exactly when Shift needs them.

**Cards** (content agreed with the user)
- **Orbit:** Fit view; look along X / Y / Z (existing `standardView`); Orthographic toggle.
- **Pick:** All · None · Invert; select by element (menu of the elements present); Connected fragment (of the current
  selection); Grow by one bond; "Select atoms" field taking the console's atom spec (`1-5, 8`, `C,O`, …) with the
  parse error shown under it.
- **Shift (Manipulate):** Translate X/Y/Z (Å); Rotate around [Origin | Selection centre | Atom N] by X/Y/Z angles
  (°); Move [Selected atoms | Everything] (Selected disabled with no selection → Everything). Reset clears the
  fields; Apply moves once as one undo step ("Move Atoms"): rotate about X, then Y, then Z (fixed axes) around the
  chosen centre, then translate. Plus buttons: Centre at origin, Align to principal axes.
- **Sketch:** what is being placed (element / fragment name), order for new bonds (single/double/triple), Add
  hydrogens, Clean up (UFF via the existing build clean-up if available, else omitted), and the hint text (moved from
  the library sidebar).
- **Link:** bond-order picker and hint (moved from the floating `LinkPanel`).
- **Gauge:** measure mode and the monitor list (moved from the floating `MeasurePanel`). Monitors kept from Gauge
  stay listed in the inspector as "Measurements" while other tools are active.

**Rules**
- The right-click Modify (bond/angle/dihedral) panel stays floating in the 3D view: it isn't a tool.
- With the inspector hidden, Gauge and Link keep their floating panels so their controls never vanish.
- Geometry operations (manipulate, principal-axis alignment, grow-by-one-bond) live in MolBuild with checks; the
  cards are thin SwiftUI over them. All edits go through `apply(_:_:)` (undo).
- README updated (Sketch in 3D section).

**Non-goals:** new tools; per-tool settings persisted across launches (fields reset per window); live preview of
Shift values before Apply.

**Left to the builder:** exact layout/spacing, number field style (reuse the inspector's `NumberField` if it fits).
