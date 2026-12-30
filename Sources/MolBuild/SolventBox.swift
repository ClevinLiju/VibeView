import Foundation
import MolSIMD
import MolCore

// Solvent around a structure, or a box of pure solvent: whole, rigid molecules at the liquid's density. They start on a lattice, turned at
// random (the same way for the same seed), and are pushed apart until no two atoms overlap, also across the periodic boundary. That is a
// starting packing for a minimisation and equilibration, not a liquid structure. The solute's atoms are not touched.

public struct Solvent: Sendable {
    public var id: String
    public var name: String
    var smiles: String
    /// g/cm³ at 20 °C (Burdick & Jackson solvent tables).
    public var density: Double
    /// PDB name of a molecule of it (wwPDB Chemical Component Dictionary); UNL where that has no plain one.
    var residue: String
    var aliases: [String] = []

    public static let all: [Solvent] = [
        .init(id: "water", name: "Water", smiles: "O", density: 0.9982, residue: "HOH", aliases: ["h2o"]),
        .init(id: "methanol", name: "Methanol", smiles: "CO", density: 0.7913, residue: "MOH", aliases: ["meoh"]),
        .init(id: "ethanol", name: "Ethanol", smiles: "CCO", density: 0.7892, residue: "EOH", aliases: ["etoh"]),
        .init(id: "acetonitrile", name: "Acetonitrile", smiles: "CC#N", density: 0.7822, residue: "CCN", aliases: ["mecn", "acn"]),
        .init(id: "acetone", name: "Acetone", smiles: "CC(C)=O", density: 0.7900, residue: "ACN"),
        .init(id: "dmso", name: "Dimethyl sulfoxide", smiles: "CS(C)=O", density: 1.1004, residue: "DMS"),
        .init(id: "dmf", name: "N,N-Dimethylformamide", smiles: "CN(C)C=O", density: 0.9487, residue: "DMF"),
        .init(id: "chloroform", name: "Chloroform", smiles: "ClC(Cl)Cl", density: 1.4892, residue: "MCH", aliases: ["chcl3"]),
        .init(id: "dichloromethane", name: "Dichloromethane", smiles: "ClCCl", density: 1.326, residue: "DCM", aliases: ["dcm", "ch2cl2"]),
        .init(id: "thf", name: "Tetrahydrofuran", smiles: "C1CCOC1", density: 0.888, residue: "UNL", aliases: ["tetrahydrofuran"]),
        .init(id: "toluene", name: "Toluene", smiles: "Cc1ccccc1", density: 0.8669, residue: "MBN"),
        .init(id: "hexane", name: "n-Hexane", smiles: "CCCCCC", density: 0.6594, residue: "HEX"),
    ]
    public static func named(_ s: String) -> Solvent? { let k = s.lowercased(); return all.first { $0.id == k || $0.aliases.contains(k) } }
}

public enum SolventError: Error, LocalizedError, Equatable, Sendable {
    case unknown(String), alreadyPeriodic, noSolute, badNumber(String), tooSmall(Double), tooMany(Int, limit: Int), nothingFits, unresolved, cancelled

    public var errorDescription: String? {
        switch self {
        case .unknown(let s): "Unknown solvent “\(s)”. Known: \(Solvent.all.map(\.id).joined(separator: ", "))."
        case .alreadyPeriodic: "This structure already has a unit cell, and the solvent box would replace it. Build the box around the molecule alone."
        case .noSolute: "A shell needs a structure to go around. Give the size of a box or a number of molecules instead."
        case .badNumber(let s): s
        case .tooSmall(let e): String(format: "The box is too small: every edge must be at least %.1f Å here.", e)
        case let .tooMany(n, limit): "That would be \(n) atoms; the limit is \(limit). Make the box smaller."
        case .nothingFits: "There is no room for a solvent molecule. Make the box or the shell larger."
        case .unresolved: "The molecules could not be packed without overlaps. Try another seed, or a larger box."
        case .cancelled: "Cancelled."
        }
    }
}

public enum SolventBox {
    public static let atomLimit = 50_000

    public enum Extent: Sendable, Equatable {
        /// Å of solvent beyond the structure on every side (periodic box).
        case padding(Double)
        /// Cubic periodic box of this edge.
        case edge(Double)
        /// Cubic periodic box for this many solvent molecules.
        case count(Int)
        /// Molecules within this distance of the structure; not periodic.
        case shell(Double)
    }
    public struct Result: Sendable {
        public var molecule: Molecule
        public var count: Int
        /// g/cm³ of the solvent in the room the structure leaves.
        public var density: Double
    }

