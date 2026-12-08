# Coordinates tab (XYZ + Z-matrix) — short design

**Why:** the user wants to see the current structure as XYZ text, copy it out, or edit it and see the
structure change; plus the same as a Z-matrix. The Z-matrix part already exists (Results ▸ Z-Matrix tab:
table, editable text, Copy / Apply / Open as New Document) but is hard to find and has no XYZ.

**Approaches considered**
- **A. Extend the Z-Matrix results tab into "Coordinates" (Table | Z-matrix | XYZ)** — picked. Reuses the
  working edit/apply flow, one place for all coordinate editing.
- B. A separate Coordinates window — easier to find, but duplicates the Z-matrix editor and gives two places
  to edit the same thing.

**Design**
- The Results tab `zmatrix` is retitled **Coordinates**; its view gets a three-way picker: Table, Z-matrix
  (the existing text pane with its format picker), XYZ.
- **XYZ view:** standard XYZ (count line, title line, `El  x y z` with 6 decimals, Å). Same controls as the
  Z-matrix text: Edited badge + Revert, Copy, Open as New Document, Apply. Regenerates when the structure
  changes unless there is an unsaved draft.
- **Apply** (one undo step via `replaceMolecule`):
  - same atom count and element sequence → positions only (bonds, colours, labels, indices kept);
  - otherwise → structure rebuilt from the text, bonds perceived from distances.
- **Errors:** parsed as you type; the first problem shows as "Line N: …" under the editor and Apply is
  disabled until it is fixed. A missing/wrong count line is tolerated (count taken from the atom lines).
- **Opening it:** View ▸ Coordinates menu item and a `coords` console command open the tab on XYZ.
- Checks for the XYZ text parser and the apply rules (positions-only vs rebuild); README updated.

**Not included:** other text formats (PDB, MOL) in this view; live updates while typing.

**Left to the builder:** where the parser lives (MolIO next to `ZMatrixText`), exact error wording.
