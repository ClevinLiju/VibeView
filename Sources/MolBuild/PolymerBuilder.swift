import Foundation
import MolSIMD
import MolCore

// Peptides from a sequence. Backbone and side chains have standard bond lengths and angles (Engh & Huber, Acta Cryst. A 1991, 47, 392),
// ω = 180° and the same φ/ψ everywhere; side chains take the common rotamer that is least in the way. Atoms carry PDB (version 3) names
// and their residue (ResidueTag), so that the cartoon, the sequence viewer and PDB export know them. DNA: NucleicAcid.swift.

public enum PolymerError: Error, LocalizedError, Equatable, Sendable {
    case empty
    case letter(Character, String)
    case rna
    case tooLong(Int, limit: Int)
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .empty: "Type a sequence."
        case let .letter(c, known): "“\(c)” is not a one-letter code here. Known: \(known)."
        case .rna: "RNA isn't available. For DNA, write T instead of U."
        case let .tooLong(n, limit): "\(n) residues are too many (at most \(limit))."
        case .cancelled: "Cancelled."
        }
    }
}

/// φ and ψ of regular structures (IUPAC-IUB 1970; polyproline II: Arnott & Dover 1968).
public enum PeptideShape: String, CaseIterable, Sendable {
    case alpha, threeTen, beta, ppii, extended

    public var title: String {
        switch self {
        case .alpha: "α-helix"
        case .threeTen: "3₁₀-helix"
        case .beta: "β-strand"
        case .ppii: "Polyproline II helix"
        case .extended: "Fully extended"
        }
    }
    public var phi: Double {
        switch self { case .alpha: -57; case .threeTen: -49; case .beta: -139; case .ppii: -78; case .extended: 180 }
    }
    public var psi: Double {
        switch self { case .alpha: -47; case .threeTen: -26; case .beta: 135; case .ppii: 149; case .extended: 180 }
    }
}

/// One residue as it is put together: a small molecule with atom names. Ghosts are atoms of the neighbours, there for the geometry only.
struct ResidueSketch {
    var m = Molecule()
    var ghosts = Set<Int>()

    func index(_ name: String) -> Int? { m.atoms.firstIndex { $0.label == name } }
    func at(_ name: String) -> Vec3 { m.atoms[index(name)!].position }

    @discardableResult
    mutating func add(_ name: String, _ p: Vec3, element: Int? = nil, on parent: String? = nil, order: BondOrder = .single, ghost: Bool = false) -> Int {
        let z = element ?? Elements.atomicNumber(symbol: String(name.first!))!
        let i = m.buildAddAtom(z, at: p)
        m.atoms[i].label = name
        if ghost { ghosts.insert(i) }
        if let parent { m.bonds.append(Bond(index(parent)!, i, order: order)) }
        return i
    }
    mutating func bond(_ a: String, _ b: String, _ order: BondOrder = .single) { m.bonds.append(Bond(index(a)!, index(b)!, order: order)) }

    /// Å to hydrogen (neutron distances, rounded).
    static func length(_ z: Int) -> Double { [6: 1.09, 7: 1.01, 8: 0.97, 16: 1.34][z] ?? 1.0 }

    /// Hydrogens in the free directions of an atom. `inPlane`: sp².
    mutating func hydrogens(_ names: [String], on parent: String, inPlane: Bool) {
        let i = index(parent)!, z = m.atoms[i].atomicNumber, p = m.atoms[i].position
        for (name, d) in zip(names, Editing.newDirections(m, atom: i, count: names.count, hyb: inPlane ? .sp2 : .sp3)) {
            add(name, p + d * Self.length(z), element: 1, on: parent)
        }
    }

