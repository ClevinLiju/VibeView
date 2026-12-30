import Foundation
import MolCore
import MolIO
import MolSIMD

// Ramachandran regions (MolCore/Ramachandran.swift) and the sign of φ and ψ, against a crystal structure and published conformations.

extension Checks {
    static let ramachandran: [Check] = [
        Check("core.ramachandran.crambin") {
            // Crambin (1CRN) has a right-handed α-helix from residue 7 to 19 (its HELIX record; the last turn is wider); nearly all residues lie in the regions.
            let f = try MMCIFFormat.parse(String(contentsOf: testDataURL("io/mmcif_1crn.cif"), encoding: .utf8))
            var at: [Int: [String: Vec3]] = [:], names: [Int: String] = [:]
            for (a, r) in zip(f.pdb.models[0].atoms, f.pdb.atomRecords[0]) { at[r.resSeq, default: [:]][r.name] = a.position; names[r.resSeq] = r.resName }
            var inside = 0
            for k in 2...45 {
                let p = at[k - 1]!, q = at[k]!, n = at[k + 1]!
                let phi = VecMath.dihedral(p["C"]!, q["N"]!, q["CA"]!, q["C"]!), psi = VecMath.dihedral(q["N"]!, q["CA"]!, q["C"]!, n["N"]!)
                if (8...16).contains(k) { try expect((-90)...(-45) ~= phi && (-65)...(-20) ~= psi, "residue \(k): \(phi), \(psi)") }
                if Ramachandran.gridLevel(phi: phi, psi: psi, Ramachandran.kind(names[k]!, next: names[k + 1]!)) > 0 { inside += 1 }
            }
            try expect(inside >= 42, "\(inside) of 44 residues inside the regions")
        },
        Check("core.ramachandran.regions") {
            // α-helix, polyproline II and the antiparallel strand are free of contacts; the left-handed helix is close to them.
            for (phi, psi, least) in [(-57.0, -47.0, 2), (-78, 149, 2), (-139, 135, 1), (57, 47, 1)] {
                try expect(Ramachandran.level(phi: phi, psi: psi, .general) >= least, "\(phi), \(psi)")
            }
            for (phi, psi) in [(0.0, 0.0), (0, 180), (90, -90), (120, 120), (-120, -120)] { try expect(Ramachandran.level(phi: phi, psi: psi, .general) == 0, "\(phi), \(psi)") }
            // Glycine is not chiral: its map is symmetric about the centre, and larger than the others.
            func area(_ k: RamachandranClass) -> Int { Ramachandran.grids[k]!.reduce(0) { $0 + $1.filter { $0 != "0" }.count } }
            for phi in stride(from: -177.5, to: 180, by: 10) { for psi in stride(from: -177.5, to: 180, by: 10) {
                try expect(Ramachandran.level(phi: phi, psi: psi, .glycine) == Ramachandran.level(phi: -phi, psi: -psi, .glycine), "\(phi), \(psi)")
                // The ring of proline holds φ near -65; every place free for alanine is free for glycine.
                if phi > -30 || phi < -120 { try expect(Ramachandran.level(phi: phi, psi: psi, .proline) == 0, "proline \(phi), \(psi)") }
                try expect(Ramachandran.level(phi: phi, psi: psi, .glycine) >= Ramachandran.level(phi: phi, psi: psi, .general), "\(phi), \(psi)")
            } }
            try expect(area(.glycine) > area(.general) && area(.general) > area(.preProline), "\(RamachandranClass.allCases.map(area))")
            // The grid and the angles agree, also at ±180.
            try expect(Ramachandran.gridLevel(phi: -57, psi: -47, .general) == 2 && Ramachandran.gridLevel(phi: 180, psi: 180, .glycine) == Ramachandran.gridLevel(phi: -180, psi: -180, .glycine))
        },
    ]
}
