import Foundation
import MolCore

// Sequences of proteins and nucleic acids: what a file says about its polymers besides the atoms (the full sequence with
// residues that were not resolved, molecule names, modified residues), one-letter codes, and the alignment of the residues
// that have atoms with the full sequence. PDB: SEQRES, MODRES, COMPND, HETNAM and REMARK 465 (wwPDB format guide 3.3);
// PDBx/mmCIF: _pdbx_poly_seq_scheme or _entity_poly_seq, _entity, _chem_comp and _pdbx_struct_mod_residue.

/// One residue of a chain's full sequence.
public struct StatedResidue: Sendable, Equatable, Hashable {
    public var name: String
    /// Number in the author's scheme, when the file gives one (also for residues without atoms).
    public var seq: Int?
    public var iCode: String
    public init(name: String, seq: Int? = nil, iCode: String = "") { self.name = name; self.seq = seq; self.iCode = iCode }
}

/// The polymers of a PDB or mmCIF file, by author chain.
public struct PolymerInfo: Sendable, Equatable {
    public var entryID = ""
    public var sequences: [String: [StatedResidue]] = [:]
    /// Unresolved residues listed in REMARK 465, in file order (PDB only: mmCIF numbers them in `sequences`).
    public var unresolved: [String: [StatedResidue]] = [:]
    /// Molecule name of a chain ("HEMOGLOBIN (DEOXY) (ALPHA CHAIN)").
    public var descriptions: [String: String] = [:]
    /// Standard residue a modified one derives from (MSE → MET).
    public var parents: [String: String] = [:]
    /// Names of ligands and modified residues by component id.
    public var compounds: [String: String] = [:]
    public init() {}

