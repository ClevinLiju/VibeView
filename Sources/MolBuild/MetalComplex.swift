import Foundation
import MolSIMD
import MolCore

// Mononuclear metal complexes from a metal, a coordination geometry and a list of ligands.
//
// Metal–ligand distances are the sum of the covalent radii (Cordero et al., Dalton Trans. 2008, 2832; Elements.swift). Strong
// π-acceptors sit closer than that, by the typical amounts in `Ligand.shift` (CO 0.24, CN⁻ 0.14, NO⁺ 0.38 Å: octahedral carbonyls
// 1.83–1.91 Å, hexacyanometallates 1.89–1.94 Å, nitroprusside Fe–N 1.66 Å). Ligands are built from their SMILES and stay rigid:
// monodentate ones point their lone pair at the metal, chelates keep their own bite, so that the angle at the metal is what
// bond lengths and backbone give (about 80° for bpy), not the ideal 90°. A η-ring takes one site, its centre on the site's axis.

public enum CoordinationGeometry: String, CaseIterable, Sendable {
    case linear, trigonalPlanar, squarePlanar, tetrahedral, squarePyramidal, trigonalBipyramidal, pianoStool, octahedral, trigonalPrismatic,
         pentagonalBipyramidal, squareAntiprismatic

    public var title: String {
        switch self {
        case .linear: "Linear"
        case .trigonalPlanar: "Trigonal planar"
        case .squarePlanar: "Square planar"
        case .tetrahedral: "Tetrahedral"
        case .squarePyramidal: "Square pyramidal"
        case .trigonalBipyramidal: "Trigonal bipyramidal"
        case .pianoStool: "Piano stool (one ring, three legs)"
        case .octahedral: "Octahedral"
        case .trigonalPrismatic: "Trigonal prismatic"
        case .pentagonalBipyramidal: "Pentagonal bipyramidal"
        case .squareAntiprismatic: "Square antiprismatic"
        }
    }

    /// Unit vectors from the metal to the sites.
    public var sites: [Vec3] {
        /// `polar` degrees from +z, `turn` degrees about it.
        func at(_ polar: Double, _ turn: Double) -> Vec3 {
            let p = polar * .pi / 180, t = turn * .pi / 180
            return Vec3(sin(p) * cos(t), sin(p) * sin(t), cos(p))
        }
        func ring(_ n: Int, _ polar: Double, from: Double = 0) -> [Vec3] { (0..<n).map { at(polar, from + 360 * Double($0) / Double(n)) } }
        let up = Vec3(0, 0, 1)
        switch self {
        case .linear: return [up, -up]
        case .trigonalPlanar: return ring(3, 90)
        case .squarePlanar: return ring(4, 90)
        case .tetrahedral: return [up] + ring(3, 109.4712206)
        case .squarePyramidal: return [up] + ring(4, 100)          // basal ligands below the metal, as usually found
        case .trigonalBipyramidal: return [up, -up] + ring(3, 90)
        case .pianoStool: return [up] + ring(3, 125)               // legs at 90° to one another
        case .octahedral: return [up, -up] + ring(4, 90)
        case .trigonalPrismatic: return ring(3, 49.1) + ring(3, 130.9)   // a prism with square faces
        case .pentagonalBipyramidal: return [up, -up] + ring(5, 90)
        case .squareAntiprismatic: return ring(4, 59.3) + ring(4, 120.7, from: 45)   // equal edges (hard spheres)
        }
    }

    /// What the sites are called where they differ by position.
    func role(_ i: Int) -> String? {
        switch self {
        case .trigonalBipyramidal, .pentagonalBipyramidal: i < 2 ? "axial" : "equatorial"
        case .squarePyramidal: i == 0 ? "apical" : "basal"
        default: nil
        }
    }
}

