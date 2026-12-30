import Foundation
import MolCore
import MolIO
import MolAnalysis
import MolSIMD

// analysis.secondaryStructure: protein residues, backbone atoms and secondary structure for the cartoon view.
//
// Residues come from the PDB file's ATOM/HETATM records when the document was opened from a PDB file (atoms are
// matched to records by their coordinates, so edits that add, delete or reorder atoms keep the residues of the
// untouched atoms). Otherwise the backbone is perceived from the bond graph (N–CA–C(=O) linked by C–N peptide
// bonds). Secondary structure comes from the file's HELIX/SHEET records when present, else from a simplified DSSP
// (backbone N–H···O=C electrostatic H-bond energies, i→i+3/i+4 turns, parallel/antiparallel bridges and ladders).

extension Engine {
    func analysisSecondaryStructure(_ p: Params) async throws -> JSON {
        let d = try await store.get(try p.docId())
        let frame = p.optInt("frame")
        let mol: Molecule
        if let f = frame {
            if f == 0 && d.frames.isEmpty { mol = d.molecule } else {
                guard let fm = d.frame(f) else { throw RPCError.badRequest("frame \(f) is out of range") }
                mol = fm
            }
        } else { mol = d.molecule }
        let mode = p.optString("source") ?? "auto"
        guard ["auto", "file", "computed"].contains(mode) else { throw RPCError.badRequest("source must be auto, file or computed") }
        let pdbPath = d.format == .pdb || d.format == .pdbqt ? d.path : nil
        let input = AsyncCapture(Unchecked((mol, pdbPath, frame ?? 0, mode)))
        let out = try await Offload.run(input) { box, cancelled -> JSON? in
            let (m, path, f, mode) = box.value.value
            return SecondaryStructure.analyze(m, pdbPath: path, model: f, mode: mode, cancelled: cancelled)
        }
        return out
    }
}

enum SecondaryStructure {
    struct Residue {
        var chain: String
        var seq: Int
        var iCode: String
        var name: String
        var n = -1, ca = -1, c = -1, o = -1, h = -1
        var atoms: [Int] = []
        var isProline = false
        /// Nucleotides only: the end of the base (N1 of purines, N3 of pyrimidines). Their `ca`, `c`, `o` are C4', C3', C1'.
        var tip = -1
    }

    struct FileRange { var chain: String; var startSeq: Int; var startICode: String; var endSeq: Int; var endICode: String; var ss: Character }

    static let waterNames: Set<String> = ["HOH", "WAT", "DOD", "H2O", "SOL", "TIP", "TIP3", "TP3", "SPC"]

    // MARK: Entry