    public static func parsePDB(_ text: String) -> PolymerInfo {
        var out = PolymerInfo()
        var compnd = "", missingTable = false
        func field(_ b: [UInt8], _ from: Int, _ to: Int) -> String {
            guard from <= b.count else { return "" }
            return String(decoding: b[(from - 1)..<min(to, b.count)], as: UTF8.self).trimmingCharacters(in: .whitespaces)
        }
        text.enumerateLines { line, stop in
            if line.hasPrefix("ATOM  ") || line.hasPrefix("HETATM") { stop = true; return }
            if line.hasPrefix("SEQRES") {
                let b = Array(line.utf8)
                out.sequences[field(b, 12, 12), default: []] += field(b, 20, 70).split(separator: " ").map { StatedResidue(name: String($0)) }
            } else if line.hasPrefix("MODRES") {
                let b = Array(line.utf8)
                let name = field(b, 13, 15), parent = field(b, 25, 27)
                if !name.isEmpty, !parent.isEmpty, name != parent { out.parents[name] = parent }
            } else if line.hasPrefix("COMPND") {
                compnd += " " + field(Array(line.utf8), 11, 80)
            } else if line.hasPrefix("HETNAM") {
                let b = Array(line.utf8)
                let id = field(b, 12, 14), more = !field(b, 9, 10).isEmpty
                guard !id.isEmpty else { return }
                let part = field(b, 16, 70)
                // A name broken after a hyphen or bracket goes on without a space.
                if more, let old = out.compounds[id] { out.compounds[id] = old + (old.hasSuffix("-") || old.hasSuffix(",") ? "" : " ") + part }
                else { out.compounds[id] = part }
            } else if line.hasPrefix("HEADER") {
                out.entryID = field(Array(line.utf8), 63, 66)
            } else if line.hasPrefix("REMARK 465") {
                if line.contains("RES C SSSEQI") { missingTable = true; return }
                guard missingTable else { return }
                let t = line.dropFirst(10).split(separator: " ").map(String.init)
                guard t.count >= 3, t[t.count - 2].count == 1, let (n, ic) = residueNumber(t[t.count - 1]) else { return }
                out.unresolved[t[t.count - 2], default: []].append(StatedResidue(name: t[t.count - 3], seq: n, iCode: ic))
            }
        }
        var molecule = ""
        for token in compnd.split(separator: ";") {
            guard let colon = token.firstIndex(of: ":") else { continue }
            let key = token[..<colon].trimmingCharacters(in: .whitespaces), v = token[token.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            switch key {
            case "MOL_ID": molecule = ""
            case "MOLECULE": molecule = v
            case "CHAIN": for c in v.split(whereSeparator: { $0 == "," || $0 == " " }) { out.descriptions[String(c)] = molecule }
            default: break
            }
        }
        return out
    }

    /// "42" or "42A".
    static func residueNumber(_ s: String) -> (Int, String)? {
        if let n = Int(s) { return (n, "") }
        guard let l = s.last, l.isLetter, let n = Int(s.dropLast()) else { return nil }
        return (n, String(l))
    }
}

public enum PolymerSequence {
    /// One-letter codes of the standard residues (IUPAC-IUB 1983; U and O for selenocysteine and pyrrolysine).
    static let letters: [String: Character] = [
        "ALA": "A", "ARG": "R", "ASN": "N", "ASP": "D", "CYS": "C", "GLN": "Q", "GLU": "E", "GLY": "G", "HIS": "H", "ILE": "I",
        "LEU": "L", "LYS": "K", "MET": "M", "PHE": "F", "PRO": "P", "SER": "S", "THR": "T", "TRP": "W", "TYR": "Y", "VAL": "V",
        "SEC": "U", "PYL": "O", "ASX": "B", "GLX": "Z", "UNK": "X",
        // Protonation states and program-specific names of standard residues.
        "HID": "H", "HIE": "H", "HIP": "H", "HSD": "H", "HSE": "H", "HSP": "H", "ASH": "D", "GLH": "E", "LYN": "K", "ARN": "R",
        "CYX": "C", "CYM": "C",
        "DA": "A", "DC": "C", "DG": "G", "DT": "T", "DU": "U", "DI": "I", "A": "A", "C": "C", "G": "G", "U": "U", "T": "T", "I": "I",
        "ADE": "A", "CYT": "C", "GUA": "G", "THY": "T", "URA": "U", "RA": "A", "RC": "C", "RG": "G", "RU": "U", "N": "N", "DN": "N",
    ]
    /// Parents of common modified residues (wwPDB Chemical Component Dictionary, mon_nstd_parent_comp_id), for files that
    /// don't name them.
    static let commonParents: [String: String] = [
        "MSE": "MET", "FME": "MET", "SEP": "SER", "TPO": "THR", "PTR": "TYR", "TYS": "TYR", "HYP": "PRO", "MLY": "LYS", "M3L": "LYS",
        "MLZ": "LYS", "ALY": "LYS", "KCX": "LYS", "LLP": "LYS", "CSO": "CYS", "CSD": "CYS", "CME": "CYS", "OCS": "CYS", "CSX": "CYS",
        "CAS": "CYS", "PCA": "GLN", "CGU": "GLU", "AIB": "ALA", "NLE": "LEU", "DAL": "ALA", "DAR": "ARG", "DLE": "LEU", "DVA": "VAL",
        "DTR": "TRP", "DPN": "PHE", "DPR": "PRO", "DSN": "SER", "DLY": "LYS", "DTY": "TYR",
        "DSG": "ASN", "DAS": "ASP", "DCY": "CYS", "DGN": "GLN", "DGL": "GLU", "DHI": "HIS", "DIL": "ILE", "MED": "MET", "DTH": "THR", "HIC": "HIS", "AGM": "ARG",
        "PSU": "U", "H2U": "U", "5MU": "U", "4SU": "U", "OMU": "U", "5MC": "C", "OMC": "C", "2MG": "G", "M2G": "G", "7MG": "G",
        "OMG": "G", "YG": "G", "YYG": "G", "1MA": "A", "6MA": "A", "MA6": "A", "A2M": "A", "5CM": "DC", "5BU": "U", "BRU": "DU", "8OG": "DG",
    ]
    static let nucleotides: Set<String> = [
        "A", "C", "G", "U", "T", "I", "N", "DA", "DC", "DG", "DT", "DU", "DI", "DN", "ADE", "CYT", "GUA", "THY", "URA", "RA", "RC", "RG", "RU",
    ]

    /// Letter of a residue, and whether it is a modified one shown by its parent's letter ("X" without a known parent).
    public static func letter(_ name: String, parents: [String: String] = [:]) -> (letter: Character, modified: Bool) {
        let n = name.uppercased()
        if let l = letters[n] { return (l, false) }
        if let p = parents[n] ?? commonParents[n], let l = letters[p.uppercased()] { return (l, true) }
        return ("X", true)
    }

    public static func isNucleotide(_ name: String, parents: [String: String] = [:]) -> Bool {
        let n = name.uppercased()
        return nucleotides.contains(n) || (parents[n] ?? commonParents[n]).map { nucleotides.contains($0.uppercased()) } ?? false
    }

