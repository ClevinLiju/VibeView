import Foundation
import MolCore
import MolIO
import MolSIMD

// protein.sequence {docId}: the chains of a structure as sequences, for the sequence viewer (sequence-viewer.js).
//   {atomCount, entry, chains: [{id, kind: protein|dna|rna|hybrid, name, full, letters, names, seq, iCode, group, residue, ss,
//    modified}], ligands: [{group, name, compound, chain, seq, iCode, atoms}], waters: [{chain, count, groups}]}
// One entry per residue: `letters` and `ss` are strings (ss "-" for residues without atoms), `group` indexes
// analysis.secondaryStructure's `groups` and `residue` its residue arrays (-1: no atoms / not on the cartoon). `full`: the
// file states the full sequence, so residues without atoms are its unresolved ones; otherwise a "·" stands for each number
// skipped where the backbone is broken.

enum ProteinSequence {
    struct Cell { var name: String; var letter: Character; var modified = false; var seq: Int?; var iCode = ""; var group = -1; var residue = -1; var ss: Character = "-" }
    /// Skipped numbers drawn one by one; a longer jump becomes this many.
    static let longestGap = 60

    static func build(_ m: Molecule, pdbPath: String?, cancelled: () -> Bool) -> JSON? {
        guard let s = SecondaryStructure.analyze(m, pdbPath: pdbPath, model: 0, mode: "auto", cancelled: cancelled) else { return nil }
        func strings(_ j: JSON?) -> [String] { j?.arrayValue?.map { $0.stringValue ?? "" } ?? [] }
        func ints(_ j: JSON?) -> [Int] { j?.arrayValue?.map { $0.intValue ?? 0 } ?? [] }
        let g = s["groups"]
        let names = strings(g?["name"]), chains = strings(g?["chain"]), seqs = ints(g?["seq"]), iCodes = strings(g?["iCode"])
        let water = g?["water"]?.arrayValue?.map { $0.boolValue ?? false } ?? []
        let atomGroup = ints(g?["atomGroup"]), ca = ints(s["ca"]), ss = Array(s["ss"]?.stringValue ?? "")
        let fromFile = s["residueSource"]?.stringValue == "file"
        var atomsIn = [Int](repeating: 0, count: names.count)
        for k in atomGroup where k >= 0 { atomsIn[k] += 1 }
        var residueOf = [Int](repeating: -1, count: names.count)
        for (r, a) in ca.enumerated() where a >= 0 && a < atomGroup.count && atomGroup[a] >= 0 { residueOf[atomGroup[a]] = r }
        let segments = s["segments"]?.arrayValue?.compactMap { $0.arrayValue?.first?.intValue } ?? []
        let starts = Set(segments)   // residues that begin a new piece of backbone

        let entry = fromFile ? pdbPath.flatMap { PDBCache.shared.get($0, assembly: m.assembly) } : nil
        let info = entry?.polymers ?? PolymerInfo()
        // Whether each group belongs to its chain's polymer, and its place there (mmCIF).
        var inPolymer = [Bool?](repeating: nil, count: names.count), labelSeq = [Int?](repeating: nil, count: names.count)
        if let records = entry?.models.first {
            let recordOf = SecondaryStructure.recordOfAtoms(m, records)
            for (i, k) in atomGroup.enumerated() where k >= 0 && recordOf[i] >= 0 { inPolymer[k] = records[recordOf[i]].polymer; labelSeq[k] = records[recordOf[i]].labelSeq }
        }
        var statedNames: [String: Set<String>] = [:]
        for (c, list) in info.sequences { statedNames[c] = Set(list.map(\.name)) }
        func isResidue(_ k: Int) -> Bool {
            if water[k] || inPolymer[k] == false { return false }
            return residueOf[k] >= 0 || PDBResidueBondOrders.standardResidues.contains(names[k].uppercased())
                || SecondaryStructure.nucleotideNames.contains(names[k].uppercased()) || statedNames[chains[k]]?.contains(names[k]) == true
        }

        var order: [String] = [], members: [String: [Int]] = [:], ligands: [JSON] = [], waters: [String: [Int]] = [:], waterOrder: [String] = []
        for k in names.indices {
            if water[k] { if waters[chains[k]] == nil { waterOrder.append(chains[k]) }; waters[chains[k], default: []].append(k); continue }
            if isResidue(k) { if members[chains[k]] == nil { order.append(chains[k]) }; members[chains[k], default: []].append(k); continue }
            ligands.append(obj(["group": k, "name": names[k], "compound": info.compounds[names[k]], "chain": chains[k], "seq": seqs[k], "iCode": iCodes[k], "atoms": atomsIn[k]]))
        }
        if cancelled() { return nil }

        func cell(_ k: Int) -> Cell {
            let l = PolymerSequence.letter(names[k], parents: info.parents), r = residueOf[k]
            return Cell(name: names[k], letter: l.letter, modified: l.modified, seq: seqs[k], iCode: iCodes[k], group: k, residue: r, ss: r >= 0 && r < ss.count ? ss[r] : "L")
        }
        var out: [JSON] = []
        for chain in order {
            let groups = members[chain]!
            let observed = groups.map { StatedResidue(name: names[$0], seq: seqs[$0], iCode: iCodes[$0]) }
            var cells: [Cell] = [], full = false
            if let stated = info.sequences[chain], !stated.isEmpty {
                let labels = groups.compactMap { labelSeq[$0] }
                let at: [Int]?
                if labels.count == groups.count, zip(labels, labels.dropFirst()).allSatisfy({ $0 < $1 }), labels.first! >= 1, labels.last! <= stated.count { at = labels.map { $0 - 1 } } else { at = PolymerSequence.align(observed, to: stated) }
                if let at {
                    full = true
                    cells = PolymerSequence.numbered(stated, observed: observed, at: at, unresolved: info.unresolved[chain] ?? []).map {
                        let l = PolymerSequence.letter($0.name, parents: info.parents)
                        return Cell(name: $0.name, letter: l.letter, modified: l.modified, seq: $0.seq, iCode: $0.iCode)
                    }
                    for (k, j) in zip(groups, at) { cells[j] = cell(k) }
                }
            }
            if !full {
                for (n, k) in groups.enumerated() {
                    if n > 0, residueOf[k] < 0 || starts.contains(residueOf[k]) {
                        let jump = seqs[k] - seqs[groups[n - 1]] - 1
                        if jump > 0, jump < 100_000 {
                            for q in 0..<min(jump, longestGap) { cells.append(Cell(name: "", letter: "·", seq: jump <= longestGap ? seqs[groups[n - 1]] + 1 + q : nil)) }
                        }
                    }
                    cells.append(cell(k))
                }
            }
            let nucleic = cells.filter { PolymerSequence.isNucleotide($0.name, parents: info.parents) }
            let deoxy = nucleic.filter { ($0.name.count > 1 && $0.name.hasPrefix("D")) || $0.name == "T" || $0.name == "THY" }.count
            let kind = nucleic.count * 2 <= cells.filter({ !$0.name.isEmpty }).count ? "protein" : deoxy == 0 ? "rna" : deoxy * 10 >= nucleic.count * 9 ? "dna" : "hybrid"
            out.append(obj([
                "id": chain, "kind": kind, "name": info.descriptions[chain], "full": full, "letters": String(cells.map(\.letter)), "names": cells.map(\.name),
                "seq": JSON.array(cells.map { $0.seq.map { .number(Double($0)) } ?? .null }), "iCode": cells.contains { !$0.iCode.isEmpty } ? cells.map(\.iCode).json : JSON.null,
                "group": cells.map(\.group), "residue": cells.map(\.residue), "ss": String(cells.map(\.ss)),
                "modified": cells.indices.filter { cells[$0].modified && !cells[$0].name.isEmpty },
            ]))
        }
        return obj([
            "atomCount": m.atoms.count, "entry": info.entryID, "chains": JSON.array(out), "ligands": JSON.array(ligands),
            "waters": JSON.array(waterOrder.map { obj(["chain": $0, "count": waters[$0]!.count, "groups": waters[$0]!]) }),
        ])
    }
}

extension Engine {
    func proteinSequence(_ p: Params) async throws -> JSON {
        let d = try await store.get(try p.docId())
        let path = d.format == .pdb || d.format == .pdbqt ? d.path : nil
        return try await Offload.run(AsyncCapture(Unchecked((d.molecule, path)))) { box, cancelled -> JSON? in
            ProteinSequence.build(box.value.value.0, pdbPath: box.value.value.1, cancelled: cancelled)
        }
    }
}
