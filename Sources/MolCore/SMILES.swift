import Foundation
import MolSIMD

// Owned by Lead 1. SMILES writer and parser (OpenSMILES subset: organic subset, bracket atoms
// with H count / charge / isotope / class, bonds - = # $ :, branches, ring closures incl. %nn and %(nnn),
// dot-disconnected fragments). Stereo marks (@, @@, @TH1/2, /, \) are parsed into `SMILESParseResult.stereo`
// and written from 3D coordinates (Stereo.swift) or from a given StereoSpec. The lone pair of a sulfoxide counts as an implicit
// hydrogen does: right after the atom before the centre, or first (the reading PubChem has too).
// A text that begins with "InChI=" is read by InChI.swift, so InChIs work wherever SMILES do.
// The writer is deterministic but NOT canonical.

public enum SMILESError: Error, CustomStringConvertible, Equatable {
    case unexpectedCharacter(Character, position: Int)
    case unknownElement(String, position: Int)
    case unclosedBracket(position: Int)
    case unbalancedParenthesis(position: Int)
    case unclosedRing(Int)
    case danglingBond(position: Int)
    case inchi(String)
    /// The structure is understood, but not built: its configuration at this atom (0-based) could not be reached.
    case configuration(atom: Int)

    public var description: String {
        switch self {
        case let .unexpectedCharacter(c, p): return "unexpected '\(c)' at \(p)"
        case let .unknownElement(s, p): return "unknown element '\(s)' at \(p)"
        case let .unclosedBracket(p): return "unclosed '[' at \(p)"
        case let .unbalancedParenthesis(p): return "unbalanced parenthesis at \(p)"
        case let .unclosedRing(n): return "ring closure \(n) never closed"
        case let .danglingBond(p): return "bond symbol without a following atom at \(p)"
        case let .inchi(why): return "this InChI can't be read: \(why)"
        case let .configuration(atom): return "no 3D structure with the configuration given at atom \(atom + 1) was found"
        }
    }
}

public struct SMILESParseResult: Sendable {
    public var molecule: Molecule
    /// Formal charge per atom (index-aligned with `molecule.atoms`).
    public var formalCharges: [Int]
    /// Per atom: true if written as an aromatic (lowercase) atom.
    public var aromatic: [Bool]
    /// Tetrahedral centres (@ / @@) and double-bond geometry (/ \) as written.
    public var stereo = StereoSpec()
}

public enum SMILES {
    /// Organic-subset normal valences (OpenSMILES).
    static let organicValences: [Int: [Int]] = [
        5: [3], 6: [4], 7: [3, 5], 8: [2], 15: [3, 5], 16: [2, 4, 6], 9: [1], 17: [1], 35: [1], 53: [1],
    ]

    static func implicitHydrogens(z: Int, bondSum: Int, aromatic: Bool) -> Int {
        guard let vals = organicValences[z] else { return 0 }
        // Aromatic atoms: one valence unit goes to the pi system and only the lowest normal valence applies
        // (OpenSMILES). So "c" with 2 ring bonds gets 1 H, pyridine "n" (2 bonds) and substituted or fused
        // "n" (3 bonds) get 0; a pyrrole-type N-H must be written "[nH]".
        if aromatic { return max(0, vals[0] - bondSum - 1) }
        for v in vals where v >= bondSum { return v - bondSum }
        return 0
    }

    // MARK: - Parser