    struct Random: RandomNumberGenerator {   // SplitMix64
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
        mutating func turn() -> simd_quatd {   // uniform (Shoemake)
            let u = Double.random(in: 0..<1, using: &self), a = Double.random(in: 0..<2 * .pi, using: &self), b = Double.random(in: 0..<2 * .pi, using: &self)
            return simd_quatd(ix: (1 - u).squareRoot() * sin(a), iy: (1 - u).squareRoot() * cos(a), iz: u.squareRoot() * sin(b), r: u.squareRoot() * cos(b))
        }
    }

    /// Closest approach the packing aims for, as a part of the sum of the van der Waals radii: O···O 2.58, O···H 1.85, C···C 2.89 Å.
    static func contact(_ a: Int, _ b: Int) -> Double {
        let r = Elements.element(a).vdwRadius + Elements.element(b).vdwRadius
        return a == 1 && b == 1 ? 0.75 * r : a == 1 || b == 1 ? 0.68 * r : 0.85 * r
    }

    /// Room a structure takes in a liquid (Å³): its van der Waals volume over the packing density of condensed matter, 0.7.
    static func volume(_ m: Molecule) -> Double {
        guard !m.atoms.isEmpty else { return 0 }
        let step = 0.5, r = 2.8, grid = NeighborGrid(positions: m.positions, cellSize: r)
        let lo = m.positions.reduce(m.atoms[0].position) { simd_min($0, $1) }, hi = m.positions.reduce(m.atoms[0].position) { simd_max($0, $1) }
        var inside = 0
        for x in stride(from: lo.x - 2, through: hi.x + 2, by: step) { for y in stride(from: lo.y - 2, through: hi.y + 2, by: step) { for z in stride(from: lo.z - 2, through: hi.z + 2, by: step) {
            let p = Vec3(x, y, z)
            if grid.neighbors(of: p, within: r).contains(where: { let v = m.atoms[$0].element.vdwRadius; return simd_distance_squared(m.atoms[$0].position, p) < v * v }) { inside += 1 }
        } } }
        return Double(inside) * step * step * step / 0.7
    }