public struct ComplexLigand: Sendable {
    public var id: String
    public var name: String
    public var charge: Int
    /// Atoms of the SMILES that bind: one, the two ends of a chelate, or all of a ring's (`ring`).
    var donors: [Int]
    var smiles = ""
    /// A single atom instead of a SMILES.
    var element = 0
    var ring = false
    /// Å, added to the sum of covalent radii.
    var shift = 0.0
    /// M–donor–neighbour angle of a donor with one neighbour; 180 for the linear ones.
    var bend = 180.0
    /// Backbone torsion that brings the two donors of a chelate together.
    var torsion: (Int, Int, Int, Int, Double)? = nil
    var aliases: [String] = []
    public var sitesTaken: Int { ring ? 1 : donors.count }
    /// Both ends of a chelate are alike.
    var symmetric = true

    public static let all: [ComplexLigand] = [
        .init(id: "F", name: "Fluoride", charge: -1, donors: [0], element: 9),
        .init(id: "Cl", name: "Chloride", charge: -1, donors: [0], element: 17),
        .init(id: "Br", name: "Bromide", charge: -1, donors: [0], element: 35),
        .init(id: "I", name: "Iodide", charge: -1, donors: [0], element: 53),
        .init(id: "H", name: "Hydride", charge: -1, donors: [0], element: 1),
        .init(id: "OH", name: "Hydroxide", charge: -1, donors: [0], smiles: "[OH-]", bend: 115),
        .init(id: "CN", name: "Cyanide", charge: -1, donors: [0], smiles: "[C-]#N", shift: -0.14),
        .init(id: "NCS", name: "Thiocyanate (N-bound)", charge: -1, donors: [0], smiles: "[N-]=C=S"),
        .init(id: "CH3", name: "Methyl", charge: -1, donors: [0], smiles: "[CH3-]", aliases: ["me"]),
        .init(id: "CO", name: "Carbonyl", charge: 0, donors: [0], smiles: "[C-]#[O+]", shift: -0.24),
        .init(id: "NO", name: "Nitrosyl (linear, NO⁺)", charge: 1, donors: [0], smiles: "N#[O+]", shift: -0.38),
        .init(id: "NH3", name: "Ammonia", charge: 0, donors: [0], smiles: "N"),
        .init(id: "H2O", name: "Water", charge: 0, donors: [0], smiles: "O", aliases: ["water", "aqua"]),
        .init(id: "MeCN", name: "Acetonitrile", charge: 0, donors: [0], smiles: "N#CC", aliases: ["acn", "ncme"]),
        .init(id: "py", name: "Pyridine", charge: 0, donors: [0], smiles: "n1ccccc1"),
        .init(id: "PH3", name: "Phosphine", charge: 0, donors: [0], smiles: "P"),
        .init(id: "PMe3", name: "Trimethylphosphine", charge: 0, donors: [0], smiles: "P(C)(C)C"),
        .init(id: "PPh3", name: "Triphenylphosphine", charge: 0, donors: [0], smiles: "P(c1ccccc1)(c1ccccc1)c1ccccc1"),
        .init(id: "Cp", name: "Cyclopentadienyl (η⁵)", charge: -1, donors: [0, 1, 2, 3, 4], smiles: "[cH-]1cccc1", ring: true, shift: -0.03),
        .init(id: "C6H6", name: "Benzene (η⁶)", charge: 0, donors: [0, 1, 2, 3, 4, 5], smiles: "c1ccccc1", ring: true, shift: -0.03, aliases: ["benzene", "bz"]),
        .init(id: "en", name: "Ethylenediamine", charge: 0, donors: [0, 3], smiles: "NCCN", torsion: (0, 1, 2, 3, 45)),
        .init(id: "bpy", name: "2,2′-Bipyridine", charge: 0, donors: [3, 11], smiles: "c1ccnc(c1)-c1ccccn1", torsion: (3, 4, 6, 11, 0), aliases: ["bipy"]),
        .init(id: "phen", name: "1,10-Phenanthroline", charge: 0, donors: [2, 12], smiles: "c1cnc2c(c1)ccc1cccnc12"),
        .init(id: "acac", name: "Acetylacetonate", charge: -1, donors: [2, 6], smiles: "CC(=O)/C=C(/C)[O-]", torsion: (2, 1, 3, 4, 0)),
        .init(id: "ox", name: "Oxalate", charge: -2, donors: [5, 4], smiles: "C(=O)(C(=O)[O-])[O-]", torsion: (5, 0, 2, 4, 0)),
        .init(id: "OAc", name: "Acetate (κ²)", charge: -1, donors: [2, 3], smiles: "CC(=O)[O-]", aliases: ["acetate"]),
        .init(id: "gly", name: "Glycinate", charge: -1, donors: [0, 4], smiles: "NCC(=O)[O-]", torsion: (0, 1, 2, 4, 15), symmetric: false),
    ]

