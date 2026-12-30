import Foundation

/// The residue an atom belongs to, for structures built here (peptides, nucleic acids, solvent boxes). A document opened from a
/// PDB or mmCIF file has its residues in the file instead. A class, so that an atom carries one pointer and shares it with the
/// rest of its residue.
public final class ResidueTag: Sendable, Hashable, Codable {
    /// PDB residue name ("ALA", "DA", "HOH").
    public let name: String
    public let chain: String
    public let seq: Int

    public init(name: String, chain: String, seq: Int) { self.name = name; self.chain = chain; self.seq = seq }

    public static func == (a: ResidueTag, b: ResidueTag) -> Bool {
        a === b || (a.seq == b.seq && a.name == b.name && a.chain == b.chain)
    }
    public func hash(into h: inout Hasher) { h.combine(name); h.combine(chain); h.combine(seq) }
}

extension Molecule {
    /// The residue of every atom; a hydrogen without one (added later) takes that of the atom it is on. Nil without any residue.
    public func residueTags() -> [ResidueTag?]? {
        guard atoms.contains(where: { $0.residue != nil }) else { return nil }
        var out = atoms.map(\.residue)
        for b in bonds where b.a < atoms.count && b.b < atoms.count {
            if atoms[b.a].atomicNumber == 1, out[b.a] == nil { out[b.a] = atoms[b.b].residue }
            if atoms[b.b].atomicNumber == 1, out[b.b] == nil { out[b.b] = atoms[b.a].residue }
        }
        return out
    }
}
