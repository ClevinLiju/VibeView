import Foundation
import MolCore
import MolBuild
import MolSIMD

// protein.ramachandran {docId} → {residues: [{phi, psi, kind: general|glycine|proline|preProline, level: 0…2, mirrored, chain, seq, iCode, name,
//   atoms: [C before, N, CA, C, N after]}], step, regions: {general: [72 strings of 72 digits, ψ and φ from -180], …}}
// Residues with both angles only: none at chain ends, breaks, or without a backbone atom. The regions are computed from atom contacts
// (MolCore/Ramachandran.swift). `mirrored`: a D-amino acid, whose level is that of its mirror image.

enum RamachandranPlot {
    static func build(_ m: Molecule, path: String?, cancelled: () -> Bool) -> JSON? {
        guard let s = SecondaryStructure.analyze(m, pdbPath: path, model: 0, mode: "file", cancelled: cancelled) else { return nil }
        func ints(_ k: String) -> [Int] { s[k]?.arrayValue?.map { $0.intValue ?? -1 } ?? [] }
        func strings(_ k: String) -> [String] { s[k]?.arrayValue?.map { $0.stringValue ?? "" } ?? [] }
        let n = ints("n"), ca = ints("ca"), c = ints("c"), seq = ints("seq"), names = strings("name"), chains = strings("chain"), codes = strings("iCode")
        let count = ca.count - (s["nucleotideCount"]?.intValue ?? 0)
        let parent = Dictionary(uniqueKeysWithValues: PeptideBuilder.mirrorNames.filter { $0.key != $0.value }.map { ($0.value, $0.key) })
        var out: [JSON] = []
        for segment in s["segments"]?.arrayValue ?? [] {
            guard let a = segment.arrayValue?.first?.intValue, let b = segment.arrayValue?.last?.intValue, b <= count, b - a >= 3 else { continue }
            for r in (a + 1)..<(b - 1) {
                let atoms = [c[r - 1], n[r], ca[r], c[r], n[r + 1]]
                guard atoms.allSatisfy(m.atoms.indices.contains) else { continue }
                let p = atoms.map { m.atoms[$0].position }
                let phi = VecMath.dihedral(p[0], p[1], p[2], p[3]), psi = VecMath.dihedral(p[1], p[2], p[3], p[4])
                let mirrored = parent[names[r]] != nil, sign = mirrored ? -1.0 : 1.0
                let kind = Ramachandran.kind(parent[names[r]] ?? names[r], next: parent[names[r + 1]] ?? names[r + 1])
                out.append(obj(["phi": phi, "psi": psi, "kind": kind.rawValue, "level": Ramachandran.gridLevel(phi: sign * phi, psi: sign * psi, kind), "mirrored": mirrored,
                                "chain": chains[r], "seq": seq[r], "iCode": codes[r], "name": names[r], "atoms": atoms]))
            }
        }
        var regions: [String: JSON] = [:]
        for (k, rows) in Ramachandran.grids { regions[k.rawValue] = rows.json }
        return obj(["residues": JSON.array(out), "step": Ramachandran.step, "regions": JSON.object(regions)])
    }
}

extension Engine {
    func proteinRamachandran(_ p: Params) async throws -> JSON {
        let d = try await store.get(try p.docId())
        let path = d.format == .pdb || d.format == .pdbqt ? d.path : nil
        return try await Offload.run(AsyncCapture(Unchecked((d.molecule, path)))) { box, cancelled -> JSON? in
            RamachandranPlot.build(box.value.value.0, path: box.value.value.1, cancelled: cancelled)
        }
    }
}