    /// Parses a SMILES string. Implicit hydrogens become explicit H atoms when `addHydrogens`.
    /// Coordinates are a crude non-overlapping 2D/3D layout (z = 0 plane), intended to be cleaned
    /// up by a force field; bonds and orders are exact.
    public static func parse(_ text: String, addHydrogens: Bool = true) throws -> SMILESParseResult {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("InChI=") { return try InChI.parse(trimmed, addHydrogens: addHydrogens) }
        let chars = Array(trimmed)
        var atomsZ: [Int] = []
        var arom: [Bool] = []
        var charges: [Int] = []
        var isotopes: [Int?] = []
        var explicitH: [Int?] = []  // nil = implicit (organic subset)
        var bonds: [(Int, Int, BondOrder, explicit: Bool)] = []
        var stack: [Int] = []
        var prev: Int? = nil
        var pendingBond: BondOrder? = nil
        var pendingPos = 0
        var rings: [Int: (atom: Int, order: BondOrder?, up: Bool?)] = [:]
        var i = 0
        // Stereo bookkeeping (OpenSMILES): neighbour order per atom as written (-1 = implicit H, -2 = lone pair,
        // <= -100 = open ring digit), chirality (0 none, 1 @, 2 @@), and directional single bonds (/ \).
        var nbrOrder: [[Int]] = []
        var chiral: [Int] = []
        var bondDirs: [(from: Int, to: Int, up: Bool)] = []
        var pendingUp: Bool? = nil

        func addAtom(_ z: Int, aromatic: Bool, h: Int?, charge: Int, chirality: Int = 0, isotope: Int? = nil) {
            let idx = atomsZ.count
            atomsZ.append(z); arom.append(aromatic); explicitH.append(h); charges.append(charge); isotopes.append(isotope)
            nbrOrder.append([]); chiral.append(chirality)
            if let p = prev {
                let order = pendingBond ?? ((aromatic && arom[p]) ? .aromatic : .single)
                bonds.append((p, idx, order, pendingBond != nil))
                nbrOrder[p].append(idx); nbrOrder[idx].append(p)
                if let up = pendingUp { bondDirs.append((p, idx, up)) }
            }
            // A bracket hydrogen follows the "from" atom (or comes first when there is none).
            if let h, h > 0 { nbrOrder[idx].append(contentsOf: [Int](repeating: -1, count: h)) }
            else if chirality > 0, [15, 16, 33, 34].contains(z) { nbrOrder[idx].append(-2) }
            pendingBond = nil; pendingUp = nil
            prev = idx
        }

        func elementZ(_ s: String) -> Int? {
            guard let z = Elements.atomicNumber(symbol: s), z > 0 else { return nil }
            return z
        }

        while i < chars.count {
            let c = chars[i]
            switch c {
            case "(":
                guard let p = prev else { throw SMILESError.unbalancedParenthesis(position: i) }
                stack.append(p); i += 1
            case ")":
                guard let p = stack.popLast() else { throw SMILESError.unbalancedParenthesis(position: i) }
                prev = p; i += 1
            case ".":
                prev = nil; pendingBond = nil; i += 1
            case "-": pendingBond = .single; pendingPos = i; i += 1
            case "=": pendingBond = .double; pendingPos = i; i += 1
            case "#": pendingBond = .triple; pendingPos = i; i += 1
            case "$": pendingBond = .triple; pendingPos = i; i += 1  // quadruple not representable
            case ":": pendingBond = .aromatic; pendingPos = i; i += 1
            case "/", "\\": pendingBond = pendingBond ?? .single; pendingUp = c == "/"; pendingPos = i; i += 1
            case "%", "0"..."9":
                var num: Int
                if c == "%", i + 1 < chars.count, chars[i + 1] == "(" {   // %(100): more than 99 rings open at once
                    var k = i + 2, digits = ""
                    while k < chars.count, chars[k].isNumber, digits.count < 5 { digits.append(chars[k]); k += 1 }
                    guard k < chars.count, chars[k] == ")", let n = Int(digits) else { throw SMILESError.unexpectedCharacter(c, position: i) }
                    num = n; i = k + 1
                } else if c == "%" {
                    guard i + 2 < chars.count, let d1 = chars[i + 1].wholeNumberValue, let d2 = chars[i + 2].wholeNumberValue
                    else { throw SMILESError.unexpectedCharacter(c, position: i) }
                    num = d1 * 10 + d2; i += 3
                } else {
                    // "5" with a combining accent lies between "0" and "9" too, and has no value.
                    guard let d = c.wholeNumberValue else { throw SMILESError.unexpectedCharacter(c, position: i) }
                    num = d; i += 1
                }
                guard let p = prev else { throw SMILESError.unexpectedCharacter(c, position: i - 1) }
                if let open = rings.removeValue(forKey: num) {
                    let order = pendingBond ?? open.order ?? ((arom[p] && arom[open.atom]) ? .aromatic : .single)
                    bonds.append((open.atom, p, order, pendingBond != nil || open.order != nil))
                    nbrOrder[p].append(open.atom)
                    if let slot = nbrOrder[open.atom].firstIndex(of: -100 - num) { nbrOrder[open.atom][slot] = p }
                    if let up = pendingUp { bondDirs.append((p, open.atom, up)) }
                    else if let up = open.up { bondDirs.append((open.atom, p, up)) }
                } else {
                    rings[num] = (p, pendingBond, pendingUp)
                    nbrOrder[p].append(-100 - num)
                }
                pendingBond = nil; pendingUp = nil
            case "[":
                guard let close = chars[i...].firstIndex(of: "]") else { throw SMILESError.unclosedBracket(position: i) }
                let body = Array(chars[(i + 1)..<close])
                var j = 0
                while j < body.count, body[j].isNumber { j += 1 }
                let mass = Int(String(body[..<j])) ?? 0
                guard j < body.count else { throw SMILESError.unknownElement(String(body), position: i) }
                var sym = String(body[j]); j += 1
                var aromatic = false
                if j < body.count, body[j].isLowercase, body[j].isLetter {
                    let two = sym + String(body[j])
                    if elementZ(two) != nil, !(sym.first!.isLowercase) { sym = two; j += 1 }
                    else if sym.first!.isLowercase, ["se", "as", "te"].contains(two) { sym = two; j += 1 }
                }
                if sym.first!.isLowercase { aromatic = true }
                guard let z = sym == "*" ? 0 : elementZ(sym) else { throw SMILESError.unknownElement(sym, position: i) }
                guard mass == 0 || z == 0 || Isotopes.isPossible(mass, z: z) else { throw SMILESError.unknownElement(String(body[..<j]), position: i) }
                var ats = 0
                while j < body.count, body[j] == "@" { j += 1; ats += 1 }
                // @TH1 / @TH2 are read as @ / @@; other chirality classes are ignored.
                if j + 2 < body.count, body[j] == "T", body[j + 1] == "H", let k = body[j + 2].wholeNumberValue { ats = k; j += 3 }
                else if ats == 1, j + 2 < body.count, ["AL", "SP", "TB", "OH"].contains(String(body[j...(j + 1)])), body[j + 2].isNumber {
                    ats = 0; j += 2
                    while j < body.count, body[j].isNumber { j += 1 }
                }
                var h = 0
                if j < body.count, body[j] == "H" {
                    j += 1; h = 1
                    var digits = ""
                    while j < body.count, body[j].isNumber { digits.append(body[j]); j += 1 }
                    if !digits.isEmpty {
                        guard let n = Int(digits), n <= 20 else { throw SMILESError.unexpectedCharacter("H", position: i) }
                        h = n
                    }
                }
                var charge = 0
                while j < body.count, body[j] == "+" || body[j] == "-" {
                    let sign = body[j] == "+" ? 1 : -1
                    j += 1
                    var digits = ""
                    while j < body.count, body[j].isNumber { digits.append(body[j]); j += 1 }
                    let n = digits.isEmpty ? 1 : Int(digits) ?? 1000
                    guard n <= 100, abs(charge) <= 100 else { throw SMILESError.unexpectedCharacter(sign > 0 ? "+" : "-", position: i) }
                    charge += sign * n
                }
                if j < body.count, body[j] == ":" {   // atom class ":n" (ignored)
                    j += 1
                    while j < body.count, body[j].isNumber { j += 1 }
                }
                // [Ph], [OMe] or [NO2] are not SMILES: read as P, O and N they would give another molecule.
                guard j == body.count else { throw SMILESError.unexpectedCharacter(body[j], position: i + 1 + j) }
                addAtom(z, aromatic: aromatic, h: h, charge: charge, chirality: min(ats, 2), isotope: mass > 0 && z > 0 ? mass : nil)
                i = close + 1
            case "*":
                addAtom(0, aromatic: false, h: 0, charge: 0); i += 1
            default:
                guard c.isLetter else { throw SMILESError.unexpectedCharacter(c, position: i) }
                var sym = String(c)
                if (c == "C" || c == "B"), i + 1 < chars.count, (chars[i + 1] == "l" && c == "C") || (chars[i + 1] == "r" && c == "B") {
                    sym.append(chars[i + 1]); i += 1
                }
                i += 1
                let aromatic = c.isLowercase
                let allowed: Set<String> = ["B", "C", "N", "O", "P", "S", "F", "Cl", "Br", "I", "b", "c", "n", "o", "p", "s"]
                guard allowed.contains(sym), let z = elementZ(sym) else {
                    throw SMILESError.unknownElement(sym, position: i - sym.count)
                }
                addAtom(z, aromatic: aromatic, h: nil, charge: 0)
            }
        }
        if pendingBond != nil { throw SMILESError.danglingBond(position: pendingPos) }
        if !stack.isEmpty { throw SMILESError.unbalancedParenthesis(position: chars.count) }
        if let open = rings.keys.min() { throw SMILESError.unclosedRing(open) }

        // Hydrogen counts.
        let heavyCount = atomsZ.count
        var hCounts = [Int](repeating: 0, count: heavyCount)
        for a in 0..<heavyCount {
            if let h = explicitH[a] { hCounts[a] = h; continue }
            var sum = 0
            for b in bonds where b.0 == a || b.1 == a { sum += b.2 == .aromatic ? 1 : Int(b.2.rawValue) }
            hCounts[a] = implicitHydrogens(z: atomsZ[a], bondSum: sum, aromatic: arom[a])
        }

        var mol = Molecule()
        for a in 0..<heavyCount {
            mol.atoms.append(Atom(id: a, atomicNumber: atomsZ[a], position: .zero))
            mol.atoms[a].isotope = isotopes[a]
        }
        var seen = Set<Int64>()
        for b in bonds where b.0 != b.1 {
            let bond = Bond(b.0, b.1, order: b.2)
            if seen.insert(Int64(bond.a) << 32 | Int64(bond.b)).inserted { mol.bonds.append(bond) }
        }
        var fc = charges, ar = arom
        var hydrogensOf = [[Int]](repeating: [], count: heavyCount)
        if addHydrogens {
            for a in 0..<heavyCount {
                for _ in 0..<hCounts[a] {
                    let idx = mol.atoms.count
                    mol.atoms.append(Atom(id: idx, atomicNumber: 1, position: .zero))
                    mol.bonds.append(Bond(a, idx))
                    fc.append(0); ar.append(false)
                    hydrogensOf[a].append(idx)
                }
            }
        }
        mol.charge = charges.reduce(0, +)
        layout(&mol)
        var result = SMILESParseResult(molecule: mol, formalCharges: fc, aromatic: ar)
        if addHydrogens {
            result.stereo = stereoSpec(heavyCount: heavyCount, nbrOrder: nbrOrder, chiral: chiral,
                                       hydrogensOf: hydrogensOf, bonds: mol.bonds, bondDirs: bondDirs)
        }
        return result
    }