    static func analyze(_ m: Molecule, pdbPath: String?, model: Int, mode: String, cancelled: () -> Bool) -> JSON? {
        var residues: [Residue] = []
        var waters: [Int] = []
        var ranges: [FileRange] = []
        var residueSource = "topology"
        var atomChainID = [String?](repeating: nil, count: m.atoms.count)
        var orphanAtoms: [Int] = []
        var assembly: PDBAssembly? = nil
        var nucleotides: [Residue] = [], predicted = false
        var fileRecords: [AtomRecord]? = nil   // residue groups (Methods+ResidueGroups.swift)
        var recordOf: [Int] = []   // record of every atom, -1 without one
        if let path = pdbPath, let parsed = PDBCache.shared.get(path, assembly: m.assembly) {
            ranges = parsed.ranges
            if m.assembly == nil { assembly = parsed.assemblies.first }   // an assembly built as atoms has nothing left to draw
            if !parsed.models.isEmpty {
                fileRecords = parsed.models[min(model, parsed.models.count - 1)]
                recordOf = recordOfAtoms(m, fileRecords!)
                (residues, waters, atomChainID, orphanAtoms) = fromRecords(m, records: fileRecords!, recordOf: recordOf)
                nucleotides = nucleotideResidues(m, records: fileRecords!, recordOf: recordOf)
                if !residues.isEmpty || !nucleotides.isEmpty { residueSource = "file"; predicted = parsed.predicted }
            }
        }
        if let tagged = addTagged(m, to: fileRecords ?? [], recordOf: recordOf) {
            (residues, waters, atomChainID, orphanAtoms) = fromRecords(m, records: tagged.records, recordOf: tagged.recordOf)
            nucleotides = nucleotideResidues(m, records: tagged.records, recordOf: tagged.recordOf)
            if !residues.isEmpty || !nucleotides.isEmpty { residueSource = "file"; (fileRecords, recordOf) = (tagged.records, tagged.recordOf) }
        }
        if cancelled() { return nil }
        if residues.isEmpty && nucleotides.isEmpty {
            residues = fromTopology(m)
            for r in residues { for a in r.atoms { atomChainID[a] = r.chain } }
        }
        if cancelled() { return nil }

        // Peptide links: C(i)–N(i+1) bond length, or CA–CA distance when a residue lacks its N or C.
        func linked(_ a: Residue, _ b: Residue) -> Bool {
            guard a.chain == b.chain else { return false }
            if a.c >= 0 && b.n >= 0 { return simd_distance(m.atoms[a.c].position, m.atoms[b.n].position) < 2.0 }
            return simd_distance(m.atoms[a.ca].position, m.atoms[b.ca].position) < 4.3
        }
        // Polymer residues: standard amino acids, plus anything peptide-linked to a neighbour (modified residues such as
        // MSE, also when written as HETATM). A lone non-standard group with N/CA/C names is a ligand.
        if residueSource == "file" {
            let n = residues.count
            var keep = [Bool](repeating: false, count: n)
            for r in 0..<n {
                if PDBResidueBondOrders.standardResidues.contains(residues[r].name.uppercased()) { keep[r] = true }
                if r > 0 && linked(residues[r - 1], residues[r]) { keep[r] = true; keep[r - 1] = true }
            }
            residues = residues.indices.filter { keep[$0] }.map { residues[$0] }
        }

        // Continuous backbone segments and chain breaks.
        let R = residues.count
        var segment = [Int](repeating: 0, count: R)
        var segments: [[Int]] = []
        var start = 0
        for r in 0..<R {
            if r > 0 && !linked(residues[r - 1], residues[r]) { segments.append([start, r]); start = r }
            segment[r] = segments.count
        }
        if R > 0 { segments.append([start, R]) }

        var ss = [Character](repeating: "L", count: R)
        var ssSource = "none"
        if R > 0 {
            if mode != "computed" && !ranges.isEmpty && residueSource == "file" {
                applyFileRanges(ranges, residues: residues, ss: &ss)
                ssSource = "file"
            } else if mode != "file" {
                guard let computed = dssp(m, residues: residues, segment: segment, cancelled: cancelled) else { return nil }
                ss = computed
                ssSource = "computed"
            }
        }

        // Nucleic acids after the proteins: one segment per strand of linked nucleotides, ss "N".
        let proteinResidues = residues
        for (k, r) in nucleotides.enumerated() {
            let joined = k > 0 && nucleotides[k - 1].chain == r.chain
                && simd_distance(m.atoms[nucleotides[k - 1].ca].position, m.atoms[r.ca].position) < 8.0
            if joined { segments[segments.count - 1][1] += 1 } else { segments.append([R + k, R + k + 1]) }
            ss.append("N"); residues.append(r)
        }

        // Atoms covered by the cartoon: residue atoms plus hydrogens bonded to them that have no record.
        var polymer = [Bool](repeating: false, count: m.atoms.count)
        for r in residues { for a in r.atoms { polymer[a] = true } }
        if !proteinResidues.isEmpty { for a in orphanAtoms { polymer[a] = true } }
        var isWater = [Bool](repeating: false, count: m.atoms.count)
        for w in waters { isWater[w] = true }
        for b in m.bonds where b.a < m.atoms.count && b.b < m.atoms.count {
            for (x, y) in [(b.a, b.b), (b.b, b.a)] where m.atoms[x].atomicNumber == 1 && !polymer[x] && polymer[y] && !isWater[x] {
                polymer[x] = true
            }
            for (x, y) in [(b.a, b.b), (b.b, b.a)] where m.atoms[x].atomicNumber == 1 && !isWater[x] && isWater[y] {
                isWater[x] = true
            }
        }

        var helices = 0, strands = 0
        for r in 0..<R {
            let s = ss[r]
            let prev: Character = r > 0 && segment[r - 1] == segment[r] ? ss[r - 1] : "-"
            if (s == "H" || s == "G" || s == "I") && !(prev == "H" || prev == "G" || prev == "I") { helices += 1 }
            if s == "E" && prev != "E" { strands += 1 }
        }

        // Chain of every atom (index into "chains", -1 when unknown), for chain colouring of ligands and assemblies.
        var chainNames: [String] = [], chainIndex: [String: Int] = [:]
        for r in residues where chainIndex[r.chain] == nil { chainIndex[r.chain] = chainNames.count; chainNames.append(r.chain) }
        for c in atomChainID { if let c = c, chainIndex[c] == nil { chainIndex[c] = chainNames.count; chainNames.append(c) } }
        let atomChain = atomChainID.map { c in c.flatMap { chainIndex[$0] } ?? -1 }
        // Mean B factor (or confidence) of every residue, from the records of its atoms.
        var bFactors: JSON = .null
        if residueSource == "file", let recs = fileRecords, recs.contains(where: { $0.b != 0 }) {
            bFactors = .array(residues.map { r in
                let v = r.atoms.compactMap { recordOf[$0] >= 0 ? recs[recordOf[$0]].b : nil }.filter(\.isFinite)
                return .number(v.isEmpty ? 0 : ((v.reduce(0, +) / Double(v.count)) * 100).rounded() / 100)
            })
        }
        // Biological assembly 1 (REMARK 350), only when the residues come from the same file.
        var assemblyJSON: JSON = .null
        if let a = assembly, residueSource == "file", a.chains.contains(where: { chainIndex[$0] != nil }) {
            assemblyJSON = obj([
                "id": a.id,
                "chains": a.chains,
                "parts": JSON.array(a.parts.map { p in
                    obj(["chains": p.chains, "operators": JSON.array(p.operators.map { .array($0.map { .number($0) }) })])
                }),
            ])
        }

        return obj([
            "atomCount": m.atoms.count,
            "chains": chainNames,
            "atomChain": atomChain,
            "assembly": assemblyJSON,
            "residueCount": residues.count,
            "nucleotideCount": nucleotides.count,
            "tip": residues.map { $0.tip },
            "bFactor": bFactors,
            "predicted": predicted,
            "residueSource": residueSource,
            "source": ssSource,
            "ss": String(ss),
            "chain": residues.map { $0.chain },
            "seq": residues.map { $0.seq },
            "iCode": residues.map { $0.iCode },
            "name": residues.map { $0.name },
            "n": residues.map { $0.n }, "ca": residues.map { $0.ca }, "c": residues.map { $0.c }, "o": residues.map { $0.o },
            "segments": JSON.array(segments.map { .array($0.map { .number(Double($0)) }) }),
            "polymerAtoms": polymer.indices.filter { polymer[$0] },
            "waterAtoms": isWater.indices.filter { isWater[$0] },
            "helixCount": helices, "strandCount": strands,
            "groups": residueGroups(m, records: residueSource == "file" ? fileRecords : nil, recordOf: recordOf, residues: proteinResidues),
            "glycans": fileRecords.map { glycans(m, records: $0, recordOf: recordOf) } ?? JSON.null,
        ])
    }