    public static func named(_ s: String) -> ComplexLigand? {
        let k = s.lowercased()
        return all.first { $0.id == s } ?? all.first { $0.id.lowercased() == k || $0.aliases.contains(k) }
    }
}

public enum ComplexError: Error, LocalizedError, Equatable, Sendable {
    case notAMetal(String)
    case unknownLigand(String)
    case sites(needed: Int, given: Int, geometry: String)
    case noArrangement(String)
    case noSuchIsomer(Int)
    case crowded(String)

    public var errorDescription: String? {
        switch self {
        case .notAMetal(let s): "\(s) is not a metal."
        case .unknownLigand(let s): "Unknown ligand “\(s)”. Known: \(ComplexLigand.all.map(\.id).joined(separator: ", "))."
        case let .sites(n, g, geometry): "\(geometry) has \(n) sites, but the ligands take \(g)."
        case .noArrangement(let s): s
        case .noSuchIsomer(let n): n == 1 ? "There is only one isomer." : "The isomer is a number from 1 to \(n)."
        case .crowded(let s): "These ligands don’t fit around the metal: \(s)."
        }
    }
}

public struct ComplexIsomer: Sendable, Equatable {
    /// "cis", "fac", "Δ", "trans-Cl, cis-NH3"…; empty when there is only one.
    public var name: String
    public var chiral: Bool
    /// Ligand (index into the list) on every site.
    public var ligandAt: [Int]
    /// Which end of a chelate is there.
    var endAt: [Int]
}

public enum MetalComplex {
    public struct Result: Sendable {
        public var molecule: Molecule
        public var isomers: [ComplexIsomer]
        /// What to choose for the multiplicity, in words.
        public var spinHint: String
    }

    // MARK: isomers

    /// The rotations (or, mirrored, the rotated reflections) that map the sites onto themselves, as permutations.
    static func symmetries(_ sites: [Vec3], mirrored: Bool) -> [[Int]] {
        let from = mirrored ? sites.map { Vec3($0.x, -$0.y, $0.z) } : sites
        func frame(_ a: Vec3, _ b: Vec3) -> [Vec3]? {
            let n = simd_cross(a, b)
            guard simd_length(n) > 1e-3 else { return nil }
            let z = simd_normalize(n)
            return [a, simd_cross(z, a), z]
        }
        guard let second = from.indices.first(where: { frame(from[0], from[$0]) != nil }), let f = frame(from[0], from[second]) else {
            return [Array(sites.indices), sites.indices.reversed()]   // on a line
        }
        let angle = simd_dot(from[0], from[second])
        var out: [[Int]] = []
        for i in sites.indices { for j in sites.indices where j != i && abs(simd_dot(sites[i], sites[j]) - angle) < 1e-3 {
            guard let t = frame(sites[i], sites[j]) else { continue }
            let p = from.map { v -> Int in
                let w = t[0] * simd_dot(f[0], v) + t[1] * simd_dot(f[1], v) + t[2] * simd_dot(f[2], v)
                return sites.firstIndex { simd_length($0 - w) < 1e-2 } ?? -1
            }
            if !p.contains(-1), Set(p).count == p.count { out.append(p) }
        } }
        return out
    }