    /// Stereo elements from the parser's bookkeeping (needs explicit hydrogens for "[C@H]"-type centres).
    static func stereoSpec(heavyCount: Int, nbrOrder: [[Int]], chiral: [Int], hydrogensOf: [[Int]],
                           bonds: [Bond], bondDirs: [(from: Int, to: Int, up: Bool)]) -> StereoSpec {
        var spec = StereoSpec()
        for c in 0..<heavyCount where chiral[c] > 0 {
            var hs = hydrogensOf[c]
            var order: [Int] = []
            for v in nbrOrder[c] {
                if v == -1 { if !hs.isEmpty { order.append(hs.removeFirst()) } }
                else if v == -2 { if nbrOrder[c].count == 4 { order.append(c) } }
                else if v >= 0 { order.append(v) }
            }
            // organic-subset implicit H on a chiral atom isn't in nbrOrder; it can't be, since chirality needs brackets
            // Two rings closed with the same atom leave three; so do the lone pairs of elements that turn inside out (N).
            guard order.count == 4, Set(order).count == 4 else { continue }
            spec.tetrahedral.append(TetraStereo(center: c, neighbors: order, anticlockwise: chiral[c] == 1))
        }
        // u(A, N): +1 for "/" written A→N, −1 for "/" written N→A ("\\" the reverse). cis ⇔ equal signs.
        func u(_ a: Int, _ nb: Int) -> Int? {
            for d in bondDirs {
                if d.from == a && d.to == nb { return d.up ? 1 : -1 }
                if d.to == a && d.from == nb { return d.up ? -1 : 1 }
            }
            return nil
        }
        guard !bondDirs.isEmpty else { return spec }
        let adj = nbrOrder.map { $0.filter { $0 >= 0 } }
        for b in bonds where b.order == .double && b.a < heavyCount && b.b < heavyCount {
            let na = nbrOrder[b.a].filter { $0 >= 0 && $0 != b.b }
            let nb = nbrOrder[b.b].filter { $0 >= 0 && $0 != b.a }
            var refA: (Int, Int)? = nil, refB: (Int, Int)? = nil
            for x in na { if let s = u(b.a, x) { refA = (x, s); break } }
            for y in nb { if let s = u(b.b, y) { refB = (y, s); break } }
            // Marks around a small ring's double bond belong to its neighbours.
            if let ra = refA, let rb = refB, Stereo.smallRing(adj, b.a, b.b) == nil {
                spec.doubleBonds.append(DoubleBondStereo(a: b.a, b: b.b, refA: ra.0, refB: rb.0, cis: ra.1 == rb.1))
            }
        }
        return spec
    }

