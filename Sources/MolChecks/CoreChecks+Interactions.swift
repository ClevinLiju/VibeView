import Foundation
import MolSIMD
import MolCore
import MolBuild

// Non-covalent contacts must never become covalent bonds in the bond perception path (the Windows renderer
// draws hydrogen bonds as dashed lines, windows/renderer/src/interactions.js), while normal metal–ligand bonds
// stay bonds. Also the ring rule the gauge sliders mirror (gauge-slider.js ringLock).

private func iMol(_ a: [(Int, Vec3)]) -> Molecule {
    var m = Molecule()
    for (i, (z, p)) in a.enumerated() { m.atoms.append(Atom(id: i, atomicNumber: z, position: p)) }
    return m
}

/// Water dimer (Cs, MP2-like): O1–H3···O4 with H···O 1.95 Å.
private let waterDimer = iMol([
    (8, Vec3(-1.551007, -0.114520, 0)), (1, Vec3(-1.934259, 0.762503, 0)), (1, Vec3(-0.599677, 0.040712, 0)),
    (8, Vec3(1.350625, 0.111469, 0)), (1, Vec3(1.680398, -0.373741, -0.758561)), (1, Vec3(1.680398, -0.373741, 0.758561)),
])

/// Cyclic acetic acid dimer (Ci): O–H···O = 1.68 Å, O···O 2.68 Å.
private let aceticDimer: Molecule = {
    let half: [(Int, Vec3)] = [
        (6, Vec3(0, 2.00, 0)), (8, Vec3(1.12, 1.34, 0)), (8, Vec3(-1.12, 1.34, 0)), (1, Vec3(-1.12, 0.34, 0)),
        (6, Vec3(0, 3.50, 0)), (1, Vec3(0, 3.86, 1.03)), (1, Vec3(0.89, 3.86, -0.515)), (1, Vec3(-0.89, 3.86, -0.515)),
    ]
    return iMol(half + half.map { ($0.0, -$0.1) })
}()

/// [Zn(NH3)4]2+ (tetrahedral, Zn–N 2.05 Å).
private let zincAmmine: Molecule = {
    var a: [(Int, Vec3)] = [(30, .zero)]
    for d in [Vec3(1, 1, 1), Vec3(-1, -1, 1), Vec3(-1, 1, -1), Vec3(1, -1, -1)] {
        let u = simd_normalize(d), n = u * 2.05
        a.append((7, n))
        // three hydrogens around the Zn–N axis
        let p = simd_normalize(simd_cross(u, abs(u.x) < 0.9 ? Vec3(1, 0, 0) : Vec3(0, 1, 0))), q = simd_cross(u, p)
        for k in 0..<3 {
            let t = Double(k) * 2 * .pi / 3
            a.append((1, n + u * 0.34 + (p * cos(t) + q * sin(t)) * 0.95))
        }
    }
    return iMol(a)
}()

private func pairs(_ bonds: [Bond]) -> Set<String> { Set(bonds.map { "\($0.a)-\($0.b)" }) }

extension Checks {
    static let interactions: [Check] = [
        Check("interactions.waterDimerNoHBondAsBond") {
            let b = waterDimer.perceivedBonds()
            try expect(b.count == 4, "water dimer: 4 O–H bonds, got \(b.count)")
            try expect(!pairs(b).contains("2-3"), "H···O hydrogen bond perceived as a bond")
        },
        Check("interactions.aceticDimerNoHBondAsBond") {
            let b = aceticDimer.perceivedBonds()
            try expect(b.count == 14, "acetic acid dimer: 7 bonds per monomer, got \(b.count)")
            // H3···O9 (the inverted copy's carbonyl O) must not be a bond; each hydrogen keeps one bond.
            try expect(!pairs(b).contains("3-9") && !pairs(b).contains("1-11"), "O–H···O perceived as a bond")
            var deg = [Int](repeating: 0, count: aceticDimer.atoms.count)
            for x in b { deg[x.a] += 1; deg[x.b] += 1 }
            for (i, a) in aceticDimer.atoms.enumerated() where a.atomicNumber == 1 { try expect(deg[i] == 1, "H\(i + 1) has \(deg[i]) bonds") }
        },
        Check("interactions.metalLigandStaysBonded") {
            let b = zincAmmine.perceivedBonds()
            let zn = b.filter { $0.a == 0 || $0.b == 0 }
            try expect(zn.count == 4, "Zn–N coordination bonds: 4, got \(zn.count)")
            try expect(b.count == 16, "[Zn(NH3)4]: 16 bonds, got \(b.count)")
        },
        Check("interactions.ringBondMovesOneAtom") {
            // Cyclohexane-like ring: a ring bond's side is the lone atom (the sliders disable it), a substituent's is not.
            var m = iMol((0..<6).map { k in let t = Double(k) * .pi / 3; return (6, Vec3(1.5 * cos(t), 1.5 * sin(t), 0)) } + [(1, Vec3(2.6, 0, 0))])
            m.bonds = (0..<6).map { Bond($0, ($0 + 1) % 6) } + [Bond(0, 6)]
            try expect(GeometryEdit.movingSide(m, fixed: 0, moving: 1) == [1], "ring bond side")
            try expect(GeometryEdit.movingSide(m, fixed: 0, moving: 6) == [6], "terminal H side")
            try expect(m.neighbors(of: 1).count > 1 && m.neighbors(of: 6).count == 1, "ring atom vs terminal atom")
            try expect(GeometryModify.movingAtoms(m, [0, 1], moving: .smaller).count == 1, "ring bond moves a single atom")
        },
    ]
}
