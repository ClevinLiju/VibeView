import Foundation
import MolSIMD

// 2D structure depiction: coordinates for a skeletal (ChemDraw-style) drawing of a molecule.
//
// Hydrogens on a single heavy atom are folded into their parent (drawn as "OH", "NH2"…); rings are laid out as
// regular polygons (fused rings share an edge, spiro rings an atom, bridged rings are relaxed by springs);
// chains zig-zag at 120°; substituents fan out into the largest free angle. Clashes are then reduced by flipping
// the smaller side of acyclic bonds. Coordinates are in bond lengths (1.0 = one bond).

public typealias Vec2 = SIMD2<Double>

/// A molecule prepared for 2D drawing.
public struct Depiction: Sendable, Equatable {
    /// Drawn atoms (heavy atoms, plus hydrogens that cannot be folded into a parent).
    public var molecule: Molecule
    /// Index in the source molecule for each drawn atom.
    public var sourceIndex: [Int]
    /// Hydrogens folded into each drawn atom (explicit H in the source plus implicit ones, if any).
    public var hydrogenCount: [Int]
    /// Formal charge of each drawn atom.
    public var formalCharge: [Int]
    /// 2D coordinates of each drawn atom, in bond lengths.
    public var points: [Vec2]
    /// Bond orders to draw (aromatic bonds as one Kekulé structure).
    public var displayOrders: [BondOrder]
    /// Stereo bonds to draw as wedges (bond index → narrow-end atom and kind), from the tetrahedral centres.
    public var wedges: [Int: Wedge] = [:]

    public struct Wedge: Sendable, Equatable {
        public enum Kind: Sendable { case solid, hashed }
        /// The stereocentre (narrow end).
        public var from: Int
        public var kind: Kind
        public init(from: Int, kind: Kind) { self.from = from; self.kind = kind }
    }

    /// Bounding box of the points.
    public var bounds: (min: Vec2, max: Vec2) {
        guard let f = points.first else { return (.zero, .zero) }
        var lo = f, hi = f
        for p in points { lo = simd_min(lo, p); hi = simd_max(hi, p) }
        return (lo, hi)
    }

    /// The depiction as a flat 3D molecule (z = 0) in Ångström, for viewing the drawing as sticks in 3D.
    /// `bondLength` is the Å length of one drawn bond; folded hydrogens are added back when `hydrogens`.
    public func flatMolecule(bondLength: Double = 1.45, hydrogens: Bool = false) -> Molecule {
        var m = Molecule(title: molecule.title)
        for (i, a) in molecule.atoms.enumerated() {
            var b = Atom(id: i, atomicNumber: a.atomicNumber, position: Vec3(points[i].x * bondLength, points[i].y * bondLength, 0))
            b.customColor = a.customColor
            b.pseudoLabel = a.pseudoLabel
            m.atoms.append(b)
        }
        for (k, b) in molecule.bonds.enumerated() { m.bonds.append(Bond(b.a, b.b, order: displayOrders[k])) }
        guard hydrogens else { return m }
        let adj = molecule.adjacency()
        for i in molecule.atoms.indices where hydrogenCount[i] > 0 {
            let dirs = Depiction.freeDirections(at: points[i], neighbours: adj[i].map { points[$0] }, count: hydrogenCount[i])
            for d in dirs {
                let p = points[i] + d * 0.75
                let h = m.atoms.count
                m.atoms.append(Atom(id: h, atomicNumber: 1, position: Vec3(p.x * bondLength, p.y * bondLength, 0)))
                m.bonds.append(Bond(i, h))
            }
        }
        return m
    }

    /// Directions (unit vectors) for `count` new bonds at a point, spread over the largest free angle.
    public static func freeDirectionsPublic(at p: Vec2, neighbours: [Vec2], count: Int) -> [Vec2] {
        freeDirections(at: p, neighbours: neighbours, count: count)
    }

    static func freeDirections(at p: Vec2, neighbours: [Vec2], count: Int) -> [Vec2] {
        guard count > 0 else { return [] }
        let angles = neighbours.map { atan2($0.y - p.y, $0.x - p.x) }.sorted()
        if angles.isEmpty {
            return (0..<count).map { k in let a = Double(k) * 2 * .pi / Double(count); return Vec2(cos(a), sin(a)) }
        }
        if angles.count == 1 {
            // Opposite the one bond, fanned out 120° apart (two) or 90° (three).
            let back = angles[0] + .pi
            let spread = count == 1 ? 0 : min(2 * .pi / 3, 2 * .pi / Double(count + 1))
            return (0..<count).map { k in
                let a = back + (Double(k) - Double(count - 1) / 2) * spread
                return Vec2(cos(a), sin(a))
            }
        }
        var bestStart = 0.0, bestGap = -1.0
        for k in angles.indices {
            let a = angles[k], b = k + 1 < angles.count ? angles[k + 1] : angles[0] + 2 * .pi
            if b - a > bestGap { bestGap = b - a; bestStart = a }
        }
        return (0..<count).map { k in
            let a = bestStart + bestGap * Double(k + 1) / Double(count + 1)
            return Vec2(cos(a), sin(a))
        }
    }
}

