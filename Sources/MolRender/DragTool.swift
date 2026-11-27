// Platform-neutral pointer-tool enum (shared by the SceneKit and OpenGL renderers).

/// Pointer tool for left-drags in the 3D view (round 3).
/// - rotate: drag orbits (default; shift-drag = box select, shift-option-drag = lasso).
/// - boxSelect / lasso: drag selects; none = replace, shift = add, command or option = subtract.
/// - moveSelection: drag translates the selected atoms in the view plane, option-drag rotates them about
///   their centroid; with an empty selection the drag orbits.
public enum DragTool: String, Sendable, CaseIterable { case rotate, boxSelect, lasso, moveSelection }