    /// Every way to put the ligands on the sites that is not a turned copy of another. Mirror images count as two.
    public static func isomers(_ geometry: CoordinationGeometry, _ ligands: [ComplexLigand]) throws -> [ComplexIsomer] {
        let sites = geometry.sites, n = sites.count
        let given = ligands.reduce(0) { $0 + $1.sitesTaken }
        guard given == n else { throw ComplexError.sites(needed: n, given: given, geometry: geometry.title) }
        if geometry == .pianoStool, ligands.filter(\.ring).count != 1 { throw ComplexError.noArrangement("A piano stool has one ring (Cp or C6H6) and three other sites.") }
        // The kind of ligand on a site, and the end of an unsymmetrical chelate; the partner site of a chelate.
        var kinds: [String] = []
        let kindOf = ligands.map { l -> Int in if let k = kinds.firstIndex(of: l.id) { return k }; kinds.append(l.id); return kinds.count - 1 }
        let order = ligands.indices.sorted { (ligands[$0].sitesTaken, kindOf[$1], $1) > (ligands[$1].sitesTaken, kindOf[$0], $0) }   // chelates first
        func angle(_ i: Int, _ j: Int) -> Double { VecMath.angle(sites[i], .zero, sites[j]) }
        let closest = (0..<n).flatMap { i in (0..<i).map { angle(i, $0) } }.min() ?? 0
        let turns = symmetries(sites, mirrored: false), mirror = symmetries(sites, mirrored: true).first
        struct State { var ligand: [Int], end: [Int], partner: [Int] }
        func moved(_ s: State, _ p: [Int]) -> [Int] {
            var code = [Int](repeating: 0, count: 2 * n)
            for v in 0..<n {
                let l = s.ligand[v]
                code[2 * p[v]] = kindOf[l] * 2 + (ligands[l].symmetric ? 0 : s.end[v])
                code[2 * p[v] + 1] = s.partner[v] < 0 ? -1 : p[s.partner[v]]
            }
            return code
        }
        func canonical(_ s: State, _ first: [Int]? = nil) -> [Int] {
            turns.map { t in moved(s, first.map { f in f.map { t[$0] } } ?? t) }.min { $0.lexicographicallyPrecedes($1) }!
        }
        var seen: [[Int]: Int] = [:], states: [State] = []
        func place(_ k: Int, _ s: State) {
            guard k < order.count else {
                if seen[canonical(s)] == nil { seen[canonical(s)] = states.count; states.append(s) }
                return
            }
            let l = order[k]
            // Ligands of one kind are filled in the order of their sites, or every arrangement would come up many times.
            let after = k > 0 && kindOf[order[k - 1]] == kindOf[l] ? (s.ligand.firstIndex(of: order[k - 1]) ?? -1) : -1
            for v in 0..<n where s.ligand[v] < 0 && v > after {
                if geometry == .pianoStool, ligands[l].ring != (v == 0) { continue }
                var t = s
                t.ligand[v] = l
                if ligands[l].sitesTaken == 1 { place(k + 1, t); continue }
                for w in (v + 1)..<max(n, v + 1) where s.ligand[w] < 0 && angle(v, w) < min(125, closest + 20) {
                    var u = t
                    u.ligand[w] = l; u.partner[v] = w; u.partner[w] = v
                    for flip in ligands[l].symmetric ? [0] : [0, 1] { u.end[v] = flip; u.end[w] = 1 - flip; place(k + 1, u) }
                }
            }
        }
        place(0, State(ligand: .init(repeating: -1, count: n), end: .init(repeating: 0, count: n), partner: .init(repeating: -1, count: n)))
        guard !states.isEmpty else { throw ComplexError.noArrangement("These chelates can’t span the sites of a \(geometry.title.lowercased()) complex.") }

        var out: [ComplexIsomer] = []
        for s in states {
            let chiral = mirror.map { canonical(s, $0) != canonical(s) } ?? false
            var parts = positionNames(geometry, ligands, kindOf, s.ligand, s.end).map { [$0] } ?? []
            if chiral {
                let h = helicity(sites, s.partner)
                if h != 0 { parts.insert(h > 0 ? "Δ" : "Λ", at: 0) }
            }
            out.append(ComplexIsomer(name: parts.joined(separator: "-"), chiral: chiral, ligandAt: s.ligand, endAt: s.end))
        }
        if out.count == 1 { out[0].name = "" }
        // Alike in words (mirror images without two chelates, odd mixtures): numbered.
        let words = Dictionary(grouping: out.indices, by: { out[$0].name })
        for (w, list) in words where list.count > 1 || (w.isEmpty && out.count > 1) {
            for (k, i) in list.enumerated() { out[i].name = (w.isEmpty ? "isomer" : w) + (out[i].chiral && list.count == 2 ? ", enantiomer \(k + 1)" : " \(k + 1)") }
        }
        return out
    }

