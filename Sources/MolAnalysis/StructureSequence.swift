import Foundation
import simd
import MolCore
import MolIO

/// The residues, ligands and waters of a structure with their atoms.
public struct ResidueTable: Sendable {
    public var name: [String] = [], chain: [String] = [], seq: [Int] = [], iCode: [String] = [], water: [Bool] = []
    /// Per atom: its residue (-1: none).
    public var atomGroup: [Int]
    /// Per residue: its atoms.
    public var atoms: [[Int]] = []
    /// Per atom: its name in the file ("NE2"); empty when unknown.
    public var atomNames: [String]
    /// The residues come from the file's records, not from the bonds.
    public var fromFile = false
    var labelSeq: [Int?] = [], polymer: [Bool?] = []

    /// "HEM 142 A".
    public func label(_ k: Int) -> String { "\(name[k]) \(seq[k])\(iCode[k])\(chain[k].isEmpty ? "" : " " + chain[k])" }

    init(_ m: Molecule, records: [PDBProteinRecords.AtomRecord]?, protein: ProteinStructure) {
        let n = m.atoms.count
        atomGroup = [Int](repeating: -1, count: n)
        atomNames = [String](repeating: "", count: n)
        func add(_ name: String, _ chain: String, _ seq: Int, _ iCode: String, water: Bool) -> Int {
            self.name.append(name); self.chain.append(chain); self.seq.append(seq); self.iCode.append(iCode); self.water.append(water)
            labelSeq.append(nil); polymer.append(nil)
            return self.name.count - 1
        }
        if let records, !records.isEmpty {
            struct Key: Hashable { var chain: String, seq: Int, iCode: String, name: String }
            var at: [Key: Int] = [:]
            let match = ProteinAnalysis.recordMatcher(m, records: records)
            for i in 0..<n {
                guard let k = match(i) else { continue }
                let r = records[k], key = Key(chain: r.chainID, seq: r.resSeq, iCode: r.iCode, name: r.resName)
                let g = at[key] ?? add(r.resName, r.chainID, r.resSeq, r.iCode, water: ProteinAnalysis.waterNames.contains(r.resName.uppercased()))
                at[key] = g
                atomGroup[i] = g; atomNames[i] = r.name
                labelSeq[g] = r.labelSeq; polymer[g] = r.polymer
            }
            fromFile = !name.isEmpty
        }
        if !fromFile {
            // Residues perceived from the bonds; what is left over is water or a ligand, molecule by molecule.
            for r in protein.residues {
                let g = add(r.name, r.chain, r.seq, r.iCode, water: false)
                for a in r.atoms { atomGroup[a] = g }
                polymer[g] = true
            }
            if !protein.residues.isEmpty {
                var count = 0
                for f in m.fragments() where f.allSatisfy({ atomGroup[$0] < 0 }) {
                    let heavy = f.filter { m.atoms[$0].atomicNumber != 1 }
                    guard !heavy.isEmpty else { continue }
                    count += 1
                    let water = heavy.count == 1 && m.atoms[heavy[0]].atomicNumber == 8
                    let g = add(water ? "HOH" : heavy.count == 1 ? Elements.symbol(m.atoms[heavy[0]].atomicNumber).uppercased() : "LIG", "", count, "", water: water)
                    for a in f { atomGroup[a] = g }
                    polymer[g] = false
                }
            }
        }
        // Hydrogens without a record of their own (added later) go with their heavy atom.
        for b in m.bonds where b.a < n && b.b < n {
            if atomGroup[b.a] < 0, m.atoms[b.a].atomicNumber == 1 { atomGroup[b.a] = atomGroup[b.b] }
            else if atomGroup[b.b] < 0, m.atoms[b.b].atomicNumber == 1 { atomGroup[b.b] = atomGroup[b.a] }
        }
        atoms = [[Int]](repeating: [], count: name.count)
        for (i, g) in atomGroup.enumerated() where g >= 0 { atoms[g].append(i) }
    }

    public func atomName(_ i: Int, in m: Molecule) -> String { atomNames[i].isEmpty ? "\(Elements.symbol(m.atoms[i].atomicNumber))\(i + 1)" : atomNames[i] }
}