    /// The hydrogens the carbons still need, named after them: HB2 and HB3 of a CH₂ go clockwise from the atom that leads on, seen
    /// from the main chain (IUPAC-IUB-IUPAB 1998, Markley et al.). `before`: the neighbour on the main chain's side.
    mutating func carbonHydrogens(before: [String: String], skip: Set<String>) {
        for i in m.atoms.indices where m.atoms[i].atomicNumber == 6 && !ghosts.contains(i) {
            let name = m.atoms[i].label!
            guard !skip.contains(name) else { continue }
            let own = m.bonds.filter { $0.a == i || $0.b == i }
            let count = 4 - Int(own.reduce(0) { $0 + $1.order.rawValue }), rest = String(name.dropFirst())
            guard count > 0 else { continue }
            let inPlane = own.contains { $0.order == .double }
            if count != 2 { hydrogens(count == 1 ? ["H" + rest] : (1...count).map { "H\(rest)\($0)" }, on: name, inPlane: inPlane); continue }
            let sugar = rest.hasSuffix("'")
            let from = index(before[name]!)!, on = own.map { $0.a == i ? $0.b : $0.a }.first { $0 != from }!
            hydrogens(sugar ? ["H\(rest)", "H\(rest)'"] : ["H\(rest)2", "H\(rest)3"], on: name, inPlane: false)
            let h = m.atoms.count - 2, p = m.atoms[i].position, axis = simd_normalize(p - m.atoms[from].position)
            if !sugar, simd_dot(simd_cross(m.atoms[on].position - p, m.atoms[h].position - p), axis) < 0 {
                (m.atoms[h].position, m.atoms[h + 1].position) = (m.atoms[h + 1].position, m.atoms[h].position)
            }
        }
    }

    /// Adds the residue to a molecule; returns its atoms' new indices by name.
    func append(to out: inout Molecule, tag: ResidueTag) -> [String: Int] {
        var at: [Int: Int] = [:], names: [String: Int] = [:]
        for (i, a) in m.atoms.enumerated() where !ghosts.contains(i) {
            var b = a
            b.id = out.atoms.count; b.residue = tag
            at[i] = b.id; names[a.label!] = b.id
            out.atoms.append(b)
        }
        for b in m.bonds { if let x = at[b.a], let y = at[b.b] { out.bonds.append(Bond(x, y, order: b.order)) } }
        return names
    }
}

public enum PeptideBuilder {
    public enum Start: String, Sendable, CaseIterable { case charged, neutral, acetyl }
    public enum End: String, Sendable, CaseIterable { case charged, neutral, methylamide }
    public static let limit = 500

    public struct Spec: Sendable {
        public var sequence: String
        public var shape: PeptideShape
        /// All residues are D-amino acids, in the mirror image of the shape (φ and ψ change sign).
        public var mirrored = false
        public var start = Start.charged, end = End.charged
        public init(sequence: String, shape: PeptideShape) { self.sequence = sequence; self.shape = shape }
    }

    static let names: [Character: String] = [
        "A": "ALA", "R": "ARG", "N": "ASN", "D": "ASP", "C": "CYS", "Q": "GLN", "E": "GLU", "G": "GLY", "H": "HIS", "I": "ILE",
        "L": "LEU", "K": "LYS", "M": "MET", "F": "PHE", "P": "PRO", "S": "SER", "T": "THR", "W": "TRP", "Y": "TYR", "V": "VAL",
    ]
    /// Names of the D-amino acids (wwPDB Chemical Component Dictionary).
    public static let mirrorNames: [String: String] = [
        "ALA": "DAL", "ARG": "DAR", "ASN": "DSG", "ASP": "DAS", "CYS": "DCY", "GLN": "DGN", "GLU": "DGL", "GLY": "GLY", "HIS": "DHI", "ILE": "DIL",
        "LEU": "DLE", "LYS": "DLY", "MET": "MED", "PHE": "DPN", "PRO": "DPR", "SER": "DSN", "THR": "DTH", "TRP": "DTR", "TYR": "DTY", "VAL": "DVA",
    ]