    /// Handedness of the chelate rings (IUPAC Red Book IR-9.3.4.11): each pair of ring edges is a pair of skew lines, one the axis of
    /// a helix and the other its tangent. Positive: right-handed, Δ.
    static func helicity(_ sites: [Vec3], _ partner: [Int]) -> Double {
        let edges = partner.indices.filter { partner[$0] > $0 }.map { (sites[partner[$0]] - sites[$0], (sites[$0] + sites[partner[$0]]) / 2) }
        var sum = 0.0
        for (i, a) in edges.enumerated() { for b in edges[..<i] {
            let turn = -simd_dot(simd_cross(a.0, b.0), b.1 - a.1) * simd_dot(a.0, b.0)
            if abs(turn) > 1e-3 { sum += turn > 0 ? 1 : -1 }
        } }
        return sum
    }

    /// cis/trans, fac/mer, or axial/equatorial… of the ligands that do not make up the majority.
    static func positionNames(_ g: CoordinationGeometry, _ ligands: [ComplexLigand], _ kindOf: [Int], _ ligandAt: [Int], _ endAt: [Int]) -> String? {
        let sites = g.sites
        // Donors of one sort: a kind of ligand, or one end of an unsymmetrical chelate.
        var sorts: [(name: String, at: [Int])] = [], keys: [Int] = []
        for v in sites.indices {
            let l = ligandAt[v], one = ligands[l].symmetric, key = kindOf[l] * 2 + (one ? 0 : endAt[v])
            if one, ligands[l].sitesTaken > 1 { if !keys.contains(key) { keys.append(key); sorts.append(("", [])) }; continue }   // its place follows from the others, or is Δ/Λ
            if let k = keys.firstIndex(of: key) { sorts[k].at.append(v); continue }
            keys.append(key); sorts.append((one ? ligands[l].id : ligands[l].id + (endAt[v] == 0 ? "-N" : "-O"), [v]))
        }
        guard sorts.count > 1 else { return nil }
        func trans(_ a: Int, _ b: Int) -> Bool { VecMath.angle(sites[a], .zero, sites[b]) > 150 }
        func word(_ at: [Int]) -> String? {
            let roles = at.compactMap { g.role($0) }
            if !roles.isEmpty {
                let same = Set(roles).count == 1
                if same, at.count == 2, roles[0] == "basal" || g == .pentagonalBipyramidal && roles[0] == "equatorial" {
                    let far = VecMath.angle(sites[at[0]], .zero, sites[at[1]]) > 125
                    return (far ? "trans-" : "cis-") + roles[0]
                }
                return same ? (at.count == 2 ? "di" : at.count > 2 ? "all-" : "") + roles[0] : Array(Set(roles)).sorted().joined(separator: "/")
            }
            guard g == .octahedral || g == .squarePlanar else { return nil }
            if at.count == 2 { return trans(at[0], at[1]) ? "trans" : "cis" }
            if at.count == 3, g == .octahedral { return at.contains { a in at.contains { trans(a, $0) } } ? "mer" : "fac" }
            return nil
        }
        let ranked = sorts.filter { !$0.at.isEmpty }.sorted { ($0.at.count, $0.name) < ($1.at.count, $1.name) }
        let named = ranked.compactMap { s in word(s.at).map { (s.name, $0) } }
        guard let first = named.first else {
            // All different: say what is opposite one of them.
            guard g == .octahedral || g == .squarePlanar, let one = ranked.first, one.at.count == 1,
                  let other = ranked.first(where: { $0.at.contains { trans(one.at[0], $0) } }) else { return nil }
            return "\(one.name) trans to \(other.name)"
        }
        if sorts.count == 2 { return g.role(0) == nil ? first.1 : "\(first.0) \(first.1)" }
        return named.map { g.role(0) == nil ? "\($0.1)-\($0.0)" : "\($0.0) \($0.1)" }.joined(separator: ", ")
    }