    public static func build(_ solute: Molecule, _ solvent: Solvent, _ extent: Extent, distance: Double = 2.0, seed: Int = 1,
                             cancelled: () -> Bool = { false }) throws -> Result {
        guard solute.cell == nil else { throw SolventError.alreadyPeriodic }
        guard distance >= 1.5, distance <= 5 else { throw SolventError.badNumber("The distance to the structure must be between 1.5 and 5 Å.") }
        var shape = try SMILES3D.build(solvent.smiles)
        let mass = shape.atoms.reduce(0) { $0 + $1.element.mass }, room = mass / solvent.density / 0.602_214_076   // Å³ per molecule
        let middle = shape.atoms.reduce(Vec3.zero) { $0 + $1.position } / Double(shape.atoms.count)
        for i in shape.atoms.indices { shape.atoms[i].position -= middle }
        let n = shape.atoms.count, reach = shape.atoms.map { simd_length($0.position) }.max()!

        // The box.
        let P = solute.positions, empty = P.isEmpty
        let lo = P.reduce(P.first ?? .zero) { simd_min($0, $1) }, hi = P.reduce(P.first ?? .zero) { simd_max($0, $1) }
        let size = hi - lo, taken = volume(solute), least = 2 * reach + 3.5
        var edges: Vec3, wanted: Int?, shell: Double?
        switch extent {
        case .padding(let d):
            guard !empty else { throw SolventError.noSolute }
            guard d >= distance, d <= 100 else { throw SolventError.badNumber("The solvent around the structure must be \(distance) to 100 Å deep.") }
            edges = size + 2 * d
        case .shell(let d):
            guard !empty else { throw SolventError.noSolute }
            guard d >= distance, d <= 60 else { throw SolventError.badNumber("The shell must be \(distance) to 60 Å thick.") }
            edges = size + 2 * (d + 2 * reach + 2); shell = d
        case .edge(let e):
            guard e > 0, e <= 500 else { throw SolventError.badNumber("The edge must be a length up to 500 Å.") }
            edges = Vec3(repeating: e)
        case .count(let k):
            guard k >= 1 else { throw SolventError.badNumber("The number of molecules must be at least 1.") }
            guard k <= atomLimit / n else { throw SolventError.tooMany(min(k, 1_000_000_000) * n + P.count, limit: atomLimit) }
            wanted = k; edges = Vec3(repeating: cbrt(Double(k) * room + taken))
        }
        if case .padding = extent { edges = simd_max(edges, Vec3(repeating: least)) } else if shell != nil { edges = simd_max(edges, Vec3(repeating: least)) }
        let needed = empty ? least : max(least, size.max() + 2 * distance)
        guard edges.min() >= least, (0..<3).allSatisfy({ edges[$0] >= (empty ? 0 : size[$0] + 2 * distance) - 1e-9 }) else { throw SolventError.tooSmall(needed) }
        let free = edges.x * edges.y * edges.z - taken
        let count = wanted ?? Int((free / room).rounded())
        guard count >= 1 else { throw SolventError.nothingFits }
        guard count * n + P.count <= atomLimit else { throw SolventError.tooMany(count * n + P.count, limit: atomLimit) }
        let origin = empty ? Vec3.zero : (lo + hi) / 2 - edges / 2

        // A lattice with just enough places outside the structure; the few left over stay empty.
        var random = Random(state: UInt64(bitPattern: Int64(seed)))
        let near = NeighborGrid(positions: P, cellSize: 4)
        var places: [Vec3] = [], spacing = cbrt(edges.x * edges.y * edges.z / Double(count)) * 1.02
        while places.count < count {
            if cancelled() { throw SolventError.cancelled }
            let k = SIMD3<Int>((0..<3).map { max(1, Int((edges[$0] / spacing).rounded())) })
            places = []
            for x in 0..<k.x { for y in 0..<k.y { for z in 0..<k.z {
                let p = Vec3((Double(x) + 0.5) / Double(k.x) * edges.x, (Double(y) + 0.5) / Double(k.y) * edges.y, (Double(z) + 0.5) / Double(k.z) * edges.z)
                if empty || near.neighbors(of: p + origin, within: distance + 0.6).isEmpty { places.append(p) }
            } } }
            spacing *= 0.985
            guard spacing > 1 else { throw SolventError.nothingFits }
        }
        places.shuffle(using: &random)
        var center = Array(places.prefix(count)), turn = (0..<count).map { _ in random.turn() }

        try relax(shape, &center, &turn, solute: P.map { $0 - origin }, soluteZ: solute.atoms.map(\.atomicNumber), distance: distance, edges: edges, cancelled: cancelled)

        // The structure with the solvent behind it, every molecule in one piece.
        var out = solute, kept = 0
        let within = shell.map { NeighborGrid(positions: P, cellSize: max($0, 1)) }
        var seen: [Int: Int] = [:]
        for i in shape.atoms.indices {
            let z = shape.atoms[i].atomicNumber
            seen[z, default: 0] += 1
            shape.atoms[i].label = Elements.symbol(z) + (solvent.id == "water" && z == 8 ? "" : "\(seen[z]!)")
        }
        for k in 0..<count {
            let at = shape.atoms.map { origin + center[k] + turn[k].act($0.position) }
            if let within, !at.contains(where: { !within.neighbors(of: $0, within: shell!).isEmpty }) { continue }
            kept += 1
            let off = out.atoms.count, tag = ResidueTag(name: solvent.residue, chain: "W", seq: kept)
            for (i, a) in shape.atoms.enumerated() {
                var b = a
                b.id = off + i; b.position = at[i]; b.residue = tag
                out.atoms.append(b)
            }
            for b in shape.bonds { out.bonds.append(Bond(b.a + off, b.b + off, order: b.order)) }
        }
        guard kept > 0 else { throw SolventError.nothingFits }
        if shell == nil { out.cell = UnitCell(origin: origin, a: Vec3(edges.x, 0, 0), b: Vec3(0, edges.y, 0), c: Vec3(0, 0, edges.z)) }
        if empty { out.title = "\(solvent.name) box" }
        return Result(molecule: out, count: kept, density: Double(count) * mass / 0.602_214_076 / free)
    }