public enum Depictor {
    /// Prepare and lay out a depiction. `formalCharges` (index-aligned with `m.atoms`) overrides the heuristic
    /// charges derived from bond orders. `keepHydrogens` draws every hydrogen as its own atom.
    /// `stereo` (indices of `m`): cis/trans and wedges to honour; nil reads them from the coordinates (cis/trans also from flat ones).
    public static func depict(_ m: Molecule, formalCharges: [Int]? = nil, keepHydrogens: Bool = false,
                              stereo: StereoSpec? = nil) -> Depiction {
        let spec = stereo ?? Stereo.perceive(m)
        var d = prepare(m, formalCharges: formalCharges, keepHydrogens: keepHydrogens, stereo: spec)
        d.points = layout(d.molecule)
        if !spec.isEmpty { applyStereo(&d, source: m, spec: spec) }
        return d
    }

    /// Depict a SMILES string (charges, aromaticity and stereo as written).
    public static func depict(smiles: String) throws -> Depiction {
        let r = try SMILES.parse(smiles, addHydrogens: true)
        var d = depict(r.molecule, formalCharges: r.formalCharges, stereo: r.stereo)
        d.molecule.title = smiles
        return d
    }

    /// Coordinates that span three dimensions (not a flat sketch or all zero).
    public static func isThreeDimensionalPublic(_ m: Molecule) -> Bool { isThreeDimensional(m) }

    static func isThreeDimensional(_ m: Molecule) -> Bool {
        guard m.atoms.count >= 4 else { return false }
        let zs = m.atoms.map(\.position.z), xs = m.atoms.map(\.position.x)
        return (zs.max()! - zs.min()!) > 0.3 && (xs.max()! - xs.min()!) > 0.3
    }

    // MARK: Stereo in 2D

    /// Make double bonds cis/trans as specified (mirroring one side, or in a ring one atom) and choose wedges for tetrahedral centres.
    static func applyStereo(_ d: inout Depiction, source m: Molecule, spec: StereoSpec) {
        var toDraw = [Int: Int]()                         // source index → drawn index
        for (k, s) in d.sourceIndex.enumerated() { toDraw[s] = k }
        let dm = d.molecule
        let adj = dm.adjacency()
        // Double bonds: mirror the b side across the bond when the drawing has the wrong geometry.
        struct Drawn { var a: Int, b: Int, ra: Int, rb: Int, cis: Bool }
        let doubles = spec.doubleBonds.compactMap { db -> Drawn? in
            guard let a = toDraw[db.a], let b = toDraw[db.b] else { return nil }
            // references must be drawn; fall back to the other substituent (flipping the relation)
            func drawnRef(_ x: Int, _ ref: Int, _ other: Int) -> (Int, Bool)? {
                if let r = toDraw[ref] { return (r, false) }
                if let alt = adj[x].first(where: { $0 != other }) { return (alt, true) }
                return nil
            }
            guard let (ra, fa) = drawnRef(a, db.refA, b), let (rb, fb) = drawnRef(b, db.refB, a) else { return nil }
            var wantCis = db.cis
            if fa { wantCis.toggle() }
            if fb { wantCis.toggle() }
            return Drawn(a: a, b: b, ra: ra, rb: rb, cis: wantCis)
        }
        func right(_ db: Drawn, _ points: [Vec2]) -> Bool {
            let pa = points[db.a], e = points[db.b] - pa
            func side(_ q: Vec2) -> Double { let v = q - pa; return e.x * v.y - e.y * v.x }
            return (side(points[db.ra]) * side(points[db.rb]) > 0) == db.cis
        }
        /// Atoms reached from `start` without going through `blocked`.
        func reach(_ start: Int, _ blocked: Int) -> Set<Int> {
            var seen: Set<Int> = [start], stack = [start]
            while let x = stack.popLast() { for y in adj[x] where y != blocked && !seen.contains(y) { seen.insert(y); stack.append(y) } }
            return seen
        }
        for db in doubles where !right(db, d.points) {
            let (a, b) = (db.a, db.b), pa = d.points[a]
            // atoms on b's side (not reachable from a without crossing the double bond)
            let seen = reach(b, a)
            if adj[a].contains(where: { $0 != b && seen.contains($0) }) {
                // In a ring: one of the two atoms, with what hangs on it, is mirrored through the line between its neighbours in
                // the ring, so that it points inwards. The one that spoils no other double bond and leaves more room.
                var best: (points: [Vec2], wrong: Int, room: Double)?
                for (x, y) in [(a, b), (b, a)] {
                    let sides = adj[x].filter { $0 != y }.map { (first: $0, atoms: reach($0, x)) }
                    let ring = sides.filter { $0.atoms.contains(y) }
                    guard ring.count == 1 else { continue }   // (x is in two rings)
                    let p = d.points[y], line = d.points[ring[0].first] - p
                    guard simd_length(line) > 1e-6 else { continue }
                    let u = simd_normalize(line), moved = sides.filter { !$0.atoms.contains(y) }.reduce(Set([x])) { $0.union($1.atoms) }
                    var points = d.points
                    for k in moved { let v = points[k] - p; points[k] = p + 2 * simd_dot(v, u) * u - v }
                    var room = Double.infinity
                    for k in moved { for o in points.indices where !moved.contains(o) && !adj[k].contains(o) { room = min(room, simd_distance(points[k], points[o])) } }
                    let wrong = doubles.filter { !right($0, points) }.count
                    if best == nil || (wrong, -room) < (best!.wrong, -best!.room) { best = (points, wrong, room) }
                }
                if let best { d.points = best.points }
                continue
            }
            let u = simd_normalize(d.points[b] - pa)
            for x in seen where x != b {
                let v = d.points[x] - pa
                let along = simd_dot(v, u) * u
                d.points[x] = pa + along - (v - along)
            }
        }
        // Wedges: one bond per centre, solid (toward the viewer) or hashed, matching the parity.
        var used = Set<Int>()
        let centres = Set(spec.tetrahedral.compactMap { toDraw[$0.center] })
        for t in spec.tetrahedral {
            guard let c = toDraw[t.center] else { continue }
            let drawnNbrs = adj[c]
            // 2D positions for the four neighbours; hydrogens that aren't drawn sit in the free direction
            func pos2(_ s: Int) -> Vec2 { toDraw[s].map { d.points[$0] } ?? d.points[c] }
            let ringAtoms = dm.ringAtomMask()
            let candidates = drawnNbrs.sorted { x, y in
                func score(_ n: Int) -> Int {
                    (centres.contains(n) ? 4 : 0) + (ringAtoms[n] && ringAtoms[c] && dm.isRingBond(c, n) ? 2 : 0) + (adj[n].count > 1 ? 1 : 0)
                }
                return score(x) < score(y)
            }
            for n in candidates {
                guard let k = dm.bondIndex(c, n), !used.contains(k), dm.bonds[k].order == .single else { continue }
                let src = d.sourceIndex[n]
                // A hydrogen that isn't drawn points opposite the wedge (behind the centre when the wedge comes
                // toward the viewer), as ChemDraw and RDKit read it; drawn neighbours lie in the plane.
                let cpos = d.points[c]
                let p = t.neighbors.map { s -> Vec3 in
                    if s == src { let q = pos2(s); return Vec3(q.x, q.y, 1) }
                    if toDraw[s] == nil { return Vec3(cpos.x, cpos.y, -1) }
                    let q = pos2(s); return Vec3(q.x, q.y, 0)
                }
                guard let ac = Stereo.anticlockwise(p, tolerance: 1e-4) else { continue }
                d.wedges[k] = Depiction.Wedge(from: c, kind: ac == t.anticlockwise ? .solid : .hashed)
                used.insert(k)
                break
            }
        }
    }

