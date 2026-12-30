import Foundation
import MolCore
import MolSIMD

/// Builds the atoms of a biological assembly (PDBAssembly) from those of the file. Every operator makes a copy of its
/// chains; the first copy of a chain keeps its name, the next ones are "A-2", "A-3" (as in RCSB's assembly files). Bonds are
/// those of the original atoms, copied; the only bonds looked for between copies are disulfides. An atom on a symmetry axis,
/// which an operator maps onto itself, is kept once.
public enum AssemblyBuilder {
    /// Largest structure built (as for supercells). The cartoon draws larger assemblies as copies of the file's atoms.
    public static let maxAtoms = 200_000
    /// From here on, the window asks first.
    public static let largeAtoms = 60_000
    /// Copies of one atom closer than this are the same atom on a symmetry axis (Å).
    static let sameAtom = 0.5

    /// One chain under one operator.
    public struct Copy: Sendable, Equatable {
        public var chain: String
        public var name: String
        public var unit: Int       // index in `operators`
    }

    public struct Plan: Sendable, Equatable {
        public var operators: [[Double]] = []
        public var copies: [Copy] = []
        /// The rotation of a copy's operator.
        func rotation(_ copy: Int) -> simd_double3x3 {
            let o = operators[copies[copy].unit]
            return simd_double3x3(rows: [Vec3(o[0], o[1], o[2]), Vec3(o[4], o[5], o[6]), Vec3(o[8], o[9], o[10])])
        }
    }

    /// The copies of the chains in `present`, in the order of the file's operators.
    public static func plan(_ a: PDBAssembly, present: Set<String>) -> Plan {
        var out = Plan(), used = present, count: [String: Int] = [:], seen = Set<String>()
        for part in a.parts {
            for op in part.operators where op.count == 12 && op.allSatisfy(\.isFinite) {
                let unit: Int
                if let k = out.operators.firstIndex(where: { zip($0, op).allSatisfy { abs($0 - $1) < 1e-5 } }) { unit = k } else { unit = out.operators.count; out.operators.append(op) }
                for chain in part.chains where present.contains(chain) && seen.insert("\(unit)|\(chain)").inserted {
                    var k = count[chain, default: 0] + 1
                    var name = chain
                    if k > 1 { name = "\(chain)-\(k)"; while used.contains(name) { k += 1; name = "\(chain)-\(k)" } }
                    count[chain] = k
                    used.insert(name)
                    out.copies.append(Copy(chain: chain, name: name, unit: unit))
                }
            }
        }
        return out
    }

    public static func apply(_ op: [Double], to p: Vec3) -> Vec3 {
        Vec3(op[0] * p.x + op[1] * p.y + op[2] * p.z + op[3], op[4] * p.x + op[5] * p.y + op[6] * p.z + op[7],
             op[8] * p.x + op[9] * p.y + op[10] * p.z + op[11])
    }

    public struct Placed: Sendable { public var source: Int; public var copy: Int; public var position: Vec3 }
    public struct Expansion: Sendable {
        public var atoms: [Placed] = []
        /// Atoms left out because a copy of them is already there.
        public var shared = 0
        /// Per operator: the new index of each original atom (-1: not in that copy).
        var index: [[Int32]] = []
    }

    /// The atoms of the assembly: `positions` with their `chains` (nil: not in the file, left out) under every copy of the plan.
    public static func expand(positions: [Vec3], chains: [String?], plan: Plan) -> Expansion {
        var out = Expansion()
        var ofChain: [String: [Int]] = [:]
        for (i, c) in chains.enumerated() { if let c { ofChain[c, default: []].append(i) } }
        out.index = [[Int32]](repeating: [Int32](repeating: -1, count: positions.count), count: plan.operators.count)
        for (k, copy) in plan.copies.enumerated() {
            let op = plan.operators[copy.unit], identity = PDBAssembly.isIdentity(op)
            for i in ofChain[copy.chain] ?? [] {
                let p = identity ? positions[i] : apply(op, to: positions[i])
                var there: Int32 = -1
                for u in 0..<out.index.count where out.index[u][i] >= 0 {
                    if simd_length_squared(out.atoms[Int(out.index[u][i])].position - p) < sameAtom * sameAtom { there = out.index[u][i]; break }
                }
                if there >= 0 { out.index[copy.unit][i] = there; out.shared += 1; continue }
                out.index[copy.unit][i] = Int32(out.atoms.count)
                out.atoms.append(Placed(source: i, copy: k, position: p))
            }
        }
        return out
    }

    /// Number of atoms the assembly would have, before atoms on symmetry axes are merged.
    public static func atomCount(_ plan: Plan, perChain: [String: Int]) -> Int {
        plan.copies.reduce(0) { $0 + (perChain[$1.chain] ?? 0) }
    }

    /// `chains`: the chain of every atom of `m` (nil: unknown; such atoms follow the atom they are bonded to).
    public static func build(_ a: PDBAssembly, from m: Molecule, chains: [String?]) -> (molecule: Molecule, shared: Int, bridges: Int) {
        var chains = chains
        let adj = m.adjacency()
        var queue = chains.indices.filter { chains[$0] != nil }, h = 0
        while h < queue.count { let i = queue[h]; h += 1; for j in adj[i] where chains[j] == nil { chains[j] = chains[i]; queue.append(j) } }
        let plan = Self.plan(a, present: Set(chains.compactMap { $0 }))
        let e = expand(positions: m.atoms.map(\.position), chains: chains, plan: plan)
        var out = m
        out.assembly = a.id
        out.disorder = nil   // the alternatives are those of the file's own atoms
        out.atoms = e.atoms.enumerated().map { k, p in
            var x = m.atoms[p.source]; x.id = k; x.position = p.position; x.disorder = nil
            if x.displacement?.count == 6 { x.turnDisplacement(plan.rotation(p.copy)) }
            return x
        }
        out.bonds = []
        out.bonds.reserveCapacity(m.bonds.count * max(1, plan.operators.count))
        var seen = Set<Int64>()
        func add(_ x: Int32, _ y: Int32, _ order: BondOrder) {
            guard x >= 0, y >= 0, x != y, seen.insert(Int64(min(x, y)) << 32 | Int64(max(x, y))).inserted else { return }
            out.bonds.append(Bond(Int(x), Int(y), order: order))
        }
        for index in e.index { for b in m.bonds { add(index[b.a], index[b.b], b.order) } }
        // Disulfides between copies (S–S 1.8–2.3 Å).
        let before = out.bonds.count
        let s = out.atoms.indices.filter { out.atoms[$0].atomicNumber == 16 }
        for (x, y) in NeighborGrid(positions: s.map { out.atoms[$0].position }, cellSize: 2.3).pairs(within: 2.3)
        where plan.copies[e.atoms[s[x]].copy].unit != plan.copies[e.atoms[s[y]].copy].unit
            && simd_length_squared(out.atoms[s[x]].position - out.atoms[s[y]].position) > 1.8 * 1.8 {
            add(Int32(s[x]), Int32(s[y]), .single)
        }
        // The charge scales when every atom was copied equally often; otherwise nothing better than the file's is known.
        if !m.atoms.isEmpty, (e.atoms.count + e.shared) % m.atoms.count == 0, Set(plan.copies.map(\.chain)).count * plan.operators.count == plan.copies.count {
            out.charge = m.charge * ((e.atoms.count + e.shared) / m.atoms.count)
        }
        return (out, e.shared, out.bonds.count - before)
    }
}
