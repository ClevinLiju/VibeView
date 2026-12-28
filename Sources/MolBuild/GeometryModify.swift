import Foundation
import MolCore

/// GaussView-style "Modify Bond / Angle / Dihedral": set an internal coordinate and choose which atoms move.
public enum GeometryModify {
    public enum Moving: String, CaseIterable, Sendable {
        case smaller   // whichever end's side has fewer atoms
        case last      // the last atom's side (atom 2, 3 or 4)
        case first     // atom 1's side
        case both      // each side takes half the change
    }

    /// Distance (2 atoms, Å), angle (3, °) or dihedral (4, °).
    public static func value(_ m: Molecule, _ a: [Int]) -> Double {
        switch a.count {
        case 2: GeometryEdit.distance(m, a[0], a[1])
        case 3: GeometryEdit.angle(m, a[0], a[1], a[2])
        case 4: GeometryEdit.dihedral(m, a[0], a[1], a[2], a[3])
        default: .nan
        }
    }

    /// Slider limits for a value of `count` atoms; a distance leaves room to pull the ends apart from `start`.
    public static func sliderRange(count: Int, start: Double) -> ClosedRange<Double> {
        switch count {
        case 2: 0.5...max(5, start.isFinite ? start * 2 : 5)
        case 3: 1...179
        default: -180...180
        }
    }

    /// Why `v` can't be set for a value of `count` atoms, or nil when it can.
    public static func problem(count: Int, value v: Double) -> String? {
        if !v.isFinite { return "Not a number" }
        switch count {
        case 2: return v > 0.3 ? nil : "Distance must be above 0.3 Å"
        case 3: return v > 0 && v < 180 ? nil : "Angle must be between 0° and 180°"
        default: return nil
        }
    }

    public static func set(_ m: inout Molecule, _ a: [Int], to v: Double, moving: Moving) {
        guard (2...4).contains(a.count), a.allSatisfy({ m.atoms.indices.contains($0) }), Set(a).count == a.count else { return }
        let r = Array(a.reversed())   // reversed order measures the same value and moves atom 1's side
        func setRaw(_ m: inout Molecule, _ x: [Int], _ v: Double) {
            switch x.count {
            case 2: GeometryEdit.setDistance(&m, x[0], x[1], to: v)
            case 3: GeometryEdit.setAngle(&m, x[0], x[1], x[2], to: v)
            default: GeometryEdit.setDihedral(&m, x[0], x[1], x[2], x[3], to: v)
            }
        }
        switch moving {
        case .last: setRaw(&m, a, v)
        case .first: setRaw(&m, r, v)
        case .smaller:
            switch a.count {
            case 2: GeometryEdit.setDistanceMovingSmaller(&m, a[0], a[1], to: v)
            case 3: GeometryEdit.setAngleMovingSmaller(&m, a[0], a[1], a[2], to: v)
            default: GeometryEdit.setDihedralMovingSmaller(&m, a[0], a[1], a[2], a[3], to: v)
            }
        case .both:
            let cur = value(m, a)
            var delta = v - cur
            if a.count == 4 { delta = (delta + 540).truncatingRemainder(dividingBy: 360) - 180 }
            setRaw(&m, a, cur + delta / 2)
            setRaw(&m, r, v)
        }
    }

    /// The atoms that `set` moves for this choice (computed on the unmodified structure).
    public static func movingAtoms(_ m: Molecule, _ a: [Int], moving: Moving) -> Set<Int> {
        guard (2...4).contains(a.count), a.allSatisfy({ m.atoms.indices.contains($0) }), Set(a).count == a.count else { return [] }
        let n = a.count
        let lastSide = GeometryEdit.movingSide(m, fixed: a[n - 2], moving: a[n - 1])
        let firstSide = GeometryEdit.movingSide(m, fixed: a[1], moving: a[0])
        switch moving {
        case .last: return lastSide
        case .first: return firstSide
        case .both: return lastSide.union(firstSide)
        case .smaller:
            // Same rule as GeometryEdit.set*MovingSmaller: a lone ring atom can't move alone.
            func cost(_ side: Set<Int>, _ end: Int) -> Int { side.count == 1 && m.neighbors(of: end).count > 1 ? Int.max : side.count }
            return cost(firstSide, a[0]) < cost(lastSide, a[n - 1]) ? firstSide : lastSide
        }
    }

    /// Order 2–4 selected atoms into a bonded chain (a–b, a–b–c, a–b–c–d) when the bonds allow it.
    /// Two unbonded atoms still give a distance; larger unconnected selections give nil.
    public static func chain(_ selection: Set<Int>, in m: Molecule) -> [Int]? {
        let atoms = selection.sorted()
        guard (2...4).contains(atoms.count), atoms.allSatisfy({ m.atoms.indices.contains($0) }) else { return nil }
        func extend(_ path: [Int]) -> [Int]? {
            if path.count == atoms.count { return path }
            for n in atoms where !path.contains(n) && m.bond(between: path.last!, and: n) != nil {
                if let p = extend(path + [n]) { return p }
            }
            return nil
        }
        for s in atoms { if let p = extend([s]) { return p } }
        return atoms.count == 2 ? atoms : nil
    }
}
