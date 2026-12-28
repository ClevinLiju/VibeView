import Foundation
import simd
import MolCore
import MolBuild

// Right-click Modify Bond / Angle / Dihedral (MolBuild/GeometryModify.swift).

/// Butane-like C0–C1–C2–C3 chain with two H on C0 and one on C3 (C0's side is the larger one).
fileprivate func modChain() -> Molecule {
    let p: [(Int, Vec3)] = [(6, Vec3(0, 0, 0)), (6, Vec3(1.25, 0.88, 0)), (6, Vec3(2.5, 0, 0.1)), (6, Vec3(3.75, 0.88, 0.4)),
                            (1, Vec3(-0.9, 0.6, 0)), (1, Vec3(0, -0.7, 0.8)), (1, Vec3(4.6, 0.3, 0.6))]
    var m = Molecule(atoms: p.enumerated().map { Atom(id: $0.offset, atomicNumber: $0.element.0, position: $0.element.1) }, title: "chain")
    for (a, b) in [(0, 1), (1, 2), (2, 3), (0, 4), (0, 5), (3, 6)] { m.addBond(a, b, order: .single) }
    return m
}

extension Checks {
    static let buildModify: [Check] = [
        Check("build.modify.reachesTargetEveryMode") {
            let cases: [([Int], Double)] = [([1, 2], 1.80), ([0, 1, 2], 125), ([0, 1, 2, 3], 63)]
            for (atoms, target) in cases {
                for mode in GeometryModify.Moving.allCases {
                    var m = modChain()
                    GeometryModify.set(&m, atoms, to: target, moving: mode)
                    try expectClose(GeometryModify.value(m, atoms), target, tol: 1e-6)
                }
            }
        },
        Check("build.modify.movingSideChoice") {
            let m0 = modChain()
            var last = m0; GeometryModify.set(&last, [0, 1, 2, 3], to: 120, moving: .last)
            try expect(last.atoms[0].position == m0.atoms[0].position && last.atoms[3].position != m0.atoms[3].position)
            var first = m0; GeometryModify.set(&first, [0, 1, 2, 3], to: 120, moving: .first)
            try expect(first.atoms[3].position == m0.atoms[3].position && first.atoms[0].position != m0.atoms[0].position)
            var both = m0; GeometryModify.set(&both, [0, 1, 2, 3], to: 120, moving: .both)
            try expect(both.atoms[3].position != m0.atoms[3].position && both.atoms[0].position != m0.atoms[0].position)
            // Smaller side: C3 + one H is smaller than C0 + two H, so C0 stays put.
            var small = m0; GeometryModify.set(&small, [0, 1, 2, 3], to: 120, moving: .smaller)
            try expect(small.atoms[0].position == m0.atoms[0].position)
            // Bond lengths survive a dihedral change.
            for (a, b) in [(0, 1), (1, 2), (2, 3), (0, 4), (3, 6)] {
                try expectClose(GeometryEdit.distance(both, a, b), GeometryEdit.distance(m0, a, b), tol: 1e-9)
            }
        },
        Check("build.modify.chainOrdersSelection") {
            let m = modChain()
            let c4 = try unwrapChain(GeometryModify.chain([3, 1, 2, 0], in: m))
            try expect(c4 == [0, 1, 2, 3] || c4 == [3, 2, 1, 0], "\(c4)")
            let c3 = try unwrapChain(GeometryModify.chain([4, 1, 0], in: m))
            try expect(c3[1] == 0, "vertex must be the shared atom: \(c3)")
            try expect(GeometryModify.chain([0, 3], in: m) == [0, 3])            // unbonded pair: still a distance
            try expect(GeometryModify.chain([4, 6, 2], in: m) == nil)            // not a chain
            try expect(GeometryModify.chain([0], in: m) == nil)
        },
        Check("build.modify.sliderRangeAndLimits") {
            try expect(GeometryModify.sliderRange(count: 2, start: 1.5) == 0.5...5)
            try expect(GeometryModify.sliderRange(count: 2, start: 8) == 0.5...16, "far-apart atoms get a longer slider")
            try expect(GeometryModify.sliderRange(count: 3, start: 109) == 1...179)
            try expect(GeometryModify.sliderRange(count: 4, start: 60) == -180...180)
            for (n, v) in [(2, 0.3), (2, .nan), (3, 0), (3, 180), (4, .infinity)] as [(Int, Double)] {
                try expect(GeometryModify.problem(count: n, value: v) != nil, "\(n) \(v)")
            }
            for (n, v) in [(2, 1.5), (3, 120), (4, -180), (4, 270)] as [(Int, Double)] {
                try expect(GeometryModify.problem(count: n, value: v) == nil, "\(n) \(v)")
            }
        },
        Check("build.modify.rejectsBadInput") {
            var m = modChain()
            let before = m
            GeometryModify.set(&m, [0, 0], to: 2, moving: .last)
            GeometryModify.set(&m, [0, 99], to: 2, moving: .last)
            try expect(m == before)
        },
    ]
}

fileprivate func unwrapChain(_ c: [Int]?) throws -> [Int] {
    guard let c else { throw CheckFailure(description: "no chain") }
    return c
}

extension Checks {
    static let buildModifyMoving: [Check] = [
        Check("build.modify.movingAtomsMatchesSet") {
            // Whatever `movingAtoms` reports is exactly what `set` moves.
            let m0 = modChainPublic()
            for atoms in [[1, 2], [0, 1, 2], [0, 1, 2, 3]] {
                for mode in GeometryModify.Moving.allCases {
                    var m = m0
                    GeometryModify.set(&m, atoms, to: atoms.count == 2 ? 1.9 : 100, moving: mode)
                    let moved = Set(m.atoms.indices.filter { simd_distance(m.atoms[$0].position, m0.atoms[$0].position) > 1e-9 })
                    let predicted = GeometryModify.movingAtoms(m0, atoms, moving: mode)
                    try expect(moved.isSubset(of: predicted), "\(atoms) \(mode): moved \(moved.sorted()) predicted \(predicted.sorted())")
                }
            }
        },
    ]
}

fileprivate func modChainPublic() -> Molecule { modChain() }

extension Checks {
    static let buildAtomColors: [Check] = [
        Check("build.atomColor.followsEditsAndCodable") {
            // A custom colour lives on the atom: it survives deleting other atoms (renumbering) and a JSON
            // round trip; data saved before the field existed still decodes (nil = element colour).
            var m = modChain()
            m.atoms[3].customColor = SIMD3(0.1, 0.8, 0.3)
            Editing.deleteAtoms(&m, [0, 4])
            try expect(m.atoms[2].customColor == SIMD3(0.1, 0.8, 0.3) && m.atoms[2].atomicNumber == 6, "colour moved with the atom")   // old atom 3 is now 2
            try expect(m.atoms.filter { $0.customColor != nil }.count == 1)
            let back = try JSONDecoder().decode(Molecule.self, from: JSONEncoder().encode(m))
            try expect(back == m)
            let old = #"{"id":0,"atomicNumber":8,"position":[0,0,0],"charge":0}"#
            let a = try JSONDecoder().decode(Atom.self, from: Data(old.utf8))
            try expect(a.customColor == nil && a.atomicNumber == 8)
        },
    ]
}