    // MARK: Preparation

    /// Isotopes are drawn as atoms, and so is the hydrogen that makes a C=N–H cis or trans.
    static func prepare(_ m: Molecule, formalCharges: [Int]?, keepHydrogens: Bool, stereo: StereoSpec = StereoSpec()) -> Depiction {
        let n = m.atoms.count
        let adj = m.adjacency()
        var fold = [Bool](repeating: false, count: n)   // hydrogen folded into its parent
        if !keepHydrogens {
            for i in 0..<n where m.atoms[i].atomicNumber == 1 && adj[i].count == 1 && m.atoms[adj[i][0]].atomicNumber != 1 && m.atoms[i].isotope == nil {
                fold[i] = true
            }
            for h in SMILES.imineHydrogens(m, adj, stereo) { fold[h] = false }
        }
        var newIndex = [Int](repeating: -1, count: n)
        var out = Molecule(charge: m.charge, multiplicity: m.multiplicity, title: m.title)
        var source: [Int] = []
        for i in 0..<n where !fold[i] {
            newIndex[i] = out.atoms.count
            var a = m.atoms[i]; a.id = out.atoms.count
            out.atoms.append(a); source.append(i)
        }
        let display = m.kekuleDisplayOrders()
        var orders: [BondOrder] = []
        for (k, b) in m.bonds.enumerated() where b.a < n && b.b < n && newIndex[b.a] >= 0 && newIndex[b.b] >= 0 && b.a != b.b {
            out.bonds.append(Bond(newIndex[b.a], newIndex[b.b], order: b.order))
            orders.append(display[k])
        }
        var hCount = [Int](repeating: 0, count: out.atoms.count)
        for i in 0..<n where fold[i] { hCount[newIndex[adj[i][0]]] += 1 }
        let charges = (formalCharges?.count == n ? formalCharges! : m.formalCharges())
        return Depiction(molecule: out, sourceIndex: source, hydrogenCount: hCount,
                         formalCharge: source.map { charges.indices.contains($0) ? charges[$0] : 0 },
                         points: [Vec2](repeating: .zero, count: out.atoms.count), displayOrders: orders)
    }

    // MARK: Layout