    /// 3D-SNFG symbols of the sugars (macOS 6dae04d GlycanSymbols / MolRender GlycanLayer; drawn by the renderer's
    /// glycan-layer.js on the cartoon): `{residues: [{name, resName, chain, seq, shape, color: [r,g,b], center, normal,
    /// axis, atoms}], links: [[i, j]]}` with positions from the molecule (records matched by position), null without sugars.
    static func glycans(_ m: Molecule, records: [AtomRecord], recordOf: [Int]) -> JSON {
        guard records.contains(where: { GlycanSymbols.table[$0.resName] != nil }) else { return .null }
        var atoms: [Int] = [], names: [String] = [], resNames: [String] = [], chains: [String] = [], seqs: [Int] = [], pos: [Vec3] = []
        for (i, a) in m.atoms.enumerated() {
            let k = recordOf[i]
            guard k >= 0, GlycanSymbols.table[records[k].resName] != nil else { continue }
            let r = records[k]
            atoms.append(i); names.append(r.name); resNames.append(r.resName); chains.append(r.chainID); seqs.append(r.resSeq); pos.append(a.position)
        }
        let g = GlycanSymbols.analyze(names: names, resNames: resNames, chains: chains, seqs: seqs, positions: pos)
        guard !g.residues.isEmpty else { return .null }
        let res: [JSON] = g.residues.map { r in
            obj(["name": r.symbol.name, "resName": r.resName, "chain": r.chain, "seq": r.seq, "shape": r.symbol.shape.rawValue,
                 "color": [r.symbol.color.x, r.symbol.color.y, r.symbol.color.z],
                 "center": JSONShapes.vec3(r.center), "normal": JSONShapes.vec3(r.normal), "axis": JSONShapes.vec3(r.axis),
                 "atoms": r.atoms.map { atoms[$0] }])
        }
        return obj(["residues": JSON.array(res), "links": JSON.array(g.links.map { .array([.number(Double($0.0)), .number(Double($0.1))]) })])
    }

    // MARK: Residues from PDB records

    /// `Int64(_:)` traps on NaN and beyond ±9.2e18; coordinates come from files.
    @inline(__always) static func gridInt(_ v: Double) -> Int64 { v.isNaN ? 0 : Int64(max(-1e15, min(1e15, v))) }

    static func posKey(_ v: Vec3) -> Int64 {
        let x = gridInt((v.x * 1000).rounded()) & 0x1FFFFF, y = gridInt((v.y * 1000).rounded()) & 0x1FFFFF
        let z = gridInt((v.z * 1000).rounded()) & 0x1FFFFF
        return (x << 42) | (y << 21) | z
    }

    /// The ATOM/HETATM columns this method needs (read without the full PDBFormat parse, which is much slower).
    struct AtomRecord {
        var name: String; var resName: String; var chainID: String; var resSeq: Int; var iCode: String; var position: Vec3; var b = 0.0
        /// Part of the chain's polymer: before its TER record (PDB), with a place in the sequence (mmCIF). Nil: the file doesn't say.
        var polymer: Bool? = nil
        var labelSeq: Int? = nil
    }

    /// The record of every atom (-1: none). Atoms opened from the file and not added to or deleted since are its records in
    /// order, wherever they have been moved to; otherwise they are found by their coordinates.
    static func recordOfAtoms(_ m: Molecule, _ records: [AtomRecord]) -> [Int] {
        if m.atoms.count == records.count, zip(m.atoms, records).allSatisfy({ $0.label == $1.name }) { return Array(records.indices) }
        var byPos: [Int64: Int] = [:]
        byPos.reserveCapacity(records.count)
        for (k, a) in records.enumerated() { byPos[posKey(a.position)] = k }
        return m.atoms.map { byPos[posKey($0.position)] ?? -1 }
    }

    /// The records with one more for every atom that has none but was built as part of a residue (ResidueTag). Nil when there are no such atoms.
    static func addTagged(_ m: Molecule, to records: [AtomRecord], recordOf: [Int]) -> (records: [AtomRecord], recordOf: [Int])? {
        guard let tags = m.residueTags() else { return nil }
        var records = records, at = recordOf.isEmpty ? [Int](repeating: -1, count: m.atoms.count) : recordOf
        var added = false
        for (i, a) in m.atoms.enumerated() where at[i] < 0 {
            guard let t = tags[i] else { continue }
            at[i] = records.count; added = true
            records.append(AtomRecord(name: a.label ?? Elements.symbol(a.atomicNumber), resName: t.name, chainID: t.chain, resSeq: t.seq, iCode: "", position: a.position))
        }
        return added ? (records, at) : nil
    }

