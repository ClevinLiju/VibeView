import Foundation
import MolSIMD
import MolCore
import MolBuild

// Copy / paste of fragments and "replace atom with fragment" (MolBuild/ClipboardFragment.swift).

fileprivate func clipCounts(_ m: Molecule) -> [Int: Int] {
    var c: [Int: Int] = [:]
    for a in m.atoms { c[a.atomicNumber, default: 0] += 1 }
    return c
}

fileprivate func clipBenzene() throws -> Molecule {
    guard let f = FragmentLibrary.fragment(id: "benzene") else { throw CheckFailure(description: "no benzene fragment") }
    return f.molecule
}

fileprivate func clipGroup(_ id: String, onFirstHOf m: Molecule) throws -> Molecule {
    guard let g = GroupLibrary.group(id: id) else { throw CheckFailure(description: "no group \(id)") }
    guard let h = m.atoms.firstIndex(where: { $0.atomicNumber == 1 }) else { throw CheckFailure(description: "no H") }
    return try Builder.clickGroup(g, on: .atom(h), in: m)
}

/// Shortest distance between atoms that are not bonded and not 1,3-related (share no neighbour).
fileprivate func clipClosestNonbonded(_ m: Molecule) -> Double {
    let adj = m.atoms.indices.map { Set(m.buildNeighbors(of: $0)) }
    var best = Double.infinity
    for i in m.atoms.indices {
        for j in (i + 1)..<m.atoms.count where !adj[i].contains(j) && adj[i].isDisjoint(with: adj[j]) {
            best = min(best, VecMath.distance(m.atoms[i].position, m.atoms[j].position))
        }
    }
    return best
}

/// Si(CH3)3 heavy atoms of a TMS-substituted molecule (Si and its three methyl carbons).
fileprivate func clipTMSHeavy(_ m: Molecule) throws -> [Int] {
    guard let si = m.atoms.firstIndex(where: { $0.atomicNumber == 14 }) else { throw CheckFailure(description: "no Si") }
    let methyls = m.buildNeighbors(of: si).filter { n in m.atoms[n].atomicNumber == 6 && m.buildNeighbors(of: n).filter { m.atoms[$0].atomicNumber == 1 }.count == 3 }
    return [si] + methyls
}

fileprivate func clipCheckTMS(_ r: (molecule: Molecule, newAtoms: Range<Int>), host: Molecule, label: String) throws {
    let m = r.molecule
    try expect(r.newAtoms.count == 13, "\(label): 13 new atoms, got \(r.newAtoms.count)")
    guard let si = m.atoms.indices.first(where: { m.atoms[$0].atomicNumber == 14 && r.newAtoms.contains($0) }) else { throw CheckFailure(description: "\(label): no new Si") }
    let ringC = m.buildNeighbors(of: si).filter { !r.newAtoms.contains($0) }
    try expect(ringC.count == 1 && m.atoms[ringC[0]].atomicNumber == 6, "\(label): Si bonded to one host carbon")
    try expectClose(VecMath.distance(m.atoms[si].position, m.atoms[ringC[0]].position), 1.87, tol: 0.02)
    try expect(clipClosestNonbonded(m) > 1.0, "\(label): closest nonbonded contact \(clipClosestNonbonded(m))")
    try expect(Editing.fragmentAtoms(m, 0).count == m.atoms.count, "\(label): one connected molecule")
    _ = host
}

