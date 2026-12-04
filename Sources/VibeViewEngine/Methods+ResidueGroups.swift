import Foundation
import MolCore

// Residue identity of every atom, for residue hover names and residue focus (port of macOS MolRender
// ResidueFocus.swift ResidueTag). Returned by analysis.secondaryStructure as "groups":
//   name/chain/seq/iCode: one entry per residue group (amino acids, ligands and waters alike),
//   water: true for water groups,
//   atomGroup: group index of every atom (-1 when the atom has no residue).
// From a PDB file a group is a run of consecutive ATOM/HETATM records with the same chain, number, insertion code
// and name (the PDB convention, as in fromRecords); otherwise only the residues perceived from the bond graph.

extension SecondaryStructure {
    static func residueGroups(_ m: Molecule, records: [AtomRecord]?, residues: [Residue]) -> JSON {
        var names: [String] = [], chains: [String] = [], seqs: [Int] = [], iCodes: [String] = [], water: [Bool] = []
        var atomGroup = [Int](repeating: -1, count: m.atoms.count)
        if let records, !records.isEmpty {
            var byPos: [Int64: Int] = [:]
            byPos.reserveCapacity(records.count)
            for (k, a) in records.enumerated() { byPos[posKey(a.position)] = k }
            var run = [Int](repeating: 0, count: records.count)
            var runs = 0
            for k in records.indices {
                if k > 0 {
                    let a = records[k - 1], b = records[k]
                    if a.resSeq != b.resSeq || a.chainID != b.chainID || a.iCode != b.iCode || a.resName != b.resName { runs += 1 }
                }
                run[k] = runs
            }
            var groupOfRun = [Int](repeating: -1, count: runs + 1)
            for (i, a) in m.atoms.enumerated() {
                guard let k = byPos[posKey(a.position)] else { continue }
                let g = run[k]
                if groupOfRun[g] < 0 {
                    let r = records[k]
                    groupOfRun[g] = names.count
                    names.append(r.resName); chains.append(r.chainID); seqs.append(r.resSeq); iCodes.append(r.iCode)
                    water.append(waterNames.contains(r.resName.uppercased()))
                }
                atomGroup[i] = groupOfRun[g]
            }
        } else {
            for r in residues {
                let g = names.count
                names.append(r.name); chains.append(r.chain); seqs.append(r.seq); iCodes.append(r.iCode); water.append(false)
                for a in r.atoms where a < atomGroup.count { atomGroup[a] = g }
            }
        }
        return obj(["name": names, "chain": chains, "seq": seqs, "iCode": iCodes, "water": water, "atomGroup": atomGroup])
    }
}