    // MARK: building

    /// A ligand in the metal's frame: the metal at the origin, the site's axis along +z (for a chelate the bisector, its donors in the xz plane).
    private static func posed(_ l: ComplexLigand, metal: Int) throws -> Molecule {
        func reach(_ z: Int) -> Double { Elements.element(metal).covalentRadius + Elements.element(z).covalentRadius + l.shift }
        var m: Molecule
        if l.element > 0 { m = Molecule(atoms: [Atom(id: 0, atomicNumber: l.element, position: .zero)]) } else { m = try SMILES3D.build(l.smiles) }
        if let (a, b, c, d, wanted) = l.torsion {   // the whole side beyond b–c turns
            let by = wanted - m.dihedral(a, b, c, d), o = m.atoms[b].position, axis = m.atoms[c].position - o
            for i in GeometryEdit.movingSide(m, fixed: b, moving: c) { m.atoms[i].position = VecMath.rotate(m.atoms[i].position, about: o, axis: axis, degrees: by) }
        }
        let d = l.donors.map { m.atoms[$0].position }
        func turn(_ x: Vec3, _ z: Vec3, origin: Vec3) {   // origin → 0, z → +z, x into the xz plane
            let ez = simd_normalize(z), ey = simd_normalize(simd_cross(ez, x)), ex = simd_cross(ey, ez)
            for i in m.atoms.indices { let p = m.atoms[i].position - origin; m.atoms[i].position = Vec3(simd_dot(p, ex), simd_dot(p, ey), simd_dot(p, ez)) }
        }
        if l.ring {
            let c = d.reduce(.zero, +) / Double(d.count), radius = simd_length(d[0] - c), r = reach(6)
            let normal = simd_cross(d[0] - c, d[1] - c)
            turn(d[0] - c, normal, origin: c - simd_normalize(normal) * (r * r - radius * radius).squareRoot())
        } else if d.count == 2 {
            let r0 = reach(m.atoms[l.donors[0]].atomicNumber), r1 = reach(m.atoms[l.donors[1]].atomicNumber)
            let bite = simd_distance(d[0], d[1]), along = simd_normalize(d[1] - d[0])
            // The backbone lies on one side of the line between the donors, the metal on the other.
            let inside = backbone(m, l.donors[0], l.donors[1]).map { m.atoms[$0].position }
            let middle = inside.reduce(.zero, +) / Double(max(inside.count, 1)) - d[0]
            let away = -simd_normalize(middle - simd_dot(middle, along) * along)
            let x = (r0 * r0 - r1 * r1 + bite * bite) / (2 * bite)
            let at = d[0] + along * x + away * max(0, r0 * r0 - x * x).squareRoot()
            turn(d[0] - at, simd_normalize(d[0] - at) + simd_normalize(d[1] - at), origin: at)
        } else {
            let near = m.neighbors(of: l.donors[0]).map { simd_normalize(m.atoms[$0].position - d[0]) }
            var lone = -near.reduce(.zero, +)
            if near.count == 1, l.bend < 180 { lone = VecMath.rotate(near[0], about: .zero, axis: VecMath.perpendicular(near[0]), degrees: l.bend) }
            lone = simd_length(lone) > 1e-3 ? simd_normalize(lone) : Vec3(0, 0, -1)
            turn(VecMath.perpendicular(lone), -lone, origin: d[0] + lone * reach(m.atoms[l.donors[0]].atomicNumber))
        }
        return m
    }

    /// The atoms on the shortest way from a to b, without the two.
    private static func backbone(_ m: Molecule, _ a: Int, _ b: Int) -> [Int] {
        let adj = m.adjacency()
        var from = [Int](repeating: -1, count: m.atoms.count), queue = [a]
        from[a] = a
        while !queue.isEmpty, from[b] < 0 { let i = queue.removeFirst(); for j in adj[i] where from[j] < 0 { from[j] = i; queue.append(j) } }
        var out: [Int] = [], i = from[b]
        while i >= 0, i != a { out.append(i); i = from[i] }
        return out
    }

    /// Distance over the sum of the van der Waals radii, below which two atoms that are not bonded clash.
    static let clash = 0.66