    static func readAtomRecords(_ text: String) -> [[AtomRecord]] {
        var models: [[AtomRecord]] = []
        var cur: [AtomRecord] = [], alt: [(label: String, occupancy: Double)] = [], ends: [String: Int] = [:]
        func finishModel() {
            if !cur.isEmpty {
                for k in cur.indices { if let e = ends[cur[k].chainID] { cur[k].polymer = k < e } }
                // The conformer the document shows (PDBFormat.parse).
                if alt.contains(where: { !$0.label.isEmpty }) {
                    cur = PDBFormat.preferredAltLocs(zip(cur, alt).map { r, a in
                        PDBAtomRecord(serial: 0, name: "", altLoc: a.label, chainID: r.chainID, resSeq: r.resSeq, iCode: r.iCode, occupancy: a.occupancy)
                    }).map { cur[$0] }
                }
                models.append(cur)
            }
            cur = []; alt = []; ends = [:]
        }
        func field(_ b: ArraySlice<UInt8>, _ from: Int, _ to: Int) -> String {
            let lo = b.startIndex + from - 1, hi = min(b.startIndex + to, b.endIndex)
            guard lo < hi else { return "" }
            return String(decoding: b[lo..<hi], as: UTF8.self).trimmingCharacters(in: .whitespaces)
        }
        let bytes = Array(text.utf8)
        var start = 0
        while start < bytes.count {
            var end = start
            while end < bytes.count && bytes[end] != 10 { end += 1 }
            var lineEnd = end
            if lineEnd > start && bytes[lineEnd - 1] == 13 { lineEnd -= 1 }
            let b = bytes[start..<lineEnd]
            start = end + 1
            guard b.count >= 6 else { continue }
            let rec = field(b, 1, 6)
            if rec == "ATOM" || rec == "HETATM" {
                guard b.count >= 54, let x = Double(field(b, 31, 38)), let y = Double(field(b, 39, 46)),
                      let z = Double(field(b, 47, 54)) else { continue }
                cur.append(AtomRecord(name: field(b, 13, 16), resName: field(b, 18, 20), chainID: field(b, 22, 22),
                                      resSeq: PDBFormat.number(field(b, 23, 26), width: 4) ?? 0, iCode: field(b, 27, 27), position: Vec3(x, y, z), b: Double(field(b, 61, 66)) ?? 0))
                alt.append((field(b, 17, 17), Double(field(b, 55, 60)) ?? 1))
            } else if rec == "TER", let last = cur.last {
                ends[last.chainID] = cur.count
            } else if rec == "ENDMDL" || rec == "END" {
                finishModel()
                if rec == "END" { break }
            }
        }
        finishModel()
        return models
    }

    static func fromRecords(_ m: Molecule, records: [AtomRecord], recordOf: [Int]) -> ([Residue], [Int], [String?], [Int]) {
        // Residues are runs of consecutive records with the same chain/number/insertion code/name (the PDB convention),
        // so repeated chain IDs (large assemblies) stay apart.
        var run = [Int](repeating: 0, count: records.count)
        var runs = 0
        for k in records.indices {
            if k > 0 {
                let a = records[k - 1], b = records[k]
                if a.resSeq != b.resSeq || a.chainID != b.chainID || a.iCode != b.iCode || a.resName != b.resName { runs += 1 }
            }
            run[k] = runs
        }
        var groups = [Residue?](repeating: nil, count: records.isEmpty ? 0 : runs + 1)
        var names = [[String]](repeating: [], count: groups.count)
        var waters: [Int] = []
        var atomChain = [String?](repeating: nil, count: m.atoms.count)
        for (i, a) in m.atoms.enumerated() {
            let k = recordOf[i]
            guard k >= 0 else { continue }
            let rec = records[k]
            atomChain[i] = rec.chainID
            if waterNames.contains(rec.resName.uppercased()) { waters.append(i); continue }
            let g = run[k]
            if groups[g] == nil {
                groups[g] = Residue(chain: rec.chainID, seq: rec.resSeq, iCode: rec.iCode, name: rec.resName)
                groups[g]!.isProline = rec.resName.uppercased() == "PRO"
            }
            // A repeated atom name (alternate locations kept in the document) belongs to the residue but not to the backbone.
            groups[g]!.atoms.append(i)
            if names[g].contains(rec.name) { continue }
            names[g].append(rec.name)
            switch rec.name {
            case "N": groups[g]!.n = i
            case "CA" where a.atomicNumber == 6: groups[g]!.ca = i
            case "C": groups[g]!.c = i
            case "O", "OT1", "O1": if groups[g]!.o < 0 { groups[g]!.o = i }
            case "H", "HN": groups[g]!.h = i
            default: break
            }
        }
        // A CA plus N or C is enough to place the residue on the trace (truncated or partly disordered backbones).
        let all = groups.compactMap { $0 }
        let placed = { (r: Residue) in r.ca >= 0 && (r.n >= 0 || r.c >= 0) }
        // Fragments of standard residues that cannot be placed (e.g. only C and O resolved) still belong to the polymer.
        let orphans = all.filter { !placed($0) && PDBResidueBondOrders.standardResidues.contains($0.name.uppercased()) }.flatMap { $0.atoms }
        return (all.filter(placed), waters, atomChain, orphans)
    }

    // MARK: Residues from the bond graph

    static let nucleotideNames: Set<String> = ["A", "C", "G", "U", "T", "I", "DA", "DC", "DG", "DT", "DU", "DI",
                                               "ADE", "CYT", "GUA", "THY", "URA", "RA", "RC", "RG", "RU"]

