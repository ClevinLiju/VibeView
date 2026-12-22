import Foundation
import MolSIMD
import MolCore

// Regressions from the engine review: aromatic rings read with bonds already marked aromatic, alignment of long chains.
extension Checks {
    /// Runs `body` on a thread with the 1 MB stack of a Windows main thread and dispatch workers.
    static func onSmallStack<T>(_ body: @escaping () throws -> T) throws -> T {
        nonisolated(unsafe) var out: Result<T, Error>?
        nonisolated(unsafe) let work = body
        let done = DispatchSemaphore(value: 0)
        let t = Thread { out = Result { try work() }; done.signal() }
        t.stackSize = 1 << 20
        t.start()
        done.wait()
        return try out!.get()
    }

    private static func ringSizes(_ m: Molecule) -> [Int] { m.aromaticRings().map(\.count).sorted() }

    static let coreAudit: [Check] = [
        Check("core.aromatic.already_marked") {
            // The parser marks the bonds aromatic; the rings must be found again from those orders, and from Kekulé ones.
            let cases: [(String, String, [Int])] = [
                ("furan", "c1ccoc1", [5]), ("thiophene", "c1ccsc1", [5]), ("pyrrole", "c1cc[nH]c1", [5]), ("imidazole", "c1c[nH]cn1", [5]),
                ("oxazole", "c1cocn1", [5]), ("indole", "c1ccc2[nH]ccc2c1", [5, 6]), ("benzofuran", "c1ccc2occc2c1", [5, 6]),
                ("pyridine", "c1ccncc1", [6]), ("pyrimidine", "c1cncnc1", [6]), ("benzene", "c1ccccc1", [6]), ("naphthalene", "c1ccc2ccccc2c1", [6, 6]),
                ("purine", "c1ncc2[nH]cnc2n1", [5, 6]), ("carbazole", "c1ccc2c(c1)[nH]c1ccccc12", [5, 6, 6]), ("indolizine", "c1ccn2cccc2c1", [5, 6]),
                ("azulene", "c1ccc2cccc2cc1", [5, 7]),   // ten electrons around both rings, neither has six
            ]
            for (name, smiles, want) in cases {
                var m = try Molecule(smiles: smiles)
                try expect(m.bonds.contains { $0.order == .aromatic }, "\(name): marked by the parser")
                try expect(ringSizes(m) == want, "\(name) with aromatic bonds: \(ringSizes(m)), expected \(want)")
                try expect(m.kekulize(), "\(name): kekulize")
                try expect(ringSizes(m) == want, "\(name) with Kekulé bonds: \(ringSizes(m)), expected \(want)")
            }
        },
        Check("core.aromatic.not_aromatic") {
            // Rings that must stay plain, whatever their N, O and S could give.
            let cases = [("1,4-dioxin", "C1=COC=CO1", 0), ("2H-pyran", "C1C=CC=CO1", 0), ("cyclopentadiene", "C1C=CC=C1", 0), ("tetrahydrofuran", "C1CCOC1", 0),
                         ("indoline", "C1Cc2ccccc2N1", 1), ("2,3-dihydrobenzofuran", "C1Cc2ccccc2O1", 1), ("1,4-benzodioxin", "C1=COc2ccccc2O1", 1),
                         ("thianthrene", "c1ccc2c(c1)Sc1ccccc1S2", 2), ("1H-azepine", "C1=CC=CNC=C1", 0),
                         ("pentalene", "C1=CC2=CC=CC2=C1", 0), ("heptalene", "C1=CC=C2C=CC=CC=C2C=C1", 0), ("1,4-naphthoquinone", "O=C1C=CC(=O)c2ccccc12", 1)]
            for (name, smiles, want) in cases {
                let m = try Molecule(smiles: smiles)
                try expect(m.aromaticRings().count == want, "\(name): \(ringSizes(m))")
            }
            // An eight-electron ring stays plain even when a file calls all its bonds aromatic.
            var azepine = try Molecule(smiles: "C1=CC=CNC=C1")
            for i in azepine.bonds.indices where azepine.atoms[azepine.bonds[i].a].atomicNumber != 1 && azepine.atoms[azepine.bonds[i].b].atomicNumber != 1 {
                azepine.bonds[i].order = .aromatic
            }
            try expect(azepine.aromaticRings().isEmpty, "1H-azepine marked aromatic: eight electrons")
            var cp = try Molecule(smiles: "C1C=CC=C1")
            for i in cp.bonds.indices where cp.atoms[cp.bonds[i].a].atomicNumber != 1 && cp.atoms[cp.bonds[i].b].atomicNumber != 1 { cp.bonds[i].order = .aromatic }
            try expect(cp.aromaticRings().isEmpty, "cyclopentadiene marked aromatic: five electrons")
        },
        Check("core.smiles.absurd_numbers") {
            // Each of these ended the program (out of memory, overflow, a digit without a value) instead of throwing.
            for s in ["[CH1000000000]", "[C+9223372036854775807+9223372036854775807]", "C5\u{301}CC5", "[CH99]"] {
                do { _ = try SMILES.parse(s); throw CheckFailure(description: "\(s) was accepted") } catch is SMILESError {}
            }
            try expect(try SMILES.parse("[Fe+3]").molecule.charge == 3 && SMILES.parse("[O--]").molecule.charge == -2 && SMILES.parse("[CH4]").molecule.atoms.count == 5)
        },
        Check("core.align.many_hydrogens") {
            // All-atom alignment of a structure with 6000 hydrogens listed every pair of them.
            var m = Molecule()
            let n = 3000
            for i in 0..<n {
                let p = Vec3(1.26 * Double(i), i % 2 == 0 ? 0 : 0.87, 0), s = i % 2 == 0 ? -1.0 : 1.0
                m.addAtom(atomicNumber: i == 0 ? 7 : 6, position: p)
                if i > 0 { m.addBond(3 * i - 3, 3 * i) }
                for z in [0.89, -0.89] { m.addAtom(atomicNumber: 1, position: p + Vec3(0, s * 0.63, z)); m.addBond(3 * i, m.atoms.count - 1) }
            }
            var r = m
            for i in r.atoms.indices { let p = r.atoms[i].position; r.atoms[i].position = Vec3(-p.y, p.x, p.z) }
            let t0 = Date()
            let fit = try MoleculeAlignment.align(m, onto: r, atoms: .all, matchByOrder: false)
            try expect(fit.matchedAtoms == 3 * n && fit.rmsd < 1e-6, "\(fit.matchedAtoms) \(fit.rmsd)")
            try expect(Date().timeIntervalSince(t0) < 15, "\(Date().timeIntervalSince(t0)) s")
        },
        Check("core.align.long_chain") {
            // One stack frame per matched atom overflowed the stack on proteins.
            var m = Molecule(), r = Molecule()
            let n = 12_000
            for i in 0..<n {
                let p = Vec3(1.25 * Double(i), i % 2 == 0 ? 0 : 0.9, 0.3 * sin(Double(i) / 40))
                m.addAtom(atomicNumber: i == 0 ? 7 : 6, position: p)
                r.addAtom(atomicNumber: i == n - 1 ? 7 : 6, position: Vec3(p.y, p.x, p.z))
                if i > 0 { m.addBond(i - 1, i); r.addBond(i - 1, i) }
            }
            // The reference is numbered from the other end, so only the bond graph gives the mapping.
            for i in 0..<n { r.atoms[i].position = Vec3(m.atoms[n - 1 - i].position.y, m.atoms[n - 1 - i].position.x, -m.atoms[n - 1 - i].position.z) }
            let (a, b) = (m, r)
            let fit = try onSmallStack { try MoleculeAlignment.align(a, onto: b) }
            try expect(fit.method == .connectivity && fit.matchedAtoms == n && fit.rmsd < 1e-6, "\(fit.method) \(fit.matchedAtoms) \(fit.rmsd)")
        },
    ]
}
