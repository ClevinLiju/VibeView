import Foundation
import MolSIMD
import MolCore

// From the sites of a crystal CIF to the atoms of its cell: the symmetry operations, occupancies, disorder and displacement
// ellipsoids. Written from the IUCr core CIF dictionary and the meaning SHELXL gives to PART numbers.
//
// Disorder: sites with the same _atom_site_disorder_group (1, 2, …) of one _atom_site_disorder_assembly occur together,
// different groups are alternatives. Most files leave the assembly out even when several independent parts are disordered:
// those are told apart by distance (alternatives overlap) and by their occupancies. A negative group is disordered about a
// symmetry element: the images of the group that overlap each other are the alternatives. Sites that share a place without
// a group (two metals in one position) are alternatives too.

/// Finds sites near a point in a periodic cell (fractional coordinates).
struct PeriodicGrid {
    private let cell: UnitCell, n: [Int], skewed: Bool
    private var bins: [Int: [Int]] = [:]
    private(set) var points: [Vec3] = []

    /// `reach`: the largest distance (Å) asked for.
    init(cell: UnitCell, reach: Double) {
        self.cell = cell
        let v = cell.volume
        let star = [simd_length(simd_cross(cell.b, cell.c)) / v, simd_length(simd_cross(cell.a, cell.c)) / v, simd_length(simd_cross(cell.a, cell.b)) / v]
        n = star.map { max(1, min(512, Int(min(512, 1 / (reach * $0))))) }
        skewed = reach > 0.5
    }

    private func bin(_ f: Vec3) -> [Int] {
        (0..<3).map { k in min(n[k] - 1, max(0, Int((f[k] - floor(f[k])) * Double(n[k])))) }
    }

    mutating func add(_ f: Vec3) {
        let b = bin(f)
        bins[(b[0] * n[1] + b[1]) * n[2] + b[2], default: []].append(points.count)
        points.append(f)
    }

    /// Shortest distance between two sites and any of their lattice translations.
    func distance(_ p: Vec3, _ q: Vec3) -> Double {
        var d = p - q
        d -= Vec3(d.x.rounded(), d.y.rounded(), d.z.rounded())
        guard skewed else { return simd_length(cell.cartesian(d) - cell.origin) }
        var best = Double.infinity   // in an oblique cell the nearest image need not be the one with the smallest fractions
        for i in -1...1 { for j in -1...1 { for k in -1...1 {
            best = min(best, simd_length(cell.cartesian(d + Vec3(Double(i), Double(j), Double(k))) - cell.origin))
        } } }
        return best
    }

    /// Indices (in the order added) of the points in the bins around `f`: every point within the reach, and some others.
    func near(_ f: Vec3) -> [Int] {
        let b = bin(f)
        func around(_ k: Int) -> [Int] { n[k] <= 3 ? Array(0..<n[k]) : [(b[k] + n[k] - 1) % n[k], b[k], (b[k] + 1) % n[k]] }
        let (xs, ys, zs) = (around(0), around(1), around(2))
        var out: [Int] = []
        for x in xs { for y in ys { for z in zs { if let list = bins[(x * n[1] + y) * n[2] + z] { out += list } } } }
        return out
    }
}

struct CrystalSites {
    struct Site {
        var z: Int
        var frac: Vec3
        var label: String?
        var occupancy: Double?
        var group = 0
        var assembly: String?
        /// [Uiso] in Å² or the tensor in fractional coordinates.
        var u: [Double]?
        var isotope: Int?
    }

    let sites: [Site]
    let ops: [SymOp]
    let cell: UnitCell

    private var assemblies: [Disorder.Assembly] = []
    /// Per site: its assembly and component. Of a site in a negative group: the component of its first orientation.
    private var tag: [DisorderTag?]
    /// Per site in a negative group, per operation: the orientation (nil: the same image as an earlier operation's).
    private var orientation: [Int: [Int?]] = [:]

    static func build(_ sites: [Site], ops: [SymOp], cell: UnitCell) -> (atoms: [Atom], disorder: Disorder?) {
        var b = CrystalSites(sites: sites, ops: ops, cell: cell)
        b.findShared()
        b.findGroups()
        return b.place()
    }

