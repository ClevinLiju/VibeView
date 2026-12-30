import Foundation
import MolCore

/// Alternate locations of a PDB or mmCIF file as disorder: every residue with more than one altLoc label is an assembly, its
/// labels are the components. The conformer `PDBFormat.preferredAltLocs` keeps is the one shown.
enum AltLocs {
    /// `atoms` and `recs`: every atom of the file; `keep`: those shown. Returns these, tagged, and the others.
    static func split(_ atoms: [Atom], _ recs: [PDBAtomRecord], keep: [Int]) -> (atoms: [Atom], disorder: Disorder?) {
        struct Key: Hashable { var chain: String, seq: Int, icode: String }
        struct Residue { var name: String; var labels: [String] = []; var occupancy: [String: (sum: Double, n: Int)] = [:]; var sites: [String] = []; var shown = "" }
        let kept = Set(keep)
        var residues: [Key: Residue] = [:], order: [Key] = []
        func key(_ r: PDBAtomRecord) -> Key { Key(chain: r.chainID, seq: r.resSeq, icode: r.iCode) }
        for (i, r) in recs.enumerated() where !r.altLoc.isEmpty {
            let k = key(r)
            if residues[k] == nil { order.append(k); residues[k] = Residue(name: "\(r.resName) \(r.chainID)\(r.resSeq)\(r.iCode)") }
            if residues[k]!.occupancy[r.altLoc] == nil { residues[k]!.labels.append(r.altLoc) }
            let o = residues[k]!.occupancy[r.altLoc] ?? (0, 0)
            residues[k]!.occupancy[r.altLoc] = (o.sum + r.occupancy, o.n + 1)
            if kept.contains(i) { residues[k]!.shown = r.altLoc }
            if !residues[k]!.sites.contains(r.name) { residues[k]!.sites.append(r.name) }
        }
        var list: [Disorder.Assembly] = [], id: [Key: Int] = [:]
        for k in order {
            let r = residues[k]!
            guard r.labels.count > 1, let major = r.labels.firstIndex(of: r.shown) else { continue }
            id[k] = list.count
            list.append(.init(name: r.name, sites: r.sites.prefix(4).joined(separator: ", ") + (r.sites.count > 4 ? " …" : ""),
                              components: r.labels.map { l in .init(name: l, occupancy: r.occupancy[l]!.sum / Double(r.occupancy[l]!.n)) }, major: major))
        }
        var tag: ResidueTag?   // shared by the atoms of one residue
        func atom(_ i: Int, id n: Int) -> Atom {
            var a = atoms[i]
            a.id = n
            guard let k = id[key(recs[i])], let c = residues[key(recs[i])]!.labels.firstIndex(of: recs[i].altLoc) else { return a }
            a.disorder = DisorderTag(assembly: k, component: c)
            return a
        }
        let shown = keep.enumerated().map { atom($1, id: $0) }
        guard !list.isEmpty else { return (shown, nil) }
        var hidden: [Atom] = []
        for i in atoms.indices where !kept.contains(i) {
            var a = atom(i, id: i)
            guard a.disorder != nil else { continue }
            // The records of the file know the conformer shown only.
            let r = recs[i]
            if tag?.seq != r.resSeq || tag?.chain != r.chainID || tag?.name != r.resName { tag = ResidueTag(name: r.resName, chain: r.chainID, seq: r.resSeq) }
            a.residue = tag
            hidden.append(a)
        }
        return (shown, Disorder(assemblies: list, hidden: hidden, lettered: true))
    }

    /// Uiso from the B factors beside given tensors, for the atoms without one. A file without tensors is left alone: its B
    /// factors may be anything (a prediction's confidence).
    static func addIsotropic(_ atoms: inout [Atom], _ recs: [PDBAtomRecord]) {
        guard atoms.contains(where: { $0.displacement != nil }) else { return }
        for i in atoms.indices where atoms[i].displacement == nil && recs[i].tempFactor > 0 { atoms[i].displacement = [recs[i].tempFactor / (8 * Double.pi * Double.pi)] }
    }
}