    /// Side chains beyond CB: "atom parent, its parent, the one before | length angle torsion [=]" ("c" and "d": relative to χ1 and χ2),
    /// "+ a b [=]" a ring bond, "h H… atom" hydrogens in the free places of an N. Charged as at pH 7: Asp⁻, Glu⁻, Lys⁺, Arg⁺, His neutral.
    private static let sideChains: [String: String] = [
        "ALA": "", "GLY": "", "PRO": "",
        "ARG": "CG CB CA N 1.52 113.7 c0;CD CG CB CA 1.52 111.4 180;NE CD CG CB 1.46 111.7 180;CZ NE CD CG 1.327 124.5 180;NH1 CZ NE CD 1.325 120.3 0 =;NH2 CZ NE CD 1.325 120 180;HE NE CD CG 1.01 117.5 0;HH11 NH1 CZ NE 1.01 120 0;HH12 NH1 CZ NE 1.01 120 180;HH21 NH2 CZ NE 1.01 120 0;HH22 NH2 CZ NE 1.01 120 180",
        "ASN": "CG CB CA N 1.516 112.6 c0;OD1 CG CB CA 1.231 120.8 d-20 =;ND2 CG CB CA 1.328 116.4 d160;HD21 ND2 CG CB 1.01 120 180;HD22 ND2 CG CB 1.01 120 0",
        "ASP": "CG CB CA N 1.516 112.6 c0;OD1 CG CB CA 1.249 118.4 d-15 =;OD2 CG CB CA 1.249 118.4 d165",
        "CYS": "SG CB CA N 1.808 114.4 c0;HG SG CB CA 1.34 96 180",
        "GLN": "CG CB CA N 1.52 114.1 c0;CD CG CB CA 1.516 112.6 180;OE1 CD CG CB 1.231 120.8 0 =;NE2 CD CG CB 1.328 116.4 180;HE21 NE2 CD CG 1.01 120 180;HE22 NE2 CD CG 1.01 120 0",
        "GLU": "CG CB CA N 1.52 114.1 c0;CD CG CB CA 1.516 112.6 180;OE1 CD CG CB 1.249 118.4 0 =;OE2 CD CG CB 1.249 118.4 180",
        "HIS": "CG CB CA N 1.497 113.8 c0;ND1 CG CB CA 1.371 121.6 -70;CD2 CG CB CA 1.356 129.1 110 =;CE1 ND1 CG CB 1.319 105.6 180 =;NE2 CD2 CG CB 1.374 106.5 180;+ CE1 NE2;h HE2 NE2",
        "ILE": "CG1 CB CA N 1.53 110.4 c0;CG2 CB CA N 1.521 110.5 c-123;CD1 CG1 CB CA 1.513 113.8 170",
        "LEU": "CG CB CA N 1.53 116.3 c0;CD1 CG CB CA 1.521 110.7 d175;CD2 CG CB CA 1.521 110.7 d-63",
        "LYS": "CG CB CA N 1.52 114.1 c0;CD CG CB CA 1.52 111.3 180;CE CD CG CB 1.52 111.3 180;NZ CE CD CG 1.489 111.9 180;h HZ1 HZ2 HZ3 NZ",
        "MET": "CG CB CA N 1.52 114.1 c0;SD CG CB CA 1.803 112.7 180;CE SD CG CB 1.791 100.9 180",
        "PHE": "CG CB CA N 1.502 113.8 c0;CD1 CG CB CA 1.384 120.7 90 =;CD2 CG CB CA 1.384 120.7 -90;CE1 CD1 CG CB 1.382 120.7 180;CE2 CD2 CG CB 1.382 120.7 180 =;CZ CE1 CD1 CG 1.382 120 0 =;+ CE2 CZ",
        "SER": "OG CB CA N 1.417 111.1 c0;HG OG CB CA 0.97 108 180",
        "THR": "OG1 CB CA N 1.433 109.6 c0;CG2 CB CA N 1.521 110.5 c-122;HG1 OG1 CB CA 0.97 108 180",
        "TRP": "CG CB CA N 1.498 113.6 c0;CD1 CG CB CA 1.365 126.9 90 =;CD2 CG CB CA 1.433 126.8 -90;NE1 CD1 CG CB 1.374 110.2 180;CE2 CD2 CG CB 1.409 107.2 180;CE3 CD2 CG CB 1.398 133.9 0 =;CZ2 CE2 CD2 CG 1.394 122.4 180 =;CZ3 CE3 CD2 CG 1.382 118.6 180;CH2 CZ2 CE2 CD2 1.368 117.5 0;+ NE1 CE2;+ CZ3 CH2 =;h HE1 NE1",
        "TYR": "CG CB CA N 1.512 113.9 c0;CD1 CG CB CA 1.389 120.8 90 =;CD2 CG CB CA 1.389 120.8 -90;CE1 CD1 CG CB 1.382 121.2 180;CE2 CD2 CG CB 1.382 121.2 180 =;CZ CE1 CD1 CG 1.378 119.6 0 =;OH CZ CE1 CD1 1.376 120 180;HH OH CZ CE1 0.97 110 0;+ CE2 CZ",
        "VAL": "CG1 CB CA N 1.521 110.5 c0;CG2 CB CA N 1.521 110.5 c122",
    ]
    /// χ1 and the turn of χ2 to try, the commonest first.
    private static func rotamers(_ name: String) -> [(Double, Double)] {
        switch name {
        case "VAL": [(175, 0), (-60, 0), (63, 0)]
        case "SER", "THR": [(62, 0), (-65, 0), (180, 0)]
        case "ASN", "ASP": [0.0, 60, -60].flatMap { turn in [(-65, turn), (180, turn), (62, turn)] }   // χ2 is broad
        case "LEU": [(-65, 0), (180, -110), (-65, -110), (180, 0)]
        default: [(-65, 0), (180, 0), (62, 0)]
        }
    }