    /// Simple BFS layout: each atom placed at bond length from its parent, children fanned out
    /// at 120° steps, components offset along x. Not a real 2D depiction.
    static func layout(_ mol: inout Molecule) {
        let n = mol.atoms.count
        guard n > 0 else { return }
        let adj = mol.adjacency()
        var placed = [Bool](repeating: false, count: n)
        var dir = [Vec3](repeating: Vec3(1, 0, 0), count: n)
        var xOffset = 0.0
        for start in 0..<n where !placed[start] {
            placed[start] = true
            mol.atoms[start].position = Vec3(xOffset, 0, 0)
            var queue = [start], head = 0
            var maxX = xOffset
            while head < queue.count {
                let u = queue[head]; head += 1
                let kids = adj[u].filter { !placed[$0] }
                let base = atan2(dir[u].y, dir[u].x)
                let spread = [0.0, 60, -60, 120, -120, 180, 30, -30, 90, -90, 150, -150]
                for (k, v) in kids.enumerated() {
                    let ang = degToRad(spread[k % spread.count]) + base + (k >= spread.count ? 0.2 : 0)
                    let d = Vec3(cos(ang), sin(ang), 0)
                    let len = max(0.7, mol.atoms[u].element.covalentRadius + mol.atoms[v].element.covalentRadius)
                    // Flat (z = 0): a placeholder sketch, never read as 3D (stereo comes from the SMILES itself).
                    let p = mol.atoms[u].position + d * len
                    mol.atoms[v].position = p
                    dir[v] = d
                    placed[v] = true
                    queue.append(v)
                    maxX = max(maxX, p.x)
                }
            }
            xOffset = maxX + 3.0
        }
    }

