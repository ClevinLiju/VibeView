import Foundation
import MolSIMD
import MolCore
import MolBuild

// Metal complexes (MolBuild/MetalComplex.swift). Isomer counts are the textbook ones (e.g. Miessler, Fischer, Tarr, Inorganic
// Chemistry, tables of octahedral isomers; Pólya counting), mirror images counted separately; distances and angles from crystal structures.

private func ligands(_ s: String) -> [ComplexLigand] { s.split(separator: " ").map { ComplexLigand.named(String($0))! } }

private func complex(_ metal: String, _ ox: Int, _ g: CoordinationGeometry, _ l: String, isomer: String? = nil) throws -> Molecule {
    let list = ligands(l), all = try MetalComplex.isomers(g, list)
    let k = isomer.map { w in all.firstIndex { $0.name == w } ?? -1 } ?? 0
    try expect(k >= 0, "\(l): no isomer \(isomer ?? ""), only \(all.map(\.name))")
    return try MetalComplex.build(metal: Elements.atomicNumber(symbol: metal)!, oxidation: ox, geometry: g, ligands: list, isomer: k).molecule
}

extension Checks {
    static let buildComplex: [Check] = [
        Check("build.complex.isomerCounts") {
            let table: [(CoordinationGeometry, String, Int, Int)] = [   // ligands, stereoisomers, of these chiral
                (.octahedral, "Cl Cl NH3 NH3 NH3 NH3", 2, 0), (.octahedral, "Cl Cl Cl NH3 NH3 NH3", 2, 0), (.octahedral, "Cl NH3 NH3 NH3 NH3 NH3", 1, 0),
                (.octahedral, "Cl Cl Br NH3 NH3 NH3", 3, 0), (.octahedral, "Cl Cl NH3 NH3 CO CO", 6, 2), (.octahedral, "Cl Cl NH3 NH3 CO Br", 8, 4),
                (.octahedral, "F Cl Br I NH3 CO", 30, 30), (.octahedral, "en en en", 2, 2), (.octahedral, "en en Cl Cl", 3, 2), (.octahedral, "en en Cl Br", 3, 2),
                (.octahedral, "en Cl Cl NH3 NH3", 4, 2), (.octahedral, "gly gly gly", 4, 4),
                (.squarePlanar, "Cl Cl NH3 NH3", 2, 0), (.squarePlanar, "Cl Br NH3 NH3", 2, 0), (.squarePlanar, "Cl Br NH3 py", 3, 0), (.squarePlanar, "gly gly", 2, 0),
                (.tetrahedral, "Cl Cl NH3 NH3", 1, 0), (.tetrahedral, "Cl Br NH3 CO", 2, 2),
                (.trigonalBipyramidal, "Cl Cl CO CO CO", 3, 0), (.trigonalBipyramidal, "Cl CO CO CO CO", 2, 0), (.trigonalBipyramidal, "F Cl Br I CO", 20, 20),
                (.squarePyramidal, "Cl CO CO CO CO", 2, 0), (.squarePyramidal, "F Cl Br I CO", 30, 30),
                (.linear, "Cl NH3", 1, 0), (.trigonalPlanar, "Cl Br I", 1, 0), (.pianoStool, "Cp Cl CO NH3", 2, 2), (.pianoStool, "Cp CO CO Cl", 1, 0),
            ]
            for (g, l, count, chiral) in table {
                let all = try MetalComplex.isomers(g, ligands(l))
                try expect(all.count == count && all.filter(\.chiral).count == chiral, "\(g) \(l): \(all.map(\.name))")
                try expect(Set(all.map(\.name)).count == all.count, "\(g) \(l): names \(all.map(\.name))")
            }
            func names(_ g: CoordinationGeometry, _ l: String) throws -> Set<String> { Set(try MetalComplex.isomers(g, ligands(l)).map(\.name)) }
            try expect(try names(.octahedral, "en en Cl Cl") == ["trans", "Δ-cis", "Λ-cis"], "\(try names(.octahedral, "en en Cl Cl"))")
            try expect(try names(.octahedral, "Cl Cl Cl NH3 NH3 NH3") == ["fac", "mer"])
            try expect(try names(.octahedral, "gly gly gly") == ["Δ-fac", "Λ-fac", "Δ-mer", "Λ-mer"], "\(try names(.octahedral, "gly gly gly"))")
            try expect(try names(.trigonalBipyramidal, "Cl CO CO CO CO") == ["Cl axial", "Cl equatorial"])
        },
        Check("build.complex.namesMatchGeometry") {
            func angle(_ m: Molecule, _ z: Int) -> [Double] {
                let at = m.neighbors(of: 0).filter { m.atoms[$0].atomicNumber == z }
                return at.indices.flatMap { i in at[..<i].map { m.angle(at[i], 0, $0) } }.sorted()
            }
            let cis = try complex("Pt", 2, .squarePlanar, "Cl Cl NH3 NH3", isomer: "cis"), trans = try complex("Pt", 2, .squarePlanar, "Cl Cl NH3 NH3", isomer: "trans")
            try expectClose(angle(cis, 17)[0], 90, tol: 0.5); try expectClose(angle(trans, 17)[0], 180, tol: 0.5)
            try expect(cis.charge == 0 && cis.formula == trans.formula && cis.atoms.count == 11, "\(cis.formula) \(cis.charge)")
            let fac = try complex("Rh", 3, .octahedral, "Cl Cl Cl NH3 NH3 NH3", isomer: "fac"), mer = try complex("Rh", 3, .octahedral, "Cl Cl Cl NH3 NH3 NH3", isomer: "mer")
            try expect(angle(fac, 17).allSatisfy { abs($0 - 90) < 0.5 } && abs(angle(mer, 17)[2] - 180) < 0.5, "\(angle(fac, 17)) \(angle(mer, 17))")
        },
        Check("build.complex.handedness") {
            // Δ is a right-handed propeller (Λ-(+)-[Co(en)3]3+ the left-handed one): seen along the threefold axis, each chelate climbs
            // counter-clockwise by a positive turn. No use of the pairwise rule that names the isomers.
            for (name, sign) in [("Δ", 1.0), ("Λ", -1.0)] {
                let m = try complex("Co", 3, .octahedral, "en en en", isomer: name)
                let n = m.neighbors(of: 0)
                try expect(n.count == 6 && n.allSatisfy { m.atoms[$0].atomicNumber == 7 }, "\(n)")
                // Chelates: N atoms 11 atoms apart (one en) → pairs in order.
                let pairs = [(n[0], n[1]), (n[2], n[3]), (n[4], n[5])]
                let mid = pairs.map { (m.atoms[$0.0].position + m.atoms[$0.1].position) / 2 }
                let axis = simd_normalize(simd_cross(mid[1] - mid[0], mid[2] - mid[0]))
                for (p, c) in zip(pairs, mid) {
                    var v = m.atoms[p.1].position - m.atoms[p.0].position
                    if simd_dot(v, axis) < 0 { v = -v }
                    let r = c - axis * simd_dot(c, axis)
                    try expect(simd_dot(simd_cross(r, v), axis) * sign > 0.5, "\(name): \(simd_dot(simd_cross(r, v), axis))")
                }
            }
        },
        Check("build.complex.distances") {
            // Crystal structures: [Co(NH3)6]3+ 1.96–1.97, [Co(en)3]3+ 1.96 (N–Co–N 85°), Cr(CO)6 1.91, ferrocene Fe–C 2.05–2.06, [Ru(bpy)3]2+ 2.06 (78–79°),
            // [Fe(CN)6]3− 1.94, cisplatin Pt–N 2.01–2.05 and Pt–Cl 2.32–2.33 Å.
            func check(_ m: Molecule, _ z: Int, _ d: Double, _ tol: Double, _ bite: Double? = nil) throws {
                let n = m.neighbors(of: 0).filter { m.atoms[$0].atomicNumber == z }
                try expect(!n.isEmpty)
                for a in n { try expect(abs(m.distance(0, a) - d) < tol, "\(m.title): \(m.distance(0, a)), found \(d)") }
                if let bite {
                    let least = n.indices.flatMap { i in n[..<i].map { m.angle(n[i], 0, $0) } }.min()!
                    try expect(abs(least - bite) < 4, "\(m.title): bite \(least), found \(bite)")
                }
            }
            try check(try complex("Co", 3, .octahedral, "NH3 NH3 NH3 NH3 NH3 NH3"), 7, 1.965, 0.03)
            try check(try complex("Co", 3, .octahedral, "en en en"), 7, 1.96, 0.03, 85)
            try check(try complex("Cr", 0, .octahedral, "CO CO CO CO CO CO"), 6, 1.91, 0.03)
            try check(try complex("Ru", 2, .octahedral, "bpy bpy bpy"), 7, 2.06, 0.12, 78.5)
            try check(try complex("Fe", 3, .octahedral, "CN CN CN CN CN CN"), 6, 1.94, 0.03)
            try check(try complex("Pt", 2, .squarePlanar, "Cl Cl NH3 NH3"), 17, 2.325, 0.07)
            let fc = try complex("Fe", 2, .linear, "Cp Cp")
            try expect(fc.neighbors(of: 0).count == 10 && fc.charge == 0 && fc.formula == "C10H10Fe", "\(fc.formula)")
            try check(fc, 6, 2.055, 0.03)
            let aqua = try complex("Zn", 2, .octahedral, "H2O H2O H2O H2O H2O H2O")
            for o in aqua.neighbors(of: 0) { let h = aqua.neighbors(of: o).filter { $0 != 0 }; try expectClose(aqua.angle(h[0], o, h[1]), 105, tol: 4); try expect(aqua.angle(0, o, h[0]) > 110) }
            // Carbonyls and cyanides are linear at carbon; pyridine and ammonia point their lone pair at the metal.
            let co = try complex("Cr", 0, .octahedral, "CO CO CO CO CO CO")
            for c in co.neighbors(of: 0) { let o = co.neighbors(of: c).first { $0 != 0 }!; try expectClose(co.angle(0, c, o), 180, tol: 0.5) }
            let py = try complex("Ag", 1, .linear, "py py")
            for n in py.neighbors(of: 0) { for c in py.neighbors(of: n) where c != 0 { try expectClose(py.angle(0, n, c), 121, tol: 3) } }
        },
        Check("build.complex.everyLigandFits") {
            // Six of a kind, or what fits: whole ligands, nothing on top of anything, charge from the parts, and clean-up leaves it standing.
            for l in ComplexLigand.all {
                let g: CoordinationGeometry = l.id == "Cp" || l.id == "C6H6" ? .linear : l.id == "PPh3" ? .tetrahedral : .octahedral
                let list = [ComplexLigand](repeating: l, count: g.sites.count / l.sitesTaken)
                for k in try MetalComplex.isomers(g, list).indices {
                    let m = try MetalComplex.build(metal: 44, oxidation: 2, geometry: g, ligands: list, isomer: k).molecule
                    try expect(m.charge == 2 + list.count * l.charge, "\(l.id): charge \(m.charge)")
                    try expect(try contact(m) > 0.62, "\(l.id): contact \(try contact(m))")
                    let fresh = Set(m.perceivedBonds().map { [$0.a, $0.b] }), own = Set(m.bonds.map { [$0.a, $0.b] })
                    // (In κ² acetate the metal is as close to the carbon, 2.4–2.5 Å in crystals, as a bond to a big metal is long.)
                    try expect(["PPh3", "OAc"].contains(l.id) || fresh == own, "\(l.id): bonds read from the distances differ: \(fresh.symmetricDifference(own))")
                    let clean = Cleanup.minimize(m, maxSteps: 500, keepMetals: true).molecule
                    let near = m.neighbors(of: 0)
                    for (i, a) in near.enumerated() {
                        try expect(abs(clean.distance(0, a) - m.distance(0, a)) < 0.12, "\(l.id): \(m.distance(0, a)) → \(clean.distance(0, a))")
                        for b in near[..<i] { try expect(abs(clean.angle(a, 0, b) - m.angle(a, 0, b)) < 12, "\(l.id): \(m.angle(a, 0, b)) → \(clean.angle(a, 0, b))") }
                    }
                }
            }
        },
        Check("build.complex.crowdedAndMixed") {
            for (metal, ox, g, l) in [("Pt", 2, CoordinationGeometry.squarePlanar, "PPh3 PPh3 Cl Cl"), ("Rh", 1, .squarePlanar, "PPh3 PPh3 PPh3 Cl"), ("Ru", 2, .octahedral, "bpy bpy py Cl"),
                                      ("Fe", 0, .trigonalBipyramidal, "CO CO CO CO CO"), ("Mn", 1, .pianoStool, "Cp CO CO CO"), ("Ti", 4, .tetrahedral, "Cp Cp Cl Cl"),
                                      ("Zr", 4, .squareAntiprismatic, "acac acac acac acac"), ("Mo", 4, .pentagonalBipyramidal, "CN CN CN CN CN CN CN"), ("Cu", 2, .squarePyramidal, "acac acac H2O")] {
                let list = ligands(l)
                for k in try MetalComplex.isomers(g, list).indices {
                    let m = try MetalComplex.build(metal: Elements.atomicNumber(symbol: metal)!, oxidation: ox, geometry: g, ligands: list, isomer: k).molecule
                    try expect(try contact(m) > 0.6, "\(m.title) \(k): \(try contact(m))")
                }
            }
        },
        Check("build.complex.spin") {
            func built(_ metal: String, _ ox: Int, _ g: CoordinationGeometry, _ l: String) throws -> MetalComplex.Result {
                try MetalComplex.build(metal: Elements.atomicNumber(symbol: metal)!, oxidation: ox, geometry: g, ligands: ligands(l))
            }
            let fe2 = try built("Fe", 2, .octahedral, "H2O H2O H2O H2O H2O H2O")   // d6: S = 0 or 2
            try expect(fe2.spinHint.contains("d6") && fe2.spinHint.contains("1 low-spin") && fe2.spinHint.contains("5 high-spin") && fe2.molecule.multiplicity == 1, fe2.spinHint)
            let fe3 = try built("Fe", 3, .octahedral, "CN CN CN CN CN CN")          // d5: S = 1/2 or 5/2
            try expect(fe3.spinHint.contains("2 low-spin") && fe3.spinHint.contains("6 high-spin") && fe3.molecule.multiplicity == 2 && fe3.molecule.charge == -3, fe3.spinHint)
            try expect(try built("Cu", 2, .squarePlanar, "NH3 NH3 NH3 NH3").spinHint.contains("multiplicity 2"))   // d9
            try expect(try built("Cr", 3, .octahedral, "NH3 NH3 NH3 NH3 NH3 NH3").spinHint.contains("multiplicity 4"))   // d3
            try expect(try built("Ni", 2, .tetrahedral, "Cl Cl Cl Cl").molecule.title == "[NiCl4]2−", try built("Ni", 2, .tetrahedral, "Cl Cl Cl Cl").molecule.title)
        },
        Check("build.complex.refused") {
            func message(_ f: () throws -> Void) -> String { do { try f(); return "" } catch { return (error as? LocalizedError)?.errorDescription ?? "\(error)" } }
            try expect(message { _ = try MetalComplex.isomers(.octahedral, ligands("Cl Cl")) }.contains("6 sites"))
            try expect(message { _ = try MetalComplex.isomers(.linear, ligands("en")) }.contains("span"))
            try expect(message { _ = try MetalComplex.isomers(.pianoStool, ligands("CO CO CO CO")) }.contains("ring"))
            try expect(message { _ = try MetalComplex.isomers(.octahedral, []) }.contains("6 sites"))
            try expect(message { _ = try MetalComplex.build(metal: 6, oxidation: 4, geometry: .tetrahedral, ligands: ligands("Cl Cl Cl Cl")) }.contains("not a metal"))
            try expect(message { _ = try MetalComplex.build(metal: 29, oxidation: 1, geometry: .linear, ligands: ligands("Cl Cl"), isomer: 4) }.contains("only one"))
            try expect(message { _ = try MetalComplex.build(metal: 28, oxidation: 0, geometry: .squareAntiprismatic, ligands: ligands("PPh3 PPh3 PPh3 PPh3 PPh3 PPh3 PPh3 PPh3")) }.contains("don’t fit"))
        },
    ]
}

/// Smallest distance over the sum of the van der Waals radii between atoms of different ligands (donors among themselves left out).
private func contact(_ m: Molecule) throws -> Double {
    var bare = m
    let donors = Set(m.neighbors(of: 0))
    bare.bonds.removeAll { $0.a == 0 || $0.b == 0 }
    let adj = bare.adjacency()
    var part = [Int](repeating: -1, count: m.atoms.count), parts = 0
    for i in m.atoms.indices where part[i] < 0 { var s = [i]; part[i] = parts; while let x = s.popLast() { for y in adj[x] where part[y] < 0 { part[y] = parts; s.append(y) } }; parts += 1 }
    var best = 9.0
    for i in 1..<m.atoms.count { for j in 1..<i where part[i] != part[j] && !(donors.contains(i) && donors.contains(j)) {
        best = min(best, m.distance(i, j) / (m.atoms[i].element.vdwRadius + m.atoms[j].element.vdwRadius))
    } }
    return best
}