/// The chains of a structure as sequences, with the residues the experiment didn't resolve.
public struct StructureSequence: Sendable {
    public struct Cell: Sendable, Equatable {
        public var name: String
        public var letter: Character
        /// Shown by the letter of the residue it derives from (MSE: M).
        public var modified = false
        public var seq: Int?
        public var iCode = ""
        /// Index in `residues`; -1: no atoms in the structure.
        public var group = -1
        /// Index in `protein`'s residues; -1: not on the cartoon.
        public var residue = -1
        public var number: String { seq.map { "\($0)\(iCode)" } ?? "?" }
    }
    public enum Kind: String, Sendable { case protein = "Protein", dna = "DNA", rna = "RNA", hybrid = "DNA/RNA" }
    public struct Chain: Sendable, Equatable {
        public var id: String
        public var kind: Kind
        /// Molecule name in the file.
        public var name: String
        /// The file states the full sequence: residues without atoms are its unresolved ones. Otherwise a "·" stands for each
        /// number skipped where the backbone is broken.
        public var full: Bool
        public var cells: [Cell]
        public var missing: Int { cells.reduce(0) { $0 + ($1.group < 0 ? 1 : 0) } }
        /// Residues, without the placeholders of skipped numbers.
        public var count: Int { full ? cells.count : cells.count - missing }
    }
    public struct Ligand: Sendable, Equatable {
        public var group: Int
        public var compound: String?
        public init(group: Int, compound: String?) { self.group = group; self.compound = compound }
    }

    public var atomCount: Int
    public var entryID: String
    public var chains: [Chain]
    public var ligands: [Ligand]
    public var waterCount: Int
    public var residues: ResidueTable
    public var protein: ProteinStructure

    /// Skipped numbers drawn one by one; a longer jump becomes this many.
    static let longestGap = 60

    public init(_ m: Molecule, records: PDBProteinRecords?) {
        let p = ProteinAnalysis.looksLikeProtein(m) || records != nil ? ProteinAnalysis.analyze(m, records: records) : .empty
        let models = records?.models ?? []
        let table = ResidueTable(m, records: models.first { $0.count == m.atoms.count } ?? models.first, protein: p)
        atomCount = m.atoms.count; protein = p; residues = table
        let info = table.fromFile ? records?.polymers ?? PolymerInfo() : PolymerInfo()
        entryID = info.entryID

        var residueOf = [Int](repeating: -1, count: table.name.count)
        for (r, x) in p.residues.enumerated() where x.ca >= 0 && table.atomGroup[x.ca] >= 0 { residueOf[table.atomGroup[x.ca]] = r }
        let starts = Set(p.segments.map(\.lowerBound))   // residues that begin a new piece of backbone
        let stated = info.sequences.mapValues { Set($0.map(\.name)) }
        func inPolymer(_ k: Int) -> Bool {
            if table.water[k] || table.polymer[k] == false { return false }
            let n = table.name[k].uppercased()
            return residueOf[k] >= 0 || PDBResidueBondOrders.standardResidues.contains(n) || ProteinAnalysis.nucleotideNames.contains(n)
                || stated[table.chain[k]]?.contains(table.name[k]) == true
        }
        var order: [String] = [], members: [String: [Int]] = [:]
        ligands = []; waterCount = 0
        for k in table.name.indices {
            if table.water[k] { waterCount += 1 } else if inPolymer(k) {
                if members[table.chain[k]] == nil { order.append(table.chain[k]) }
                members[table.chain[k], default: []].append(k)
            } else { ligands.append(Ligand(group: k, compound: info.compounds[table.name[k]])) }
        }
        func cell(_ k: Int) -> Cell {
            let l = PolymerSequence.letter(table.name[k], parents: info.parents)
            return Cell(name: table.name[k], letter: l.letter, modified: l.modified, seq: table.seq[k], iCode: table.iCode[k], group: k, residue: residueOf[k])
        }
        chains = order.map { chain in
            let groups = members[chain]!
            let observed = groups.map { StatedResidue(name: table.name[$0], seq: table.seq[$0], iCode: table.iCode[$0]) }
            var cells: [Cell] = [], full = false
            if let all = info.sequences[chain], !all.isEmpty {
                let labels = groups.compactMap { table.labelSeq[$0] }
                let rising = labels.count == groups.count && zip(labels, labels.dropFirst()).allSatisfy { $0 < $1 }
                let at = rising && labels[0] >= 1 && labels[labels.count - 1] <= all.count ? labels.map { $0 - 1 } : PolymerSequence.align(observed, to: all)
                if let at {
                    full = true
                    cells = PolymerSequence.numbered(all, observed: observed, at: at, unresolved: info.unresolved[chain] ?? []).map {
                        let l = PolymerSequence.letter($0.name, parents: info.parents)
                        return Cell(name: $0.name, letter: l.letter, modified: l.modified, seq: $0.seq, iCode: $0.iCode)
                    }
                    for (k, j) in zip(groups, at) { cells[j] = cell(k) }
                }
            }
            if !full {
                for (n, k) in groups.enumerated() {
                    if n > 0, residueOf[k] < 0 || starts.contains(residueOf[k]) {
                        let before = table.seq[groups[n - 1]], jump = table.seq[k] - before - 1
                        if jump > 0, jump < 100_000 {
                            for q in 0..<min(jump, Self.longestGap) { cells.append(Cell(name: "", letter: "·", seq: jump <= Self.longestGap ? before + 1 + q : nil)) }
                        }
                    }
                    cells.append(cell(k))
                }
            }
            let named = cells.filter { !$0.name.isEmpty }, nucleic = named.filter { PolymerSequence.isNucleotide($0.name, parents: info.parents) }
            let deoxy = nucleic.filter { ($0.name.count > 1 && $0.name.hasPrefix("D")) || $0.name == "T" || $0.name == "THY" }.count
            let kind: Kind = nucleic.count * 2 <= named.count ? .protein : deoxy == 0 ? .rna : deoxy * 10 >= nucleic.count * 9 ? .dna : .hybrid
            return Chain(id: chain, kind: kind, name: info.descriptions[chain] ?? "", full: full, cells: cells)
        }
    }