    /// DNA and RNA: residues with the sugar's C4', C3' and C1' that are standard nucleotides or linked to a neighbour
    /// (modified bases such as 2MG); a lone ATP or NAD stays a ligand.
    static func nucleotideResidues(_ m: Molecule, records: [AtomRecord], recordOf: [Int]) -> [Residue] {
        struct Key: Hashable { var chain: String, seq: Int, iCode: String, name: String }
        struct Unit { var residue: Residue; var p = -1, o3 = -1, n1 = -1, n3 = -1, n9 = -1 }
        guard records.contains(where: { $0.name == "C4'" || $0.name == "C4*" }) else { return [] }
        var at: [Key: Int] = [:], units: [Unit] = []
        for (i, k) in recordOf.enumerated() {
            guard k >= 0 else { continue }
            let r = records[k]
            let key = Key(chain: r.chainID, seq: r.resSeq, iCode: r.iCode, name: r.resName)
            let g: Int
            if let known = at[key] { g = known } else {
                g = units.count; at[key] = g
                units.append(Unit(residue: Residue(chain: r.chainID, seq: r.resSeq, iCode: r.iCode, name: r.resName)))
            }
            units[g].residue.atoms.append(i)
            switch r.name.replacingOccurrences(of: "*", with: "'") {
            case "C4'": units[g].residue.ca = i
            case "C3'": units[g].residue.c = i
            case "C1'": units[g].residue.o = i
            case "O3'": units[g].o3 = i
            case "P": units[g].p = i
            case "N1": units[g].n1 = i
            case "N3": units[g].n3 = i
            case "N9": units[g].n9 = i
            default: break
            }
        }
        let sugars = units.filter { $0.residue.ca >= 0 && $0.residue.c >= 0 && $0.residue.o >= 0 && ($0.n1 >= 0 || $0.n3 >= 0) }
        func linked(_ a: Int, _ b: Int) -> Bool {
            guard a >= 0, b < sugars.count, sugars[a].o3 >= 0, sugars[b].p >= 0 else { return false }
            return simd_distance(m.atoms[sugars[a].o3].position, m.atoms[sugars[b].p].position) < 2.1
        }
        return sugars.indices.compactMap { k in
            let u = sugars[k]
            guard nucleotideNames.contains(u.residue.name.uppercased()) || linked(k - 1, k) || linked(k, k + 1) else { return nil }
            var r = u.residue
            // Purines (sugar on N9) pair with N1, pyrimidines with N3.
            r.tip = u.n9 >= 0 ? (u.n1 >= 0 ? u.n1 : u.n3) : (u.n3 >= 0 ? u.n3 : u.n1)
            return r
        }
    }

    static func fromTopology(_ m: Molecule) -> [Residue] {
        let n = m.atoms.count
        guard n >= 4, !m.bonds.isEmpty else { return [] }
        let adj = m.adjacency()
        let z = m.atoms.map { $0.atomicNumber }
        func heavy(_ i: Int) -> [Int] { adj[i].filter { z[$0] > 1 } }
        // Backbone candidates: carbonyl C (bonded to a terminal O and to a CA that is bonded to an N).
        var resOfC: [Int: Residue] = [:]
        var cOfN: [Int: Int] = [:]   // N atom -> carbonyl C of the same residue
        for c in 0..<n where z[c] == 6 {
            let hn = heavy(c)
            guard let o = hn.first(where: { z[$0] == 8 && heavy($0).count == 1 }) else { continue }
            for ca in hn where z[ca] == 6 && ca != c {
                guard heavy(ca).count <= 4, let nn = heavy(ca).first(where: { z[$0] == 7 }) else { continue }
                var r = Residue(chain: "", seq: 0, iCode: "", name: "UNK")
                r.n = nn; r.ca = ca; r.c = c; r.o = o
                r.h = adj[nn].first(where: { z[$0] == 1 }) ?? -1
                r.isProline = heavy(nn).filter { $0 != ca && z[$0] == 6 }.count >= 2 && r.h < 0
                resOfC[c] = r
                cOfN[nn] = c
                break
            }
        }
        guard !resOfC.isEmpty else { return [] }
        // Peptide links C(i) -> N(i+1).
        var nextC: [Int: Int] = [:], hasPrev = Set<Int>()
        for (c, _) in resOfC {
            for nb in adj[c] where z[nb] == 7 {
                if let c2 = cOfN[nb], c2 != c, resOfC[c2]?.n == nb { nextC[c] = c2; hasPrev.insert(c2); break }
            }
        }
        // Order chains by their first atom index; residue order follows the links.
        let starts = resOfC.keys.filter { !hasPrev.contains($0) }.sorted { resOfC[$0]!.n < resOfC[$1]!.n }
        var out: [Residue] = []
        var visited = Set<Int>()
        var inBackbone = [Bool](repeating: false, count: n)
        for r in resOfC.values { for a in [r.n, r.ca, r.c, r.o] { inBackbone[a] = true } }
        let chainNames = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ").map(String.init)
        var chainIndex = 0
        var claimed = [Bool](repeating: false, count: n)
        for s in starts + resOfC.keys.sorted() where !visited.contains(s) {   // the second list catches cycles
            var cur: Int? = s, seq = 1
            let chain = chainIndex < chainNames.count ? chainNames[chainIndex] : "\(chainIndex + 1)"
            chainIndex += 1
            while let c = cur, !visited.contains(c), var r = resOfC[c] {
                visited.insert(c)
                r.chain = chain; r.seq = seq; seq += 1
                // Residue atoms: backbone + side chain reached from CA without crossing the backbone (capped).
                var atoms = [r.n, r.ca, r.c, r.o]
                for a in atoms { claimed[a] = true }
                var stack = adj[r.ca].filter { !inBackbone[$0] }
                stack += adj[r.n].filter { z[$0] == 1 } + adj[r.c].filter { z[$0] == 8 && !inBackbone[$0] && heavy($0).count == 1 }
                while let a = stack.popLast(), atoms.count < 40 {
                    if claimed[a] || inBackbone[a] { continue }
                    claimed[a] = true; atoms.append(a)
                    for nb in adj[a] where !claimed[nb] && !inBackbone[nb] { stack.append(nb) }
                }
                r.atoms = atoms
                out.append(r)
                cur = nextC[c]
            }
        }
        // A lone "residue" is most likely an amide in a small molecule, not a protein.
        return out.count >= 3 ? out : []
    }