    /// 2D coordinates (bond length 1) for every atom of `m`, components side by side.
    public static func layout(_ m: Molecule) -> [Vec2] {
        let n = m.atoms.count
        guard n > 0 else { return [] }
        let adj = m.adjacency()
        var pts = [Vec2](repeating: .zero, count: n)
        // Connected components, largest first.
        var comp = [Int](repeating: -1, count: n)
        var comps: [[Int]] = []
        for s in 0..<n where comp[s] < 0 {
            var q = [s]; comp[s] = comps.count; var h = 0
            while h < q.count { let u = q[h]; h += 1; for v in adj[u] where comp[v] < 0 { comp[v] = comps.count; q.append(v) } }
            comps.append(q)
        }
        let rings = m.smallestSetOfSmallestRings()
        var x = 0.0
        for c in comps.sorted(by: { $0.count > $1.count }) {
            let set = Set(c)
            var engine = ComponentLayout(m: m, adj: adj, atoms: c, rings: rings.filter { set.contains($0[0]) })
            let local = orient(engine.run(), atoms: c)
            var lo = Vec2(.infinity, .infinity), hi = -lo
            for i in c { lo = simd_min(lo, local[i]); hi = simd_max(hi, local[i]) }
            let shift = Vec2(x - lo.x, -(lo.y + hi.y) / 2)
            for i in c { pts[i] = local[i] + shift }
            x += (hi.x - lo.x) + 1.6
        }
        return pts
    }

    /// Rotate so the long axis is horizontal, snapped to 30° steps so bonds keep their textbook angles.
    static func orient(_ p: [Vec2], atoms: [Int]) -> [Vec2] {
        guard atoms.count > 2 else {
            if atoms.count == 2 {   // a lone bond: horizontal
                var q = p; let a = atoms[0], b = atoms[1]
                let d = simd_length(p[b] - p[a])
                q[a] = .zero; q[b] = Vec2(d, 0); return q
            }
            return p
        }
        var c = Vec2.zero
        for i in atoms { c += p[i] }
        c /= Double(atoms.count)
        var sxx = 0.0, sxy = 0.0, syy = 0.0
        for i in atoms { let d = p[i] - c; sxx += d.x * d.x; sxy += d.x * d.y; syy += d.y * d.y }
        let theta = 0.5 * atan2(2 * sxy, sxx - syy)          // long-axis angle
        let step = Double.pi / 6
        let snapped = (theta / step).rounded() * step
        let r = -snapped, cs = cos(r), sn = sin(r)
        var q = p
        for i in atoms { let d = p[i] - c; q[i] = Vec2(cs * d.x - sn * d.y, sn * d.x + cs * d.y) }
        return q
    }
}

/// Lays out one connected component.
private struct ComponentLayout {
    let m: Molecule
    let adj: [[Int]]
    let atoms: [Int]
    let rings: [[Int]]
    var pos: [Vec2]
    var placed: [Bool]
    /// Ring system id per atom (-1 = acyclic).
    var system: [Int]
    var systems: [[Int]] = []      // ring indices per system
    var systemAtoms: [[Int]] = []
    var turn: [Double]             // zig-zag sign of the bond that placed the atom

    init(m: Molecule, adj: [[Int]], atoms: [Int], rings: [[Int]]) {
        self.m = m; self.adj = adj; self.atoms = atoms; self.rings = rings
        let n = m.atoms.count
        pos = [Vec2](repeating: .zero, count: n)
        placed = [Bool](repeating: false, count: n)
        system = [Int](repeating: -1, count: n)
        turn = [Double](repeating: 1, count: n)
        buildSystems()
    }

    mutating func buildSystems() {
        // Union rings that share atoms.
        var parent = Array(rings.indices)
        func find(_ x: Int) -> Int { var x = x; while parent[x] != x { parent[x] = parent[parent[x]]; x = parent[x] }; return x }
        var owner: [Int: Int] = [:]
        for (r, ring) in rings.enumerated() {
            for a in ring {
                if let o = owner[a] { let ra = find(r), rb = find(o); if ra != rb { parent[ra] = rb } } else { owner[a] = r }
            }
        }
        var idOf: [Int: Int] = [:]
        for r in rings.indices {
            let root = find(r)
            if idOf[root] == nil { idOf[root] = systems.count; systems.append([]); systemAtoms.append([]) }
            systems[idOf[root]!].append(r)
        }
        for (s, rs) in systems.enumerated() {
            var set = Set<Int>()
            for r in rs { set.formUnion(rings[r]) }
            systemAtoms[s] = set.sorted()
            for a in set { system[a] = s }
        }
    }

    mutating func run() -> [Vec2] {
        if atoms.count == 1 { return pos }
        // Start from the biggest ring system, else from one end of the longest chain.
        if let s = systems.indices.max(by: { systemAtoms[$0].count < systemAtoms[$1].count }) {
            let local = layoutSystem(s)
            for a in systemAtoms[s] { pos[a] = local[a]!; placed[a] = true }
            var queue = systemAtoms[s]
            grow(&queue)
        } else {
            let start = farthest(from: farthest(from: atoms[0]))
            pos[start] = .zero; placed[start] = true
            // First bond at -30° so the chain zig-zags along x.
            if let v = adj[start].first {
                pos[v] = Vec2(cos(-.pi / 6), sin(-.pi / 6)); placed[v] = true; turn[v] = 1
                var queue = [start, v]
                if system[v] >= 0 { placeSystem(system[v], anchor: v, from: start); queue += systemAtoms[system[v]] }
                grow(&queue)
            }
        }
        // Anything left (shouldn't happen): place near the origin.
        for a in atoms where !placed[a] { pos[a] = Vec2(Double(a % 7), -3); placed[a] = true }
        untangle()
        return pos
    }