    public static func build(metal: Int, oxidation: Int, geometry: CoordinationGeometry, ligands: [ComplexLigand], isomer: Int = 0) throws -> Result {
        guard Elements.element(metal).isMetal else { throw ComplexError.notAMetal(Elements.element(metal).name) }
        let isomers = try isomers(geometry, ligands)
        guard isomers.indices.contains(isomer) else { throw ComplexError.noSuchIsomer(isomers.count) }
        let chosen = isomers[isomer], sites = geometry.sites
        var shapes: [String: Molecule] = [:]
        for l in ligands where shapes[l.id] == nil { shapes[l.id] = try posed(l, metal: metal) }

        // Every ligand on its site(s). What is left to choose: the turn about the site's axis, or the pucker of a chelate.
        struct Placed { var positions: [Vec3], axis: Vec3, free: Bool, mirror: [Vec3]? }
        var placed: [Placed] = []
        for (k, l) in ligands.enumerated() {
            let shape = shapes[l.id]!, at = sites.indices.filter { chosen.ligandAt[$0] == k }
            let ez: Vec3, ex: Vec3
            if at.count == 2 {
                let first = sites[chosen.endAt[at[0]] == 0 ? at[0] : at[1]], second = sites[chosen.endAt[at[0]] == 0 ? at[1] : at[0]]
                ez = simd_normalize(first + second); ex = simd_normalize(first - second)
            } else { ez = sites[at[0]]; ex = VecMath.perpendicular(ez) }
            let ey = simd_cross(ez, ex)
            func out(_ flip: Double) -> [Vec3] { shape.atoms.map { ex * $0.position.x + ey * ($0.position.y * flip) + ez * $0.position.z } }
            let offAxis = shape.atoms.contains { $0.position.x * $0.position.x + $0.position.y * $0.position.y > 0.01 }
            placed.append(Placed(positions: out(1), axis: ez, free: at.count == 1 && offAxis, mirror: at.count == 2 ? out(-1) : nil))
        }
        let radius = ligands.map { shapes[$0.id]!.atoms.map(\.element.vdwRadius) }
        func strain(_ k: Int, _ at: [Vec3]) -> Double {
            var e = 0.0
            for j in placed.indices where j != k {
                for (a, p) in at.enumerated() { for (b, q) in placed[j].positions.enumerated() {
                    let s = radius[k][a] + radius[j][b], x = 0.6 * s * s / max(simd_distance_squared(p, q), 0.04)
                    e += x * x * x * x * x * x
                } }
            }
            return e
        }
        for _ in 0..<8 {
            var changed = false
            for k in placed.indices {
                var best = (strain(k, placed[k].positions), placed[k].positions)
                let now = best.0
                if placed[k].free {
                    for s in 1..<72 {
                        let q = simd_quatd(angle: Double(s) * .pi / 36, axis: placed[k].axis)
                        let at = placed[k].positions.map { q.act($0) }, e = strain(k, at)
                        if e < best.0 - 1e-9 { best = (e, at) }
                    }
                } else if let other = placed[k].mirror {
                    let e = strain(k, other)
                    if e < best.0 - 1e-9 { placed[k].mirror = placed[k].positions; best = (e, other) }
                }
                if best.0 < now { placed[k].positions = best.1; changed = changed || best.0 < now * 0.999 }
            }
            if !changed { break }
        }

        var m = Molecule(atoms: [Atom(id: 0, atomicNumber: metal, position: .zero)])
        var bound: Set<Int> = [0], owner = [-1]
        for (k, l) in ligands.enumerated() {
            var shape = shapes[l.id]!
            shape.positions = placed[k].positions
            let off = m.buildAppend(shape)
            owner += [Int](repeating: k, count: shape.atoms.count)
            for d in l.donors { m.bonds.append(Bond(0, off + d)); bound.insert(off + d) }
            if l.ring { bound.formUnion(off..<m.atoms.count) }
        }
        m.charge = oxidation + ligands.reduce(0) { $0 + $1.charge }
        m.title = title(metal, ligands, charge: m.charge)
        if let c = closestContact(m, owner), c.ratio < 0.8 {
            m = Cleanup.minimize(m, frozen: bound, maxSteps: 400, keepMetals: true).molecule
            if let c = closestContact(m, owner), c.ratio < clash {
                throw ComplexError.crowded(String(format: "%@ and %@ end up %.1f Å apart", ligands[owner[c.a]].id, ligands[owner[c.b]].id, c.distance))
            }
        }
        let electrons = m.atoms.reduce(0) { $0 + $1.atomicNumber } - m.charge
        m.multiplicity = electrons % 2 == 0 ? 1 : 2
        return Result(molecule: m, isomers: isomers, spinHint: spinHint(metal, oxidation, geometry, odd: electrons % 2 != 0))
    }