    // MARK: - Writer

    /// Writes a SMILES string. Hydrogens bonded to exactly one heavy atom are folded into
    /// implicit/bracket H counts. Bonds with `.aromatic` order are written with lowercase atoms.
    /// `formalCharges` (index-aligned) adds bracket charges; default all 0.
    /// `stereo`: write @ / @@ for tetrahedral centres and / \\ for double bonds, read from the 3D coordinates
    /// (flat or zero coordinates give none). `spec` (indices of `mol`, e.g. from `SMILES.parse`) is written instead of
    /// the geometry when given. Structures over 5000 atoms are written without stereo.
    public static func write(_ mol: Molecule, formalCharges: [Int]? = nil, stereo: Bool = true, spec: StereoSpec? = nil) -> String {
        writeOrdered(mol, formalCharges: formalCharges, stereo: stereo, spec: spec).smiles
    }

    /// `write` plus the atom written at each position: atom k of the parsed string is atom `order[k]` of `mol`.
    public static func writeOrdered(_ mol: Molecule, formalCharges: [Int]? = nil, stereo: Bool = true,
                                    spec: StereoSpec? = nil) -> (smiles: String, order: [Int]) {
        let n = mol.atoms.count
        guard n > 0 else { return ("", []) }
        let adj = mol.adjacency()
        var orderOf: [Int64: BondOrder] = [:]
        for b in mol.bonds { orderOf[Int64(b.a) << 32 | Int64(b.b)] = b.order }
        func order(_ i: Int, _ j: Int) -> BondOrder { orderOf[Int64(min(i, j)) << 32 | Int64(max(i, j))] ?? .single }

        // The configuration: a given spec is written only where it means something (no marks on a CH2 group).
        let found = stereo && n <= 5000 && spec.map({ !$0.isEmpty }) ?? true ? spec.map { Stereo.meaningful($0, in: mol) } ?? Stereo.perceive(mol) : StereoSpec()
        let folded = foldedHydrogens(mol, adj, formalCharges: formalCharges, stereo: found)
        var hCount = [Int](repeating: 0, count: n)
        for i in 0..<n where folded[i] { hCount[adj[i][0]] += 1 }
        var aromaticAtom = [Bool](repeating: false, count: n)
        for b in mol.bonds where b.order == .aromatic { aromaticAtom[b.a] = true; aromaticAtom[b.b] = true }

        // Spanning-tree DFS to find ring closures.
        var visited = [Bool](repeating: false, count: n)
        var children = [[Int]](repeating: [], count: n)
        var treeEdge = Set<Int64>()
        var roots: [Int] = []
        var backEdges: [(Int, Int)] = []
        func key(_ i: Int, _ j: Int) -> Int64 { Int64(min(i, j)) << 32 | Int64(max(i, j)) }
        var visitOrder: [Int] = []
        // Programs disagree on the lone pair of a centre that is written first, so another atom is.
        let lonePairs = Set(found.tetrahedral.filter { $0.neighbors.contains($0.center) }.map(\.center))
        for first in 0..<n where !visited[first] && !folded[first] {
            let s = lonePairs.contains(first) ? adj[first].first { !folded[$0] && !lonePairs.contains($0) } ?? first : first
            roots.append(s)
            var stack: [(Int, Int?)] = [(s, nil)]
            while let (u, parent) = stack.popLast() {
                if visited[u] { continue }
                visited[u] = true
                visitOrder.append(u)
                if let p = parent { children[p].append(u); treeEdge.insert(key(p, u)) }
                for v in adj[u].reversed() where !folded[v] && !visited[v] { stack.append((v, u)) }
            }
        }
        var rank = [Int](repeating: 0, count: n)
        for (r, a) in visitOrder.enumerated() { rank[a] = r }
        var parentOf = [Int](repeating: -1, count: n)
        for u in 0..<n { for v in children[u] { parentOf[v] = u } }
        var seenBack = Set<Int64>()
        for u in 0..<n where !folded[u] {
            for v in adj[u] where !folded[v] && !treeEdge.contains(key(u, v)) {
                if seenBack.insert(key(u, v)).inserted { backEdges.append(rank[u] < rank[v] ? (u, v) : (v, u)) }
            }
        }
        // Assign ring digits in output order: opening at the earlier atom.
        backEdges.sort { (rank[$0.0], rank[$0.1]) < (rank[$1.0], rank[$1.1]) }
        var inUse = Set<Int>()
        var openAt = [[(Int, Int)]](repeating: [], count: n)  // (partner, digit)
        var closeEvents: [Int: [(Int, Int)]] = [:]
        // Simulate output order to reuse digits.
        var events: [(atom: Int, open: Bool, edge: Int)] = []
        for (e, (u, v)) in backEdges.enumerated() { events.append((u, true, e)); events.append((v, false, e)) }
        events.sort { rank[$0.atom] != rank[$1.atom] ? rank[$0.atom] < rank[$1.atom] : (!$0.open && $1.open) }
        var digitOf = [Int](repeating: 0, count: backEdges.count)
        for ev in events {
            if ev.open {
                var d = 1
                while inUse.contains(d) { d += 1 }
                inUse.insert(d); digitOf[ev.edge] = d
            } else { inUse.remove(digitOf[ev.edge]) }
        }
        for (e, (u, v)) in backEdges.enumerated() {
            openAt[u].append((v, digitOf[e]))
            closeEvents[v, default: []].append((u, digitOf[e]))
        }

        // ---- Stereo from geometry ----
        var chiralTag = [String](repeating: "", count: n)
        var marks: [Int64: Int] = [:]        // single bond → 1 "/" or −1 "\", as written (see directionMarks)
        if !found.isEmpty {
            for t in found.tetrahedral where !folded[t.center] {
                let c = t.center
                // neighbour order as written: parent, lone pair, hydrogens, ring closures (as emitted), branches
                var w: [Int] = []
                if parentOf[c] >= 0 { w.append(parentOf[c]) }
                if t.neighbors.contains(c) { w.append(c) }
                w += adj[c].filter { folded[$0] }
                w += (closeEvents[c] ?? []).map(\.0) + openAt[c].map(\.0) + children[c]
                guard let ac = t.parity(for: w) else { continue }
                chiralTag[c] = ac ? "@" : "@@"
            }
            marks = directionMarks(mol, doubles: found.doubleBonds.map { ($0.a, $0.b) }, spec: spec == nil ? nil : found, parentOf: parentOf, rank: rank,
                                   folded: folded, order: order)
        }

        /// `opening`: at the first digit of a ring closure. Its mark stands at the second.
        func bondSymbol(_ i: Int, _ j: Int, opening: Bool = false) -> String {
            if !opening, let m = marks[key(i, j)], m != 0 { return m > 0 ? "/" : "\\" }
            switch order(i, j) {
            case .single: return (aromaticAtom[i] && aromaticAtom[j]) ? "-" : ""
            case .aromatic: return ""
            case .double: return "="
            case .triple: return "#"
            }
        }
        func digitString(_ d: Int) -> String { d < 10 ? String(d) : d < 100 ? "%\(d)" : "%(\(d))" }

        func atomString(_ i: Int) -> String {
            let z = mol.atoms[i].atomicNumber
            let sym = z == 0 ? "*" : Elements.symbol(z)
            let charge = formalCharges?[i] ?? 0
            let arom = aromaticAtom[i]
            var sum = 0
            for v in adj[i] where !folded[v] {
                let o = order(i, v)
                sum += o == .aromatic ? 1 : Int(o.rawValue)
            }
            let canArom = [5, 6, 7, 8, 15, 16].contains(z)
            let symText = (arom && (canArom || z == 34 || z == 33)) ? sym.lowercased() : sym
            let isotope = mol.atoms[i].isotope
            if z != 0, charge == 0, isotope == nil, chiralTag[i].isEmpty, SMILES.organicValences[z] != nil, (!arom || canArom),
               implicitHydrogens(z: z, bondSum: sum, aromatic: arom && canArom) == hCount[i] {
                return symText
            }
            var s = "[" + (isotope.map(String.init) ?? "") + symText + chiralTag[i]
            if hCount[i] == 1 { s += "H" } else if hCount[i] > 1 { s += "H\(hCount[i])" }
            if charge > 0 { s += charge == 1 ? "+" : "+\(charge)" }
            if charge < 0 { s += charge == -1 ? "-" : "-\(-charge)" }
            return s + "]"
        }

        // Iterative pre-order walk of the spanning tree (an explicit stack instead of recursion, so long
        // chains can't overflow the thread stack: 1 MB on Windows' main thread, less on worker threads).
        enum Step { case atom(Int), text(String) }
        var out = ""
        var written: [Int] = []
        var steps: [Step] = []
        for (k, r) in roots.enumerated() {
            if k > 0 { out += "." }
            steps.append(.atom(r))
            while let step = steps.popLast() {
                switch step {
                case .text(let s):
                    out += s
                case .atom(let u):
                    out += atomString(u)
                    written.append(u)
                    for (partner, d) in closeEvents[u] ?? [] { out += bondSymbol(u, partner) + digitString(d) }
                    for (partner, d) in openAt[u] { out += bondSymbol(u, partner, opening: true) + digitString(d) }
                    // Pushed in reverse, so they pop as: "(" bond child … ")" for every child but the last.
                    let kids = children[u]
                    for (k, v) in kids.enumerated().reversed() {
                        let last = k == kids.count - 1
                        if !last { steps.append(.text(")")) }
                        steps.append(.atom(v))
                        steps.append(.text(bondSymbol(u, v)))
                        if !last { steps.append(.text("(")) }
                    }
                }
            }
        }
        return (out, written)
    }

