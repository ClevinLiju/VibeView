# My Fragments Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Saved, pinned and SMILES-made fragments in a "My Fragments" sidebar section, with a chosen attachment point.

**Architecture:** MolBuild `UserFragments` (pure: build a `Fragment` from a structure + selection, change its anchor, JSON encode/decode) and a file store in the app (`MyFragmentsStore`, ObservableObject, registers each with `FragmentLibrary.register`). Sidebar section + context menus in the app.

**Spec:** `docs/superpowers/specs/2026-12-09-my-fragments-design.md`

## Global Constraints
- Real-SDK build + `VIBEVIEW_SNAPSHOT_SYSTEM=1` captures for UI. British-leaning UI text. No attribution lines. Branch `coordinates-tab`. Stage files by explicit path only (never `git add Sources`).
- Store under `~/Library/Application Support/VibeView/Fragments/`, overridable with `VIBEVIEW_FRAGMENTS_DIR` for tests.

## Review Focus
- Saving a selection whose atoms are not bonded to each other (two pieces) still saves (anchor from the first cut / guess). Test: `build.userfrag.disconnectedSelection`.
- A structure with no hydrogens and no cut bond can't get an attachment: save refuses with a message, nothing written. Test: `build.userfrag.noAttachmentRefused`.
- Corrupt or foreign JSON in the folder is skipped, not a crash (app: store load; tested via `UserFragments.decode`). Test: `build.userfrag.decodeRejectsGarbage`.
- Thumbnails refresh after Set Attachment Point (cache keyed by id must be invalidated) — capture.
- Deleting the fragment currently selected as the Sketch payload falls back to carbon — code review.

---

### Task 1: `UserFragments` (MolBuild)
**Files:** Create `Sources/MolBuild/UserFragments.swift`, `Sources/MolChecks/BuildChecks+UserFragments.swift`; register in `Harness.swift`.
**Produces:** `public enum UserFragments { static func make(id:name:from m: Molecule, selection: Set<Int>) throws -> Fragment; static func withAnchor(_ f: Fragment, _ anchor: Int) -> Fragment?; static func anchorCandidates(_ f: Fragment) -> [Int]; static func encode(_ f: Fragment) throws -> Data; static func decode(_ d: Data) throws -> Fragment }`; errors as `UserFragments.Failure: LocalizedError` ("No atom can take a bond: add a hydrogen where it should attach").
- Checks: `oneHydrogenMarksAttachment` (water-ethanol: select an O–H hydrogen → anchor O, leaving that H, all atoms kept), `cutBondBecomesAttachment` (ethanol, select O + its H → 2 heavy+H... anchor O, leaving H along the O–C direction at ~0.96–1.1 Å, other cut capped), `guessWhenNothingSelected`, `disconnectedSelection`, `noAttachmentRefused` (CO2 whole, nothing selected → throws), `withAnchorMovesStub` (anchor changes, leaving is a hydrogen on it), `roundTripJSON`, `decodeRejectsGarbage`.
- Commit "UserFragments: fragments from a structure or selection with a chosen attachment, JSON".

### Task 2: Store, sidebar, menus
**Files:** Create `Sources/VibeViewApp/Palette/MyFragments.swift` (store + sheets); modify `LibrarySidebar.swift` (section + [+] menu + context menus), `ViewportKeys.swift` (right-click "Save as Fragment…"), `FragmentThumbnails.swift` (`invalidate(id:)`), `README.md`.
- Store loads all JSON at launch, registers them, publishes `[Fragment]` + pinned built-in ids; save/rename/delete/pin/unpin/setAnchor write files.
- Sheets: name prompt (Save as / Rename), SMILES prompt (SMILES3D.build then guess), attachment picker (heavy atoms with H, thumbnail preview).
- Verify with captures (seed a temp `VIBEVIEW_FRAGMENTS_DIR`). Full suite green. Commit "My Fragments: save, pin and SMILES fragments in the library sidebar, with a chosen attachment point".