    private init(sites: [Site], ops: [SymOp], cell: UnitCell) {
        self.sites = sites; self.ops = ops; self.cell = cell
        tag = [DisorderTag?](repeating: nil, count: sites.count)
    }

    // MARK: placing

    private static func wrapped(_ op: SymOp, _ p: Vec3) -> Vec3 {
        var f = op.apply(p)
        f -= Vec3(floor(f.x), floor(f.y), floor(f.z))
        for k in 0..<3 where f[k] > 1 - 1e-6 { f[k] = 0 }
        return f
    }

    /// Applies every operation, wraps into [0, 1) and drops images that land on an atom already placed (of the same element
    /// and the same alternative).
    private func place() -> (atoms: [Atom], disorder: Disorder?) {
        var grid = PeriodicGrid(cell: cell, reach: 0.1)
        var out: [Atom] = []
        for (i, s) in sites.enumerated() {
            for (k, op) in ops.enumerated() {
                var t = tag[i]
                if let turns = orientation[i] {
                    guard let o = turns[k] else { continue }
                    t!.component += o
                }
                let f = Self.wrapped(op, s.frac)
                if grid.near(f).contains(where: { out[$0].atomicNumber == s.z && out[$0].disorder == t && grid.distance(grid.points[$0], f) < 0.1 }) { continue }
                grid.add(f)
                var a = Atom(id: out.count, atomicNumber: s.z, position: cell.cartesian(f))
                a.label = s.label
                a.isotope = s.isotope
                a.disorder = t
                if let o = s.occupancy, abs(o - 1) > 1e-6 { a.occupancy = o }
                if let u = s.u { a.displacement = u.count == 6 ? Displacement.cartesian(fractional: Displacement.turned(u, by: op.rot), cell: cell) : u }
                out.append(a)
            }
        }
        guard !assemblies.isEmpty else { return (out, nil) }
        let major = assemblies.map(\.major)
        let hidden = out.filter { a in a.disorder.map { $0.component != major[$0.assembly] } ?? false }
        var shown = out.filter { a in a.disorder.map { $0.component == major[$0.assembly] } ?? true }
        for i in shown.indices { shown[i].id = i }
        return (shown, Disorder(assemblies: assemblies, hidden: hidden))
    }

    // MARK: finding the alternatives

    private func radius(_ i: Int) -> Double { Elements.element(sites[i].z).covalentRadius }

    /// Labels of the first few sites, for the list of assemblies.
    private func names(_ list: [Int]) -> String {
        let l = list.compactMap { sites[$0].label }
        return l.prefix(4).joined(separator: ", ") + (l.count > 4 ? " …" : "")
    }

    /// The mean of what is stated.
    private func occupancy(_ list: [Int]) -> Double? {
        let o = list.compactMap { sites[$0].occupancy }
        return o.isEmpty ? nil : (o.reduce(0, +) / Double(o.count) * 1e6).rounded() / 1e6
    }

    private static func groups(of n: Int, joined: [(Int, Int)]) -> [[Int]] {
        var parent = Array(0..<n)
        func root(_ i: Int) -> Int { var i = i; while parent[i] != i { parent[i] = parent[parent[i]]; i = parent[i] }; return i }
        for (a, b) in joined { let x = root(a), y = root(b); if x != y { parent[max(x, y)] = min(x, y) } }
        var out: [Int: [Int]] = [:]
        for i in 0..<n { out[root(i), default: []].append(i) }
        return out.keys.sorted().map { out[$0]! }
    }

