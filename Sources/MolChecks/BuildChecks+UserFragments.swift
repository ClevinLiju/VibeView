// Windows port of macOS c2e0f36 / 42261e9 (BuildChecks+UserFragments.swift), plus the fragment sketch (33ceb70).
import Foundation
import MolSIMD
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
        Check("build.userfrag.ringWithoutItsHydrogens") {
            // Toluene's ring carbons picked alone: attached where the methyl was, not at the first C–H.
            let m = try SMILES3D.build("c1ccccc1C")
            let f = try UserFragments.make(id: "u8", name: "Phenyl", from: m, selection: Set(0..<6))
            try expect(m.bond(between: 5, and: 6) != nil && f.anchor == 5 && f.molecule.atoms.count == 12, "anchor \(f.anchor), \(f.molecule.atoms.count) atoms")
        },
        Check("build.userfrag.guessWhenNothingSelected") {
            let f = try UserFragments.make(id: "u3", name: "Ethanol", from: ufEthanol(), selection: [])
            try expect(f.molecule.atoms.count == 9 && f.molecule.atoms[f.anchor].atomicNumber == 6, "first carbon with an H")
        },
        Check("build.userfrag.disconnectedSelection") {
            let f = try UserFragments.make(id: "u4", name: "Bits", from: ufEthanol(), selection: [2, 3, 4])
            try expect(f.molecule.atoms[f.anchor].atomicNumber == 8, "anchor from the first cut bond (O–C1)")
            // H4 was picked up without its carbon: dropped, not left floating. O, H3 and the attachment H remain.
            try expect(f.molecule.atoms.count == 3, "\(f.molecule.atoms.count) atoms")
            let loose = f.molecule.atoms.indices.filter { f.molecule.buildNeighbors(of: $0).isEmpty }
            try expect(loose.isEmpty, "no unbonded atoms: \(loose)")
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
            let f = try UserFragments.make(id: "user-u7", name: "Methyl", from: ufEthanol(), selection: [0, 4, 5, 6])
            let g = try UserFragments.decode(try UserFragments.encode(f))
            try expect(g.id == f.id && g.name == f.name && g.anchor == f.anchor && g.leaving == f.leaving && g.molecule == f.molecule)
        },
        Check("build.userfrag.formatIsOwned") {
            // A version-1 file written by hand (atoms as [Z, x, y, z], bonds as [a, b, order]) reads back; the file
            // format does not depend on Molecule's Codable layout.
            let json = #"{"version":1,"id":"user-x","name":"Methyl","anchor":0,"leaving":1,"atoms":[[6,0,0,0],[1,1.09,0,0],[1,-0.36,1.03,0],[1,-0.36,-0.51,0.89],[1,-0.36,-0.51,-0.89]],"bonds":[[0,1,1],[0,2,1],[0,3,1],[0,4,1]]}"#
            let f = try UserFragments.decode(Data(json.utf8))
            try expect(f.molecule.atoms.count == 5 && f.molecule.bonds.count == 4 && f.anchor == 0 && f.leaving == 1 && f.name == "Methyl")
        },
        Check("build.userfrag.decodeRejectsGarbage") {
            let ok = #""atoms":[[6,0,0,0],[1,1.09,0,0]],"bonds":[[0,1,1]]"#
            for junk in ["{}", "nonsense",
                         #"{"version":1,"id":"user-x","name":"y","anchor":5,"leaving":6,"# + ok + "}",          // anchor out of range
                         #"{"version":1,"id":"user-x","name":"y","anchor":1,"leaving":0,"# + ok + "}",          // leaving is not a hydrogen
                         #"{"version":1,"id":"user-x","name":"y","anchor":0,"leaving":1,"atoms":[[6,0,0,0],[1,1.09,0,0]],"bonds":[[0,7,1]]}"#,   // bond index
                         #"{"version":1,"id":"../x","name":"y","anchor":0,"leaving":1,"# + ok + "}",            // id outside the folder
                         #"{"version":1,"id":"benzene","name":"y","anchor":0,"leaving":1,"# + ok + "}",         // shadows a built-in
                         #"{"version":9,"id":"user-x","name":"y","anchor":0,"leaving":1,"# + ok + "}"] {        // newer format
                var threw = false
                do { _ = try UserFragments.decode(Data(junk.utf8)) } catch { threw = true }
                try expect(threw, "rejects \(junk)")
            }
        },
        // Windows: the fragment icon geometry (MolBuild FragmentSketch; macOS 33ceb70 draws it in the app).
        Check("build.fragsketch.stubPointsRight") {
            for f in FragmentLibrary.all {
                let s = FragmentSketch.make(f)
                guard let ai = s.stubAnchor, let to = s.stubTo else { throw CheckFailure(description: "\(f.id): no stub") }
                let a = s.nodes[ai].p
                try expect(to.x - a.x > 0.05 && abs(to.y - a.y) < 1e-6, "\(f.id): stub \(a) → \(to)")
                let all = s.nodes.map(\.p) + [to]
                try expect(all.allSatisfy { $0.x >= -1e-9 && $0.x <= 1 + 1e-9 && $0.y >= -1e-9 && $0.y <= 1 + 1e-9 }, "\(f.id): outside the unit square")
            }
        },
        Check("build.fragsketch.labelsAndKekule") {
            let f = try UserFragments.make(id: "user-s1", name: "Ethanol", from: ufEthanol(), selection: [3])
            let s = FragmentSketch.make(f)
            // Heavy atoms only; O loses the hydrogen it attaches through, so it is drawn as a bare "O".
            try expect(s.nodes.count == 3 && s.nodes.map(\.label) == [nil, nil, "O"], "\(s.nodes.map(\.label))")
            try expect(s.stubAnchor == 2, "stub on O")
            if let b = FragmentLibrary.all.first(where: { $0.name == "Benzene" }) {
                let bs = FragmentSketch.make(b)
                try expect(bs.edges.filter { $0.order == 2 }.count == 3, "benzene: one Kekulé structure")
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
