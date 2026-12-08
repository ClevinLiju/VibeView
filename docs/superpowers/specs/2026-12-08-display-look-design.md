# Fine-tuning the look (⋯ Display) — design

**Why:** the user likes Avogadro 2's render settings (AO + strength, fog + strength/position, depth blur +
strength/position, edge outline) and wants to "modify exactly how the atoms look". VibeView's renderer already has
most parameters; the window exposes only switches and an atom-size slider.

**Approaches**
- **A. Sliders inside the ⋯ Display popover, under each switch, shown while it is on** — picked by the user.
- B. A separate Rendering panel like Avogadro's dialog — rejected: another window, duplicates the switches.

**Design**
- Look: Atom size (exists), **Bond thickness** (`bondRadius`, 0.05–0.3 Å).
- Effects, each a switch with its sliders below while on:
  - Ambient occlusion — Strength (0–3), Radius (0.5–3 Å).
  - **Shadows** — switch only.
  - Depth cueing (fog) — **Strength** (0.1–1: how far into the fog the back of the molecule goes) and **Start**
    (0 = front of the molecule … 1 = back). Defaults reproduce today's fixed range.
  - **Depth blur** — switch + Strength (0–1, mapped to the camera f-stop); focus stays on the rotation centre.
  - **Outline** — switch + Width (0.5–4 pt) + Colour (Auto or a picked colour).
- **Reset look** restores every value above to the defaults.
- Live while dragging; every change is also remembered as the default for new windows (as the existing switches
  are). Settings ▸ Viewer gains Shadows and Outline switches and a "Reset look" button; the sliders stay in ⋯.
- Fog range and blur mapping are pure functions in MolRender with checks.

**Non-goals:** per-element radii; a separate rendering window; ray-traced export changes beyond what already reads
these options.