    // MARK: HELIX / SHEET records

    static func parseRanges(_ text: String) -> [FileRange] {
        var out: [FileRange] = []
        func field(_ b: [UInt8], _ from: Int, _ to: Int) -> String {
            guard from <= b.count else { return "" }
            return String(decoding: b[(from - 1)..<min(to, b.count)], as: UTF8.self).trimmingCharacters(in: .whitespaces)
        }
        text.enumerateLines { line, _ in
            guard line.hasPrefix("HELIX ") || line.hasPrefix("SHEET ") else { return }
            let b = Array(line.utf8)
            if line.hasPrefix("HELIX"), let s = PDBFormat.number(field(b, 22, 25), width: 4), let e = PDBFormat.number(field(b, 34, 37), width: 4) {
                let cls = Int(field(b, 39, 40)) ?? 1
                out.append(FileRange(chain: field(b, 20, 20), startSeq: s, startICode: field(b, 26, 26), endSeq: e,
                                     endICode: field(b, 38, 38), ss: cls == 5 ? "G" : (cls == 3 ? "I" : "H")))
            } else if line.hasPrefix("SHEET"), let s = PDBFormat.number(field(b, 23, 26), width: 4), let e = PDBFormat.number(field(b, 34, 37), width: 4) {
                out.append(FileRange(chain: field(b, 22, 22), startSeq: s, startICode: field(b, 27, 27), endSeq: e,
                                     endICode: field(b, 38, 38), ss: "E"))
            }
        }
        return out
    }

    static func applyFileRanges(_ ranges: [FileRange], residues: [Residue], ss: inout [Character]) {
        var index: [String: Int] = [:]
        for (k, r) in residues.enumerated() { index["\(r.chain)|\(r.seq)|\(r.iCode)"] = k }
        for g in ranges {
            guard let a = index["\(g.chain)|\(g.startSeq)|\(g.startICode)"], let b = index["\(g.chain)|\(g.endSeq)|\(g.endICode)"],
                  a <= b else { continue }
            for k in a...b where residues[k].chain == g.chain { ss[k] = g.ss }
        }
    }

    // MARK: Simplified DSSP

    /// Squared distance with plain scalar math (the generic SIMD helpers are slow in debug builds).
    @inline(__always) static func dist2(_ a: Vec3, _ b: Vec3) -> Double {
        let x = a.x - b.x, y = a.y - b.y, z = a.z - b.z
        return x * x + y * y + z * z
    }