    func farthest(from s: Int) -> Int {
        var dist = [Int: Int](); dist[s] = 0
        var q = [s], h = 0, last = s
        while h < q.count {
            let u = q[h]; h += 1; last = u
            for v in adj[u] where dist[v] == nil { dist[v] = dist[u]! + 1; q.append(v) }
        }
        return last
    }

    /// Size of the subtree hanging off `v` when coming from `u` (for branch ordering).
    func branchSize(_ v: Int, from u: Int) -> Int {
        var seen: Set<Int> = [u, v], stack = [v], count = 0
        while let x = stack.popLast() {
            count += 1
            if count > 200 { return count }
            for y in adj[x] where !seen.contains(y) { seen.insert(y); stack.append(y) }
        }
        return count
    }

    /// Breadth-first growth from already placed atoms.
    mutating func grow(_ queue: inout [Int]) {
        var head = 0
        while head < queue.count {
            let u = queue[head]; head += 1
            let kids = adj[u].filter { !placed[$0] }.sorted { branchSize($0, from: u) > branchSize($1, from: u) }
            guard !kids.isEmpty else { continue }
            let placedNbrs = adj[u].filter { placed[$0] }
            let dirs = directions(for: u, placedNeighbours: placedNbrs, count: kids.count)
            for (k, v) in kids.enumerated() {
                pos[v] = pos[u] + dirs[k].dir
                placed[v] = true
                turn[v] = dirs[k].turn
                queue.append(v)
                if system[v] >= 0 && system[v] != system[u] {
                    placeSystem(system[v], anchor: v, from: u)
                    queue += systemAtoms[system[v]].filter { $0 != v }
                }
            }
        }
    }

    func isLinear(_ u: Int) -> Bool {
        // sp centres: a triple bond, or two double bonds (allene, CO2).
        var doubles = 0
        for b in m.bonds where b.a == u || b.b == u {
            if b.order == .triple { return true }
            if b.order == .double { doubles += 1 }
        }
        return doubles >= 2
    }

    func directions(for u: Int, placedNeighbours: [Int], count: Int) -> [(dir: Vec2, turn: Double)] {
        let p = pos[u]
        if placedNeighbours.count == 1 {
            let back = pos[placedNeighbours[0]]
            let din = simd_normalize(p - back)
            let base = atan2(din.y, din.x)
            func at(_ deg: Double, _ t: Double) -> (Vec2, Double) {
                let a = base + deg * .pi / 180; return (Vec2(cos(a), sin(a)), t)
            }
            let s = -turn[u]
            if isLinear(u) && count == 1 { return [at(0, turn[u])] }
            switch count {
            case 1: return [at(60 * s, s)]
            case 2: return [at(60 * s, s), at(-60 * s, -s)]
            case 3: return [at(0, turn[u]), at(90, 1), at(-90, -1)]
            default:
                return (0..<count).map { k in at(-150 + 300 * Double(k) / Double(count - 1), 1) }
            }
        }
        if placedNeighbours.isEmpty {
            return (0..<count).map { k in let a = -Double.pi / 6 + Double(k) * 2 * .pi / Double(count); return (Vec2(cos(a), sin(a)), 1) }
        }
        // Several placed neighbours (ring atoms, fusion atoms): use the free angle that is farthest from every
        // placed atom, so a substituent on a fusion carbon points out between the rings, not into one.
        let angles = placedNeighbours.map { atan2(pos[$0].y - p.y, pos[$0].x - p.x) }.sorted()
        var best: (start: Double, gap: Double, score: Double)? = nil
        for k in angles.indices {
            let a = angles[k], b = k + 1 < angles.count ? angles[k + 1] : angles[0] + 2 * .pi
            let gap = b - a
            // Crowding around the new positions (a ring centre is crowded by all its atoms; outside is not).
            var crowd = 0.0
            for j in 1...count {
                let ang = a + gap * Double(j) / Double(count + 1)
                let q = p + Vec2(cos(ang), sin(ang))
                for x in atoms where placed[x] && x != u {
                    let d = simd_distance(pos[x], q)
                    if d < 3 { crowd += 1 / max(d * d, 0.09) }
                }
            }
            let score = -crowd + gap * 0.05
            if best == nil || score > best!.score + 1e-6 { best = (a, gap, score) }
        }
        let b = best!
        return (1...count).map { j in
            let ang = b.start + b.gap * Double(j) / Double(count + 1)
            return (Vec2(cos(ang), sin(ang)), 1)
        }
    }

    // MARK: Ring systems