    /// Partly occupied sites without a group in one place: two elements sharing a position, or a split atom.
    private mutating func findShared() {
        let part = sites.indices.filter { sites[$0].group == 0 && (sites[$0].occupancy ?? 1) < 0.999 }
        guard part.count > 1 else { return }
        var grid = PeriodicGrid(cell: cell, reach: 0.5), pairs: [(Int, Int)] = []
        for (k, i) in part.enumerated() {
            for j in grid.near(sites[i].frac) where grid.distance(grid.points[j], sites[i].frac) < 0.5 { pairs.append((j, k)) }
            grid.add(sites[i].frac)
        }
        var known: [String: Int] = [:]
        for cluster in Self.groups(of: part.count, joined: pairs) where cluster.count > 1 {
            // Two entries of one element in exactly the same place (Fe2+ and Fe3+) are one alternative.
            var kinds: [[Int]] = []
            for i in cluster.map({ part[$0] }) {
                if let k = kinds.firstIndex(where: { sites[$0[0]].z == sites[i].z && grid.distance(sites[$0[0]].frac, sites[i].frac) < 0.1 }) { kinds[k].append(i) } else { kinds.append([i]) }
            }
            guard kinds.count > 1 else { continue }
            let symbols = kinds.map { Elements.symbol(sites[$0[0]].z) }, distinct = Set(symbols).count == symbols.count
            let parts = kinds.enumerated().map { k, list in
                Disorder.Component(name: distinct ? symbols[k] : sites[list[0]].label ?? "\(symbols[k]) \(k + 1)", occupancy: list.compactMap { sites[$0].occupancy }.reduce(0, +))
            }
            // The same mixture at many positions of an alloy or mineral is one choice.
            let key = parts.map { String(format: "%@ %.3f", $0.name, $0.occupancy ?? 0) }.joined(separator: "|")
            let id = known[key] ?? assemblies.count
            if known[key] == nil {
                known[key] = id
                assemblies.append(.init(name: "\(id + 1)", sites: names(cluster.map { part[$0] }), components: parts))
            }
            for (c, list) in kinds.enumerated() { for i in list { tag[i] = DisorderTag(assembly: id, component: c) } }
        }
    }

    /// Sites with a disorder group.
    private mutating func findGroups() {
        var named: [String: [Int]] = [:], order: [String] = [], loose: [Int] = []
        for i in sites.indices where sites[i].group != 0 {
            if let a = sites[i].assembly { if named[a] == nil { order.append(a) }; named[a, default: []].append(i) } else { loose.append(i) }
        }
        for a in order { add(name: a, named[a]!) }
        for list in split(loose) { add(name: "\(assemblies.count + 1)", list) }
    }

    /// One assembly: its groups, each negative one as many times as it has orientations.
    private mutating func add(name: String, _ list: [Int]) {
        let id = assemblies.count
        let numbers = Set(list.map { sites[$0].group }).sorted { abs($0) != abs($1) ? abs($0) < abs($1) : $0 > $1 }
        var parts: [Disorder.Component] = [], tags: [Int: DisorderTag] = [:], turns: [Int: [Int?]] = [:]
        for g in numbers {
            let members = list.filter { sites[$0].group == g }, occ = occupancy(members)
            for i in members { tags[i] = DisorderTag(assembly: id, component: parts.count) }
            let title = numbers.count > 1 ? "group \(abs(g))" : ""
            var count = 1
            if g < 0 {
                for piece in connected(members) {
                    let o = orientations(piece)
                    count = max(count, (o.compactMap { $0 }.max() ?? 0) + 1)
                    for i in piece { turns[i] = o }
                }
            }
            for k in 0..<count {
                let turn = count > 1 ? "orientation \(k + 1)" : ""
                parts.append(.init(name: [title.isEmpty && turn.isEmpty ? "group \(abs(g))" : title, turn].filter { !$0.isEmpty }.joined(separator: ", "), occupancy: occ))
            }
        }
        guard parts.count > 1 else { return }   // no alternative is described: ordinary atoms of a partly occupied site
        assemblies.append(.init(name: name, sites: names(list), components: parts))
        for (i, t) in tags { tag[i] = t }
        for (i, o) in turns { orientation[i] = o }
    }