    /// The letters of a typed sequence: without spaces, line breaks, numbers, and the header of a FASTA record.
    public static func letters(_ s: String) -> [Character] {
        s.split(whereSeparator: \.isNewline).filter { !$0.hasPrefix(">") }.joined().uppercased().filter { !$0.isWhitespace && !$0.isNumber && $0 != "-" && $0 != "*" }.map { $0 }
    }

    /// P bonded to a, with the angle at a to b and the torsion P–a–b–c.
    private static func put(_ a: Vec3, _ b: Vec3, _ c: Vec3, _ d: Double, _ angle: Double, _ torsion: Double) -> Vec3 {
        ZMatrix.place(dist: d, angle: angle, dihedral: torsion, a: a, b: b, c: c)
    }

    /// CG of a proline ring, whose CB and CD are where the main chain puts them: on the circle around CB–CD, where the angles suffer least.
    private static func prolineCG(ca: Vec3, cb: Vec3, cd: Vec3, n: Vec3) -> Vec3 {
        let v = cd - cb, gap = simd_length(v), r1 = 1.503, r2 = 1.503
        let x = (gap * gap + r1 * r1 - r2 * r2) / (2 * gap), axis = v / gap, h = max(0.01, r1 * r1 - x * x).squareRoot()
        let u = VecMath.perpendicular(axis), w = simd_cross(axis, u)
        var best = (Double.infinity, cb)
        for k in 0..<360 {
            let t = Double(k) * .pi / 180, p = cb + axis * x + (u * cos(t) + w * sin(t)) * h
            let e = pow(VecMath.angle(ca, cb, p) - 104.5, 2) + pow(VecMath.angle(p, cd, n) - 103.5, 2)
            if e < best.0 { best = (e, p) }
        }
        return best.1
    }

