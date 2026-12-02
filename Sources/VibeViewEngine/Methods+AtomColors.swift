import Foundation
import MolCore

// Per-atom display colours (macOS AtomColors / Atom.customColor): the `setAtomColor` edit op and the JSON shape
// of a colour. The colour lives on the atom, so it follows deletions, undo and sessions.

enum AtomColorOps {
    /// A colour from JSON: "#RRGGBB", [r, g, b] (0...1) or null (nil = element colour).
    static func color(_ j: JSON?) throws -> SIMD3<Double>? {
        guard let j, !j.isNull else { return nil }
        if var s = j.stringValue?.trimmingCharacters(in: .whitespaces) {
            if s.hasPrefix("#") { s.removeFirst() }
            guard s.count == 6, let v = UInt32(s, radix: 16) else { throw RPCError.badRequest("colour must be #RRGGBB") }
            return SIMD3(Double((v >> 16) & 0xFF) / 255, Double((v >> 8) & 0xFF) / 255, Double(v & 0xFF) / 255)
        }
        guard let a = j.arrayValue, a.count >= 3, let r = a[0].doubleValue, let g = a[1].doubleValue, let b = a[2].doubleValue else {
            throw RPCError.badRequest("colour must be \"#RRGGBB\", [r, g, b] or null")
        }
        func c(_ x: Double) -> Double { min(1, max(0, x)) }
        return SIMD3(c(r), c(g), c(b))
    }
}

extension EditOps {
    /// `setAtomColor {atoms: [Int]? , element: Int?, color: "#RRGGBB"|[r,g,b]|null}`: colours the listed atoms, or
    /// every atom of `element`, or (neither given) resets every atom. Returns nil for other op types.
    static func applyColorOp(_ type: String, _ op: Params, to m0: Molecule) throws -> (String, Molecule)? {
        guard type == "setAtomColor" else { return nil }
        var m = m0
        let color = try AtomColorOps.color(op["color"])
        var targets: [Int]
        if let z = op.optInt("element") {
            targets = m.atoms.indices.filter { m.atoms[$0].atomicNumber == z }
        } else if let a = try op.optInts("atoms") {
            targets = a
            try checkAtoms(targets, in: m)
        } else {
            guard color == nil else { throw RPCError.badRequest("setAtomColor needs 'atoms' or 'element'") }
            targets = Array(m.atoms.indices)
        }
        for i in targets { m.atoms[i].customColor = color }
        return (color == nil ? "Reset Colour" : "Set Colour", m)
    }
}
