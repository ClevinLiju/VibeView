import Foundation
import MolSIMD
import MolCore
import MolIO

/// Monosaccharides in PDB/mmCIF structures and their SNFG symbols (Symbol Nomenclature for Glycans, Varki et al.,
/// Glycobiology 25, 1323 (2015)), for drawing glycans as 3D symbols on the cartoon.
public enum GlycanSymbols {
    public enum Shape: String, Sendable { case sphere, cube, cone, diamond, star }

    public struct Symbol: Sendable, Equatable {
        public var name: String      // "GlcNAc", "Man"…
        public var shape: Shape
        /// sRGB 0…1.
        public var color: SIMD3<Double>
    }

    /// SNFG colours.
    static let blue = SIMD3<Double>(0.0, 0.447, 0.737), green = SIMD3<Double>(0.0, 0.651, 0.318), yellow = SIMD3<Double>(1.0, 0.831, 0.0)
    static let red = SIMD3<Double>(0.929, 0.110, 0.141), orange = SIMD3<Double>(0.957, 0.475, 0.125), purple = SIMD3<Double>(0.647, 0.263, 0.600)
    static let lightBlue = SIMD3<Double>(0.561, 0.800, 0.914), brown = SIMD3<Double>(0.631, 0.478, 0.302)

    /// PDB chemical component code → symbol (both anomers where they have separate codes).
    public static let table: [String: Symbol] = {
        var t: [String: Symbol] = [:]
        func add(_ codes: [String], _ name: String, _ shape: Shape, _ color: SIMD3<Double>) { for c in codes { t[c] = Symbol(name: name, shape: shape, color: color) } }
        add(["GLC", "BGC"], "Glc", .sphere, blue)
        add(["MAN", "BMA"], "Man", .sphere, green)
        add(["GAL", "GLA"], "Gal", .sphere, yellow)
        add(["NAG", "NDG"], "GlcNAc", .cube, blue)
        add(["BM3", "95Z"], "ManNAc", .cube, green)
        add(["NGA", "A2G"], "GalNAc", .cube, yellow)
        add(["FUC", "FUL"], "Fuc", .cone, red)
        add(["RAM", "RM4"], "Rha", .cone, green)
        add(["XYP", "XYS"], "Xyl", .star, orange)
        add(["SIA", "SLB"], "Neu5Ac", .diamond, purple)
        add(["NGC", "NGE"], "Neu5Gc", .diamond, lightBlue)
        add(["GCU", "BDP"], "GlcA", .diamond, blue)
        add(["IDR"], "IdoA", .diamond, brown)
        return t
    }()

    public struct Residue: Sendable, Equatable {
        public var resName: String, chain: String, seq: Int
        public var symbol: Symbol
        /// Ring centre (Å) and the ring plane's normal.
        public var center: Vec3
        public var normal: Vec3
        /// Direction in the ring plane from the centre towards C1 (orients cubes and stars).
        public var axis: Vec3
        public var atoms: [Int]
    }

    public struct Analysis: Sendable, Equatable {
        public var residues: [Residue]
        /// Linked residue pairs (indices into `residues`), from inter-residue bonds of ≤ 1.65 Å.
        public var links: [(Int, Int)]
        public static func == (a: Analysis, b: Analysis) -> Bool { a.residues == b.residues && a.links.map { [$0.0, $0.1] } == b.links.map { [$0.0, $0.1] } }
    }

    /// Finds sugar residues from per-atom records (name, residue name, chain, number; same order as `positions`).
    public static func analyze(names: [String], resNames: [String], chains: [String], seqs: [Int], positions: [Vec3]) -> Analysis {
        let n = min(names.count, resNames.count, chains.count, seqs.count, positions.count)
        var groups: [String: [Int]] = [:], order: [String] = []
        for i in 0..<n where table[resNames[i]] != nil {
            let key = "\(chains[i])|\(seqs[i])|\(resNames[i])"
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append(i)
        }
        var res: [Residue] = []
        for key in order {
            let atoms = groups[key]!
            let first = atoms[0]
            // Pyranose ring C1–C5 + O5; furanose C1–C4 + O4; sialic acids C2–C6 + O6.
            let ringNames: [[String]] = [["C1", "C2", "C3", "C4", "C5", "O5"], ["C2", "C3", "C4", "C5", "C6", "O6"], ["C1", "C2", "C3", "C4", "O4"]]
            var ring: [Vec3] = []
            for names_ in ringNames {
                let ps = names_.compactMap { nm in atoms.first { names[$0] == nm }.map { positions[$0] } }
                if ps.count == names_.count { ring = ps; break }
            }
            guard ring.count >= 5 else { continue }
            let c = ring.reduce(Vec3.zero, +) / Double(ring.count)
            var nrm = Vec3.zero
            for k in ring.indices { nrm += simd_cross(ring[k] - c, ring[(k + 1) % ring.count] - c) }
            let normal = simd_length(nrm) > 1e-9 ? simd_normalize(nrm) : Vec3(0, 0, 1)
            var ax = ring[0] - c
            ax -= simd_dot(ax, normal) * normal
            let axis = simd_length(ax) > 1e-9 ? simd_normalize(ax) : Vec3(1, 0, 0)
            res.append(Residue(resName: resNames[first], chain: chains[first], seq: seqs[first], symbol: table[resNames[first]]!,
                               center: c, normal: normal, axis: axis, atoms: atoms))
        }
        var links: [(Int, Int)] = []
        for a in res.indices { for b in (a + 1)..<max(a + 1, res.count) {
            let close = res[a].atoms.contains { i in res[b].atoms.contains { j in simd_length(positions[i] - positions[j]) < 1.65 } }
            if close { links.append((a, b)) }
        } }
        return Analysis(residues: res, links: links)
    }

    /// From a parsed PDB/mmCIF file (model 0; Windows: MolIO's `PDBFile` instead of macOS's `PDBProteinRecords`).
    /// Positions come from `molecule` when it has the same atoms (follows edits and frames).
    public static func analyze(pdb: PDBFile, molecule: Molecule? = nil) -> Analysis {
        guard let r0 = pdb.atomRecords.first, let m0 = pdb.models.first, !r0.isEmpty, r0.count == m0.atoms.count else {
            return Analysis(residues: [], links: [])
        }
        let pos = (molecule?.atoms.count == r0.count) ? molecule!.atoms.map(\.position) : m0.atoms.map(\.position)
        return analyze(names: r0.map(\.name), resNames: r0.map(\.resName), chains: r0.map(\.chainID), seqs: r0.map(\.resSeq), positions: pos)
    }
}
