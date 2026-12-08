import Foundation
import simd
import MolCore
import MolBuild

// Library sidebar ▸ My Fragments (MolBuild `UserFragments`): fragments from a structure or selection.

/// Ethanol: C0 C1 O2, H3 on O, H4–6 on C0, H7–8 on C1.
fileprivate func ufEthanol() -> Molecule {
    let p: [(Int, Vec3)] = [(6, Vec3(0, 0, 0)), (6, Vec3(1.52, 0, 0)), (8, Vec3(2.0, 1.35, 0)), (1, Vec3(2.95, 1.35, 0)),
                            (1, Vec3(-0.38, 1.02, 0)), (1, Vec3(-0.38, -0.5, 0.88)), (1, Vec3(-0.38, -0.5, -0.88)),
                            (1, Vec3(1.9, -0.5, 0.88)), (1, Vec3(1.9, -0.5, -0.88))]
    var m = Molecule(atoms: p.enumerated().map { Atom(id: $0.offset, atomicNumber: $0.element.0, position: $0.element.1) }, title: "ethanol")
    for (a, b) in [(0, 1), (1, 2), (2, 3), (0, 4), (0, 5), (0, 6), (1, 7), (1, 8)] { m.addBond(a, b, order: .single) }
    return m
}

fileprivate func bonded(_ f: Fragment, _ a: Int, _ b: Int) -> Bool { f.molecule.bond(between: a, and: b) != nil }

extension Checks {
    static let buildUserFragments: [Check] = [
        Check("build.userfrag.oneHydrogenMarksAttachment") {
            let f = try UserFragments.make(id: "u1", name: "Ethanol", from: ufEthanol(), selection: [3])
            try expect(f.molecule.atoms.count == 9, "whole structure kept")
            try expect(f.molecule.atoms[f.anchor].atomicNumber == 8 && f.molecule.atoms[f.leaving].atomicNumber == 1, "anchor O, leaving H")
            try expect(bonded(f, f.anchor, f.leaving), "leaving H on the anchor")
        },
        Check("build.userfrag.cutBondBecomesAttachment") {
            let m = ufEthanol()
            let f = try UserFragments.make(id: "u2", name: "Methyl", from: m, selection: [0, 4, 5, 6])
            try expect(f.molecule.atoms.count == 5, "CH3 + attachment H: \(f.molecule.atoms.count)")
            try expect(f.molecule.atoms[f.anchor].atomicNumber == 6 && f.molecule.atoms[f.leaving].atomicNumber == 1 && bonded(f, f.anchor, f.leaving))
            // The attachment H points where the cut bond went (toward the old C1).
            let dir = simd_normalize(f.molecule.atoms[f.leaving].position - f.molecule.atoms[f.anchor].position)
            try expect(simd_dot(dir, Vec3(1, 0, 0)) > 0.99, "along the cut bond: \(dir)")
            let d = simd_distance(f.molecule.atoms[f.leaving].position, f.molecule.atoms[f.anchor].position)
            try expect(d > 0.9 && d < 1.2, "C–H length \(d)")
        },
        Check("build.userfrag.guessWhenNothingSelected") {
            let f = try UserFragments.make(id: "u3", name: "Ethanol", from: ufEthanol(), selection: [])
            try expect(f.molecule.atoms.count == 9 && f.molecule.atoms[f.anchor].atomicNumber == 6, "first carbon with an H")
        },
        Check("build.userfrag.disconnectedSelection") {
            let f = try UserFragments.make(id: "u4", name: "Bits", from: ufEthanol(), selection: [2, 3, 4])
            try expect(f.molecule.atoms[f.anchor].atomicNumber == 8, "anchor from the first cut bond (O–C1)")
        },
        Check("build.userfrag.noAttachmentRefused") {
            let co2 = Molecule(atoms: [Atom(id: 0, atomicNumber: 6, position: .zero), Atom(id: 1, atomicNumber: 8, position: Vec3(0, 0, 1.16)),
                                       Atom(id: 2, atomicNumber: 8, position: Vec3(0, 0, -1.16))], title: "")
            var threw = false
            do { _ = try UserFragments.make(id: "u5", name: "CO2", from: co2, selection: []) } catch { threw = !error.localizedDescription.isEmpty }
            try expect(threw, "refused with a message")
        },
        Check("build.userfrag.withAnchorMovesStub") {
            let f = try UserFragments.make(id: "u6", name: "Ethanol", from: ufEthanol(), selection: [])
            try expect(UserFragments.anchorCandidates(f).map { f.molecule.atoms[$0].atomicNumber }.sorted() == [6, 6, 8], "heavy atoms with H")
            let o = f.molecule.atoms.indices.first { f.molecule.atoms[$0].atomicNumber == 8 }!
            let g = try UserFragments.withAnchor(f, o).orThrowUF("moved")
            try expect(g.anchor == o && g.molecule.atoms[g.leaving].atomicNumber == 1 && bonded(g, o, g.leaving))
            try expect(UserFragments.withAnchor(f, f.leaving) == nil, "a hydrogen can't be the anchor")
        },
        Check("build.userfrag.roundTripJSON") {
            let f = try UserFragments.make(id: "u7", name: "Methyl", from: ufEthanol(), selection: [0, 4, 5, 6])
            let g = try UserFragments.decode(try UserFragments.encode(f))
            try expect(g.id == f.id && g.name == f.name && g.anchor == f.anchor && g.leaving == f.leaving && g.molecule == f.molecule)
        },
        Check("build.userfrag.decodeRejectsGarbage") {
            for junk in ["{}", "nonsense", #"{"id":"x","name":"y","anchor":5,"leaving":6,"molecule":{"atoms":[],"bonds":[],"title":""}}"#] {
                var threw = false
                do { _ = try UserFragments.decode(Data(junk.utf8)) } catch { threw = true }
                try expect(threw, "rejects \(junk)")
            }
        },
    ]
}

fileprivate extension Optional {
    func orThrowUF(_ what: String) throws -> Wrapped {
        guard let v = self else { throw CheckFailure(description: "missing \(what)") }
        return v
    }
}
