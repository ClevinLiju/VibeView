import Foundation

// CIP descriptors (R/S, r/s, E/Z) by the hierarchical digraph method: the tree of all paths from the stereocentre, with duplicate
// atoms for multiple bonds and ring closures, compared sphere by sphere with sequence rules 1a, 1b, 2, 3, 4a, 4b, 4c and 5 in
// turn (IUPAC Recommendations 2013, P-92; rule 1b as in Hanson et al., J. Chem. Inf. Model. 2018, 58, 1755). Rules 3 to 5 look
// at the descriptors of the other centres as they are seen from the one in question ("auxiliary" descriptors), worked out from
// the outermost sphere inwards.
//
// No label where these rules leave a tie (rule 6, atropisomers, helices and allenes are not covered), where rules 3 to 5 would
// have to look at a centre whose configuration is not known, or where the tree grows too large.

public enum CIP {
    public enum Label: String, Sendable {
        case R, S, r, s, E, Z
        /// E or Z that a mirror turns round (seqtrans, seqcis).
        case e, z

        /// 1 for the descriptor that goes with R, −1 for the one that goes with S (rules 4b and 5); 0 for those that a mirror keeps.
        fileprivate var hand: Int { self == .R || self == .z ? 1 : self == .S || self == .e ? -1 : 0 }
    }

    public struct Labels: Sendable, Equatable {
        public var centers: [(atom: Int, label: Label?)] = []
        public var doubleBonds: [(a: Int, b: Int, label: Label?)] = []
        public init() {}
        public static func == (x: Labels, y: Labels) -> Bool {
            x.centers.elementsEqual(y.centers) { $0 == $1 } && x.doubleBonds.elementsEqual(y.doubleBonds) { $0 == $1 }
        }
    }

    /// The stereocentres and double bonds of a molecule that have a known configuration, each with its label or nil. `spec`: the
    /// configuration; nil reads it from the coordinates. Bond orders are taken as they are (`SMILES.identificationCopy`).
    public static func labels(_ mol: Molecule, spec given: StereoSpec? = nil) -> Labels {
        let spec = given.map { Stereo.meaningful($0, in: mol) } ?? Stereo.perceive(mol)
        guard !spec.isEmpty else { return Labels() }
        let graph = Graph(mol, spec)
        var out = Labels()
        for t in spec.tetrahedral.sorted(by: { $0.center < $1.center }) { out.centers.append((t.center, Tree(graph, root: t.center).centerLabel())) }
        for d in spec.doubleBonds.map({ (min($0.a, $0.b), max($0.a, $0.b)) }).sorted(by: { $0 < $1 }) {
            out.doubleBonds.append((d.0, d.1, Tree(graph, root: d.0).bondLabel(to: d.1)))
        }
        return out
    }

    /// The molecule as the trees need it.
    private struct Graph {
        var adj: [[Int]]
        /// For each neighbour in `adj`: how many duplicate atoms the bond gives at either end.
        var duplicates: [[Int]]
        var z: [Int]
        var mass: [Double]
        /// Atoms of a delocalised ring: one duplicate, with the mean atomic number of the atoms it may be doubly bonded to.
        var shared: [Int: (sum: Int, count: Int)] = [:]
        var tetra: [Int: TetraStereo] = [:]
        var double: [Int: DoubleBondStereo] = [:]
        /// Whether every centre and double bond that can have a configuration has a known one.
        var complete: Bool
        func key(_ a: Int, _ b: Int) -> Int { min(a, b) * z.count + max(a, b) }