    static func dssp(_ m: Molecule, residues res: [Residue], segment: [Int], cancelled: () -> Bool) -> [Character]? {
        let R = res.count
        let P = m.atoms.map { $0.position }
        let ca = res.map { P[$0.ca] }
        // Grid on CA positions (cell 9 Å, the DSSP H-bond cutoff).
        let cell = 9.0
        func key(_ v: Vec3) -> Int64 {
            let x = gridInt((v.x / cell).rounded(.down)) & 0x1FFFFF, y = gridInt((v.y / cell).rounded(.down)) & 0x1FFFFF
            let z = gridInt((v.z / cell).rounded(.down)) & 0x1FFFFF
            return (x << 42) | (y << 21) | z
        }
        var grid: [Int64: [Int]] = [:]
        for r in 0..<R { grid[key(ca[r]), default: []].append(r) }
        func near(_ r: Int, _ cutoff: Double, _ body: (Int) -> Void) {
            let c = ca[r]
            let bx = gridInt((c.x / cell).rounded(.down)), by = gridInt((c.y / cell).rounded(.down)), bz = gridInt((c.z / cell).rounded(.down))
            let c2 = cutoff * cutoff
            for dx in -1...1 { for dy in -1...1 { for dz in -1...1 {
                let k = (((bx + Int64(dx)) & 0x1FFFFF) << 42) | (((by + Int64(dy)) & 0x1FFFFF) << 21) | ((bz + Int64(dz)) & 0x1FFFFF)
                guard let list = grid[k] else { continue }
                for j in list where j != r && dist2(ca[j], c) < c2 { body(j) }
            } } }
        }
        // Amide H: the file's H, else placed 1.0 Å from N opposite the previous carbonyl (DSSP).
        var hPos = [Vec3?](repeating: nil, count: R)
        for r in 0..<R {
            if res[r].isProline || res[r].n < 0 { continue }
            if res[r].h >= 0 { hPos[r] = P[res[r].h]; continue }
            guard r > 0, segment[r - 1] == segment[r], res[r - 1].o >= 0, res[r - 1].c >= 0 else { continue }
            let d = P[res[r - 1].c] - P[res[r - 1].o]
            let len = simd_length(d)
            if len > 1e-6 { hPos[r] = P[res[r].n] + d / len }
        }
        // Two best acceptors (C=O residue) per donor (N–H residue), E < -0.5 kcal/mol.
        var acc1 = [Int](repeating: -1, count: R), acc2 = [Int](repeating: -1, count: R)
        var e1 = [Double](repeating: 0, count: R), e2 = [Double](repeating: 0, count: R)
        for j in 0..<R {
            if j % 512 == 0 && cancelled() { return nil }
            guard let H = hPos[j] else { continue }
            let N = P[res[j].n]
            near(j, 9.0) { i in
                guard abs(i - j) >= 2 || segment[i] != segment[j], res[i].o >= 0, res[i].c >= 0 else { return }
                let C = P[res[i].c], O = P[res[i].o]
                let on2 = dist2(O, N)
                guard on2 < 30.25 else { return }   // O···N > 5.5 Å can't reach -0.5 kcal/mol
                let dON = on2.squareRoot(), dCH = dist2(C, H).squareRoot(), dOH = dist2(O, H).squareRoot(), dCN = dist2(C, N).squareRoot()
                guard dON > 0.5, dCH > 0.5, dOH > 0.5, dCN > 0.5 else { return }
                let e = max(-9.9, 27.888 * (1 / dON + 1 / dCH - 1 / dOH - 1 / dCN))
                guard e < -0.5 else { return }
                if e < e1[j] { acc2[j] = acc1[j]; e2[j] = e1[j]; acc1[j] = i; e1[j] = e }
                else if e < e2[j] { acc2[j] = i; e2[j] = e }
            }
        }
        /// C=O of i accepts from N–H of j.
        func hb(_ i: Int, _ j: Int) -> Bool {
            guard i >= 0, j >= 0, i < R, j < R else { return false }
            return acc1[j] == i || acc2[j] == i
        }
        func contiguous(_ a: Int, _ b: Int) -> Bool { a >= 0 && b < R && a <= b && segment[a] == segment[b] }

        var ss = [Character](repeating: "L", count: R)
        // n-turns.
        func turn(_ i: Int, _ n: Int) -> Bool { contiguous(i, i + n) && hb(i, i + n) }
        var t4 = [Bool](repeating: false, count: R), t3 = [Bool](repeating: false, count: R), t5 = [Bool](repeating: false, count: R)
        for i in 0..<R { t3[i] = turn(i, 3); t4[i] = turn(i, 4); t5[i] = turn(i, 5) }
        for i in 1..<max(R, 1) where t4[i - 1] && t4[i] { for k in i..<min(i + 4, R) { ss[k] = "H" } }

        // Bridges.
        var partners = [[(Int, Bool)]](repeating: [], count: R)   // (partner, parallel)
        for i in 1..<max(R - 1, 1) {
            if i % 512 == 0 && cancelled() { return nil }
            guard contiguous(i - 1, i + 1) else { continue }
            near(i, 7.0) { j in
                guard j > i + 2 || segment[j] != segment[i], j > i, contiguous(j - 1, j + 1) else { return }
                let parallel = (hb(i - 1, j) && hb(j, i + 1)) || (hb(j - 1, i) && hb(i, j + 1))
                let anti = (hb(i, j) && hb(j, i)) || (hb(i - 1, j + 1) && hb(j - 1, i + 1))
                if parallel || anti {
                    partners[i].append((j, parallel && !anti))
                    partners[j].append((i, parallel && !anti))
                }
            }
        }
        // Ladders: a bridge with a neighbouring bridge in register makes both strands E; isolated ones are B.
        var isE = [Bool](repeating: false, count: R)
        for i in 0..<R {
            for (j, par) in partners[i] {
                let step = par ? 1 : -1
                var ladder = false
                for d in [-1, 1] {
                    let i2 = i + d, j2 = j + d * step
                    guard i2 >= 0, i2 < R, segment[i2] == segment[i] else { continue }
                    if partners[i2].contains(where: { $0.0 == j2 && $0.1 == par }) { ladder = true }
                }
                if ladder { isE[i] = true; isE[j] = true }
            }
        }
        // β-bulges: one- or two-residue gaps inside a strand whose flanks pair with the same, nearby stretch of the
        // partner strand on the far side (not a hairpin turn, where the flanks pair with each other).
        for i in 1..<max(R, 1) where !isE[i] && isE[i - 1] {
            for gap in 1...2 where i + gap < R && isE[i + gap] && contiguous(i - 1, i + gap) {
                let a = i - 1, b = i + gap
                let bulge = partners[a].contains { pa in
                    partners[b].contains { pb in abs(pa.0 - pb.0) <= 5 && (min(pa.0, pb.0) > b || max(pa.0, pb.0) < a) }
                }
                if bulge { for k in i..<b { isE[k] = true } }
                break
            }
        }
        for i in 0..<R where ss[i] == "L" {
            if isE[i] { ss[i] = "E" } else if !partners[i].isEmpty { ss[i] = "B" }
        }
        // 3-10 and π helices where nothing stronger was assigned.
        for i in 1..<max(R, 1) where t3[i - 1] && t3[i] {
            let r = i..<min(i + 3, R)
            if r.allSatisfy({ ss[$0] == "L" || ss[$0] == "G" }) { for k in r { ss[k] = "G" } }
        }
        for i in 1..<max(R, 1) where t5[i - 1] && t5[i] {
            let r = i..<min(i + 5, R)
            if r.allSatisfy({ ss[$0] == "L" || ss[$0] == "I" }) { for k in r { ss[k] = "I" } }
        }
        for i in 0..<R where ss[i] == "L" && i > 0 && (t3[i - 1] || t4[i - 1]) { ss[i] = "T" }
        // Single strand residues look odd as arrows: demote to loop.
        for i in 0..<R where ss[i] == "E" {
            let left = i > 0 && ss[i - 1] == "E" && segment[i - 1] == segment[i]
            let right = i + 1 < R && ss[i + 1] == "E" && segment[i + 1] == segment[i]
            if !left && !right { ss[i] = "B" }
        }
        return ss
    }
}

