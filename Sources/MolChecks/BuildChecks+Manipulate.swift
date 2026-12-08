import Foundation
import simd
import MolCore
import MolBuild

// Shift tool card ▸ exact translate / rotate, Align to principal axes, Pick ▸ grow by one bond (MolBuild `Manipulate`).

fileprivate func mWater() -> Molecule {
    var m = Molecule(atoms: [
        Atom(id: 0, atomicNumber: 8, position: Vec3(0, 0, 0.1173)),
        Atom(id: 1, atomicNumber: 1, position: Vec3(0, 0.7572, -0.4692)),
        Atom(id: 2, atomicNumber: 1, position: Vec3(0, -0.7572, -0.4692)),
    ], title: "water")
    m.perceiveBonds()
    return m
}

fileprivate func mEthanol() -> Molecule {
    // C0 C1 O2, H3 on O, H4-6 on C0, H7-8 on C1
    let p: [(Int, Vec3)] = [(6, Vec3(0, 0, 0)), (6, Vec3(1.52, 0, 0)), (8, Vec3(2.0, 1.35, 0)), (1, Vec3(2.95, 1.35, 0)),
                            (1, Vec3(-0.38, 1.02, 0)), (1, Vec3(-0.38, -0.5, 0.88)), (1, Vec3(-0.38, -0.5, -0.88)),
                            (1, Vec3(1.9, -0.5, 0.88)), (1, Vec3(1.9, -0.5, -0.88))]
    var m = Molecule(atoms: p.enumerated().map { Atom(id: $0.offset, atomicNumber: $0.element.0, position: $0.element.1) }, title: "ethanol")
    for (a, b) in [(0, 1), (1, 2), (2, 3), (0, 4), (0, 5), (0, 6), (1, 7), (1, 8)] { m.addBond(a, b, order: .single) }
    return m
}

fileprivate func near(_ a: Vec3, _ b: Vec3, _ tol: Double = 1e-9) -> Bool { simd_distance(a, b) < tol }

fileprivate func rot(_ axis: Vec3, _ deg: Double) -> simd_double3x3 { simd_double3x3(simd_quatd(angle: deg * .pi / 180, axis: axis)) }

extension Checks {
    static let buildManipulate: [Check] = [
        Check("build.manipulate.translateOnlySelected") {
            let w = mWater(); var m = w
            Manipulate.apply(&m, atoms: [0], translate: Vec3(1, 2, 3), rotateDegrees: .zero, about: .zero)
            try expect(near(m.atoms[0].position, w.atoms[0].position + Vec3(1, 2, 3)), "moved")
            try expect(m.atoms[1].position == w.atoms[1].position && m.atoms[2].position == w.atoms[2].position, "others kept")
        },
        Check("build.manipulate.rotateAboutCentre") {
            var m = Molecule(atoms: [Atom(id: 0, atomicNumber: 6, position: Vec3(1, 0, 0))], title: "")
            var a = m
            Manipulate.apply(&a, atoms: nil, translate: .zero, rotateDegrees: Vec3(0, 0, 90), about: .zero)
            try expect(near(a.atoms[0].position, Vec3(0, 1, 0)), "\(a.atoms[0].position)")
            Manipulate.apply(&m, atoms: nil, translate: .zero, rotateDegrees: Vec3(0, 0, 90), about: Vec3(1, 0, 0))
            try expect(near(m.atoms[0].position, Vec3(1, 0, 0)), "about its own position: unchanged")
        },
        Check("build.manipulate.rotationOrderXYZ") {
            let p = Vec3(0.3, 1, -0.4)
            var m = Molecule(atoms: [Atom(id: 0, atomicNumber: 6, position: p)], title: "")
            Manipulate.apply(&m, atoms: nil, translate: Vec3(0.5, 0, 0), rotateDegrees: Vec3(90, 30, -45), about: .zero)
            let want = rot(Vec3(0, 0, 1), -45) * rot(Vec3(0, 1, 0), 30) * rot(Vec3(1, 0, 0), 90) * p + Vec3(0.5, 0, 0)
            try expect(near(m.atoms[0].position, want), "\(m.atoms[0].position) vs \(want)")
        },
        Check("build.manipulate.emptySelectionMovesAll") {
            let w = mWater(); var m = w
            Manipulate.apply(&m, atoms: [], translate: Vec3(0, 0, 1), rotateDegrees: .zero, about: .zero)
            for (a, b) in zip(m.atoms, w.atoms) { try expect(near(a.position, b.position + Vec3(0, 0, 1)), "all moved") }
        },
        Check("build.manipulate.ignoresOutOfRangeAtoms") {
            let w = mWater(); var m = w
            Manipulate.apply(&m, atoms: [0, 99, -1], translate: Vec3(1, 0, 0), rotateDegrees: .zero, about: .zero)
            try expect(near(m.atoms[0].position, w.atoms[0].position + Vec3(1, 0, 0)) && m.atoms[1].position == w.atoms[1].position)
        },
        Check("build.manipulate.principalAxesAligned") {
            var m = mEthanol()
            Manipulate.apply(&m, atoms: nil, translate: Vec3(3, -2, 5), rotateDegrees: Vec3(23, -71, 140), about: Vec3(1, 1, 1))
            Manipulate.alignToPrincipalAxes(&m)
            let masses = m.atoms.map { Elements.element($0.atomicNumber).mass }
            let c = Geometry.centerOfMass(m.positions, masses: masses)
            try expect(simd_length(c) < 1e-9, "centre of mass \(c)")
            let t = Geometry.inertiaTensor(m.positions, masses: masses, about: .zero)
            try expect(abs(t[0][1]) < 1e-6 && abs(t[0][2]) < 1e-6 && abs(t[1][2]) < 1e-6, "diagonal \(t)")
            try expect(t[0][0] <= t[1][1] + 1e-9 && t[1][1] <= t[2][2] + 1e-9, "ascending moments")
        },
        Check("build.manipulate.principalAxesDegenerate") {
            var one = Molecule(atoms: [Atom(id: 0, atomicNumber: 6, position: Vec3(2, 3, 4))], title: "")
            Manipulate.alignToPrincipalAxes(&one)
            try expect(near(one.atoms[0].position, .zero), "single atom centred")
            var co2 = Molecule(atoms: [Atom(id: 0, atomicNumber: 6, position: Vec3(1, 1, 1)),
                                       Atom(id: 1, atomicNumber: 8, position: Vec3(1, 1, 2.16)),
                                       Atom(id: 2, atomicNumber: 8, position: Vec3(1, 1, -0.16))], title: "")
            Manipulate.alignToPrincipalAxes(&co2)
            try expect(co2.atoms.allSatisfy { $0.position.x.isFinite && $0.position.y.isFinite && $0.position.z.isFinite }, "no NaN")
            try expect(abs(simd_distance(co2.atoms[1].position, co2.atoms[2].position) - 2.32) < 1e-9, "shape kept")
        },
        Check("build.manipulate.growByOneBond") {
            let m = mEthanol()
            try expect(Manipulate.grow([2], in: m) == [1, 2, 3], "\(Manipulate.grow([2], in: m).sorted())")
        },
    ]
}