        init(_ m: Molecule, _ spec: StereoSpec) {
            let n = m.atoms.count, adj = m.adjacency()
            self.adj = adj
            z = m.atoms.map(\.atomicNumber)
            mass = m.atoms.map(\.mass)
            let kekule = m.kekuleDisplayOrders()
            var order = [Int: Int]()   // duplicates of each bond
            var pi = [Int: Set<Int>](), partner = [Int: Int]()   // delocalised atoms that take part in a double bond
            // Double bonds of S and P with three or four neighbours count as single ones: d orbitals are left out (P-91.1.4.2.4).
            func hypervalent(_ i: Int) -> Bool { [15, 16, 33, 34].contains(m.atoms[i].atomicNumber) && adj[i].count > 2 }
            for (k, b) in m.bonds.enumerated() {
                let key = min(b.a, b.b) * n + max(b.a, b.b)
                if b.order == .aromatic {
                    if kekule[k] == .double { partner[b.a] = b.b; partner[b.b] = b.a }
                } else if !hypervalent(b.a), !hypervalent(b.b) { order[key] = Int(b.order.rawValue) - 1 }
            }
            for b in m.bonds where b.order == .aromatic && partner[b.a] != nil && partner[b.b] != nil {
                pi[b.a, default: []].insert(b.b); pi[b.b, default: []].insert(b.a)
            }
            // An atom with one possible partner is always bonded to it (C4=C5 of imidazole): both are out of the delocalised part.
            var ends = pi.filter { $0.value.count == 1 }.map(\.key)
            while let a = ends.popLast() {
                guard let only = pi[a], only.count == 1, let b = only.first else { continue }
                pi[a] = nil
                for c in pi.removeValue(forKey: b) ?? [] where c != a { pi[c]?.remove(b); if pi[c]?.count == 1 { ends.append(c) } }
                shared[a] = (m.atoms[b].atomicNumber, 1)
                shared[b] = (m.atoms[a].atomicNumber, 1)
            }
            for (a, others) in pi {
                if others.isEmpty { shared[a] = partner[a].map { (m.atoms[$0].atomicNumber, 1) } }
                else { shared[a] = (others.reduce(0) { $0 + m.atoms[$1].atomicNumber }, others.count) }
            }
            duplicates = (0..<n).map { i in adj[i].map { order[min(i, $0) * n + max(i, $0)] ?? 0 } }
            var centres = [Int: TetraStereo](), bonds = [Int: DoubleBondStereo]()
            for t in spec.tetrahedral { centres[t.center] = t }
            for d in spec.doubleBonds { bonds[min(d.a, d.b) * n + max(d.a, d.b)] = d }
            let all = Stereo.elements(m, parity: { centres[$0]?.parity(for: $1) }, cis: { ra, a, b, rb in
                bonds[min(a, b) * n + max(a, b)].map { $0.a == a ? $0.cis(refA: ra, refB: rb) : $0.cis(refA: rb, refB: ra) } })
            tetra = centres
            double = bonds
            complete = all.centers.allSatisfy { centres[$0] != nil } && all.doubleBonds.allSatisfy { bonds[min($0.a, $0.b) * n + max($0.a, $0.b)] != nil }
        }
    }

    private enum Rule: Int, CaseIterable { case r1a, r1b, r2, r3, r4a, r4b, r4c, r5 }

    /// The hierarchical digraph of one stereocentre. A direction in it is a node and the neighbour it is seen from, so that the
    /// same tree serves for the auxiliary descriptors, which look at it from inside.
    private final class Tree {
        enum Kind { case atom, bondDuplicate, ringDuplicate }
        struct Node {
            var atom: Int, parent: Int, kind: Kind, depth: Int
            /// Depth of the atom that a ring duplicate stands for.
            var original = 0
            /// Atomic number as a fraction.
            var z: (Int, Int)
            var children: [Int]?
            var label: Label?       // of the atom
            var bondLabel: Label?   // of the double bond to the parent
        }
        struct Way: Hashable { var node: Int, from: Int, rule: Int }

        let g: Graph
        var nodes: [Node]
        var sortedCache: [Way: [[Int]]] = [:]
        var handsCache: [Way: [Int]] = [:]
        /// What is left of the work allowed for one centre: comparisons, and atoms in the tree. Used up, there is no label.
        var budget = 1_500_000
        static let nodeLimit = 60_000

        init(_ g: Graph, root: Int) {
            self.g = g
            nodes = [Node(atom: root, parent: -1, kind: .atom, depth: 0, z: (g.z[root], 1))]
        }