    /// Place ring system `s` rigidly so `anchor` sits at its current position and points back toward `from`.
    mutating func placeSystem(_ s: Int, anchor: Int, from: Int) {
        let local = layoutSystem(s)
        let a = local[anchor]!
        let nb = adj[anchor].filter { local[$0] != nil }
        var mean = Vec2.zero
        for x in nb { mean += local[x]! }
        let outLocal = nb.isEmpty ? Vec2(1, 0) : simd_normalize(a - mean / Double(nb.count))
        let want = simd_normalize(pos[from] - pos[anchor])
        let rot = atan2(want.y, want.x) - atan2(outLocal.y, outLocal.x)
        // A ring atom with more bonds out of the ring than `from`: turn the ring so that they all share the free angle evenly
        // (80° each on a six-membered ring). With `from` in the middle of it, the next one would be squeezed in at 60°.
        let outside = adj[anchor].filter { local[$0] == nil }.count
        var turns = [0.0]
        if nb.count == 2, outside > 1 {
            let inner = acos(max(-1, min(1, simd_dot(simd_normalize(local[nb[0]]! - a), simd_normalize(local[nb[1]]! - a)))))
            let off = (2 * .pi - inner) * (0.5 - 1 / Double(outside + 1))
            turns = [off, -off]
        }
        var best: (points: [(Int, Vec2)], crowd: Double)?
        for t in turns {
            let c = cos(rot + t), sn = sin(rot + t)
            let points = systemAtoms[s].map { x -> (Int, Vec2) in
                let d = local[x]! - a
                return (x, pos[anchor] + Vec2(c * d.x - sn * d.y, sn * d.x + c * d.y))
            }
            var crowd = 0.0
            if turns.count > 1 {
                for (x, q) in points where x != anchor { for y in atoms where placed[y] && y != anchor { crowd += 1 / max(simd_distance_squared(pos[y], q), 0.09) } }
            }
            if best == nil || crowd < best!.crowd - 1e-6 { best = (points, crowd) }
        }
        for (x, q) in best!.points { pos[x] = q; placed[x] = true }
    }

    /// Local coordinates of a ring system.
    func layoutSystem(_ s: Int) -> [Int: Vec2] {
        var p: [Int: Vec2] = [:]
        var done = Set<Int>()
        let rs = systems[s]
        // First ring: the one sharing atoms with the most other rings (core of a fused system), larger first.
        func shared(_ r: Int) -> Int { rs.filter { $0 != r && !Set(rings[$0]).isDisjoint(with: rings[r]) }.count }
        let first = rs.max { (shared($0), rings[$0].count) < (shared($1), rings[$1].count) }!
        placePolygon(rings[first], center: .zero, startAngle: .pi / 2, into: &p)
        done.insert(first)
        var bridged = false
        while done.count < rs.count {
            // Next ring: most atoms already placed, preferring an edge (fused) over a spiro atom.
            let cand = rs.filter { !done.contains($0) }
            let r = cand.max { a, b in
                rings[a].filter { p[$0] != nil }.count < rings[b].filter { p[$0] != nil }.count
            }!
            let ring = rings[r]
            let have = ring.indices.filter { p[ring[$0]] != nil }
            var centroid = Vec2.zero
            for (_, v) in p { centroid += v }
            centroid /= Double(p.count)
            if have.count == 1 {
                // Spiro: polygon touching at one atom, pointing away from the system.
                let a = ring[have[0]]
                let out = simd_length(p[a]! - centroid) > 1e-6 ? simd_normalize(p[a]! - centroid) : Vec2(1, 0)
                let R = 0.5 / sin(.pi / Double(ring.count))
                let center = p[a]! + out * R
                let start = atan2(p[a]!.y - center.y, p[a]!.x - center.x)
                placePolygon(rotated(ring, toStartAt: have[0]), center: center, startAngle: start, into: &p, keep: true)
            } else if let arc = contiguousArc(have, ringSize: ring.count), arcFitsPolygon(arc, ring: ring, p: p),
                      let added = arcPlacement(arc, ring: ring, p: p), !collides(added, with: p) {
                for (x, v) in added { p[x] = v }
            } else if have.isEmpty {
                // Disconnected from what's placed (shouldn't happen in one system): put it to the side.
                placePolygon(ring, center: centroid + Vec2(3, 0), startAngle: .pi / 2, into: &p)
            } else {
                // Bridged: unplaced arcs between placed atoms bulge away from the centroid; relaxed below.
                bridged = true
                let k = ring.count
                for (hi, startIdx) in have.enumerated() {
                    let endIdx = have[(hi + 1) % have.count]
                    var gap = (endIdx - startIdx + k) % k
                    if gap == 0 { gap = k }
                    if gap <= 1 { continue }
                    let a = p[ring[startIdx]]!, b = p[ring[endIdx]]!
                    let mid = (a + b) / 2
                    var off = mid - centroid
                    if simd_length(off) < 1e-6 { off = Vec2(-(b - a).y, (b - a).x) }
                    off = simd_normalize(off)
                    for j in 1..<gap {
                        let t = Double(j) / Double(gap)
                        let bulge = sin(t * .pi) * max(0.8, Double(gap) * 0.45)
                        p[ring[(startIdx + j) % k]] = a + (b - a) * t + off * bulge
                    }
                }
            }
            done.insert(r)
        }
        if bridged { relax(&p, atoms: systemAtoms[s]) }
        return p
    }