    /// Pieces of a negative group: sites within bonding distance as listed.
    private func connected(_ list: [Int]) -> [[Int]] {
        var grid = PeriodicGrid(cell: cell, reach: 5), pairs: [(Int, Int)] = []
        for (k, i) in list.enumerated() {
            for j in grid.near(sites[i].frac) where grid.distance(grid.points[j], sites[i].frac) < radius(list[j]) + radius(i) + 0.45 { pairs.append((j, k)) }
            grid.add(sites[i].frac)
        }
        return Self.groups(of: list.count, joined: pairs).map { $0.map { list[$0] } }
    }

    /// For every operation the orientation its image of `piece` belongs to: images that overlap or touch each other differ.
    /// nil: the image is one that an earlier operation gave.
    private func orientations(_ piece: [Int]) -> [Int?] {
        let reach = 2 * (piece.map(radius).max() ?? 1) + 0.45
        var grid = PeriodicGrid(cell: cell, reach: reach)
        var out: [Int?] = [], image: [Int] = []   // per point of the grid: its operation
        var kept: [[Vec3]] = []
        for op in ops {
            let f = piece.map { Self.wrapped(op, sites[$0].frac) }
            if kept.contains(where: { zip($0, f).allSatisfy { grid.distance($0, $1) < 0.1 } }) { out.append(nil); continue }
            var taken = Set<Int>()
            for (k, p) in f.enumerated() {
                for j in grid.near(p) {
                    let other = piece[j % piece.count]
                    if grid.distance(grid.points[j], p) < radius(other) + radius(piece[k]) + 0.45 { taken.insert(out[image[j]]!) }
                }
            }
            var o = 0
            while taken.contains(o) { o += 1 }
            for p in f { grid.add(p); image.append(out.count) }
            kept.append(f)
            out.append(o)
        }
        return out
    }

    /// Sites whose assembly the file does not name, as the independent parts they are.
    private func split(_ list: [Int]) -> [[Int]] {
        guard !list.isEmpty else { return [] }
        var grid = PeriodicGrid(cell: cell, reach: 5), pairs: [(Int, Int)] = [], owner: [(site: Int, own: Bool)] = []
        for (k, i) in list.enumerated() {
            for (n, op) in ops.enumerated() where n == 0 || sites[i].group > 0 { grid.add(Self.wrapped(op, sites[i].frac)); owner.append((k, n == 0)) }
        }
        for (k, i) in list.enumerated() {
            let f = Self.wrapped(.identity, sites[i].frac)
            for j in grid.near(f) where owner[j].site != k {
                let other = list[owner[j].site], d = grid.distance(grid.points[j], f)
                if d < (sites[other].group == sites[i].group ? radius(other) + radius(i) + 0.45 : 2) { pairs.append((k, owner[j].site)) }
            }
        }
        // Parts with the same groups and occupancies are refined together: one assembly.
        struct Part { var sites: [Int]; var occupancy: [Int: Double?] }
        var parts: [String: Part] = [:], order: [String] = []
        for piece in Self.groups(of: list.count, joined: pairs).map({ $0.map { list[$0] } }) {
            let byGroup = Dictionary(grouping: piece) { sites[$0].group }
            let occ = byGroup.mapValues { occupancy($0) }
            let key = occ.keys.sorted().map { g in "\(g):" + (occ[g]!.map { String(format: "%.2f", $0) } ?? "?") }.joined(separator: " ")
            if parts[key] == nil { order.append(key); parts[key] = Part(sites: piece, occupancy: occ) } else { parts[key]!.sites += piece }
        }
        // A group on its own whose alternative is further away (a solvent that is one molecule or another): the occupancies add up to 1.
        var out = order.map { parts[$0]! }
        var i = 0
        while i < out.count {
            if out[i].occupancy.count == 1, let (g, a) = out[i].occupancy.first, let a, g > 0,
               let j = out.indices.first(where: { j in
                   guard j > i, out[j].occupancy.count == 1, let (h, b) = out[j].occupancy.first, let b, h > 0 else { return false }
                   return h != g && abs(a + b - 1) < 0.02
               }) {
                out[i].sites += out[j].sites
                out[i].occupancy.merge(out[j].occupancy) { x, _ in x }
                out.remove(at: j)
            }
            i += 1
        }
        return out.map { $0.sites.sorted() }
    }
}