        func children(_ i: Int) -> [Int] {
            if let c = nodes[i].children { return c }
            var out: [Int] = []
            let a = nodes[i].atom, depth = nodes[i].depth + 1
            func add(_ atom: Int, _ kind: Kind, original: Int = 0, z: (Int, Int)? = nil) {
                out.append(nodes.count)
                nodes.append(Node(atom: atom, parent: i, kind: kind, depth: depth, original: original, z: z ?? (g.z[atom], 1)))
            }
            if nodes[i].kind == .atom, nodes.count < Tree.nodeLimit {
                let from = nodes[i].parent < 0 ? -1 : nodes[nodes[i].parent].atom
                for (k, x) in g.adj[a].enumerated() {
                    if x != from {
                        var up = nodes[i].parent   // is x on the way to the root?
                        while up >= 0, nodes[up].atom != x { up = nodes[up].parent }
                        if up >= 0 { add(x, .ringDuplicate, original: nodes[up].depth) } else { add(x, .atom) }
                    }
                    for _ in 0..<g.duplicates[a][k] { add(x, .bondDuplicate) }
                }
                if let s = g.shared[a] { add(a, .bondDuplicate, z: (s.sum, s.count)) }
            } else if nodes[i].kind == .atom { budget = 0 }
            nodes[i].children = out
            return out
        }

        func around(_ i: Int, from: Int) -> [Int] {
            var out = children(i)
            if nodes[i].parent >= 0 { out.append(nodes[i].parent) }
            return out.filter { $0 != from }
        }

        /// Label of the double bond between a node and the one it is seen from.
        func bondLabel(_ i: Int, _ from: Int) -> Label? { nodes[i].parent == from ? nodes[i].bondLabel : from >= 0 ? nodes[from].bondLabel : nil }

        // MARK: comparing

        /// Compares two atoms by themselves: > 0 when a ranks higher.
        func compareAtoms(_ rule: Rule, _ a: Int, _ fromA: Int, _ b: Int, _ fromB: Int) -> Int {
            let x = nodes[a], y = nodes[b]
            switch rule {
            case .r1a: return x.z.0 * y.z.1 - y.z.0 * x.z.1
            case .r1b: return x.kind == .ringDuplicate && y.kind == .ringDuplicate ? y.original - x.original : 0
            case .r2:
                let p = x.kind == .atom ? g.mass[x.atom] : 0, q = y.kind == .atom ? g.mass[y.atom] : 0
                return p == q ? 0 : p > q ? 1 : -1
            case .r3:
                func order(_ l: Label?) -> Int { l == .Z || l == .z ? 2 : l == .E || l == .e ? 1 : 0 }
                return order(bondLabel(a, fromA)) - order(bondLabel(b, fromB))
            case .r4a:
                func order(_ l: Label?) -> Int { l == nil ? 0 : l!.hand == 0 ? 1 : 2 }
                let c = order(x.label) - order(y.label)
                return c != 0 ? c : order(bondLabel(a, fromA)) - order(bondLabel(b, fromB))
            case .r4c:
                func order(_ l: Label?) -> Int { l == .r ? 2 : l == .s ? 1 : 0 }
                return order(x.label) - order(y.label)
            case .r4b, .r5: return 0
            }
        }

        /// Compares two branches by one rule, sphere by sphere. The rules before it have found no difference.
        func compare(_ rule: Rule, _ a: Int, _ fromA: Int, _ b: Int, _ fromB: Int) -> Int {
            if a == b { return 0 }
            if rule == .r4b || rule == .r5 { return compareHands(rule, a, fromA, b, fromB) }
            var c = compareAtoms(rule, a, fromA, b, fromB)
            if c != 0 { return c }
            var queue = [(a, fromA, b, fromB)], head = 0
            while head < queue.count {
                let (a, fromA, b, fromB) = queue[head]
                head += 1
                budget -= 1
                if budget <= 0 { return 0 }
                let x = shallow(a, fromA, rule), y = shallow(b, fromB, rule)
                for (p, q) in zip(x, y) { c = compareAtoms(rule, p, a, q, b); if c != 0 { return c } }
                if x.count != y.count { return x.count - y.count }
                if x.isEmpty { continue }
                for (p, q) in zip(sorted(a, fromA, rule).joined(), sorted(b, fromB, rule).joined()) {
                    c = compareAtoms(rule, p, a, q, b)
                    if c != 0 { return c }
                    queue.append((p, a, q, b))
                }
            }
            return 0
        }