    /// Pushes overlapping molecules apart as rigid bodies in the periodic box. Every contact asks for the shift and turn that would undo it;
    /// a molecule makes a damped sum of them.
    private static func relax(_ shape: Molecule, _ center: inout [Vec3], _ turn: inout [simd_quatd], solute: [Vec3], soluteZ: [Int], distance: Double,
                              edges: Vec3, cancelled: () -> Bool) throws {
        let n = shape.atoms.count, count = center.count, fixed = solute.count, total = count * n + fixed
        let body = shape.positions, z = shape.atoms.map(\.atomicNumber)
        let kinds = Array(Set(z + soluteZ)).sorted(), kindOf = Dictionary(uniqueKeysWithValues: kinds.enumerated().map { ($1, $0) }), K = kinds.count
        // Contact distances by kind; the second table is for the structure's atoms.
        let pair = kinds.flatMap { a in kinds.map { contact(a, $0) } }, toSolute = pair.map { max($0, distance) }
        let kind = (0..<count).flatMap { _ in z.map { kindOf[$0]! } } + soluteZ.map { kindOf[$0]! }
        let cutoff = max(pair.max()!, fixed > 0 ? toSolute.max()! : 0)
        let inertia = max(0.05, body.reduce(0) { $0 + simd_length_squared($1) } * 2 / 3 / Double(n))
        let cells = SIMD3<Int>((0..<3).map { max(1, Int(edges[$0] / cutoff)) }), cellCount = cells.x * cells.y * cells.z
        func wrap(_ v: Double, _ e: Double) -> Double { v - e * (v / e).rounded(.down) }
        func neighbours(_ c: Int, _ k: Int) -> [Int] { k < 3 ? Array(0..<k) : [(c + k - 1) % k, c, (c + 1) % k] }
        var at = [Vec3](repeating: .zero, count: count * n) + solute.map { Vec3(wrap($0.x, edges.x), wrap($0.y, edges.y), wrap($0.z, edges.z)) }
        var arm = [Vec3](repeating: .zero, count: count * n)
        var head = [Int](repeating: -1, count: cellCount), next = [Int](repeating: -1, count: total)
        var shift = [Vec3](repeating: .zero, count: count), spin = shift
        for round in 0..<4000 {
            if cancelled() { throw SolventError.cancelled }
            for m in 0..<count { for i in 0..<n {
                let r = turn[m].act(body[i]), p = center[m] + r
                arm[m * n + i] = r; at[m * n + i] = Vec3(wrap(p.x, edges.x), wrap(p.y, edges.y), wrap(p.z, edges.z))
            } }
            for c in 0..<cellCount { head[c] = -1 }
            for i in 0..<total {
                let p = at[i], c = (min(cells.x - 1, Int(p.x / edges.x * Double(cells.x))) * cells.y + min(cells.y - 1, Int(p.y / edges.y * Double(cells.y)))) * cells.z
                    + min(cells.z - 1, Int(p.z / edges.z * Double(cells.z)))
                next[i] = head[c]; head[c] = i
            }
            for m in 0..<count { shift[m] = .zero; spin[m] = .zero }
            var worst = 0.0
            for x in 0..<cells.x { for y in 0..<cells.y { for w in 0..<cells.z {
                let here = (x * cells.y + y) * cells.z + w
                guard head[here] >= 0 else { continue }
                for x2 in neighbours(x, cells.x) { for y2 in neighbours(y, cells.y) { for w2 in neighbours(w, cells.z) {
                    let there = (x2 * cells.y + y2) * cells.z + w2
                    var i = head[here]
                    while i >= 0 {
                        if i < count * n {   // (from the solvent's side only; the structure stays)
                            let m = i / n, p = at[i]
                            var j = head[there]
                            while j >= 0 {
                                let still = j >= count * n
                                if still || j / n != m {
                                    var d = p - at[j]
                                    d.x -= edges.x * (d.x / edges.x).rounded(); d.y -= edges.y * (d.y / edges.y).rounded(); d.z -= edges.z * (d.z / edges.z).rounded()
                                    let r2 = d.x * d.x + d.y * d.y + d.z * d.z, s = still ? toSolute[kind[i] * K + kind[j]] : pair[kind[i] * K + kind[j]]
                                    if r2 < s * s {
                                        let r = max(r2.squareRoot(), 1e-3), depth = s - r, u = d / r, lever = simd_cross(arm[i], u)
                                        worst = max(worst, depth)
                                        // Shared with the partner, unless that is the structure.
                                        let push = (depth + 0.02) * (still ? 1 : 0.5) / (1 + simd_length_squared(lever) / inertia)
                                        shift[m] += u * push; spin[m] += lever * (push / inertia)
                                    }
                                }
                                j = next[j]
                            }
                        }
                        i = next[i]
                    }
                } } }
            } } }
            if worst < 0.03 { return }
            // Late rounds are gentler, so that crowded places settle instead of rattling.
            let damp = round < 300 ? 0.8 : 0.45
            for m in 0..<count {
                var s = shift[m] * damp, t = spin[m] * damp
                let l = simd_length(s), a = simd_length(t)
                if l > 0.4 { s *= 0.4 / l }
                center[m] += s
                if a > 1e-9 { if a > 0.4 { t *= 0.4 / a }; turn[m] = (simd_quatd(angle: min(a, 0.4), axis: t / simd_length(t)) * turn[m]).normalized }
            }
        }
        throw SolventError.unresolved
    }
}
