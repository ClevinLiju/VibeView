import Foundation
import simd
import MolCore

/// A 2D structure being drawn in the editor: heavy atoms with 2D positions (in bond lengths), bonds and charges.
/// Hydrogens are implicit (normal valences), as in ChemDraw. The editing logic is the platform-neutral
/// `Sketch2D` (MolCore/Sketch2D.swift, shared with the Linux editor); this class publishes it to SwiftUI.
@MainActor
final class SketchModel: ObservableObject {
    typealias Tool = Sketch2D.Tool
    typealias Hit = Sketch2D.Hit

    @Published private var state = Sketch2D()

    var molecule: Molecule { state.molecule }
    var points: [Vec2] { state.points }
    var charges: [Int] { state.charges }
    var tool: Tool {
        get { state.tool }
        set { state.tool = newValue }
    }
    /// Element for new atoms with the draw/bond/chain tools (C unless an element was picked).
    var drawElement: Int {
        get { state.drawElement }
        set { state.drawElement = newValue }
    }
    var hover: Hit {
        get { state.hover }
        set { state.hover = newValue }
    }
    /// Atoms of the zig-zag chain being dragged (preview).
    var chainPreview: [Vec2] { state.chainPreview }

    var isEmpty: Bool { state.isEmpty }
    var canUndo: Bool { state.canUndo }
    var canRedo: Bool { state.canRedo }

    var depiction: Depiction { state.depiction }

    /// SMILES of the sketch (implicit hydrogens), or nil when empty.
    var smiles: String? { state.smiles }

    func undo() { state.undo() }
    func redo() { state.redo() }
    func clear() { state.clear() }
    /// Start from an existing depiction (e.g. the 3D structure's drawing).
    func load(_ d: Depiction) { state.load(d) }

    /// Atom within `radius` (bond lengths) of `p`.
    func atom(near p: Vec2, radius: Double = 0.28) -> Int? { state.atom(near: p, radius: radius) }
    /// Bond whose segment passes within `radius` of `p`.
    func bond(near p: Vec2, radius: Double = 0.18) -> Int? { state.bond(near: p, radius: radius) }
    func hitTest(_ p: Vec2) -> Hit { state.hitTest(p) }
    /// Where a new bond from atom `i` should point (120° zig-zag, away from crowding).
    func growDirection(from i: Int) -> Vec2 { state.growDirection(from: i) }

    func click(at p: Vec2) { state.click(at: p) }
    /// Drag from `a` to `b`: a bond to an existing atom, or to a new atom (snapped to one bond length).
    func drag(from a: Vec2, to b: Vec2) { state.drag(from: a, to: b) }
    /// Zig-zag chain preview while dragging with the chain tool.
    func previewChain(from a: Vec2, to b: Vec2) { state.previewChain(from: a, to: b) }
    /// Re-lay out the sketch with the depiction engine (tidy angles and spacing).
    func clean() { state.clean() }
}
