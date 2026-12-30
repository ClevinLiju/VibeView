// Ported from macOS 53e0e84 + 2296c41 (Manipulate: exact translate/rotate, principal axes, grow by one bond; cell carried).
import Foundation
import MolSIMD
import MolCore

/// Exact moves for the Shift tool card (translate / rotate by typed amounts), Align to principal axes, and the Pick
/// card's grow-by-one-bond.
public enum Manipulate {
    /// Rotate `atoms` (nil or empty = all; out-of-range indices ignored) about the fixed X axis by `rotateDegrees.x`,
    /// then Y, then Z, each through `centre`, then translate.
    public static func apply(_ m: inout Molecule, atoms: Set<Int>?, translate: Vec3, rotateDegrees: Vec3, about centre: Vec3) {
        let all = Set(m.atoms.indices)
        let set = (atoms?.isEmpty ?? true) ? all : atoms!.intersection(all)
        let r = simd_quatd(angle: rotateDegrees.z * .pi / 180, axis: Vec3(0, 0, 1))
            * simd_quatd(angle: rotateDegrees.y * .pi / 180, axis: Vec3(0, 1, 0))
            * simd_quatd(angle: rotateDegrees.x * .pi / 180, axis: Vec3(1, 0, 0))
        let turn = simd_double3x3(r)
        func move(_ a: inout Atom) { a.position = r.act(a.position - centre) + centre + translate; a.turnDisplacement(turn) }
        for i in set { move(&m.atoms[i]) }
        if set.count == m.atoms.count { m.moveHiddenAtoms(move) }
        // Moving the whole structure carries a periodic cell with it (fractional coordinates unchanged).
        if set.count == m.atoms.count, var c = m.cell {
            c.origin = r.act(c.origin - centre) + centre + translate
            c.a = r.act(c.a); c.b = r.act(c.b); c.c = r.act(c.c)
            m.cell = c
        }
    }

    /// Centre of mass to the origin, principal axes (smallest moment first) along x, y, z in a right-handed frame.
    public static func alignToPrincipalAxes(_ m: inout Molecule) {
        guard !m.atoms.isEmpty else { return }
        var masses = m.atoms.map { $0.atomicNumber == 0 ? 0 : Elements.element($0.atomicNumber).mass }
        if masses.reduce(0, +) <= 0 { masses = Array(repeating: 1, count: m.atoms.count) }
        let c = Geometry.centerOfMass(m.positions, masses: masses)
        for i in m.atoms.indices { m.atoms[i].position -= c }
        m.moveHiddenAtoms { $0.position -= c }
        m.cell?.origin -= c
        guard m.atoms.count > 1 else { return }
        let e = VecMath.symmetricEigen(Geometry.inertiaTensor(m.positions, masses: masses, about: .zero))
        let vals = [e.values.x, e.values.y, e.values.z]
        let cols = [e.vectors.columns.0, e.vectors.columns.1, e.vectors.columns.2]
        let order = [0, 1, 2].sorted { vals[$0] < vals[$1] }
        var a = order.map { simd_normalize(cols[$0]) }
        guard a.allSatisfy({ $0.x.isFinite && $0.y.isFinite && $0.z.isFinite }) else { return }
        if simd_dot(simd_cross(a[0], a[1]), a[2]) < 0 { a[2] = -a[2] }
        func turn(_ p: Vec3) -> Vec3 { Vec3(simd_dot(a[0], p), simd_dot(a[1], p), simd_dot(a[2], p)) }
        let axes = simd_double3x3(rows: a)
        func move(_ x: inout Atom) { x.position = turn(x.position); x.turnDisplacement(axes) }
        for i in m.atoms.indices { move(&m.atoms[i]) }
        m.moveHiddenAtoms(move)
        if var cell = m.cell {
            cell.origin = turn(cell.origin); cell.a = turn(cell.a); cell.b = turn(cell.b); cell.c = turn(cell.c)
            m.cell = cell
        }
    }

    /// The Shift card's three typed fields as a vector: empty = 0, anything unparsable → nil.
    public static func vector(from fields: [String]) -> Vec3? {
        var v = [0.0, 0.0, 0.0]
        for (k, f) in fields.prefix(3).enumerated() {
            let t = f.trimmingCharacters(in: .whitespaces)
            if t.isEmpty { continue }
            guard let x = Double(t), x.isFinite else { return nil }
            v[k] = x
        }
        return Vec3(v[0], v[1], v[2])
    }

    /// The selection plus every atom bonded to it.
    public static func grow(_ sel: Set<Int>, in m: Molecule) -> Set<Int> {
        var out = sel
        for b in m.bonds where sel.contains(b.a) || sel.contains(b.b) { out.insert(b.a); out.insert(b.b) }
        return out
    }
}