    /// Fused on an edge (or peri-fused on a longer path, as in pyrene): a regular polygon through the placed
    /// path, centred on the side away from the rest of the system. Returns the new atoms' positions.
    func arcPlacement(_ arc: (start: Int, length: Int), ring: [Int], p: [Int: Vec2]) -> [Int: Vec2]? {
        var out: [Int: Vec2] = [:]
        let k = ring.count
        let iStart = arc.start, iEnd = (arc.start + arc.length - 1) % k
        let a = p[ring[iStart]]!, b = p[ring[iEnd]]!
        let mid = (a + b) / 2
        let e = b - a
        var perp = simd_normalize(Vec2(-e.y, e.x))
        var score = 0.0
        if arc.length == 2 {
            for (_, v) in p { score += simd_dot(v - mid, perp) }
        } else {
            for j in 1..<(arc.length - 1) { score += simd_dot(p[ring[(iStart + j) % k]]! - mid, perp) }
        }
        if score > 0 { perp = -perp }
        let R = 0.5 / sin(.pi / Double(k))
        let half = simd_length(e) / 2
        let center = mid + perp * (max(R * R - half * half, 0)).squareRoot() * (arc.length * 2 > k ? -1 : 1)
        let angB = atan2(b.y - center.y, b.x - center.x)
        let prev = p[ring[(iEnd - 1 + k) % k]]!
        let test = center + R * Vec2(cos(angB + 2 * .pi / Double(k)), sin(angB + 2 * .pi / Double(k)))
        let stepSign: Double = simd_distance(test, prev) < 0.5 ? -1 : 1
        for j in 1...(k - arc.length) {
            let idx = ring[(iEnd + j) % k]
            if p[idx] == nil && out[idx] == nil {
                let ang = angB + stepSign * Double(j) * 2 * .pi / Double(k)
                out[idx] = center + R * Vec2(cos(ang), sin(ang))
            }
        }
        return out
    }

    /// Any new atom lands on an existing one.
    func collides(_ added: [Int: Vec2], with p: [Int: Vec2]) -> Bool {
        for (_, v) in added { for (_, w) in p where simd_distance(v, w) < 0.45 { return true } }
        return false
    }

    func rotated(_ ring: [Int], toStartAt i: Int) -> [Int] { Array(ring[i...] + ring[..<i]) }

    /// The placed ring positions as one contiguous cyclic run (start index, length), if they form one.
    func contiguousArc(_ have: [Int], ringSize k: Int) -> (start: Int, length: Int)? {
        guard have.count >= 2, have.count < k else { return nil }
        let set = Set(have)
        // the run starts at a placed index whose predecessor is unplaced
        let starts = have.filter { !set.contains(($0 - 1 + k) % k) }
        guard starts.count == 1 else { return nil }
        var len = 0
        while set.contains((starts[0] + len) % k) { len += 1 }
        return len == have.count ? (starts[0], len) : nil
    }

    /// The path's end-to-end distance matches a regular k-gon chord (else it's distorted: treat as bridged).
    func arcFitsPolygon(_ arc: (start: Int, length: Int), ring: [Int], p: [Int: Vec2]) -> Bool {
        let k = ring.count
        let a = p[ring[arc.start]]!, b = p[ring[(arc.start + arc.length - 1) % k]]!
        let R = 0.5 / sin(.pi / Double(k))
        let chord = 2 * R * sin(.pi * Double(arc.length - 1) / Double(k))
        return abs(simd_distance(a, b) - chord) < 0.2
    }

    func placePolygon(_ ring: [Int], center: Vec2, startAngle: Double, into p: inout [Int: Vec2], keep: Bool = false) {
        let k = ring.count
        let R = 0.5 / sin(.pi / Double(k))
        for (j, a) in ring.enumerated() where !(keep && p[a] != nil) {
            let ang = startAngle + Double(j) * 2 * .pi / Double(k)
            p[a] = center + R * Vec2(cos(ang), sin(ang))
        }
    }

    /// Spring relaxation for bridged systems: bonded atoms at 1, everyone else pushed past 1.3.
    func relax(_ p: inout [Int: Vec2], atoms sys: [Int]) {
        let set = Set(sys)
        let bonds = m.bonds.filter { set.contains($0.a) && set.contains($0.b) }
        for _ in 0..<400 {
            var f: [Int: Vec2] = [:]
            for a in sys { f[a] = .zero }
            for b in bonds {
                let d = p[b.b]! - p[b.a]!
                let l = max(simd_length(d), 1e-6)
                let g = (l - 1) * 0.5 * d / l
                f[b.a]! += g; f[b.b]! -= g
            }
            for i in 0..<sys.count {
                for j in (i + 1)..<sys.count {
                    let a = sys[i], b = sys[j]
                    let d = p[b]! - p[a]!
                    let l = max(simd_length(d), 1e-6)
                    if l < 1.3 && !bonds.contains(where: { ($0.a == a && $0.b == b) || ($0.a == b && $0.b == a) }) {
                        let g = (1.3 - l) * 0.25 * d / l
                        f[a]! -= g; f[b]! += g
                    }
                }
            }
            for a in sys { p[a]! += f[a]! }
        }
    }