        /// The neighbours of a node, highest first, by what they are themselves.
        func shallow(_ i: Int, _ from: Int, _ rule: Rule) -> [Int] {
            insertionSorted(around(i, from: from)) { p, q in
                for r in Rule.allCases where r.rawValue <= rule.rawValue { let c = self.compareAtoms(r, p, i, q, i); if c != 0 { return c } }
                return 0
            }
        }

        /// The neighbours of a node in the order of their branches, highest first; those that the rules up to `rule` can't tell apart together.
        func sorted(_ i: Int, _ from: Int, _ rule: Rule) -> [[Int]] {
            let way = Way(node: i, from: from, rule: rule.rawValue)
            if let known = sortedCache[way] { return known }
            let out = groups(around(i, from: from), at: i, rule)
            sortedCache[way] = out
            return out
        }

        func groups(_ list: [Int], at i: Int, _ rule: Rule) -> [[Int]] {
            func difference(_ p: Int, _ q: Int) -> Int {
                for r in Rule.allCases where r.rawValue <= rule.rawValue { let c = compare(r, p, i, q, i); if c != 0 { return c } }
                return 0
            }
            var out: [[Int]] = []
            for p in insertionSorted(list, difference) {
                if let last = out.last?.first, difference(last, p) == 0 { out[out.count - 1].append(p) } else { out.append([p]) }
            }
            return out
        }

        func insertionSorted(_ list: [Int], _ compare: (Int, Int) -> Int) -> [Int] {
            var out = list
            guard out.count > 1 else { return out }
            for k in 1..<out.count {
                var j = k
                while j > 0, compare(out[j], out[j - 1]) > 0 { out.swapAt(j, j - 1); j -= 1 }
            }
            return out
        }

        /// Rules 4b (like pairs before unlike ones) and 5 (R before S).
        func compareHands(_ rule: Rule, _ a: Int, _ fromA: Int, _ b: Int, _ fromB: Int) -> Int {
            let below = rule == .r5 ? Rule.r4c : .r4a
            func lists(_ i: Int, _ from: Int) -> [[Int]] {
                return (rule == .r5 ? [1] : references(i, from, below)).map { hands(i, from, below, $0) }.sorted { $1.lexicographicallyPrecedes($0) }
            }
            for (x, y) in zip(lists(a, fromA), lists(b, fromB)) { let c = compareLists(x, y); if c != 0 { return c } }
            return 0
        }

        func compareLists(_ x: [Int], _ y: [Int]) -> Int {
            for (p, q) in zip(x, y) where p != q { return p - q }
            return x.count - y.count
        }

        /// The descriptors of a branch in the order of rank: 1 for those like `ref` (R is 1, S is −1), −1 for the others. Branches
        /// that the rules up to `below` can't tell apart are ranked by these lists of their own.
        func hands(_ i: Int, _ from: Int, _ below: Rule, _ ref: Int) -> [Int] {
            let way = Way(node: i, from: from, rule: below.rawValue * 2 + (ref > 0 ? 1 : 0))
            if let known = handsCache[way] { return known }
            var out: [Int] = [], queue = [(i, from)], head = 0
            while head < queue.count {
                let (i, from) = queue[head]
                head += 1
                budget -= 1
                if budget <= 0 { return [] }
                for h in [nodes[i].label?.hand ?? 0, bondLabel(i, from)?.hand ?? 0] where h != 0 { out.append(h * ref) }
                for alike in sorted(i, from, below) {
                    let ranked = alike.count == 1 ? alike : insertionSorted(alike) { self.compareLists(self.hands($0, i, below, ref), self.hands($1, i, below, ref)) }
                    for x in ranked { queue.append((x, i)) }
                }
            }
            handsCache[way] = out
            return out
        }

