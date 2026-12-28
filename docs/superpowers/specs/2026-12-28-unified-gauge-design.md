# One Gauge for measuring and modifying: design

**Why:** right-click ▸ Modify Bond/Angle/Dihedral and the Gauge tool did the same job through two different interfaces, and only the floating one had a slider.

**Design (approved 2026-12-28)**
- One card: the Gauge tool card in the inspector (floating over the view when the inspector is hidden or shows Files).
- Right-click ▸ Modify… switches to Gauge and opens the row of those atoms; missing atoms are picked in the view. Finishing a pick with the Gauge tool opens the new row too.
- An open row has a slider and the choice of which end moves. One row is open at a time; its atoms are numbered and the atoms that will move are highlighted (a highlight, not the selection, so Delete can't remove them).
- No OK/Cancel: the structure follows the slider, each drag is one undo step. Measurements stay until ✕.
- Leaving the Gauge tool closes the row; opening a row from another tool's Measurements list switches to Gauge.

**Approaches:** keep the floating Modify panel for both routes (covers the molecule, no slider in the sidebar), or the sidebar card for both (chosen).

**Code:** `Interaction/GaugeSession.swift` (state and edits on `EditorModel`), `Interaction/MeasurePanel.swift` (the card), slider limits in `GeometryModify` with checks. `ModifyPanel.swift` is removed.