    // MARK: Clash removal

    func clashScore() -> Double {
        var s = 0.0
        for i in 0..<atoms.count {
            for j in (i + 1)..<atoms.count {
                let a = atoms[i], b = atoms[j]
                let d = simd_distance(pos[a], pos[b])
                if d < 0.75 { s += (0.75 - d) * (0.75 - d) * 10 + 1 }
            }
        }
        return s
    }

    /// Flip the smaller side of acyclic single bonds across the bond line while that reduces clashes.
    mutating func untangle() {
        guard clashScore() > 0 else { return }
        let ringAtom = m.ringAtomMask()
        for _ in 0..<4 {
            var improved = false
            for b in m.bonds where !(ringAtom[b.a] && ringAtom[b.b] && m.isRingBond(b.a, b.b)) {
                guard atoms.contains(b.a) else { continue }
                let current = clashScore()
                if current == 0 { return }
                let side = sideOf(b.b, excluding: b.a)
                let small = side.count * 2 <= atoms.count ? side : Set(atoms).subtracting(side)
                guard small.count > 0, small.count < atoms.count - 1 else { continue }
                let a = pos[b.a], e = simd_normalize(pos[b.b] - a)
                let saved = pos
                for x in small {
                    let d = pos[x] - a
                    let along = simd_dot(d, e) * e
                    pos[x] = a + along - (d - along)
                }
                if clashScore() < current { improved = true } else { pos = saved }
            }
            if !improved { break }
        }
        // Last resort: nudge remaining overlapping pairs apart.
        for _ in 0..<60 {
            var moved = false
            for i in 0..<atoms.count {
                for j in (i + 1)..<atoms.count {
                    let a = atoms[i], b = atoms[j]
                    let d = pos[b] - pos[a]
                    let l = simd_length(d)
                    if l < 0.5 && !m.areBondedFast(a, b, adj) {
                        let dir = l > 1e-6 ? d / l : Vec2(0.6, 0.8)
                        pos[a] -= dir * 0.1; pos[b] += dir * 0.1; moved = true
                    }
                }
            }
            if !moved { break }
        }
    }

    func sideOf(_ start: Int, excluding blocked: Int) -> Set<Int> {
        var seen: Set<Int> = [start], stack = [start]
        while let x = stack.popLast() {
            for y in adj[x] where y != blocked && !seen.contains(y) { seen.insert(y); stack.append(y) }
        }
        return seen
    }
}

private extension Molecule {
    func areBondedFast(_ a: Int, _ b: Int, _ adj: [[Int]]) -> Bool { adj[a].contains(b) }
}

extension Depiction {
    /// A depiction of a hand-drawn sketch: heavy atoms at given 2D points (bond lengths), hydrogens implied by
    /// normal valence (as in SMILES), drawn exactly where they are (no re-layout).
    public static func sketch(_ m: Molecule, points: [Vec2], charges: [Int]) -> Depiction {
        let n = m.atoms.count
        var h = [Int](repeating: 0, count: n)
        var sum = [Int](repeating: 0, count: n)
        for b in m.bonds where b.a < n && b.b < n {
            let o = b.order == .aromatic ? 1 : Int(b.order.rawValue)
            sum[b.a] += o; sum[b.b] += o
        }
        for i in 0..<n {
            let q = i < charges.count ? charges[i] : 0
            h[i] = implicitHydrogens(z: m.atoms[i].atomicNumber, bondSum: sum[i], charge: q)
        }
        return Depiction(molecule: m, sourceIndex: Array(0..<n), hydrogenCount: h,
                         formalCharge: (0..<n).map { $0 < charges.count ? charges[$0] : 0 },
                         points: points, displayOrders: m.bonds.map(\.order))
    }

    /// Hydrogens a sketched atom carries: lowest normal valence that fits (N+ and O+ gain one bond, anions lose one).
    public static func implicitHydrogens(z: Int, bondSum: Int, charge: Int) -> Int {
        let valences: [Int: [Int]] = [5: [3], 6: [4], 7: [3, 5], 8: [2], 15: [3, 5], 16: [2, 4, 6], 9: [1], 17: [1], 35: [1], 53: [1], 14: [4]]
        guard let vs = valences[z] else { return 0 }
        // Isoelectronic shift: N+ behaves like C (4 bonds), O+ like N, O- like F; carbocations/carbanions (and those of
        // silicon) and B- go to 3 and 4 bonds respectively.
        let shift = z == 6 || z == 14 ? -abs(charge) : (z == 5 ? -charge : charge)
        for v in vs {
            let eff = v + shift
            if eff >= bondSum { return max(0, eff - bondSum) }
        }
        return 0
    }
}