    /// The tightest contact between two ligands, relative to the van der Waals radii.
    static func closestContact(_ m: Molecule, _ owner: [Int]) -> (a: Int, b: Int, distance: Double, ratio: Double)? {
        var best: (a: Int, b: Int, distance: Double, ratio: Double)?
        // (Donors side by side on a small metal are close by nature, 0.62 of the radii in a hexaaqua complex: only a real overlap counts.)
        let donor = Set(m.neighbors(of: 0))
        for i in m.atoms.indices { for j in 0..<i where owner[i] >= 0 && owner[j] >= 0 && owner[i] != owner[j] && !(donor.contains(i) && donor.contains(j)) {
            let d = m.distance(i, j), r = d / (m.atoms[i].element.vdwRadius + m.atoms[j].element.vdwRadius)
            if r < best?.ratio ?? .infinity { best = (i, j, d, r) }
        } }
        return best
    }

    /// "[CoCl2(en)2]+"
    static func title(_ metal: Int, _ ligands: [ComplexLigand], charge: Int) -> String {
        var order: [String] = [], count: [String: Int] = [:]
        for l in ligands.sorted(by: { ($0.charge, $0.id) < ($1.charge, $1.id) }) { if count[l.id] == nil { order.append(l.id) }; count[l.id, default: 0] += 1 }
        let body = order.map { id in (count[id]! > 1 && id.count > 2 || id == "en" || id == "py" || id == "ox" || (count[id]! > 1 && ["CO", "CN", "OH", "NO", "Cp"].contains(id)) ? "(\(id))" : id) + (count[id]! > 1 ? "\(count[id]!)" : "") }.joined()
        let q = charge == 0 ? "" : (abs(charge) == 1 ? "" : "\(abs(charge))") + (charge > 0 ? "+" : "−")
        return "[\(Elements.symbol(metal))\(body)]\(q)"
    }

    /// Number of d electrons, for the d block.
    public static func dElectrons(_ z: Int, oxidation: Int) -> Int? {
        let group: Int
        switch z {
        case 21...30: group = z - 18
        case 39...48: group = z - 36
        case 72...80: group = z - 68
        case 57: group = 3
        default: return nil
        }
        return (0...10).contains(group - oxidation) ? group - oxidation : nil
    }

    static func spinHint(_ metal: Int, _ oxidation: Int, _ g: CoordinationGeometry, odd: Bool) -> String {
        let parity = odd ? "an even multiplicity (2, 4, …)" : "an odd multiplicity (1, 3, …)"
        guard let d = dElectrons(metal, oxidation: oxidation) else { return "This electron count needs \(parity)." }
        let high = min(d, 10 - d) + 1
        var low = high
        switch g {
        case .octahedral, .trigonalPrismatic, .pianoStool: if (4...7).contains(d) { low = [4: 3, 5: 2, 6: 1, 7: 2][d]! }
        case .squarePlanar: if (4...8).contains(d) { low = d % 2 == 0 ? (d == 4 ? 3 : d == 6 ? 3 : 1) : 2 }
        default: if (2...8).contains(d) { low = d % 2 == 0 ? 1 : 2 }
        }
        if low == high { return "d\(d) metal: multiplicity \(high) if the ligands are closed-shell." }
        return "d\(d) metal: multiplicity \(low) low-spin, \(high) high-spin. Set it before you calculate; \(odd ? 2 : 1) is only a placeholder."
    }
}