    /// Hydrogens written as a count of the atom they are on ("[nH]") and not as atoms: all but isotopes, ions, those of H2 and
    /// the one that gives C=N–H its geometry.
    static func foldedHydrogens(_ mol: Molecule, _ adj: [[Int]], formalCharges: [Int]?, stereo: StereoSpec) -> [Bool] {
        var folded = mol.atoms.indices.map { i in
            mol.atoms[i].atomicNumber == 1 && adj[i].count == 1 && mol.atoms[adj[i][0]].atomicNumber > 1 && (formalCharges?[i] ?? 0) == 0
                && mol.atoms[i].isotope == nil
        }
        for h in imineHydrogens(mol, adj, stereo) { folded[h] = false }
        return folded
    }

    /// The hydrogens of C=N–H (and N=N–H) that make the double bond cis or trans.
    static func imineHydrogens(_ mol: Molecule, _ adj: [[Int]], _ stereo: StereoSpec) -> [Int] {
        stereo.doubleBonds.flatMap { [($0.a, $0.b), ($0.b, $0.a)] }.compactMap { x, other in
            let rest = adj[x].filter { $0 != other }
            return mol.atoms[x].atomicNumber == 7 && rest.count == 1 && mol.atoms[rest[0]].atomicNumber == 1 ? rest[0] : nil
        }
    }