    public static func build(_ s: Spec, cancelled: () -> Bool = { false }) throws -> (molecule: Molecule, notes: [String]) {
        let typed = letters(s.sequence)
        guard !typed.isEmpty else { throw PolymerError.empty }
        guard typed.count <= limit else { throw PolymerError.tooLong(typed.count, limit: limit) }
        let residues = try typed.map { c -> String in
            guard let n = names[c] else { throw PolymerError.letter(c, String(names.keys.sorted())) }
            return n
        }
        let phi = s.shape.phi, psi = s.shape.psi   // of the L residues; D ones are made as their mirror image at the end
        var notes: [String] = []
        let ringPhi = phi >= -90 && phi <= -50 ? phi : -70
        if ringPhi != phi, residues.contains("PRO") { notes.append("Proline keeps φ near \(s.mirrored ? 70 : -70)°: its ring allows nothing else.") }
        func phiOf(_ k: Int) -> Double { residues[k] == "PRO" ? ringPhi : phi }

        // Backbone.
        let R = residues.count
        var N = [Vec3](), CA = [Vec3](), C = [Vec3](), O = [Vec3]()
        let tau = 111.0
        N.append(.zero); CA.append(Vec3(1.458, 0, 0)); C.append(put(CA[0], N[0], Vec3(0, 1, 0), 1.525, tau, 0))
        for k in 0..<R {
            O.append(put(C[k], CA[k], N[k], 1.229, 120.1, psi + 180))
            let next = put(C[k], CA[k], N[k], k + 1 == R && s.end != .methylamide ? 1.25 : 1.335, 117.2, psi)   // the next N, or OXT
            N.append(next)
            guard k + 1 < R else { break }
            CA.append(put(next, C[k], CA[k], 1.458, 121.7, 180))
            C.append(put(CA[k + 1], next, C[k], 1.525, tau, phiOf(k + 1)))
        }
        // What stands before the first N (the acetyl's C, or where it would be).
        let before = put(N[0], CA[0], C[0], 1.335, 121.7, phiOf(0))

        var out = Molecule(), placed: [(Vec3, Int)] = (0..<R).flatMap { k in [(N[k], k), (CA[k], k), (C[k], k), (O[k], k)] }
        var charge = 0, link: Int?
        func tag(_ name: String, _ seq: Int) -> ResidueTag { ResidueTag(name: s.mirrored ? mirrorNames[name] ?? name : name, chain: "A", seq: seq) }
        if s.start == .acetyl {
            var r = ResidueSketch()
            r.add("C", before)
            r.add("O", put(before, N[0], CA[0], 1.229, 122.7, 0), on: "C", order: .double)
            r.add("CH3", put(before, N[0], CA[0], 1.507, 116.6, 180), on: "C")
            r.add("+N", N[0], element: 7, on: "C", ghost: true)
            r.hydrogens(["H1", "H2", "H3"], on: "CH3", inPlane: false)
            link = r.append(to: &out, tag: ResidueTag(name: "ACE", chain: "A", seq: 0))["C"]
        }
        for (k, name) in residues.enumerated() {
            if k % 16 == 0, cancelled() { throw PolymerError.cancelled }
            var r = ResidueSketch()
            let first = k == 0 && s.start != .acetyl, last = k + 1 == R && s.end != .methylamide
            r.add("N", N[k]); r.add("CA", CA[k], on: "N"); r.add("C", C[k], on: "CA"); r.add("O", O[k], on: "C", order: .double)
            if !first { r.add("-C", k == 0 ? before : C[k - 1], element: 6, on: "N", ghost: true) }
            if last { r.add("OXT", N[k + 1], on: "C") } else { r.add("+N", N[k + 1], element: 7, on: "C", ghost: true) }
            var parents = ["CA": "N"]
            if name != "GLY" { r.add("CB", put(CA[k], N[k], C[k], 1.53, name == "PRO" ? 103.0 : 110.5, -122.8), on: "CA"); parents["CB"] = "CA" }
            if name == "PRO" {
                r.add("CD", put(N[k], CA[k], C[k], 1.473, 112, phiOf(k) + 180), on: "N")
                r.add("CG", prolineCG(ca: CA[k], cb: r.at("CB"), cd: r.at("CD"), n: N[k]), on: "CB")
                r.bond("CG", "CD"); parents["CG"] = "CB"; parents["CD"] = "CG"
            }
            // Side chain: the rotamer with the fewest close contacts with the rest of the chain so far and the whole backbone.
            let bare = r
            var best: (Double, ResidueSketch)?
            let near = placed.filter { $0.1 != k && simd_distance_squared($0.0, CA[k]) < 196 } + [(O[k], k)]
            for (n, chi) in rotamers(name).enumerated() {
                var q = bare
                for line in sideChains[name]!.split(separator: ";") {
                    let w = line.split(separator: " ").map(String.init)
                    let order: BondOrder = w.last == "=" ? .double : .single
                    if w[0] == "+" { q.bond(w[1], w[2], order); continue }
                    if w[0] == "h" { continue }
                    let t = w[6].hasPrefix("c") ? chi.0 + Double(w[6].dropFirst())! : w[6].hasPrefix("d") ? chi.1 + Double(w[6].dropFirst())! : Double(w[6])!
                    q.add(w[0], put(q.at(w[1]), q.at(w[2]), q.at(w[3]), Double(w[4])!, Double(w[5])!, t), on: w[1], order: order)
                    parents[w[0]] = w[1]
                }
                var e = Double(n) * 0.5
                for a in q.m.atoms.dropFirst(bare.m.atoms.count) where a.atomicNumber > 1 { for (p, _) in near { let x = 10.2 / max(simd_distance_squared(a.position, p), 1); e += x * x * x * x * x * x } }
                if e < best?.0 ?? .infinity { best = (e, q) }
                if q.m.atoms.count == bare.m.atoms.count { break }   // no side chain to turn
            }
            r = best!.1
            placed += r.m.atoms.dropFirst(4).enumerated().filter { !r.ghosts.contains($0.offset + 4) && $0.element.atomicNumber > 1 }.map { ($0.element.position, k) }
            // Hydrogens.
            for line in sideChains[name]!.split(separator: ";") {
                let w = line.split(separator: " ").map(String.init)
                if w[0] == "h" { r.hydrogens(Array(w[1..<(w.count - 1)]), on: w.last!, inPlane: w.last != "NZ") }
            }
            let amine = name == "PRO" ? 1 : 2
            if first {
                if s.start == .charged { r.hydrogens((1...(amine + 1)).map { "H\($0 + (name == "PRO" ? 1 : 0))" }, on: "N", inPlane: false); charge += 1 }
                else { r.hydrogens(name == "PRO" ? ["H"] : ["H1", "H2"], on: "N", inPlane: false) }
            } else if name != "PRO" { r.hydrogens(["H"], on: "N", inPlane: true) }
            if last {
                if s.end == .charged { charge -= 1 } else { r.add("HXT", put(r.at("OXT"), C[k], CA[k], 0.97, 110, 180), on: "OXT") }
            }
            r.carbonHydrogens(before: parents, skip: ["C"])
            charge += ["ASP": -1, "GLU": -1, "LYS": 1, "ARG": 1][name] ?? 0
            let at = r.append(to: &out, tag: tag(name, k + 1))
            if let l = link { out.bonds.append(Bond(l, at["N"]!)) }
            link = at["C"]
        }
        if s.end == .methylamide {
            var r = ResidueSketch()
            r.add("N", N[R]); r.add("-C", C[R - 1], element: 6, on: "N", ghost: true)
            r.add("C", put(N[R], C[R - 1], CA[R - 1], 1.458, 121.7, 180), on: "N")
            r.hydrogens(["H"], on: "N", inPlane: true)
            r.hydrogens(["H1", "H2", "H3"], on: "C", inPlane: false)
            out.bonds.append(Bond(link!, r.append(to: &out, tag: ResidueTag(name: "NME", chain: "A", seq: R + 1))["N"]!))
        }
        if s.mirrored { for i in out.atoms.indices { out.atoms[i].position.z *= -1 } }
        let c = Editing.centroid(out)
        for i in out.atoms.indices { out.atoms[i].position -= c }
        out.charge = charge
        out.title = "Peptide \(typed.count <= 30 ? String(typed) : "\(typed.count) residues")"
        if let (a, b) = crowded(out) { notes.append("Atoms \(a + 1) and \(b + 1) are close to each other; \(residues.contains("PRO") ? "a proline inside a helix bends it. Run" : "run") Clean Up before a calculation.") }
        return (out, notes)
    }

    /// Two atoms of different residues closer than 1.7 Å (2.4 Å without a hydrogen) that share no bond and no neighbour.
    private static func crowded(_ m: Molecule) -> (Int, Int)? {
        let adj = m.adjacency()
        return NeighborGrid(positions: m.positions, cellSize: 2.4).pairs(within: 2.4).first { p in
            (m.distance(p.0, p.1) < 1.7 || m.atoms[p.0].atomicNumber > 1 && m.atoms[p.1].atomicNumber > 1) &&
            !adj[p.0].contains(p.1) && !adj[p.0].contains { adj[p.1].contains($0) } && m.atoms[p.0].residue != m.atoms[p.1].residue
        }.map { ($0.0, $0.1) }
    }
}
