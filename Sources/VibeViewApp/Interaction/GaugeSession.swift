import SwiftUI
import AppKit
import MolCore
import MolBuild
import MolRender

/// Which atoms move when a distance, angle or dihedral is changed.
typealias GaugeMove = GeometryModify.Moving
extension GeometryModify.Moving: Identifiable {
    public var id: String { rawValue }
    /// Menu text naming the actual end atoms, e.g. "H6 and its attached atoms".
    func title(first: String, last: String) -> String {
        switch self {
        case .smaller: "Auto: smaller end"
        case .last: "\(last) and its attached atoms"
        case .first: "\(first) and its attached atoms"
        case .both: "Both ends, half each"
        }
    }
}

/// The measurement open for editing in the Gauge card. Both routes lead here: picking atoms with the Gauge tool and
/// right-click ▸ Modify Bond / Angle / Dihedral. Only one row is open at a time, and only while Gauge is the tool.
struct GaugeSession {
    /// The atoms of the monitor being edited, in its order.
    var atoms: [Int]
    var move: GaugeMove = .smaller
    /// Slider limits, set when the row opens so they stay put while dragging.
    var range: ClosedRange<Double>
    /// Selection to bring back when the row closes.
    var previousSelection: Set<Int>
    /// While the slider is dragged: the structure it started from and the slider's value. The structure is
    /// recomputed from `base` on every move and becomes one undo step at the end.
    var drag: (base: Molecule, value: Double)?
}

extension EditorModel {
    /// Right-click ▸ Modify …: switch to Gauge with `atoms` chosen; any shortfall is picked in the view.
    func beginGauge(_ kind: MeasureMode, atoms: [Int]) {
        guard frameIndex == nil else { statusMessage = "Leave frame browsing to modify the structure"; NSSound.beep(); return }
        let picked = Array(atoms.prefix(kind.atomCount))
        closeGauge()
        tool = .measure
        measureMode = kind
        if picked.count == kind.atomCount { openGauge(picked) } else { measurePicks = picked }
    }

    /// Keep a measurement of 2–4 atoms on screen. Returns the atoms in the monitor's order: one that already
    /// measures them (in either direction) is reused.
    @discardableResult func addMonitor(for picked: [Int]) -> [Int] {
        if let m = monitors.first(where: { $0.atoms == picked || $0.atoms == picked.reversed() }) { return m.atoms }
        switch picked.count {
        case 2: monitors.append(.distance(picked[0], picked[1]))
        case 3: monitors.append(.angle(picked[0], picked[1], picked[2]))
        case 4: monitors.append(.dihedral(picked[0], picked[1], picked[2], picked[3]))
        default: break
        }
        return picked
    }

    /// Open the row measuring `atoms`, adding the monitor if there is none (in either direction).
    func openGauge(_ picked: [Int]) {
        guard (2...4).contains(picked.count), picked.allSatisfy({ molecule.atoms.indices.contains($0) }) else { return }
        closeGauge()
        let atoms = addMonitor(for: picked)
        tool = .measure
        if let k = MeasureMode.allCases.first(where: { $0.atomCount == atoms.count }) { measureMode = k }
        gauge = GaugeSession(atoms: atoms,
                             range: GeometryModify.sliderRange(count: atoms.count, start: GeometryModify.value(molecule, atoms)),
                             previousSelection: selection)
        // The highlight is not the selection, so Delete can't remove the atoms that are about to move.
        selection = []
        selectedBond = nil
        refreshGauge()
    }

    /// Close the open row (its measurement stays) and drop the picked atoms.
    func closeGauge(keepPicks: Bool = false) {
        commitGaugeDrag()
        if let g = gauge {
            gauge = nil
            gaugeHighlight = []
            if selection.isEmpty { selection = g.previousSelection.filter { $0 < molecule.atoms.count } }
        }
        if !keepPicks { measurePicks = [] }
    }

    func setGaugeMove(_ m: GaugeMove) {
        commitGaugeDrag()
        gauge?.move = m
        refreshGauge()
    }

    /// Number the open row's atoms and work out which atoms its edits move (after opening it and after every edit).
    func refreshGauge() {
        guard let g = gauge else { return }
        let moving = GeometryModify.movingAtoms(molecule, g.atoms, moving: g.move)
        if gaugeHighlight != moving { gaugeHighlight = moving }
        if measurePicks.isEmpty { measurePicks = g.atoms }
        // A distance typed past the end of the slider makes it longer.
        let v = GeometryModify.value(molecule, g.atoms)
        if g.atoms.count == 2, v > g.range.upperBound { gauge?.range = GeometryModify.sliderRange(count: 2, start: v) }
    }

    /// The slider moved: show the new geometry at once (not an undo step yet).
    func dragGauge(to v: Double) {
        guard var g = gauge, frameIndex == nil, mdFrame == nil else { return }
        let base = g.drag?.base ?? molecule
        g.drag = (base, v)
        gauge = g
        var m = base
        GeometryModify.set(&m, g.atoms, to: v, moving: g.move)
        molecule = m
    }

    /// The slider was released: the whole drag becomes one undo step.
    func commitGaugeDrag(coalesce: Bool = false) {
        guard let g = gauge, let drag = g.drag else { return }
        gauge?.drag = nil
        let edited = molecule
        molecule = drag.base
        apply(Self.gaugeActionName(g.atoms.count), coalesce: coalesce) { $0 = edited }
    }

    /// A value typed into a row. The open row moves the end chosen there; others move the smaller side.
    func setMonitor(_ mon: Monitor, to v: Double) {
        let atoms = mon.atoms
        guard atoms.allSatisfy({ molecule.atoms.indices.contains($0) }) else { return }
        if let p = GeometryModify.problem(count: atoms.count, value: v) { statusMessage = p; return }
        let move = gauge?.atoms == atoms ? gauge!.move : .smaller
        apply(Self.gaugeActionName(atoms.count)) { GeometryModify.set(&$0, atoms, to: v, moving: move) }
    }

    private static func gaugeActionName(_ n: Int) -> String { n == 2 ? "Set Distance" : n == 3 ? "Set Angle" : "Set Dihedral" }

    /// A removed measurement closes its row and leaves no markers behind.
    func monitorsChanged(from old: [Monitor]) {
        func removed(_ a: [Int]) -> Bool { old.contains { $0.atoms == a } && !monitors.contains { $0.atoms == a } }
        if let g = gauge, removed(g.atoms) { closeGauge() } else if removed(measurePicks) { measurePicks = [] }
    }
}
