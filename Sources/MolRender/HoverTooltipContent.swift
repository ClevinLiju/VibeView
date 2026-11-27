import Foundation
import simd
import MolCore

// Platform-neutral tooltip content (shared by the SceneKit and OpenGL renderers).

/// Compact, display-ready tooltip content for a hover target (pure value; build with `make`).
///
/// Atom: title "C3", subtitle "Carbon", rows: charge (when nonzero), bonded neighbors, any measurement
/// values the atom takes part in. Bond: title "C1–O2", subtitle "Double bond", rows: length, plus
/// measurements through both atoms.
public struct HoverTooltip: Sendable, Equatable {
    public struct Row: Sendable, Equatable { public var label: String; public var value: String }
    public var title: String
    public var subtitle: String
    public var rows: [Row]
    /// Element color of the hovered atom (bond: first atom), for the accent dot.
    public var accent: RGBA
    public var isEmpty: Bool { title.isEmpty }
    public static let empty = HoverTooltip(title: "", subtitle: "", rows: [], accent: .clear)

    /// One-line plain-text form ("C3 · Carbon · q −0.412").
    public var plainText: String { ([title, subtitle] + rows.map { "\($0.label) \($0.value)" }).filter { !$0.isEmpty }.joined(separator: " · ") }

    static func fmtCharge(_ q: Double) -> String { String(format: "%+.3f e", q).replacingOccurrences(of: "-", with: "−") }

    public static func make(_ info: HoverInfo, molecule m: Molecule, measurements: [Measurement] = []) -> HoverTooltip {
        func name(_ i: Int) -> String { "\(ElementPalette.symbol(m.atoms[i].atomicNumber))\(i + 1)" }
        func involved(_ atoms: Set<Int>) -> [Row] {
            measurements.compactMap { ms -> Row? in
                let a = ms.atoms
                guard a.allSatisfy({ $0 >= 0 && $0 < m.atoms.count }), !atoms.isDisjoint(with: a) else { return nil }
                let label = a.map(name).joined(separator: "–")
                switch ms {
                case let .distance(i, j): return Row(label: label, value: String(format: "%.3f Å", m.distance(i, j)))
                case let .angle(i, j, k): return Row(label: label, value: String(format: "%.1f°", m.angle(i, j, k)))
                case let .dihedral(i, j, k, l): return Row(label: label, value: String(format: "%.1f°", m.dihedral(i, j, k, l)))
                }
            }
        }
        if let a = info.atom {
            var rows: [Row] = []
            if a.charge != 0 { rows.append(Row(label: "Charge", value: fmtCharge(a.charge))) }
            if let l = a.label, !l.isEmpty { rows.append(Row(label: "Label", value: l)) }
            if !a.neighbors.isEmpty {
                let nb = a.neighbors.prefix(4).map(name).joined(separator: ", ") + (a.neighbors.count > 4 ? " …" : "")
                rows.append(Row(label: "Bonded", value: nb))
            }
            rows += involved([a.index])
            return HoverTooltip(title: name(a.index), subtitle: a.elementName, rows: rows, accent: ElementPalette.color(a.atomicNumber))
        }
        if let b = info.bond {
            let order: String
            switch b.order { case .single: order = "Single"; case .double: order = "Double"; case .triple: order = "Triple"; case .aromatic: order = "Aromatic" }
            var rows = [Row(label: "Length", value: String(format: "%.3f Å", b.length))]
            rows += involved([b.atoms.0, b.atoms.1]).filter { !($0.label == "\(name(b.atoms.0))–\(name(b.atoms.1))" || $0.label == "\(name(b.atoms.1))–\(name(b.atoms.0))") }
            return HoverTooltip(title: "\(name(b.atoms.0))–\(name(b.atoms.1))", subtitle: "\(order) bond", rows: rows,
                                accent: ElementPalette.color(m.atoms[b.atoms.0].atomicNumber))
        }
        return .empty
    }
}