/// Parsed PDB files by path (invalidated by size/modification date), so repeated requests don't re-read the file.
final class PDBCache: @unchecked Sendable {
    static let shared = PDBCache()
    struct Entry {
        var stamp: String; var models: [[SecondaryStructure.AtomRecord]]; var ranges: [SecondaryStructure.FileRange]
        var assemblies: [PDBAssembly] = []
        /// A predicted model: the B factor column holds the confidence (pLDDT, 0–100).
        var predicted = false
        var polymers = PolymerInfo()

        /// The records of an assembly built as atoms (AssemblyBuilder), with the copies' chain names.
        func expanded(_ a: PDBAssembly) -> Entry {
            var out = self
            guard let records = models.first else { return out }
            let plan = AssemblyBuilder.plan(a, present: Set(records.map(\.chainID)))
            let e = AssemblyBuilder.expand(positions: records.map(\.position), chains: records.map(\.chainID), plan: plan)
            out.models = [e.atoms.map { p in var r = records[p.source]; r.position = p.position; r.chainID = plan.copies[p.copy].name; return r }]
            out.ranges = plan.copies.flatMap { c in ranges.filter { $0.chain == c.chain }.map { var g = $0; g.chain = c.name; return g } }
            out.polymers.sequences = [:]; out.polymers.unresolved = [:]; out.polymers.descriptions = [:]
            for c in plan.copies {
                out.polymers.sequences[c.name] = polymers.sequences[c.chain]
                out.polymers.unresolved[c.name] = polymers.unresolved[c.chain]
                out.polymers.descriptions[c.name] = polymers.descriptions[c.chain]
            }
            return out
        }
    }
    private let lock = NSLock()
    private var entries: [String: Entry] = [:]
    private var order: [String] = []

    /// The file's records, or those of one of its assemblies.
    func get(_ path: String, assembly: String?) -> Entry? {
        guard let base = get(path) else { return nil }
        guard let id = assembly, let a = base.assemblies.first(where: { $0.id == id }) else { return base }
        let key = "\(path)|\(id)"
        lock.lock()
        if let e = entries[key], e.stamp == base.stamp { lock.unlock(); return e }
        lock.unlock()
        let e = base.expanded(a)
        lock.lock(); keep(e, key); lock.unlock()
        return e
    }

    /// Call with the lock held.
    private func keep(_ e: Entry, _ key: String) {
        entries[key] = e
        order.removeAll { $0 == key }
        order.append(key)
        while order.count > 4 { entries[order.removeFirst()] = nil }
    }

    func get(_ path: String) -> Entry? {
        let attrs = try? FileManager.default.attributesOfItem(atPath: path)
        let stamp = "\((attrs?[.size] as? NSNumber)?.int64Value ?? -1)|\((attrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)"
        lock.lock()
        if let e = entries[path], e.stamp == stamp { lock.unlock(); return e }
        lock.unlock()
        guard let data = FileManager.default.contents(atPath: path) else { return nil }
        let text = String(decoding: data, as: UTF8.self)
        let e: Entry
        if MMCIFFormat.looksLikeMMCIF(text) {
            // PDBx/mmCIF: the same records, helices/strands and assemblies, from MMCIFFormat.
            guard let f = try? MMCIFFormat.parse(text) else { return nil }
            let models = zip(f.pdb.models, f.pdb.atomRecords).map { m, recs in
                zip(m.atoms, recs).map { a, r in
                    SecondaryStructure.AtomRecord(name: r.name, resName: r.resName, chainID: r.chainID, resSeq: r.resSeq,
                                                  iCode: r.iCode, position: a.position, b: r.tempFactor,
                                                  polymer: f.polymers.sequences.isEmpty ? nil : r.labelSeq != nil, labelSeq: r.labelSeq)
                }
            }
            let ranges = f.secondary.map {
                SecondaryStructure.FileRange(chain: $0.chain, startSeq: $0.startSeq, startICode: $0.startICode, endSeq: $0.endSeq,
                                             endICode: $0.endICode, ss: Character($0.kind))
            }
            e = Entry(stamp: stamp, models: models, ranges: ranges, assemblies: f.pdb.assemblies, predicted: text.contains("_ma_qa_metric"),
                      polymers: f.polymers)
        } else {
            e = Entry(stamp: stamp, models: SecondaryStructure.readAtomRecords(text), ranges: SecondaryStructure.parseRanges(text),
                      assemblies: PDBFormat.parseAssemblies(text),
                      predicted: text.prefix(4096).range(of: "ALPHAFOLD|ESMFOLD|PLDDT", options: [.regularExpression, .caseInsensitive]) != nil,
                      polymers: PolymerInfo.parsePDB(text))
        }
        lock.lock(); keep(e, path); lock.unlock()
        return e
    }
}