    /// Index in `stated` of every residue of `observed` (both in chain order), or nil when they are not the same sequence.
    /// The numbering decides first (a jump by n skips n − 1 residues); a file numbered otherwise (chymotrypsin numbering,
    /// insertion codes, renumbered domains) is aligned by its residue names, with gaps preferred where the numbers jump.
    public static func align(_ observed: [StatedResidue], to stated: [StatedResidue]) -> [Int]? {
        let n = observed.count, m = stated.count
        guard n > 0, m >= n else { return nil }
        var step = [Int](repeating: 1, count: n)
        for i in 1..<max(n, 1) {
            let d = (observed[i].seq ?? 0).subtractingReportingOverflow(observed[i - 1].seq ?? 0)
            step[i] = d.overflow || d.partialValue < 1 ? 1 : d.partialValue
        }
        let allowed = n / 50   // point differences (microheterogeneity)
        let expected = (observed[0].seq ?? 1) - 1
        var best: (start: Int, misses: Int)?
        for start in 0...(m - n) {
            var j = start, misses = 0, fits = true
            for i in 0..<n {
                if i > 0 { if step[i] >= m - j { fits = false; break }; j += step[i] }
                if stated[j].name != observed[i].name { misses += 1; if misses > min(allowed, best?.misses ?? allowed) { fits = false; break } }
            }
            guard fits else { continue }
            if let b = best, (b.misses, abs(b.start - expected)) <= (misses, abs(start - expected)) { continue }
            best = (start, misses)
        }
        if let b = best {
            var j = b.start
            return (0..<n).map { i in if i > 0 { j += step[i] }; return j }
        }
        return alignByName(observed, to: stated, step: step)
    }

    /// Global alignment that places every observed residue (match +10, mismatch −15; opening a gap costs 2 where the
    /// numbers jump and 40 where they run on; gaps at the ends are free).
    private static func alignByName(_ o: [StatedResidue], to s: [StatedResidue], step: [Int]) -> [Int]? {
        let n = o.count, m = s.count
        guard n * m <= 60_000_000 else { return nil }
        let low = Int32.min / 2, w = m + 1
        // Per cell: bit 0: the match came from a gap; bit 1: the gap was opened here.
        var trace = [UInt8](repeating: 0, count: (n + 1) * w)
        var match = [Int32](repeating: low, count: w), gap = [Int32](repeating: 0, count: w)
        match[0] = 0; gap[0] = low
        if m > 0 { trace[1] = 2 }
        for i in 1...n {
            var newMatch = [Int32](repeating: low, count: w), newGap = [Int32](repeating: low, count: w)
            let open: Int32 = i == n ? 0 : (step[i] == 1 ? 40 : 2)
            for j in 1..<w {
                var t: UInt8 = 0
                let a = match[j - 1], b = gap[j - 1]
                if b > a { t = 1 }
                let from = max(a, b)
                if from > low { newMatch[j] = from + (s[j - 1].name == o[i - 1].name ? 10 : -15) }
                let opened = newMatch[j - 1] > low ? newMatch[j - 1] - open : low, extended = newGap[j - 1]
                if opened >= extended { t |= 2 }
                newGap[j] = max(opened, extended)
                trace[i * w + j] = t
            }
            match = newMatch; gap = newGap
        }
        guard max(match[m], gap[m]) > low else { return nil }
        var out = [Int](repeating: 0, count: n), i = n, j = m, inGap = gap[m] > match[m]
        while i > 0 {
            guard j > 0 else { return nil }
            let t = trace[i * w + j]
            if inGap { inGap = t & 2 == 0; j -= 1 } else { out[i - 1] = j - 1; inGap = t & 1 == 1; i -= 1; j -= 1 }
        }
        let same = (0..<n).filter { o[$0].name == s[out[$0]].name }.count
        return same * 10 >= n * 8 ? out : nil
    }

    /// `stated` with a number on every residue: those of `observed` (placed by `align`), the file's own list of unresolved
    /// residues where it fits, else counted on from the neighbours.
    public static func numbered(_ stated: [StatedResidue], observed: [StatedResidue], at: [Int], unresolved: [StatedResidue]) -> [StatedResidue] {
        var out = stated, has = [Bool](repeating: false, count: stated.count)
        for (k, j) in at.enumerated() where out.indices.contains(j) { out[j].seq = observed[k].seq; out[j].iCode = observed[k].iCode; has[j] = true }
        let missing = out.indices.filter { !has[$0] }
        if missing.count == unresolved.count, zip(missing, unresolved).allSatisfy({ out[$0].name == $1.name }) {
            for (j, u) in zip(missing, unresolved) { out[j].seq = u.seq; out[j].iCode = u.iCode }
            return out
        }
        for j in out.indices where !has[j] && out[j].seq == nil { if j > 0, let p = out[j - 1].seq { out[j].seq = p + 1 } }
        for j in out.indices.reversed() where out[j].seq == nil { if j + 1 < out.count, let q = out[j + 1].seq { out[j].seq = q - 1 } }
        return out
    }
}
