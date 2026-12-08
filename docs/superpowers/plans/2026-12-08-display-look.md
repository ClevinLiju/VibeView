# Display Look Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Sliders for atom/bond size and every effect (AO, shadows, fog, depth blur, outline) in the ⋯ Display popover, remembered for new windows, with Reset.

**Architecture:** MolRender gets `RenderLook` (Codable snapshot of the tunable options, `default`, `apply(to:)`, `init(from:)`), `FogRange.range(...)` and `DepthBlur.fStop(strength:)`; `Lighting` uses them. The app stores `RenderLook` as JSON under `ViewKeys.look`, loads it for new windows, and the popover edits `renderOptions` live and saves.

**Tech Stack:** Swift 5 mode, SwiftUI, SceneKit; `swift run vibeview-check`.

**Spec:** `docs/superpowers/specs/2026-12-08-display-look-design.md`

## Global Constraints

- Real-SDK build + `VIBEVIEW_SNAPSHOT_SYSTEM=1` captures for UI checks. British-leaning UI text. No attribution lines. Branch `coordinates-tab`.
- Default values must reproduce today's rendering exactly (fog start d−0.3r, end d+1.2r; AO 1.6 / 1.4 Å; outline 1.2 pt; f-stop 2.8; atomScale 0.25; bondRadius 0.12).

## Review Focus

- Defaults reproduce the old fog range exactly. Test: `render.look.fogDefaultsMatchOld`.
- Fog strength at its minimum never makes end ≤ start. Test: `render.look.fogRangeOrdered`.
- A stored look from an older build missing keys decodes with defaults for the missing ones. Test: `render.look.decodesPartialJSON`.
- Existing AO / depth-cue switch keys keep working (people's saved settings). Verified by `render.look.roundTrip` + manual capture.
- Dragging a slider must not rebuild geometry for effect-only changes (only atom size / bond thickness rebuild). Reviewed in code (MoleculeRenderer's rebuild condition).

---

### Task 1: `RenderLook`, fog range and blur mapping (MolRender)

**Files:** Create `Sources/MolRender/RenderLook.swift`, `Sources/MolChecks/RenderChecks+Look.swift`; modify `Sources/MolRender/RenderTypes.swift` (add `fogStrength = 1.0`, `fogPosition = 0.35`, `depthBlurStrength = 0.5`), `Sources/MolRender/Lighting.swift` (use `FogRange`, `DepthBlur`), `Sources/MolChecks/Harness.swift` (register).

**Interfaces (produces):**
- `public enum FogRange { static func range(distance d: Double, radius r: Double, strength: Double, position: Double) -> (start: Double, end: Double) }` — start = max(0, d − r + 2r·position); end = start + (d + 1.2r − (d − 0.3r)) / clamp(strength, 0.1, 1) scaled so position 0.35 + strength 1 gives exactly (d−0.3r, d+1.2r); end > start always.
- `public enum DepthBlur { static func fStop(strength: Double) -> Double }` — strength 0…1 → f-stop 8…0.6 (geometric), 0.5 ≈ 2.2; monotonic decreasing.
- `public struct RenderLook: Codable, Equatable { atomScale, bondRadius, ambientOcclusionIntensity, ambientOcclusionRadius, shadows, fogStrength, fogPosition, depthOfField, depthBlurStrength, outline, outlineWidth, outlineColor: RGBA? ; static let default; init(from: RenderOptions); func apply(to: inout RenderOptions) }` — decoding tolerates missing keys (each falls back to `default`).

- [ ] Step 1: Failing checks `render.look.fogDefaultsMatchOld`, `render.look.fogRangeOrdered` (strength 0.1 and position 1 → end > start), `render.look.fogPositionMovesStart`, `render.look.fStopMonotonic`, `render.look.roundTrip` (options → look → JSON → look → options equal), `render.look.decodesPartialJSON` (`{"atomScale":0.3}` → atomScale 0.3, rest default).
- [ ] Step 2: Run `swift run vibeview-check render.look` → compile failure.
- [ ] Step 3: Implement; Lighting uses `FogRange.range` with the options' strength/position and `DepthBlur.fStop` when `depthOfField`.
- [ ] Step 4: `swift run vibeview-check render.look` → 6/6; full suite green.
- [ ] Step 5: Commit "RenderLook: tunable look (sizes, AO, shadows, fog strength/start, depth blur, outline), fog range and blur mapping".

### Task 2: ⋯ Display controls, persistence, Settings

**Files:** Modify `Sources/VibeViewApp/Window/DisplayPopover.swift`, `Sources/VibeViewApp/Core/EditorModel.swift` (`ViewKeys.look`, load on new window after the existing keys), `Sources/VibeViewApp/Interaction/ViewActions.swift` (`saveLook()`, `resetLook()`), `Sources/VibeViewApp/Shell/PreferencesView.swift` (Viewer: Shadows, Outline, Reset look), `README.md` (View and compare).

- [ ] Step 1: `EditorModel.saveLook()` writes `RenderLook(from: renderOptions)` JSON to `ViewKeys.look`; `resetLook()` applies `.default`, keeps AO/depth-cue switches' own keys in sync, saves. New windows: decode and `apply(to:)` after the existing per-key loads.
- [ ] Step 2: Popover: Look gets Bond thickness; Effects as in the spec, sliders under each switch while on, `onChange` → `saveLook()`; Reset look button. Popover keeps its 330 width; height becomes scrollable (max 620).
- [ ] Step 3: Settings ▸ Viewer: Shadows and Outline switches bound to the stored look, "Reset look" button; caption that sliders live in ⋯.
- [ ] Step 4: Verify: capture the popover via the existing `VIBEVIEW_DISPLAY_DEMO` hook (real-SDK build) with all effects on; capture a window with outline + blur + fog on. Full suite green.
- [ ] Step 5: README line under "## View and compare"; commit "Display: sliders for atom and bond size, AO, shadows, fog, depth blur and outline; remembered for new windows, Reset look".
