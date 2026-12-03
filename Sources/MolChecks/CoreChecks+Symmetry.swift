import Foundation
import MolSIMD
import MolCore

// Symmetry elements for display (MolCore/PointGroup+Display.swift): counts and plane classes per point group,
// least-squares refinement on distorted structures.

private func symMol(_ a: [(Int, Vec3)]) -> Molecule {
    var m = Molecule()
    for (i, (z, p)) in a.enumerated() { m.atoms.append(Atom(id: i, atomicNumber: z, position: p)) }
    return m
}
private func ring(_ r: Double, _ n: Int, z: Double = 0, phase: Double = 0) -> [Vec3] {
    (0..<n).map { k in let t = phase + Double(k) * 2 * .pi / Double(n); return Vec3(r * cos(t), r * sin(t), z) }
}
private let symWater = symMol([(8, Vec3(0, 0, 0.1173)), (1, Vec3(0, 0.7572, -0.4692)), (1, Vec3(0, -0.7572, -0.4692))])
private let symAmmonia: Molecule = {
    var a: [(Int, Vec3)] = [(7, Vec3(0, 0, 0.116))]
    for p in ring(0.94, 3, z: -0.27) { a.append((1, p)) }
    return symMol(a)
}()
private let symBenzene: Molecule = {
    var a: [(Int, Vec3)] = ring(1.39, 6).map { (6, $0) }
    for p in ring(2.47, 6) { a.append((1, p)) }
    return symMol(a)
}()
private let symMethane: Molecule = {
    let s = 0.629
    return symMol([(6, .zero), (1, Vec3(s, s, s)), (1, Vec3(-s, -s, s)), (1, Vec3(-s, s, -s)), (1, Vec3(s, -s, -s))])
}()
private let symStaggeredEthane: Molecule = {
    var a: [(Int, Vec3)] = [(6, Vec3(0, 0, 0.765)), (6, Vec3(0, 0, -0.765))]
    for p in ring(1.02, 3, z: 1.16) { a.append((1, p)) }
    for p in ring(1.02, 3, z: -1.16, phase: .pi / 3) { a.append((1, p)) }
    return symMol(a)
}()

private func counts(_ d: SymmetryDisplay) -> [String: Int] {
    var c: [String: Int] = [:]
    for e in d.elements { c[e.symbol, default: 0] += 1 }
    return c
}
private func dir(_ e: SymmetryElement) -> Vec3? {
    switch e { case .rotation(let a, _), .improperRotation(let a, _): return a; case .reflection(let n): return n; default: return nil }
}

extension Checks {
    static let symmetryElements: [Check] = [
        Check("core.symmetryDisplay.water") {
            let d = Symmetry.displayElements(symWater)
            try expect(d.pointGroup == "C2v", d.pointGroup)
            try expect(counts(d) == ["C2": 1, "σv": 2], "\(counts(d))")
            try expect(d.radius > 0.8 && d.radius < 2.5, "radius \(d.radius)")
            // the C2 axis lies along z through the O
            guard let c2 = d.elements.first(where: { $0.symbol == "C2" })?.direction else { throw CheckFailure(description: "no C2") }
            try expect(abs(simd_normalize(c2).z) > 0.999, "C2 \(c2)")
            try expect(d.elements.allSatisfy { !$0.title.isEmpty })
        },
        Check("core.symmetryDisplay.ammonia") {
            let d = Symmetry.displayElements(symAmmonia)
            try expect(d.pointGroup == "C3v", d.pointGroup)
            try expect(counts(d) == ["C3": 1, "σv": 3], "\(counts(d))")
        },
        Check("core.symmetryDisplay.benzene") {
            let d = Symmetry.displayElements(symBenzene)
            try expect(d.pointGroup == "D6h", d.pointGroup)
            let c = counts(d)
            try expect(c["C6"] == 1 && c["σh"] == 1 && c["σv"] == 3 && c["σd"] == 3 && c["i"] == 1, "\(c)")
            try expect((c["C2"] ?? 0) >= 6, "\(c)")
            // σv contains carbons (atoms on the x axis at phase 0), σd bisects the C–C bonds
            for e in d.elements where e.symbol == "σv" || e.symbol == "σd" {
                let n = simd_normalize(e.direction!)
                let inPlane = symBenzene.atoms.filter { abs(simd_dot($0.position, n)) < 0.05 }.count
                try expect(e.symbol == "σv" ? inPlane == 4 : inPlane == 0, "\(e.symbol) has \(inPlane) atoms")
            }
        },
        Check("core.symmetryDisplay.methane.ethane") {
            let t = Symmetry.displayElements(symMethane)
            try expect(t.pointGroup == "Td", t.pointGroup)
            try expect(counts(t)["σd"] == 6 && counts(t)["C3"] == 4, "\(counts(t))")
            let e = Symmetry.displayElements(symStaggeredEthane)
            try expect(e.pointGroup == "D3d", e.pointGroup)
            try expect(counts(e)["σd"] == 3 && counts(e)["C3"] == 1 && counts(e)["i"] == 1 && counts(e)["S6"] == 1, "\(counts(e))")
        },
        Check("core.symmetryDisplay.refined fits the atoms") {
            // Exact benzene: refinement keeps every element (to 0.01°).
            let exact = symBenzene
            let c0 = Geometry.centerOfMass(exact.atoms.map(\.position), masses: exact.atoms.map { Elements.element($0.atomicNumber).mass })
            for e in Symmetry.detect(exact, tolerance: 0.1).elements {
                guard let a = dir(e), let b = dir(Symmetry.refined(e, molecule: exact, center: c0)) else { continue }
                let ang = acos(min(1, abs(simd_dot(simd_normalize(a), simd_normalize(b))))) * 180 / .pi
                try expect(ang < 0.01, "\(e) moved by \(ang)°")
            }
            // Distorted benzene and ethane: each refined element maps the real atoms at least as well as the raw one.
            for base in [symBenzene, symStaggeredEthane] {
                var m = base
                for i in m.atoms.indices { m.atoms[i].position += Vec3(sin(Double(i) * 1.7), cos(Double(i) * 2.3), sin(Double(i) * 0.9)) * 0.06 }
                let c = Geometry.centerOfMass(m.atoms.map(\.position), masses: m.atoms.map { Elements.element($0.atomicNumber).mass })
                func misfit(_ e: SymmetryElement) -> Double {
                    m.atoms.map { a in
                        let q = Symmetry.apply(e, to: a.position - c) + c
                        return m.atoms.filter { $0.atomicNumber == a.atomicNumber }.map { simd_distance_squared($0.position, q) }.min()!
                    }.reduce(0, +)
                }
                let r = Symmetry.detect(m, tolerance: 0.3)
                try expect(r.schoenflies == Symmetry.detect(base).schoenflies, "distorted \(r.schoenflies)")
                for e in r.elements where dir(e) != nil {
                    let raw = misfit(e), fit = misfit(Symmetry.refined(e, molecule: m, center: c))
                    try expect(fit <= raw + 1e-6, "\(r.schoenflies) \(e): refined misfit \(fit) > raw \(raw)")
                }
                // the display uses the refined elements
                let d = Symmetry.displayElements(m, tolerance: 0.3)
                try expect(d.elements.count == r.elements.filter { $0 != .identity }.count)
            }
        },
    ]
}