        /// The descriptor that the others of a branch are compared with: the one of the highest ranked centres, or both where
        /// these are divided.
        func references(_ i: Int, _ from: Int, _ rule: Rule) -> [Int] {
            var level = [[(i, from)]]
            while !level.isEmpty {
                for group in level {
                    let sum = group.flatMap { [nodes[$0.0].label?.hand ?? 0, bondLabel($0.0, $0.1)?.hand ?? 0] }.filter { $0 != 0 }
                    if !sum.isEmpty { let s = sum.reduce(0, +); return s > 0 ? [1] : s < 0 ? [-1] : [1, -1] }
                }
                budget -= level.count
                if budget <= 0 { return [] }
                level = level.flatMap { group -> [[(Int, Int)]] in
                    var next: [[(Int, Int)]] = []
                    for (i, from) in group {
                        for (k, alike) in sorted(i, from, rule).enumerated() {
                            if k == next.count { next.append([]) }
                            next[k] += alike.map { ($0, i) }
                        }
                    }
                    return next
                }
            }
            return []
        }

        // MARK: labels

        /// The substituents of a node in the order of rank; nil where two are the same by the rules up to `rule`. `mirrored`:
        /// whether a mirror leaves the label: rule 5 decided one pair (with two pairs, a mirror turns both and so the label).
        func ranked(_ i: Int, except: Int = -1, _ rule: Rule) -> (atoms: [Int], mirrored: Bool)? {
            let list = around(i, from: except).filter { nodes[$0].kind != .bondDuplicate }
            let found = groups(list, at: i, rule)
            guard budget > 0, found.count == list.count else { return nil }
            return (found.map { nodes[$0[0]].atom }, rule == .r5 && (list.count - groups(list, at: i, .r4c).count) % 2 == 1)
        }

        func center(_ i: Int, _ rule: Rule) -> Label? {
            let c = nodes[i].atom
            guard let t = g.tetra[c], let r = ranked(i, rule) else { return nil }
            guard let anticlockwise = t.parity(for: t.neighbors.contains(c) ? r.atoms + [c] : r.atoms) else { return nil }
            return anticlockwise ? (r.mirrored ? .s : .S) : (r.mirrored ? .r : .R)
        }

        /// Label of the double bond from a node to a child of it.
        func bond(_ i: Int, _ child: Int, _ rule: Rule) -> Label? {
            let a = nodes[i].atom, b = nodes[child].atom
            guard let d = g.double[g.key(a, b)], let x = ranked(i, except: child, rule), let y = ranked(child, except: i, rule),
                  let ra = x.atoms.first, let rb = y.atoms.first else { return nil }
            let cis = d.a == a ? d.cis(refA: ra, refB: rb) : d.cis(refA: rb, refB: ra)
            return x.mirrored != y.mirrored ? (cis ? .z : .e) : (cis ? .Z : .E)
        }

        func centerLabel() -> Label? { label { self.center(0, $0) } }

        func bondLabel(to b: Int) -> Label? {
            guard let child = children(0).first(where: { nodes[$0].atom == b && nodes[$0].kind == .atom }) else { return nil }
            return label(own: child) { self.bond(0, child, $0) }
        }

        private func label(own: Int = -1, _ find: (Rule) -> Label?) -> Label? {
            if let l = find(.r2) { return l }
            guard budget > 0, g.complete, labelInside(own: own) else { return nil }
            forget()
            let l = find(.r5)
            return budget > 0 ? l : nil
        }

        /// Gives every other centre and double bond in the tree its auxiliary descriptor. False when the tree is too large.
        private func labelInside(own: Int) -> Bool {
            var units: [(depth: Int, node: Int, child: Int)] = []
            var i = 0
            while i < nodes.count {
                for c in children(i) where c != own && nodes[c].kind == .atom && g.double[g.key(nodes[i].atom, nodes[c].atom)] != nil {
                    units.append((nodes[i].depth, i, c))
                }
                if i > 0, nodes[i].kind == .atom, g.tetra[nodes[i].atom] != nil { units.append((nodes[i].depth, i, -1)) }
                if budget <= 0 { return false }
                i += 1
            }
            for depth in Set(units.map(\.depth)).sorted(by: >) {
                let found = units.filter { $0.depth == depth }.map { ($0.node, $0.child, $0.child < 0 ? center($0.node, .r5) : bond($0.node, $0.child, .r5)) }
                if budget <= 0 { return false }
                for (node, child, label) in found { if child < 0 { nodes[node].label = label } else { nodes[child].bondLabel = label } }
                forget()
            }
            return true
        }

        /// The auxiliary descriptors have changed.
        private func forget() { sortedCache = [:]; handsCache = [:] }
    }
}