extension Checks {
    static let buildClipboard: [Check] = [
        Check("build.clipboard.chargeOfAPiece") {
            // Partial charges (a calculation, a PDB column) say nothing about the charge of a piece; formal ones add up to it.
            var m = try SMILES3D.build("c1ccccc1CC(=O)O")
            for i in m.atoms.indices { m.atoms[i].charge = i < 6 ? -0.15 : 0.05 }
            try expect(try ClipboardEdit.extract(m, atoms: Array(0..<6)).molecule.charge == 0, "partial charges")
            for i in m.atoms.indices { m.atoms[i].charge = i == 9 ? -1 : 0 }
            try expect(try ClipboardEdit.extract(m, atoms: [7, 8, 9]).molecule.charge == -1, "formal charges")
            m.atoms[7].charge = .nan
            try expect(try ClipboardEdit.extract(m, atoms: [7, 8, 9]).molecule.charge == 0, "a charge that isn't a number")
        },
        Check("build.clipboard.copyRecordsAttachment") {
            let tmsPh = try clipGroup("Si.trimethylsilyl", onFirstHOf: try clipBenzene())
            try expect(clipCounts(tmsPh) == [6: 9, 1: 14, 14: 1], "PhSiMe3 \(clipCounts(tmsPh))")
            let heavy = try clipTMSHeavy(tmsPh)
            try expect(heavy.count == 4, "Si + 3 methyls")
            // Selecting only the heavy atoms copies their hydrogens too.
            let f = try ClipboardEdit.extract(tmsPh, atoms: heavy)
            try expect(clipCounts(f.molecule) == [14: 1, 6: 3, 1: 9], "copied \(clipCounts(f.molecule))")
            try expect(f.attachments.count == 1, "one cut bond")
            let a = f.attachments[0]
            try expect(f.molecule.atoms[a.atom].atomicNumber == 14 && a.neighborElement == 6 && a.order == .single, "attachment on Si to C")
            let si = heavy[0]
            let ring = tmsPh.buildNeighbors(of: si).first { !heavy.contains($0) }!
            let want = simd_normalize(tmsPh.atoms[ring].position - tmsPh.atoms[si].position)
            try expectClose(simd_dot(a.direction, want), 1, tol: 1e-9)
            try expect(f.molecule.bonds.count == 12, "bonds inside the group: \(f.molecule.bonds.count)")
            try expect((try? ClipboardEdit.extract(tmsPh, atoms: [])) == nil, "empty selection refused")
        },
        Check("build.clipboard.replaceHydrogenWithTMS") {
            let tmsPh = try clipGroup("Si.trimethylsilyl", onFirstHOf: try clipBenzene())
            let f = try ClipboardEdit.extract(tmsPh, atoms: try clipTMSHeavy(tmsPh))
            let benzene = try clipBenzene()
            let h = benzene.atoms.firstIndex { $0.atomicNumber == 1 }!
            let r = try ClipboardEdit.replace(atom: h, in: benzene, with: f)
            try expect(clipCounts(r.molecule) == [6: 9, 1: 14, 14: 1], "PhSiMe3 \(clipCounts(r.molecule))")
            try clipCheckTMS(r, host: benzene, label: "benzene")
            // Si on the old C–H line.
            let si = r.molecule.atoms.firstIndex { $0.atomicNumber == 14 }!
            let c = r.molecule.buildNeighbors(of: si).first { !r.newAtoms.contains($0) }!
            let old = simd_normalize(benzene.atoms[h].position - benzene.atoms[c].position)
            let now = simd_normalize(r.molecule.atoms[si].position - r.molecule.atoms[c].position)
            try expectClose(simd_dot(old, now), 1, tol: 1e-6)
            // relax: a short clean-up of the new group only keeps the host in place.
            let rr = try ClipboardEdit.replace(atom: h, in: benzene, with: f, relax: true)
            for i in 0..<(rr.newAtoms.lowerBound) {
                let j = i < h ? i : i + 1
                try expect(VecMath.distance(rr.molecule.atoms[i].position, benzene.atoms[j].position) < 1e-9, "host atom \(j) moved")
            }
            try expect(clipClosestNonbonded(rr.molecule) > 1.0, "relaxed: no clash")
        },
        Check("build.clipboard.replaceOnTolueneAndHalogen") {
            let toluene = try clipGroup("C.methyl", onFirstHOf: try clipBenzene())
            try expect(clipCounts(toluene) == [6: 7, 1: 8], "toluene")
            let tmsPh = try clipGroup("Si.trimethylsilyl", onFirstHOf: try clipBenzene())
            let f = try ClipboardEdit.extract(tmsPh, atoms: try clipTMSHeavy(tmsPh))
            // Every ring hydrogen of toluene (ortho ones are the tight case).
            let ringH = toluene.atoms.indices.filter { i in
                toluene.atoms[i].atomicNumber == 1 && toluene.buildNeighbors(of: toluene.buildNeighbors(of: i)[0]).count == 3
            }
            try expect(ringH.count == 5, "5 ring H")
            for h in ringH { try clipCheckTMS(try ClipboardEdit.replace(atom: h, in: toluene, with: f), host: toluene, label: "toluene H\(h + 1)") }
            // A chlorine is a terminal atom too.
            var clPh = try clipBenzene()
            let h0 = clPh.atoms.firstIndex { $0.atomicNumber == 1 }!
            clPh = Builder.attachElement(17, to: clPh, replacingHydrogen: h0, addHydrogens: false)!
            let cl = clPh.atoms.firstIndex { $0.atomicNumber == 17 }!
            let r = try ClipboardEdit.replace(atom: cl, in: clPh, with: f)
            try expect(clipCounts(r.molecule) == [6: 9, 1: 14, 14: 1], "Cl → TMS \(clipCounts(r.molecule))")
            try clipCheckTMS(r, host: clPh, label: "chlorobenzene")
        },
        Check("build.clipboard.refusesNonTerminal") {
            let tmsPh = try clipGroup("Si.trimethylsilyl", onFirstHOf: try clipBenzene())
            let f = try ClipboardEdit.extract(tmsPh, atoms: try clipTMSHeavy(tmsPh))
            let benzene = try clipBenzene()
            let c = benzene.atoms.firstIndex { $0.atomicNumber == 6 }!
            do { _ = try ClipboardEdit.replace(atom: c, in: benzene, with: f); throw CheckFailure(description: "ring C replaced") }
            catch let e as ClipboardError {
                guard case .notTerminal(_, let n) = e else { throw CheckFailure(description: "\(e)") }
                try expect(n == 3 && (e.errorDescription ?? "").contains("terminal"), "\(e)")
            }
        },
        Check("build.clipboard.wholeMoleculeUsesHydrogen") {
            // No recorded attachment: one hydrogen of the heavy atom nearest the centroid leaves (methane → methyl).
            guard let methane = GroupLibrary.group(id: "C.sp3")?.fragment.molecule else { throw CheckFailure(description: "no CH4") }
            let whole = try ClipboardEdit.extract(methane, atoms: Array(methane.atoms.indices))
            try expect(whole.attachments.isEmpty, "whole molecule: no cut bond")
            let benzene = try clipBenzene()
            let h = benzene.atoms.firstIndex { $0.atomicNumber == 1 }!
            let r = try ClipboardEdit.replace(atom: h, in: benzene, with: whole)
            try expect(clipCounts(r.molecule) == [6: 7, 1: 8], "toluene \(clipCounts(r.molecule))")
            try expect(r.newAtoms.count == 4 && clipClosestNonbonded(r.molecule) > 1.0, "CH3 placed")
            let me = r.molecule.atoms.indices.first { r.newAtoms.contains($0) && r.molecule.atoms[$0].atomicNumber == 6 }!
            let host = r.molecule.buildNeighbors(of: me).first { !r.newAtoms.contains($0) }!
            try expectClose(VecMath.distance(r.molecule.atoms[me].position, r.molecule.atoms[host].position), 1.52, tol: 0.02)
            // A single atom (no hydrogens) attaches as it is.
            var br = Molecule(); br.buildAddAtom(35, at: Vec3(5, 5, 5))
            let rb = try ClipboardEdit.replace(atom: h, in: benzene, with: ClipboardFragment(molecule: br))
            try expect(clipCounts(rb.molecule) == [6: 6, 1: 5, 35: 1], "bromobenzene")
            // No hydrogen and no attachment: refused.
            var ccl = Molecule(); let c0 = ccl.buildAddAtom(6, at: .zero)
            for d in [Vec3(1, 1, 1), Vec3(1, -1, -1), Vec3(-1, 1, -1), Vec3(-1, -1, 1)] { let k = ccl.buildAddAtom(17, at: d); ccl.buildSetBond(c0, k, .single) }
            try expect((try? ClipboardEdit.replace(atom: h, in: benzene, with: ClipboardFragment(molecule: ccl))) == nil, "CCl4 refused")
        },
        Check("build.clipboard.pasteSeparateAndRoundtrip") {
            let tmsPh = try clipGroup("Si.trimethylsilyl", onFirstHOf: try clipBenzene())
            let f = try ClipboardEdit.extract(tmsPh, atoms: try clipTMSHeavy(tmsPh))
            let benzene = try clipBenzene()
            let p = try ClipboardEdit.pasteSeparate(f, into: benzene, direction: Vec3(0, 1, 0))
            try expect(p.newAtoms == 12..<26, "capped TMS-H appended: \(p.newAtoms)")
            try expect(clipCounts(p.molecule) == [6: 9, 1: 16, 14: 1], "\(clipCounts(p.molecule))")
            try expect(ClipboardEdit.minimumDistance(p.molecule, 0..<12, p.newAtoms) > 2.5, "not overlapping")
            try expect(Editing.fragmentAtoms(p.molecule, 0).count == 12, "disconnected piece")
            let cy = p.newAtoms.map { p.molecule.atoms[$0].position.y }.reduce(0, +) / Double(p.newAtoms.count)
            try expect(cy > 3, "placed along +y (\(cy))")
            // Copy everything, paste into an empty structure: same atoms, bonds and internal geometry.
            let all = try ClipboardEdit.extract(tmsPh, atoms: Array(tmsPh.atoms.indices))
            let e = try ClipboardEdit.pasteSeparate(all, into: Molecule())
            try expect(e.molecule.atoms.map(\.atomicNumber) == tmsPh.atoms.map(\.atomicNumber) && e.molecule.bonds.count == tmsPh.bonds.count, "roundtrip")
            for (i, j) in [(0, 5), (3, 20), (7, 12)] {
                try expectClose(VecMath.distance(e.molecule.atoms[i].position, e.molecule.atoms[j].position),
                                VecMath.distance(tmsPh.atoms[i].position, tmsPh.atoms[j].position), tol: 1e-9)
            }
            // Same structure pasted twice into itself does not overlap.
            let twice = try ClipboardEdit.pasteSeparate(all, into: tmsPh)
            try expect(ClipboardEdit.minimumDistance(twice.molecule, 0..<tmsPh.atoms.count, twice.newAtoms) > 2.5, "self paste beside")
        },
    ]
}