    public func secondaryStructure(_ c: Cell) -> SecondaryStructure? { protein.ss.indices.contains(c.residue) ? protein.ss[c.residue] : nil }

    // MARK: Finding

    public struct Hit: Sendable, Equatable { public var chain: Int; public var start: Int; public var length: Int }

    /// Every place a motif occurs, overlapping ones too. Letters as they are, X (also ? or .) for any residue, [ST] for one of
    /// several; T and U are the same letter in nucleic acids. nil: the text is no motif.
    public func find(motif text: String, limit: Int = 2000) -> [Hit]? {
        var pattern: [Set<Character>] = [], group: Set<Character>?   // an empty set: any residue
        for ch in text.uppercased() where !ch.isWhitespace && ch != "-" {
            switch ch {
            case "[" where group == nil: group = []
            case "]": guard let g = group, !g.isEmpty else { return nil }; pattern.append(g); group = nil
            case "X" where group == nil, "?" where group == nil, "." where group == nil: pattern.append([])
            case "A"..."Z": if group != nil { group!.insert(ch) } else { pattern.append([ch]) }
            default: return nil
            }
        }
        guard group == nil, !pattern.isEmpty else { return nil }
        var hits: [Hit] = []
        for (c, chain) in chains.enumerated() where chain.cells.count >= pattern.count {
            let sets = chain.kind == .protein ? pattern : pattern.map { $0.contains("T") || $0.contains("U") ? $0.union(["T", "U"]) : $0 }
            for i in 0...(chain.cells.count - sets.count) {
                if sets.indices.allSatisfy({ let l = chain.cells[i + $0].letter; return l != "·" && (sets[$0].isEmpty || sets[$0].contains(l)) }) {
                    hits.append(Hit(chain: c, start: i, length: sets.count))
                    if hits.count >= limit { return hits }
                }
            }
        }
        return hits
    }

    /// Residues with a number: "87", "A:87", "A 87".
    public func find(number text: String) -> [Hit]? {
        let words = text.split { $0 == ":" || $0 == " " }.map(String.init)
        guard let last = words.last, words.count <= 2, last.contains(where: \.isNumber), last.allSatisfy({ $0.isNumber || $0.isLetter || $0 == "-" }),
              last.first!.isNumber || last.first == "-" else { return nil }
        var hits: [Hit] = []
        for (c, chain) in chains.enumerated() where words.count == 1 || chain.id.uppercased() == words[0].uppercased() {
            for (i, x) in chain.cells.enumerated() where x.seq != nil && x.number.uppercased() == last.uppercased() { hits.append(Hit(chain: c, start: i, length: 1)) }
        }
        return hits
    }

    // MARK: FASTA

    /// Whole chains, or the runs of `selected` residues. Numbers skipped without a full sequence become "-".
    public func fasta(source: String, chains only: [Chain]? = nil, selected: Set<Int>? = nil) -> String {
        var out: [String] = []
        func record(_ ch: Chain, _ a: Int, _ b: Int, part: Bool) {
            let head = [source, "Chain \(ch.id.isEmpty ? "?" : ch.id)", ch.name, part ? "residues \(ch.cells[a].number)-\(ch.cells[b].number)" : ""]
            out.append(">" + head.filter { !$0.isEmpty }.joined(separator: "|"))
            let letters = ch.cells[a...b].map { $0.letter == "·" ? "-" : $0.letter }
            for i in stride(from: 0, to: letters.count, by: 60) { out.append(String(letters[i..<min(i + 60, letters.count)])) }
        }
        for ch in only ?? chains where !ch.cells.isEmpty {
            guard let selected else { record(ch, 0, ch.cells.count - 1, part: false); continue }
            var a = -1
            for i in 0...ch.cells.count {
                let on = i < ch.cells.count && ch.cells[i].group >= 0 && selected.contains(ch.cells[i].group)
                if on, a < 0 { a = i }
                if !on, a >= 0 { record(ch, a, i - 1, part: a > 0 || i < ch.cells.count); a = -1 }
            }
        }
        return out.isEmpty ? "" : out.joined(separator: "\n") + "\n"
    }
}