    /// The marks / and \ around `doubles`: single bond → 1 "/", −1 "\" or 0 (none), as written from parent to child, or for a
    /// ring closure from the atom with the second digit.
    /// A single bond between two double bonds serves both, so the marks are worked out together: first which bonds carry
    /// the same mark and which opposite ones, then the marks themselves, one connected group at a time. `rank`: when each
    /// atom is written.
    private static func directionMarks(_ mol: Molecule, doubles: [(a: Int, b: Int)], spec: StereoSpec?, parentOf: [Int], rank: [Int], folded: [Bool],
                                       order: (Int, Int) -> BondOrder) -> [Int64: Int] {
        let adj = mol.adjacency()
        func key(_ i: Int, _ j: Int) -> Int64 { Int64(min(i, j)) << 32 | Int64(max(i, j)) }
        func inTree(_ i: Int, _ j: Int) -> Bool { parentOf[i] == j || parentOf[j] == i }
        /// Substituents of `x` on single bonds: those written between their two atoms, then those on ring closures.
        func written(_ x: Int, except other: Int) -> [Int] {
            let all = adj[x].filter { $0 != other && !folded[$0] && order(x, $0) == .single }
            return all.filter { inTree(x, $0) } + all.filter { !inTree(x, $0) }
        }
        // With u(x, n) = the mark of a bond read from x to n: cis ⇔ u(a, ra) = u(b, rb).
        func away(_ x: Int, _ n: Int) -> Int { (inTree(x, n) ? parentOf[n] == x : rank[x] > rank[n]) ? 1 : -1 }
        var relations: [Int64: [(other: Int64, sign: Int)]] = [:]
        func relate(_ x: Int64, _ y: Int64, _ sign: Int) {
            relations[x, default: []].append((y, sign)); relations[y, default: []].append((x, sign))
        }
        var starts: [Int64] = [], given = Set<Int64>()
        for (a, b) in doubles {
            guard let ra = written(a, except: b).first, let rb = written(b, except: a).first else { continue }
            let cis: Bool
            if let db = spec?.doubleBonds.first(where: { ($0.a == a && $0.b == b) || ($0.a == b && $0.b == a) }) {
                cis = db.a == a ? db.cis(refA: ra, refB: rb) : db.cis(refA: rb, refB: ra)
            } else if let c = Stereo.isCis(mol, ra, a, b, rb) { cis = c } else { continue }
            relate(key(a, ra), key(b, rb), (cis ? 1 : -1) * away(a, ra) * away(b, rb))
            starts.append(key(a, ra)); given.insert(key(a, b))
        }
        guard !starts.isEmpty else { return [:] }
        for b in mol.bonds where b.order == .double {
            func marked(_ x: Int, _ other: Int) -> [Int] { written(x, except: other).filter { relations[key(x, $0)] != nil } }
            let na = marked(b.a, b.b), nb = marked(b.b, b.a)
            guard !na.isEmpty, !nb.isEmpty else { continue }   // marks at one end only say nothing (C=O, S=O, =CH2)
            for (x, n) in [(b.a, na), (b.b, nb)] where n.count == 2 {   // two substituents of one atom are on opposite sides
                relate(key(x, n[0]), key(x, n[1]), -away(x, n[0]) * away(x, n[1]))
            }
            // Marks that belong to its neighbours give this double bond a geometry too: in a small ring it has to be the ring's.
            // (Elsewhere it has two equal substituents at one end, and either is right.)
            if !given.contains(key(b.a, b.b)), let ring = Stereo.smallRing(adj, b.a, b.b) {
                let cis = (na[0] == ring.a) == (nb[0] == ring.b)
                relate(key(b.a, na[0]), key(b.b, nb[0]), (cis ? 1 : -1) * away(b.a, na[0]) * away(b.b, nb[0]))
            }
        }
        var marks: [Int64: Int] = [:]
        for start in starts where marks[start] == nil {
            var group = [start], next = 0, consistent = true
            marks[start] = 1
            while next < group.count {
                let bond = group[next]; next += 1
                for r in relations[bond] ?? [] {
                    let want = marks[bond]! * r.sign
                    if let have = marks[r.other] { if have != want { consistent = false } } else { marks[r.other] = want; group.append(r.other) }
                }
            }
            // A ring of double bonds with an odd number of cis ones: no set of marks says that, and a wrong one is worse than none.
            if !consistent { for bond in group { marks[bond] = 0 }; continue }
            // All marks of a group can be turned round at once. The first one written is "/", so that the same molecule
            // gives the same (canonical) SMILES, whichever double bond the group was begun with.
            func place(_ bond: Int64) -> (Int, Int, Int) {
                let i = Int(bond >> 32), j = Int(bond & 0xffff_ffff)
                return (max(rank[i], rank[j]), inTree(i, j) ? 0 : 1, min(rank[i], rank[j]))
            }
            if let first = group.min(by: { place($0) < place($1) }), marks[first] == -1 { for bond in group { marks[bond]! *= -1 } }
        }
        return marks
    }
}

extension Molecule {
    /// SMILES string (non-canonical). See `SMILES.write`.
    public func smiles(formalCharges: [Int]? = nil) -> String { SMILES.write(self, formalCharges: formalCharges) }

    /// Builds a molecule from SMILES with explicit hydrogens and a crude layout.
    public init(smiles: String, addHydrogens: Bool = true) throws {
        self = try SMILES.parse(smiles, addHydrogens: addHydrogens).molecule
    }
}
